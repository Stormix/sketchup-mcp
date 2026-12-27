# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'timeout'
require_relative '../extension/sketchup_mcp/bridge'
require_relative '../extension/sketchup_mcp/session'

module Sketchup
  class << self
    attr_accessor :active_model

    def version = 'simulated'
    def undo = active_model.undo
  end
end

module SketchupMCP
  module Geometry
    def self.handles?(op) = %w[add change fail].include?(op)
    def self.capabilities(_model) = {}

    def self.apply(session, op)
      raise 'not on the main thread' unless Thread.current == Thread.main
      raise 'invalid geometry' if op['op'] == 'fail'

      if op['op'] == 'change'
        target = session.target(op)
        target.value = op['value']
        return { 'path' => session.pid(target) }
      end
      session.model.add
      { 'count' => session.model.count }
    end
  end

  module Views
    def self.handles?(_op) = false
    def self.file?(_op) = false
    def self.capabilities(_model) = {}
  end

  module Query
    def self.handles?(_op) = false
    def self.measure(_session, path, _fields) = { 'path' => path }
  end
end

class HostTest < Minitest::Test
  class Leaf
    attr_accessor :persistent_id, :value, :locked, :parent

    def initialize(id)
      @persistent_id = id
    end

    def valid? = true
    def locked? = @locked
    def set_attribute(_dict, _key, value) = @marker = value
    def get_attribute(_dict, _key) = @marker
    def delete_attribute(_dict) = @marker = nil
  end

  class Instance < Leaf
    Definition = Struct.new(:entities, :instances)
    attr_accessor :definition

    def make_unique
      definition.instances.delete(self)
      copy = definition.entities.first.dup
      copy.persistent_id += 100
      self.definition = Definition.new([copy], [self])
      copy.parent = definition
    end
  end

  class Model
    attr_reader :selection, :count, :events, :instances
    attr_accessor :session, :before_commit

    def initialize
      @selection = [Leaf.new(1)]
      @selection.first.parent = self
      @count = 0
      @events = []
      @instances = [Instance.new(10), Instance.new(20)]
      definition = Instance::Definition.new([Leaf.new(30)], @instances.dup)
      definition.entities.first.parent = definition
      @instances.each do |inst|
        inst.definition = definition
        inst.parent = self
      end
    end

    def instance_path_from_pid_path(identifier)
      return [@selection.first] if identifier == '1'

      id, child_id = identifier.split('.').map(&:to_i)
      parent = instances.find { |i| i.persistent_id == id }
      raise 'missing parent' unless parent

      child = parent.definition.entities.find { |item| item.persistent_id == child_id }
      [parent, child]
    end

    def active_path = nil

    def start_operation(_description, _suppress_redraw)
      raise 'nested' if @open

      @events << :start
      @snapshot = @count
      @open = true
    end

    def add
      raise 'unprotected write' unless @open

      @count += 1
      @before_commit&.call
    end

    def commit_operation
      @events << :commit
      @previous = @snapshot
      @open = false
      session.changed!
      true
    end

    def abort_operation
      @events << :abort
      @count = @snapshot
      @open = false
      true
    end

    def undo
      @events << :undo
      @count = @previous
      session.changed!
    end
  end

  def setup
    @model = Sketchup.active_model = Model.new
    @session = @model.session = SketchupMCP::Session.new(@model)
  end

  def request(action = 'apply', **values)
    { 'session' => @session.id, 'agent' => 'a', 'id' => SecureRandom.hex(8), 'action' => action,
      'revision' => @session.revision, 'ops' => [{ 'op' => 'add' }] }.merge(values.transform_keys(&:to_s))
  end

  def dispatch(request)
    @session.dispatch(SketchupMCP::Job.new(request, JSON.generate(request).bytesize))
  end

  def test_failed_batch_and_one_step_undo
    failed = dispatch(request(ops: [{ 'op' => 'add' }, { 'op' => 'fail' }]))
    refute failed['ok']
    assert_equal 0, @model.count
    assert dispatch(request(ops: [{ 'op' => 'add' }] * 3))['ok']
    assert_equal 3, @model.count
    refute dispatch(request('undo', agent: 'b'))['ok']
    assert dispatch(request('undo'))['ok']
    assert_equal 0, @model.count
    assert_equal %i[start abort start commit undo], @model.events
  end

  def test_stale_edit_model_switch_and_human_undo_protection
    competing = request(agent: 'b')
    assert dispatch(request)['ok']
    assert_match(/stale/, dispatch(competing)['error'])
    @session.changed!
    refute dispatch(request('undo'))['ok']
    Sketchup.active_model = Model.new
    assert_match(/model session/, dispatch(request)['error'])
    assert_equal [:start, :commit], @model.events
  end

  def test_preview_aliases_selection_and_lock
    op = { 'op' => 'change', 'path' => '10.30', 'value' => 999 }
    assert_equal 2, dispatch(request('preview', ops: [op])).dig('results', 0, 'affected', 0, 'copies')
    assert_empty @model.events
    select = { 'op' => 'select', 'paths' => ['10.30'] }
    assert dispatch(request('query', ops: [select]))['ok']
    assert_equal ['10.30'], dispatch(request('status')).dig('results', 0, 'selection')
    assert_equal [], dispatch(request('status', agent: 'b')).dig('results', 0, 'selection')
    assert_equal [1], @model.selection.map(&:persistent_id)
    @model.instances.last.locked = true
    assert_match(/locked/, dispatch(request(scope: 'all', ops: [op]))['error'])
    result = dispatch(request(ops: [op]))
    assert_equal '10.130', result.dig('results', 0, 'path')
    first, other = @model.instances.map { |i| i.definition.entities.first }
    assert_equal 999, first.value
    assert_nil other.value
  end

  def test_ruby_runs_without_a_prompt
    assert_equal true, dispatch(request('status')).dig('results', 0, 'capabilities', 'ruby')
    assert_equal '2', dispatch(request(ops: [{ 'op' => 'ruby', 'code' => '1+1' }])).dig('results', 0, 'value')
    long = "#{'# padding' * 1000}\n2+2"
    assert_equal '4', dispatch(request(ops: [{ 'op' => 'ruby', 'code' => long }])).dig('results', 0, 'value')
  end

  def test_guardrails
    assert_match(/provide Ruby code/, dispatch(request(ops: [{ 'op' => 'ruby', 'code' => '' }]))['error'])
    assert_match(/wrong action/, dispatch(request('query'))['error'])
    assert_match(/wrong action/, dispatch(request(ops: [{ 'op' => 'select' }]))['error'])
    assert_match(/scope/, dispatch(request(scope: 'unexpected'))['error'])
    assert_match(/512/, dispatch(request(ops: [{ 'op' => 'add' }] * 513))['error'])
    assert_empty @model.events
  end

  def test_cancellation_can_overtake_a_request_while_it_is_being_planned
    original = ENV['LOCALAPPDATA']
    Dir.mktmpdir do |dir|
      ENV['LOCALAPPDATA'] = dir
      bridge = SketchupMCP::Bridge.new
      bridge.start
      bridge.publish(@session.id, Sketchup.version)
      endpoint = JSON.parse(File.read(Dir[File.join(dir, 'SketchupMCP/sessions/*.json')].fetch(0)))
      socket = TCPSocket.new('127.0.0.1', endpoint.fetch('port'))
      Timeout.timeout(8) do
        send_request = lambda do |req|
          socket.puts JSON.generate(req.merge('token' => endpoint.fetch('token')))
          until IO.select([socket], nil, nil, 0)
            bridge.tick(@session)
            Thread.pass
          end
          JSON.parse(socket.gets)
        end
        edit = request
        cancel = edit.merge('action' => 'cancel')
        assert_match(/no cancellable request/, send_request.call(cancel)['error'])
        assert_match(/cancelled/, send_request.call(edit)['error'])
        assert_empty @model.events
        assert send_request.call(edit)['ok']
        refute send_request.call(cancel)['ok']
        assert send_request.call(edit)['replayed']
        assert_equal 1, @model.count
      end
    ensure
      socket&.close
      bridge&.close
    end
  ensure
    ENV['LOCALAPPDATA'] = original
  end

  def test_real_loopback_with_synthetic_dispatch
    original = ENV['LOCALAPPDATA']
    Dir.mktmpdir do |dir|
      ENV['LOCALAPPDATA'] = dir
      bridge = SketchupMCP::Bridge.new
      bridge.start
      bridge.publish(@session.id, Sketchup.version)
      file = File.join(dir, 'SketchupMCP', 'sessions', "#{@session.id}.json")
      endpoint = JSON.parse(File.read(file))
      sockets = Array.new(3) { TCPSocket.new('127.0.0.1', endpoint.fetch('port')) }
      client, second, denied = sockets
      timeout = 8
      Timeout.timeout(timeout) do
        denied.puts JSON.generate(request('status', token: 'bad'))
        assert_nil denied.gets
        token = endpoint.fetch('token')
        edit = request(token: token, diagnostics: true)
        send_request = lambda do |socket, req|
          socket.puts JSON.generate(req)
          until IO.select([socket], nil, nil, 0)
            bridge.tick(@session)
            Thread.pass
          end
          JSON.parse(socket.gets)
        end
        assert send_request.call(client, edit)['ok']
        assert send_request.call(client, edit)['replayed']
        refute send_request.call(second, edit.merge('scope' => 'all'))['ok']
        assert_equal 1, @model.count

        lost = request(token: token)
        client.puts JSON.generate(lost)
        client.close
        until @model.count == 2
          bridge.tick(@session)
          Thread.pass
        end
        receipt = send_request.call(second, lost.merge('action' => 'receipt'))
        assert receipt['replayed']
        assert send_request.call(second, lost)['replayed']
        assert_equal 2, @model.count

        cancel = TCPSocket.new('127.0.0.1', endpoint.fetch('port'))
        sockets << cancel
        edit = request(token: token)
        @model.before_commit = lambda do
          cancel.puts JSON.generate(edit.merge('action' => 'cancel'))
          assert JSON.parse(cancel.gets)['ok']
        end
        assert_match(/cancelled/, send_request.call(second, edit)['error'])
        assert_equal 2, @model.count
        assert_equal :abort, @model.events.last
        bridge.publish(SecureRandom.hex(16), Sketchup.version)
        refute File.exist?(file)
        refute send_request.call(second, request(token: token))['ok']
      end
    ensure
      sockets&.each(&:close)
      bridge&.close
    end
  ensure
    ENV['LOCALAPPDATA'] = original
  end
end
