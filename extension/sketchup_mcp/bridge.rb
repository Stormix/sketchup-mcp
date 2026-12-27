# frozen_string_literal: true

require 'socket'
require 'json'
require 'securerandom'
require 'fileutils'
require 'digest/sha2'

module SketchupMCP
  FRAME_BYTES = 4 * 1024 * 1024

  class Job
    WRITES = %w[apply undo test_apply rollback_test].freeze
    attr_reader :request, :queued_at, :bytes, :reply, :fingerprint

    def initialize(request, bytes)
      @request = request
      @bytes = bytes
      if WRITES.include?(request['action'])
        @fingerprint = Digest::SHA256.digest(JSON.generate(request.values_at('action', 'revision', 'scope', 'ops', 'test_run')))
      end
      @queued_at = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
      @reply = Queue.new
      @state = :pending
      @lock = Mutex.new
    end

    def cancel
      @lock.synchronize do
        return false unless @state == :pending

        @state = :cancelled
        true
      end
    end

    # A cancellation must never be acknowledged after the last pre-commit check.
    def check!(commit: false)
      Thread.pass if commit
      @lock.synchronize do
        raise 'request cancelled' if @state == :cancelled

        @state = :committing if commit
      end
    end
  end

  class Bridge
    MAX_CLIENTS = 16
    MAX_QUEUED = 12
    EARLY_CANCEL_SECONDS = 30
    MAX_EARLY_CANCELS = 128

    def initialize
      @token = SecureRandom.hex(32)
      @jobs = SizedQueue.new(MAX_QUEUED)
      @pending = {}
      @early_cancels = {}
      @clients = {}
      @lock = Mutex.new
      @server = TCPServer.new('127.0.0.1', 0)
      @directory = File.join(ENV.fetch('LOCALAPPDATA'), 'SketchupMCP', 'sessions')
      FileUtils.mkdir_p(@directory, mode: 0o700)
    end

    def start
      @listener = Thread.new do
        loop do
          socket = @server.accept
          @lock.synchronize do
            if @clients.size < MAX_CLIENTS
              @clients[socket] = Thread.new(socket) { |client| serve(client) }
            else
              socket.close
            end
          end
        end
      rescue IOError, SystemCallError
        nil if @server.closed?
      end
    end

    def publish(session, build, title = 'Untitled')
      unpublish unless session == @session
      @session = session
      metadata = { session: session, port: @server.addr[1], token: @token,
                   build: build, ruby: RUBY_VERSION, pid: Process.pid, title: title }
      @file = File.join(@directory, "#{session}.json")
      temporary = "#{@file}.tmp"
      File.open(temporary, File::WRONLY | File::CREAT | File::EXCL | File::BINARY, 0o600) do |file|
        file.write(JSON.generate(metadata))
      end
      File.rename(temporary, @file)
    ensure
      FileUtils.rm_f(temporary) if temporary
    end

    def unpublish
      @session = nil
      FileUtils.rm_f(@file) if @file
      @file = nil
    end

    def close
      unpublish
      @server.close
      @lock.synchronize do
        @clients.each_key(&:close)
        @pending.each_value do |job|
          job.cancel
          job.reply << { 'ok' => false, 'error' => 'host stopped' }
        end
      end
    end

    # Called by the repeating SketchUp timer, one request per UI turn.
    def tick(session)
      # Some SketchUp builds run Ruby workers only while a Ruby callback is active.
      Thread.pass
      return if @jobs.empty?

      job = @jobs.pop(true)
      job.reply << session.dispatch(job)
      Thread.pass
    end

    private

    def serve(socket)
      socket.binmode
      socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
      buffer = +''.b
      authenticated = false
      loop do
        unless (newline = buffer.index("\n"))
          break if buffer.bytesize >= FRAME_BYTES
          break unless IO.select([socket], nil, nil, authenticated && buffer.empty? ? nil : 10)

          buffer << socket.readpartial([65_536, FRAME_BYTES - buffer.bytesize].min)
          next
        end
        line = buffer.slice!(0, newline + 1)
        request = JSON.parse(line, max_nesting: 48)
        break unless request.is_a?(Hash) && request.delete('token') == @token

        authenticated = true
        reply = submit(request, line.bytesize)
        encoded = JSON.generate(reply)
        encoded = '{"ok":false,"error":"response exceeds 4 MiB, request fewer fields or rows"}' if encoded.bytesize >= FRAME_BYTES
        socket.write(encoded, "\n")
      end
    rescue IOError, SystemCallError, JSON::JSONError
      nil
    ensure
      socket.close
      @lock.synchronize { @clients.delete(socket) }
    end

    def submit(request, bytes)
      unless @session && request['session'] == @session
        return { 'ok' => false, 'error' => 'model session changed' }
      end
      unless %w[agent id].all? { |key| request[key].is_a?(String) && request[key].bytesize.between?(1, 200) }
        return { 'ok' => false, 'error' => 'agent and id are required' }
      end

      key = request.values_at('session', 'agent', 'id')
      job = Job.new(request, bytes)
      @lock.synchronize do
        if request['action'] == 'cancel'
          return cancel(key)
        end
        return { 'ok' => false, 'error' => 'request already pending' } if @pending.key?(key)

        if request['action'] != 'receipt' && @early_cancels.fetch(key, 0) > Process.clock_gettime(Process::CLOCK_MONOTONIC)
          job.cancel
        end
        @jobs.push(job, true)
        @early_cancels.delete(key) unless request['action'] == 'receipt'
        @pending[key] = job
      end
      begin
        job.reply.pop
      ensure
        @lock.synchronize { @pending.delete(key) }
      end
    rescue ThreadError
      { 'ok' => false, 'error' => 'SketchUp queue full' }
    end

    def cancel(key)
      if (job = @pending[key])
        return { 'ok' => false, 'error' => 'no cancellable request' } unless job.cancel

        return { 'ok' => true, 'session' => @session, 'results' => [{ 'cancelled' => true }] }
      end

      # The second socket can overtake a request still being planned in Blood.
      @early_cancels.delete(key)
      @early_cancels.shift if @early_cancels.size >= MAX_EARLY_CANCELS
      @early_cancels[key] = Process.clock_gettime(Process::CLOCK_MONOTONIC) + EARLY_CANCEL_SECONDS
      { 'ok' => false, 'error' => 'no cancellable request; a matching arrival within 30 seconds will be checked' }
    end
  end
end
