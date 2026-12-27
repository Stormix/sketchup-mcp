# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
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
    BUILD = %w[mesh assembly box profile curve sweep].freeze

    def self.handles?(op) = BUILD.include?(op) || %w[group instance transform erase].include?(op)
    def self.capabilities(_) = {}

    def self.apply(session, op)
      raise 'bad geometry' if op['fail']

      model = session.model
      if op['op'] == 'group'
        model.erase_entities(op.fetch('paths').map { |path| session.resolve(path) })
      end
      entity = op['op'] == 'transform' ? session.resolve(op.fetch('path')) : model.add
      session.register(op, entity)
      { 'path' => session.pid(entity) }
    end
  end

  module Views
    def self.handles?(op) = %w[camera save_copy].include?(op)
    def self.write?(_) = true
    def self.file?(op) = op == 'save_copy'
    def self.capabilities(_) = {}
  end

  module Query
    def self.handles?(_) = false
  end
end

class RunTest < Minitest::Test
  Instance = Struct.new(:parent, :persistent_id, :locked) do
    def valid? = parent.items[persistent_id].equal?(self)
    def locked? = locked
  end

  class Model
    attr_accessor :session, :after_erase, :active_path, :title
    attr_reader :items, :selection, :commits, :framed, :refreshes

    def initialize
      @selection = []
      @items = {}
      @serial = 0
      @commits = []
      @refreshes = 0
      @selection << add
    end

    def entities = self
    def active_view = self
    def zoom(instances) = @framed = instances
    def refresh = @refreshes += 1
    def layers = { 'Existing' => true }
    def materials = {}
    def instance_path_from_pid_path(path) = [@items[Integer(path)]]

    def add
      @serial += 1
      @items[@serial] = Instance.new(self, @serial, false)
    end

    def erase_entities(instances)
      instances.each { |item| @items.delete(item.persistent_id) }
      after_erase&.call
    end

    def start_operation(label, _redraw)
      raise 'nested transaction' if @open

      @snapshot = @items.dup
      @open = label
    end

    def abort_operation
      @open = nil
      @items = @snapshot
      true
    end

    def commit_operation
      @commits << @open
      @open = nil
      @previous = @snapshot
      session.changed!
      true
    end

    def undo
      @items = @previous
      session.changed!
    end
  end

  def setup
    @model = Sketchup.active_model = Model.new
    @session = @model.session = SketchupMCP::Session.new(@model)
  end

  def job(action = 'test_apply', **values)
    req = { 'agent' => 'a', 'session' => @session.id, 'revision' => @session.revision,
            'action' => action, 'id' => SecureRandom.hex(8) }
    req['test_run'] = 'Shell' if %w[test_apply test_preview rollback_test].include?(action)
    req['ops'] = [{ 'op' => 'box' }] if %w[apply test_apply test_preview].include?(action)
    req.merge!(values.transform_keys(&:to_s))
    SketchupMCP::Job.new(req, JSON.generate(req).bytesize)
  end

  def call(action = 'test_apply', **values)
    @session.dispatch(job(action, **values))
  end

  def test_cleanup_is_one_undoable_change_and_retries_do_not_repeat_it
    assert call('test_preview')['ok']
    assert_empty @model.commits
    first = call(id: 'first', diagnostics: true)
    assert first['ok']
    assert_operator first.dig('diagnostics', 'first_view_ms'), :>=, 0
    assert_equal [2], @model.framed.map(&:persistent_id)
    assert call(id: 'first', revision: 0)['replayed']
    refute call(id: 'first', revision: 0, test_run: 'Other')['ok']
    assert call(ops: [{ 'op' => 'mesh' }, { 'op' => 'profile', 'tag' => 'Existing' }])['ok']
    assert_equal 1, @model.refreshes
    expected = { 'name' => 'Shell', 'batches' => 2, 'instances' => 3, 'rollback_available' => true }
    assert_equal expected, call('status').dig('results', 0, 'test_run')
    assert_nil call('status', agent: 'b').dig('results', 0, 'test_run')
    cleanup = call('rollback_test', id: 'remove')
    assert_equal({ 'test_run' => 'Shell', 'batches' => 2, 'erased' => 3 }, cleanup.dig('results', 0))
    refute cleanup.dig('test_run', 'rollback_available')
    assert call('rollback_test', id: 'remove', revision: 2)['replayed']
    assert call('receipt', id: 'remove')['replayed']
    assert_equal 3, @model.commits.size
    assert_equal [1], @model.items.keys
    assert_equal @model.items.values, @model.selection
    assert call('undo').dig('results', 0, 'undone')
    assert_equal [1, 2, 3, 4], @model.items.keys
    refute call('rollback_test')['ok']
  end

  def test_ownership_revision_and_manual_changes
    assert call['ok']
    refute call('rollback_test', agent: 'b')['ok']
    refute call('rollback_test', test_run: 'Other')['ok']
    refute call('rollback_test', revision: 0)['ok']
    refute call('rollback_test', session: 'other')['ok']
    @model.active_path = ['group']
    refute call('rollback_test')['ok']
    @model.active_path = nil
    @model.items[2].locked = true
    assert_match(/locked/, call('rollback_test')['error'])
    @model.items[2].locked = false
    @session.changed!
    refute call('rollback_test')['ok']
    refute call['ok']
    assert call(test_run: 'New')['ok']
    assert call('rollback_test', test_run: 'New')['ok']
    assert_equal [1, 2], @model.items.keys
  end

  def test_cancellation_and_failed_batch_preserve_prior_ownership
    cancelled = job
    assert cancelled.cancel
    refute @session.dispatch(cancelled)['ok']
    assert call['ok']
    failed = call(ops: [{ 'op' => 'box' }, { 'op' => 'mesh', 'fail' => true }])
    refute failed['ok']
    cleanup = job('rollback_test')
    @model.after_erase = -> { cleanup.cancel }
    assert_match(/cancelled/, @session.dispatch(cleanup)['error'])
    assert_equal [1, 2], @model.items.keys
    @model.after_erase = nil
    assert_equal 1, call('rollback_test').dig('results', 0, 'erased')
  end

  def test_only_new_geometry_and_local_targets
    [nil, '', "a\nb", ' ' * 3, 'A' * 65, "a\u202eb"].each { |name| refute call(test_run: name)['ok'] }
    refute call('apply', test_run: 'Shell')['ok']
    refute call(scope: 'all')['ok']
    [{ 'op' => 'mesh', 'path' => '1' }, { 'op' => 'transform', 'path' => '1' },
     { 'op' => 'group', 'paths' => ['1'] }, { 'op' => 'instance', 'path' => '$missing' },
     { 'op' => 'sweep', 'native' => true }, { 'op' => 'erase' }, { 'op' => 'ruby' },
     { 'op' => 'camera' }, { 'op' => 'save_copy' }, { 'op' => 'box', 'material' => 'New' },
     { 'op' => 'assembly', 'parts' => [{ 'tag' => 'New' }] }].each do |op|
      refute call('test_preview', ops: [op])['ok']
      refute call(ops: [op])['ok']
    end
    assert_empty @model.commits
    ops = [{ 'op' => 'box', 'id' => 'a' }, { 'op' => 'instance', 'path' => '$a', 'id' => 'b' },
           { 'op' => 'group', 'paths' => %w[$a $b], 'id' => 'g' }, { 'op' => 'transform', 'path' => '$g' }]
    refute call(ops: ops + [{ 'op' => 'instance', 'path' => '$a' }])['ok']
    assert call('test_preview', ops: ops)['ok']
    assert_equal 1, call(ops: ops).dig('test_run', 'instances')
    assert_equal 1, call('rollback_test').dig('results', 0, 'erased')
    assert_equal [1], @model.items.keys
  end

  def test_status_and_discovery_use_a_bounded_basename
    original = ENV['LOCALAPPDATA']
    assert_equal 'Untitled', @session.title
    @model.title = "C:\\Private\\Démo\u202e\n"
    status = call('status').dig('results', 0)
    assert_equal 'Démo', status['title']
    assert_equal Process.pid, status['pid']
    assert status.dig('capabilities', 'test_run')
    Dir.mktmpdir do |dir|
      ENV['LOCALAPPDATA'] = dir
      bridge = SketchupMCP::Bridge.new
      bridge.publish(@session.id, 'simulated', @session.title)
      path = File.join(dir, 'SketchupMCP', 'sessions', "#{@session.id}.json")
      assert_equal 'Démo', JSON.parse(File.binread(path))['title']
      @model.title = 'a' * 300
      bridge.publish(@session.id, 'simulated', @session.title)
      assert_equal 'a' * 120, JSON.parse(File.binread(path))['title']
    ensure
      bridge&.close
    end
  ensure
    ENV['LOCALAPPDATA'] = original
  end
end
