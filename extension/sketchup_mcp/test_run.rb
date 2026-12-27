# frozen_string_literal: true

module SketchupMCP
  # Keep the actual instances as well as their IDs. Never reconstruct ownership
  # from a name, an attribute copied with an instance, or SketchUp's undo stack.
  class TestRun
    MAX_ROOTS = 4096
    attr_reader :owner, :name

    def initialize(owner, name)
      @owner = owner
      @name = name
      @roots = {}
      @batches = 0
    end

    def summary(available)
      { 'name' => name, 'batches' => @batches, 'instances' => @roots.size, 'rollback_available' => available }
    end

    def validate(model, ops)
      aliases = {}
      roots = {}
      ops.each_with_index do |op, index|
        check_appearance(model, op)
        raise 'test runs require portable geometry' if op['native']

        root = index
        case op.fetch('op')
        when *Geometry::BUILD
          raise 'test runs cannot replace existing geometry' if op['path']
        when 'transform', 'instance'
          source = local_root(aliases, roots, op.fetch('path'))
          root = source if op['op'] == 'transform'
        when 'group'
          paths = op.fetch('paths')
          raise 'test group needs at least one path' unless paths.is_a?(Array) && !paths.empty?

          paths.each { |path| roots.delete(local_root(aliases, roots, path)) }
        else
          raise 'test runs accept new geometry and local group, transform or instance operations only'
        end
        roots[root] = true
        aliases["$#{op['id']}"] = root if op['id']
      end
      raise "test run exceeds #{MAX_ROOTS} placed instances" if @roots.size + roots.size > MAX_ROOTS

      roots.keys
    end

    def collect(session, indices, rows)
      added = {}
      indices.each do |index|
        path = rows.fetch(index).fetch('path')
        entity = session.resolve(path)
        unless entity.parent == session.model && path == entity.persistent_id.to_s &&
               !@roots.key?(path) && !added.key?(path)
          raise 'could not identify a unique new test instance'
        end

        added[path] = entity
      end
      added
    end

    def committed(added)
      @roots.merge!(added)
      @batches += 1
    end

    def first_batch?
      @batches == 1
    end

    def erase(session)
      @roots.each do |path, entity|
        unless entity.valid? && entity.parent == session.model && entity.persistent_id.to_s == path &&
               !entity.locked? && session.resolve(path) == entity
          raise 'a test instance changed, disappeared or is locked'
        end
      end
      instances = @roots.values
      session.model.entities.erase_entities(instances)
      raise 'could not erase every test instance' if instances.any?(&:valid?)

      { 'test_run' => name, 'batches' => @batches, 'erased' => instances.size }
    end

    private

    def local_root(aliases, roots, path)
      index = aliases[path]
      raise 'test operations must reference a new root by $id in this batch' unless roots.key?(index)

      index
    end

    def check_appearance(model, op)
      [op, *op.fetch('parts', [])].each do |item|
        raise 'test runs require existing tags' if item['tag'] && !model.layers[item['tag']]
        raise 'test runs require existing materials' if item['material'] && !model.materials[item['material']]
      end
    end
  end
end
