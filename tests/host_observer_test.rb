# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'timeout'

module Sketchup
  class ModelObserver; end
  class AppObserver; end

  class Model
    attr_reader :observer

    def add_observer(observer)
      @observer = observer
    end

    def remove_observer(observer)
      raise 'removing another observer' unless observer == @observer

      @observer = nil
    end

    def valid? = true
    def active_path = nil
    def selection = []
  end

  class << self
    attr_accessor :active_model

    def version = '26.0.0-simulated'
  end
end

module UI
  class << self
    attr_accessor :timer
  end

  def self.start_timer(interval, repeat, &callback)
    raise 'expected repeating timer' unless repeat && interval.positive?

    self.timer = callback
    42
  end

  def self.stop_timer(id)
    raise 'wrong timer' unless id == 42

    self.timer = nil
  end

  def self.messagebox(message)
    raise message
  end
end

def file_loaded?(_file) = true

require_relative '../extension/sketchup_mcp/main'

class HostObserverTest < Minitest::Test
  def endpoint
    paths = Dir[File.join(ENV.fetch('LOCALAPPDATA'), 'SketchupMCP/sessions/*.json')]
    assert_equal 1, paths.size
    JSON.parse(File.read(paths.first))
  end

  def preview(socket, metadata)
    frame = metadata.slice('token', 'session').merge(
      'agent' => 'tests', 'id' => SecureRandom.hex(10), 'action' => 'preview',
      'ops' => [{ 'op' => 'mesh', 'parameters' => { 'kind' => 'wall' },
                  'vertices' => [[0, 0, 0], [3600, 150, 2700]], 'name' => 'Synthetic' }]
    )
    socket.puts JSON.generate(frame)
    Timeout.timeout(8) do
      until IO.select([socket], nil, nil, 0)
        UI.timer.call
        Thread.pass
      end
      JSON.parse(socket.gets)
    end
  end

  def test_real_extension_modules_with_simulated_observer_events
    original = ENV['LOCALAPPDATA']
    Dir.mktmpdir do |dir|
      ENV['LOCALAPPDATA'] = dir
      first = Sketchup.active_model = Sketchup::Model.new
      host = SketchupMCP::Host.new
      host.start
      original_endpoint = endpoint
      socket = TCPSocket.new('127.0.0.1', original_endpoint.fetch('port'))
      response = preview(socket, original_endpoint)
      assert_equal 0, response['revision']
      assert_equal 'wall', response.dig('results', 0, 'parameters', 'kind')
      assert_equal [0, 0, 0, 3600, 150, 2700], response.dig('results', 0, 'local_point_bounds_mm')
      first.observer.onTransactionCommit(first)
      first.observer.onTransactionUndo(first)
      first.observer.onTransactionRedo(first)
      first.observer.onActivePathChanged(first)
      assert_equal 4, preview(socket, original_endpoint)['revision']

      second = Sketchup.active_model = Sketchup::Model.new
      host.onNewModel(second)
      assert_nil first.observer
      refute preview(socket, original_endpoint)['ok']
      current = endpoint
      refute_equal original_endpoint['session'], current['session']
      assert_equal 0, preview(socket, current)['revision']

      host.onOpenModel(second)
      refute preview(socket, current)['ok']
      host.onQuit
      assert_nil second.observer
      assert_nil UI.timer
      assert_empty Dir[File.join(dir, 'SketchupMCP/sessions/*.json')]
    ensure
      socket&.close
      host&.stop
    end
  ensure
    ENV['LOCALAPPDATA'] = original
  end
end
