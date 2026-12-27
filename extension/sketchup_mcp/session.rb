# frozen_string_literal: true

require_relative 'test_run'

module SketchupMCP
  class Session
    MAX_OPS = 512
    MAX_SELECTION = 2048
    MAX_RECEIPT_BYTES = 16 * 1024 * 1024

    attr_reader :model, :revision, :id, :cache, :scope
    attr_accessor :allow_ruby

    def initialize(model)
      @model = model
      @id = SecureRandom.hex(16)
      @revision = 0
      @cache = {}
      @selections = {}
      @receipts = {}
      @receipt_bytes = 0
      @used_test_names = {}
      @allow_ruby = false
    end

    def title
      text = model.respond_to?(:title) ? model.title.to_s.scrub : ''
      text = text.gsub(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/, '').gsub(/[\\:]/, '/').rpartition('/').last.strip
      text.empty? ? 'Untitled' : text[0, 120]
    end

    def changed!
      @cache.clear
      @revision += 1
      @undo_owner = nil
      @test_run = nil
    end

    def retire!
      @retired = true
    end

    def dispatch(job)
      request = job.request
      raise 'model session changed' if @retired || request['session'] != id || Sketchup.active_model != model

      @job = job
      @started = now
      @metrics = { 'queue_ms' => @started - job.queued_at, 'cache_hits' => 0, 'request_bytes' => job.bytes }
      @agent = request.fetch('agent')
      @scope = request.fetch('scope', 'one')
      raise 'scope must be one or all' unless %w[one all].include?(@scope)

      @aliases = {}
      @paths = {}
      @remap = {}
      action = request.fetch('action')
      key = request.fetch('id')
      return receipt(key) if action == 'receipt'

      writing = Job::WRITES.include?(action)
      if writing
        if @receipts.key?(key)
          raise 'request id reused with different content' unless @receipts[key][0] == job.fingerprint

          return receipt(key)
        end
        raise 'receipt capacity reached, restart the bridge' if @receipts.size >= 65_536
      end
      job.check!
      check_revision! if writing

      if %w[test_apply test_preview rollback_test].include?(action)
        run = named_run(request.fetch('test_run'), rollback: action == 'rollback_test')
      elsif request.key?('test_run')
        raise 'test_run requires a named test action'
      end
      results = case action
                when 'status' then [status]
                when 'undo' then [undo]
                when 'rollback_test' then rollback_test(run)
                when 'test_apply', 'test_preview' then batch(action.delete_prefix('test_'), request.fetch('ops'), run)
                when 'query', 'apply', 'preview' then batch(action, request.fetch('ops'))
                else raise 'unknown action'
                end
      response = { 'ok' => true, 'session' => id, 'revision' => revision, 'results' => results }
      response['test_run'] = run.summary(run == @test_run) if run
      if request['diagnostics']
        @metrics['host_ms'] = now - @started
        @metrics['calls'] = results.size
        response['diagnostics'] = @metrics
      end
      remember(key, response) if writing
      response
    rescue StandardError, ScriptError => e
      { 'ok' => false, 'error' => e.message.to_s.scrub[0, 2048], 'session' => id, 'revision' => revision }
    ensure
      @job = @aliases = @paths = @remap = @metrics = @referenced = nil
    end

    def cache_hit
      @metrics['cache_hits'] += 1
    end

    def record_time(name, ms)
      @metrics[name] = @metrics.fetch(name, 0) + ms
    end

    def agent_selection
      @selections.fetch(@agent, [])
    end

    def register(op, entity)
      if op['id']
        key = "$#{op['id']}"
        raise "duplicate id #{op['id']}" if @aliases.key?(key)

        @aliases[key] = pid(entity)
      end
      entity
    end

    def pid(entity, relative_to: nil)
      return @paths[entity] if !relative_to && @paths.key?(entity)

      ancestors = relative_to ? canonical(relative_to).split('.')[0...-1] : []
      (ancestors << entity.persistent_id).join('.')
    end

    def path(reference)
      identifier = canonical(reference)
      entities = model.instance_path_from_pid_path(identifier).to_a
      raise "missing target #{reference}" unless entities.last&.valid?
      entities.each_with_index do |entity, index|
        expected = index.zero? ? model : entities[index - 1].definition
        raise 'incomplete or invalid instance path' unless entity.parent == expected
      end

      @paths[entities.last] = identifier
      entities
    end

    def resolve(reference)
      path(reference).last
    end

    def target(op, key = 'path', definition: false, native: false)
      reference = op.fetch(key)
      chain = path(reference)
      check_target!(chain, definition, native)
      count = definition ? chain.size : chain.size - 1
      count.times do |i|
        instance = chain[i]
        next unless instance.respond_to?(:definition) && instance.definition.instances.size > 1

        if scope == 'all'
          check_copies!(instance.definition)
        else
          isolate(instance, chain[i + 1])
          chain = path(reference)
        end
      end
      chain.last
    end

    private

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
    end

    def check_revision!
      expected = @job.request.fetch('revision')
      raise 'stale revision, refresh before editing' unless expected.is_a?(Integer) && expected == revision
      raise 'model session changed' if @retired || Sketchup.active_model != model
    end

    def receipt(key)
      entry = @receipts.fetch(key) { raise 'no receipt' }
      entry[1].merge('replayed' => true)
    end

    def remember(key, response)
      bytes = JSON.generate(response).bytesize
      if @receipt_bytes + bytes > MAX_RECEIPT_BYTES
        response = response.merge('results' => [], 'results_omitted' => true)
      else
        @receipt_bytes += bytes
      end
      @receipts[key] = [@job.fingerprint, response]
    end

    def status
      capabilities = Geometry.capabilities(model).merge(Views.capabilities(model))
      capabilities['ruby'] = allow_ruby
      capabilities['test_run'] = true
      result = { 'build' => Sketchup.version, 'ruby' => RUBY_VERSION, 'pid' => Process.pid,
                 'title' => title, 'capabilities' => capabilities, 'selection' => agent_selection }
      result['test_run'] = @test_run.summary(true) if @test_run&.owner == @agent
      result
    end

    def named_run(name, rollback:)
      unless name.is_a?(String) && name.size.between?(1, 64) &&
             !name.match?(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/) && name.match?(/\S/)
        raise 'test_run requires 1 to 64 visible characters'
      end
      raise 'test runs require scope one' unless scope == 'one'
      if @test_run
        raise 'another test run is active' unless @test_run.owner == @agent && @test_run.name == name

        return @test_run
      end
      raise 'test run is inactive or the model changed, use a fresh name' if rollback || @used_test_names.key?(name)

      TestRun.new(@agent, name)
    end

    def rollback_test(run)
      result = transaction("MCP remove test #{run.name}") { [run.erase(self)] }
      @test_run = nil
      result
    end

    def batch(action, ops, run = nil)
      unless ops.is_a?(Array) && ops.size.between?(1, MAX_OPS) && ops.all? { |op| op.is_a?(Hash) }
        raise "provide 1 to #{MAX_OPS} operations"
      end
      ops.each do |op|
        name = op.fetch('op')
        write = if Views.handles?(name)
                  Views.write?(name)
                elsif Geometry.handles?(name) || name == 'ruby'
                  true
                elsif Query.handles?(name) || name == 'select'
                  false
                else
                  raise "unknown operation #{name}"
                end
        raise "wrong action for #{name}" if write == (action == 'query')
        if (Views.file?(name) || name == 'ruby') && ops.size != 1
          raise "#{name} must run alone"
        end
      end
      roots = run&.validate(model, ops)
      return ops.map { |op| preview(op) } if action == 'preview'
      return ops.map { |op| execute(op) } if action == 'query'

      name = ops.first['op']
      if Views.file?(name)
        result = Views.apply(self, ops.first) do
          check_revision!
          @job.check!(commit: true)
        end
        return [result]
      end
      authorize_ruby!(ops.first.fetch('code')) if name == 'ruby'
      @referenced = references(ops).flat_map { |ref| ref.split('.') }.to_h { |n| [n, true] }
      edit(ops, run, roots)
    end

    def execute(op)
      @job.check!
      name = op.fetch('op')
      return select_paths(op) if name == 'select'
      return { 'value' => TOPLEVEL_BINDING.eval(op.fetch('code')).inspect[0, 8192] } if name == 'ruby'
      return Query.apply(self, op) if Query.handles?(name)
      return Views.apply(self, op) if Views.handles?(name)

      Geometry.apply(self, op)
    end

    def edit(ops, run, roots)
      camera = Views.snapshot_camera(model) if ops.any? { |op| op['op'] == 'camera' }
      label = run ? "MCP test #{run.name}" : "MCP #{ops.first['op']} (#{ops.size})"
      previous = revision
      added = nil
      results = transaction(label, camera) do
        rows = ops.map do |op|
          result = execute(op)
          cache.clear
          result
        end
        added = run.collect(self, roots, rows) if run
        rows
      end
      if run
        run.committed(added)
        @used_test_names[run.name] = true
        @test_run = revision == previous + 1 ? run : nil
        frame_test(added.values) if @test_run && run.first_batch?
      end
      results
    end

    def frame_test(instances)
      view = model.active_view
      view.zoom(instances)
      view.refresh
      record_time('first_view_ms', now - @started)
    rescue StandardError => e
      # A camera error after commit must not turn a successful write into a failed reply.
      @metrics['view_warning'] = e.message.to_s.scrub[0, 256]
    end

    def transaction(label, camera = nil)
      raise 'finish the active group or component edit first' if model.active_path

      selection = model.selection.to_a
      @job.check!
      check_revision!
      opened = model.start_operation(label, true)
      raise 'SketchUp refused the operation' unless opened

      begin
        check_revision!
        cache.clear
        results = yield
        raise 'batch result exceeds frame limit' if JSON.generate(results).bytesize > FRAME_BYTES - 2048

        restore_selection(selection)
        check_revision!
        @job.check!(commit: true)
        previous = revision
        raise 'SketchUp could not commit' unless model.commit_operation

        opened = false
        @undo_owner = @agent if revision > previous
        results
      ensure
        cache.clear
        if opened
          raise 'SketchUp could not roll back this operation' unless model.abort_operation

          model.active_view.camera = camera if camera
          restore_selection(selection)
        end
      end
    end

    def restore_selection(selection)
      retained = selection.select(&:valid?)
      return if model.selection.to_a == retained

      model.selection.clear
      model.selection.add(retained) unless retained.empty?
    end

    def undo
      raise 'last change does not belong to this agent' unless @undo_owner == @agent
      raise 'finish the active group or component edit first' if model.active_path

      @job.check!(commit: true)
      @undo_owner = nil
      previous = revision
      Sketchup.undo
      { 'requested' => true, 'undone' => revision > previous }
    end

    def authorize_ruby!(code)
      raise 'advanced Ruby is disabled in SketchUp' unless allow_ruby
      unless code.is_a?(String) && code.size.between?(1, 1024) && !code.match?(/[\x00-\x08\x0b-\x1f\u202a-\u202e\u2066-\u2069]/)
        raise 'Ruby code must contain at most 1024 visible characters'
      end

      answer = UI.messagebox("Run this code with full access to your computer?\n\n#{code}", MB_YESNO)
      raise 'Ruby execution declined' unless answer == IDYES
    end

    def select_paths(op)
      mode = op.fetch('mode', 'replace')
      paths = op.fetch('paths', [])
      if mode == 'human'
        prefix = (model.active_path || []).map(&:persistent_id)
        paths = model.selection.map { |e| (prefix + [e.persistent_id]).join('.') }
      end
      raise 'invalid selection' unless paths.is_a?(Array) && paths.size <= MAX_SELECTION

      paths.each { |ref| resolve(ref) } unless mode == 'remove'
      selected = case mode
                 when 'replace', 'human' then paths.uniq
                 when 'add' then agent_selection | paths
                 when 'remove' then agent_selection - paths
                 else raise 'invalid selection mode'
                 end
      raise 'selection too large' if selected.size > MAX_SELECTION

      @selections.delete(@agent)
      @selections.shift if @selections.size >= 128
      @selections[@agent] = selected
      { 'selection' => selected }
    end

    def references(ops)
      ops.flat_map do |op|
        [op['path'], op['other'], *op['paths']].compact + references(op.fetch('parts', []))
      end
    end

    def preview(op)
      @job.check!
      affected = references([op]).uniq.map do |ref|
        if ref.start_with?('$')
          raise "unknown batch id #{ref}" unless @aliases.key?(ref)

          next { 'path' => ref, 'created_in_batch' => true }
        end

        chain = path(ref)
        definition_edit = %w[mesh assembly push_pull procedure].include?(op['op'])
        check_target!(chain, definition_edit, op['op'] == 'procedure')
        owner = definition_edit && chain.last.respond_to?(:definition) ? chain.last.definition : chain.last.parent
        check_copies!(owner) if scope == 'all' && owner.respond_to?(:instances)
        copies = if owner.respond_to?(:count_used_instances)
                   owner.count_used_instances
                 elsif owner.respond_to?(:instances)
                   owner.instances.size
                 else
                   1
                 end
        row = Query.measure(self, ref, %w[path name type tag material bounds_mm])
        row.merge('copies' => copies, 'scope' => scope, 'affected_count' => scope == 'one' ? 1 : copies)
      end
      if op['id']
        key = "$#{op['id']}"
        raise "duplicate id #{op['id']}" if @aliases.key?(key)

        @aliases[key] = true
      end
      row = op.slice('op', 'id', 'name', 'parameters', 'material', 'tag', 'origin', 'size', 'matrix', 'file')
      points = op['vertices'] || op['points'] || op.fetch('parts', []).flat_map { |part| part.fetch('vertices', []) }
      unless points.empty?
        limits = 3.times.map { |i| points.map { |point| point.fetch(i) }.minmax }
        row['local_point_bounds_mm'] = limits.transpose.flatten
      end
      row.merge('affected' => affected)
    end

    def canonical(reference)
      reference = @aliases.fetch(reference) { raise "unknown batch id #{reference}" } if reference.start_with?('$')
      raise 'invalid persistent path' unless reference.match?(/\A[1-9]\d*(?:\.[1-9]\d*)*\z/)
      return reference if @remap.empty?

      parent = nil
      reference.split('.').map do |pid|
        parent = @remap.dig(parent, pid) || pid
      end.join('.')
    end

    def check_target!(chain, definition, native)
      chain.each_with_index do |entity, index|
        raise 'target or ancestor is locked' if entity.respond_to?(:locked?) && entity.locked?
        next unless entity.respond_to?(:definition)

        source = entity.definition
        next unless source.respond_to?(:procedural?) && source.procedural?
        next if index == chain.size - 1 && (!definition || native)

        raise 'procedural output is protected, edit its controls instead'
      end
    end

    def check_copies!(definition, seen = {})
      return if seen[definition]

      seen[definition] = true
      definition.instances.each do |copy|
        raise 'a shared copy is locked' if copy.locked?
        next unless copy.parent.respond_to?(:instances)

        ancestor = copy.parent
        raise 'shared copy belongs to protected output' if ancestor.respond_to?(:procedural?) && ancestor.procedural?

        check_copies!(ancestor, seen)
      end
    end

    # SketchUp assigns new persistent IDs when cloning a definition. Temporary
    # attributes identify referenced children even when two faces are congruent.
    def isolate(instance, child)
      if child.nil?
        instance.make_unique
        return
      end

      marker = "SketchupMCP_#{SecureRandom.hex(12)}"
      originals = instance.definition.entities.select do |item|
        item == child || @referenced.key?(item.persistent_id.to_s)
      end
      originals.each { |item| item.set_attribute(marker, 'source', item.persistent_id.to_s) }
      instance.make_unique
      originals.each { |item| item.delete_attribute(marker) }
      mapping = {}
      instance.definition.entities.each do |item|
        source = item.get_attribute(marker, 'source')
        next unless source

        mapping[source] = item.persistent_id.to_s
        item.delete_attribute(marker)
      end
      raise 'cannot resolve the isolated instance path' unless mapping.key?(child.persistent_id.to_s)

      @remap[instance.persistent_id.to_s] = mapping
    end
  end
end
