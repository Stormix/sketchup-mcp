# frozen_string_literal: true

require_relative '../extension/sketchup_mcp/bridge'
require_relative '../extension/sketchup_mcp/session'

# Exercise the real session and commit gate with a counter in place of SketchUp geometry.
module Sketchup
  class << self
    attr_accessor :active_model

    def undo = active_model.undo
  end
end

module SketchupMCP
  module Views
    def self.handles?(_) = false
    def self.file?(_) = false
  end

  module Query
    def self.handles?(_) = false
  end

  module Geometry
    def self.handles?(op) = %w[add fail].include?(op)

    def self.apply(session, op)
      raise 'failed batch' if op['op'] == 'fail'

      session.model.add
    end
  end
end

class RecoveryModel
  ACTIONS = %w[apply_a apply_b undo_a undo_b receipt_a receipt_b human wrong_session reuse_id
               cancel_early cancel_during fail selections].freeze
  Entity = Struct.new(:persistent_id) do
    def valid? = true
    def parent = Sketchup.active_model
  end

  attr_reader :selection

  def initialize
    @selection = [Entity.new(1)]
    @count = 0
    @session = SketchupMCP::Session.new(self)
    Sketchup.active_model = self
  end

  def instance_path_from_pid_path(path) = [Entity.new(Integer(path))]
  def active_path = nil

  def start_operation(*)
    raise 'nested' if @open

    @previous = @count
    @open = true
  end

  def add
    raise 'missing transaction' unless @open

    @count += 1
    raise 'lost precommit cancellation' if @during && !@job.cancel

    @count
  end

  def abort_operation
    @open = false
    @count = @previous
  end

  def commit_operation
    raise 'acknowledged cancellation after commit gate' if @job.cancel

    @open = false
    @session.changed!
    true
  end

  def undo
    @count = @previous
    @session.changed!
  end

  def send_job(action, agent, id, revision, ops, session: @session.id, cancel: false)
    request = { 'action' => action, 'session' => session, 'agent' => agent, 'id' => id,
                'revision' => revision, 'ops' => ops }
    @job = SketchupMCP::Job.new(request, JSON.generate(request).bytesize)
    raise 'early cancellation refused' if cancel && !@job.cancel

    response = @session.dispatch(@job)
    raise 'transaction left open' if @open

    response
  end

  def select(agent, paths, mode)
    op = { 'op' => 'select', 'paths' => paths, 'mode' => mode }
    result = send_job('query', agent, 'select', 0, [op])
    raise result.inspect unless result['ok']

    result.fetch('results').first.fetch('selection')
  end

  def perform(action)
    ops = [{ 'op' => 'add' }]
    agent = action.end_with?('_b') ? 'b' : 'a'
    revision = @session.revision
    @during = action == 'cancel_during'
    response = case action
               when 'apply_a', 'apply_b' then send_job('apply', agent, action, 0, ops)
               when 'undo_a', 'undo_b' then send_job('undo', agent, action, 1, [])
               when 'receipt_a', 'receipt_b' then send_job('receipt', agent, "apply_#{agent}", 0, [])
               when 'wrong_session' then send_job('apply', agent, action, revision, ops, session: 'old')
               when 'reuse_id' then send_job('apply', agent, 'apply_a', 99, ops * 2)
               when 'cancel_early', 'cancel_during'
                 send_job('apply', agent, action, revision, ops, cancel: action == 'cancel_early')
               when 'fail' then send_job('apply', agent, action, revision, ops + [{ 'op' => 'fail' }])
               when 'human'
                 @session.changed! unless @human
                 @human = true
                 return 'ok'
               when 'selections'
                 select('a', ['2'], 'replace')
                 select('b', ['3'], 'replace')
                 raise 'selection drift' unless select('a', [], 'add') == ['2'] && select('b', [], 'add') == ['3'] &&
                                                selection.map(&:persistent_id) == [1]
                 return 'ok'
               end
    return "#{response['replayed'] ? 'replay' : 'ok'}#{response.fetch('revision')}" if response.fetch('ok')

    case response.fetch('error')
    when /stale revision/ then 'stale'
    when /session changed/ then 'session'
    when /id reused/ then 'conflict'
    when /no receipt/ then 'missing'
    when /does not belong/ then 'owner'
    when /cancelled/ then 'cancelled'
    when /failed batch/ then 'failed'
    else raise response.inspect
    end
  end

  def state
    receipts = %w[a b].select { |who| perform("receipt_#{who}") == 'replay1' }
    [@session.revision, @count, receipts.join, @human ? 1 : 0].join('/')
  end
end

# Replay each outgoing edge from a fresh host so lost replies and failed batches cannot leak state.
traces = { RecoveryModel.new.state => [] }
rows = {}
queue = traces.keys
until queue.empty?
  current = queue.shift
  rows[current] = RecoveryModel::ACTIONS.to_h do |action|
    model = RecoveryModel.new
    traces.fetch(current).each { |step| model.perform(step) }
    raise 'unstable trace' unless model.state == current

    output = model.perform(action)
    target = model.state
    unless traces.key?(target)
      raise 'unbounded model' if traces.size >= 32

      queue << target
      traces[target] = traces.fetch(current) + [action]
    end
    [action, "#{output} #{target}"]
  end
end
file = File.join(__dir__, 'recovery.json')
if ARGV == ['--record']
  File.write(file, JSON.pretty_generate(rows) + "\n")
else
  raise 'Ruby behavior differs from the Blood conformance fixture' unless JSON.parse(File.read(file)) == rows
end
puts "Synthetic session recovery: #{rows.size} states, #{rows.values.sum(&:size)} transitions"
