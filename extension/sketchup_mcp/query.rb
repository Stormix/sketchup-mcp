# frozen_string_literal: true

require 'json'

module SketchupMCP
  module Query
    MM = 25.4
    METRES = MM / 1000
    DEFAULT = %w[path type name kind material tag bounds_mm dimensions_mm area_m2 volume_m3 solid net_front_area_m2].freeze
    FILTERS = %w[name type tag material room kind storey visible in_view].freeze
    MAX_SCANNED = 4096

    module_function

    def handles?(name)
      name == 'query'
    end

    def index(session)
      session.cache_hit if session.cache.key?(:query)
      session.cache[:query] ||= Index.new(session)
    end

    def measure(session, path, fields = nil)
      index(session).lookup(path).project(fields || DEFAULT)
    end

    def targets(session, op)
      paths = op['paths']
      paths = [op['path']] if op.key?('path')
      return paths unless op.key?('selection')

      selected = case op['selection']
                 when 'agent' then session.agent_selection
                 when 'human'
                   prefix = (session.model.active_path || []).map(&:persistent_id)
                   session.model.selection.map { |e| (prefix + [e.persistent_id]).join('.') }
                 else raise ArgumentError, 'selection must be human or agent'
                 end
      paths ? paths & selected : selected
    end

    def apply(session, op)
      raise 'query revision changed, restart pagination' if op.fetch('revision', session.revision) != session.revision
      raise ArgumentError, 'use only path or paths' if op.key?('path') && op.key?('paths')

      limit = op.fetch('limit', 100)
      cursor = op.fetch('cursor', 0)
      fields = op.fetch('fields', DEFAULT)
      raise ArgumentError, 'limit must be 1..500' unless limit.is_a?(Integer) && limit.between?(1, 500)
      raise ArgumentError, 'invalid query cursor' unless cursor.is_a?(Integer) && cursor >= 0
      raise ArgumentError, 'invalid fields' unless fields.is_a?(Array) && fields.size.between?(1, 64)

      region = op['region_mm']
      if region && (region.size != 6 || 3.times.any? { |i| region[i] > region[i + 3] })
        raise ArgumentError, 'region_mm requires ordered min and max corners'
      end

      paths = targets(session, op)
      snapshot = index(session)
      geometry = op['geometry'] || %w[edge face].include?(op['type'].to_s.downcase)
      filters = op.slice(*FILTERS)
      items = []
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 0.045
      MAX_SCANNED.times do |i|
        row = paths ? paths[cursor] && snapshot.lookup(paths[cursor]) : snapshot.at(cursor, geometry)
        unless row
          cursor = nil
          break
        end
        cursor += 1
        if row.matches?(filters, op['depth'], region)
          items << row.project(fields)
          break if items.size == limit
        end
        break if (i % 8).zero? && Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      end
      cursor = nil if cursor && (paths ? paths.size == cursor : !snapshot.at(cursor, geometry))
      { 'items' => items, 'next_cursor' => cursor, 'revision' => session.revision }
    end

    class Index
      def initialize(session)
        @session = session
        @rows = {}
        @walks = {}
        @definitions = {}
      end

      def lookup(path)
        return @rows[path] if @rows.key?(path)

        @session.path(path).reduce(nil) { |parent, entity| row_for(parent, entity) }
      end

      def at(offset, geometry)
        rows, stack = @walks[geometry] ||= [[], [[nil, @session.model.entities, 0]]]
        raise ArgumentError, 'cursor is beyond the indexed page' if offset > rows.size
        while rows.size <= offset && !stack.empty?
          parent, entities, pos = stack.last
          if pos == entities.size
            stack.pop
            next
          end
          stack.last[2] += 1
          entity = entities[pos]
          next unless entity.is_a?(Sketchup::Drawingelement) && entity.persistent_id.positive?

          row = row_for(parent, entity)
          rows << row
          next unless row.definition

          raise 'model nesting exceeds 128 levels' if stack.size > 128
          stack << [row, row.children(geometry), 0]
        end
        rows[offset]
      end

      private

      def row_for(parent, entity)
        path = parent ? "#{parent.path}.#{entity.persistent_id}" : entity.persistent_id.to_s
        @rows[path] ||= Row.new(@session.model, path, parent, entity, @definitions)
      end
    end

    class Row
      attr_reader :path, :definition, :entity, :parent

      def initialize(model, path, parent, entity, definitions)
        @model, @path, @parent, @entity = model, path, parent, entity
        @definition = entity.definition if Query.container?(entity)
        @shared = definition ? (definitions[definition] ||= {}) : {}
        @values = {}
      end

      def children(geometry)
        return definition.entities if geometry

        @shared[:instances] ||= definition.entities.select { |e| Query.container?(e) }
      end

      def chain
        @chain ||= (parent ? parent.chain : []) + [entity]
      end

      def transform
        @transform ||= Sketchup::InstancePath.new(chain).transformation
      end

      def project(fields)
        fields.to_h { |key| [key, value(key)] }
      end

      def matches?(filters, depth, region)
        return false if depth && chain.size - 1 > depth
        if region
          box = value('bounds_mm')
          return false if box.empty? || 3.times.any? { |i| box[i] > region[i + 3] || box[i + 3] < region[i] }
        end
        filters.all? do |key, expected|
          actual = value(key)
          if key == 'name'
            actual.downcase.include?(expected.downcase)
          elsif actual.is_a?(String)
            actual.casecmp?(expected)
          else
            actual == expected
          end
        end
      end

      def value(key)
        return @model.drawing_element_visible?(chain) if key == 'visible'
        return value('visible') && in_view? if key == 'in_view'

        @values.fetch(key) { @values[key] = field(key) }
      end

      private

      def field(key)
        case key
        when 'path' then path
        when 'parent' then parent&.path.to_s
        when 'depth' then chain.size - 1
        when 'type' then entity.is_a?(Sketchup::ComponentInstance) ? 'component' : entity.typename.downcase
        when 'name' then (entity.respond_to?(:name) && !entity.name.empty?) ? entity.name : definition&.name.to_s
        when 'tag' then entity.layer&.name.to_s
        when 'material' then entity.material&.name || parent&.value('material').to_s
        when 'back_material' then entity.is_a?(Sketchup::Face) ? entity.back_material&.name.to_s : ''
        when 'parameters' then parameters
        when 'kind', 'id' then value('parameters')[key].to_s
        when 'room', 'storey' then (value('parameters')[key] || parent&.value(key)).to_s
        when 'locked' then chain.any? { |item| item.respond_to?(:locked?) && item.locked? }
        when 'definition' then definition&.persistent_id.to_s
        when 'definition_name' then definition&.name.to_s
        when 'copies' then definition ? definition.instances.size : 0
        when 'procedural' then definition.respond_to?(:procedural?) && definition.procedural?
        when 'transform' then matrix
        when 'scale' then [0, 4, 8].map { |i| value('transform')[i, 3].sum { |x| x * x }**0.5 }
        when 'bounds_mm' then bounds
        when 'local_bounds_mm' then local_bounds
        when 'dimensions_mm' then dimensions
        when 'area_m2' then faces.sum { |face| face.area(transform) } * METRES**2
        when 'material_areas_m2' then material_areas
        when 'net_front_area_m2' then front.sum { |face| face.area(transform) } * METRES**2
        when 'length_m' then edges.sum { |edge| edge.length(transform).to_f } * METRES
        when 'solid' then solid?
        when 'volume_m3' then volume
        when 'direct_faces' then faces.size
        when 'direct_edges' then edges.size
        when 'boundary_edges' then edges.count { |edge| edge.faces.size == 1 }
        when 'loose_edges' then edges.count { |edge| edge.faces.empty? }
        when 'nonmanifold_edges' then edges.count { |edge| edge.faces.size > 2 }
        when 'duplicate_faces' then @shared[:duplicates] ||= duplicate_faces
        when 'opening_count' then @shared[:opening_count] ||= opening_count
        when 'vertices_mm' then vertices
        when 'loops_mm' then entity.is_a?(Sketchup::Face) ? entity.loops.map { |loop| points(loop.vertices) } : []
        when 'face_paths' then paths_of(entity.is_a?(Sketchup::Edge) ? entity.faces : faces)
        when 'edge_paths' then paths_of(entity.is_a?(Sketchup::Face) ? entity.edges : edges)
        else raise ArgumentError, "unknown query field #{key}"
        end
      end

      def parameters
        return Geometry.procedure_parameters(definition) if definition.respond_to?(:procedural?) && definition.procedural?

        raw = entity.get_attribute('SketchupMCP', 'parameters') || definition&.get_attribute('SketchupMCP', 'parameters')
        return {} unless raw.is_a?(String)

        decoded = JSON.parse(raw)
        decoded.is_a?(Hash) ? decoded : {}
      rescue JSON::ParserError
        {}
      end

      def matrix
        values = transform.to_a
        # Older SketchUp models may store uniform scaling in the homogeneous coordinate.
        values.map! { |x| x / values[15].to_f } unless values[15] == 1
        (12..14).each { |i| values[i] *= MM }
        values
      end

      def corners
        box = (definition || entity).bounds
        return [] unless box.valid?

        8.times.map { |i| box.corner(i).transform(transform) }
      end

      def bounds
        world = corners.map(&:to_a)
        return [] if world.empty?

        world.transpose.map(&:minmax).transpose.flatten.map { |n| n.to_f * MM }
      end

      def dimensions
        box = value('bounds_mm')
        box.empty? ? [] : 3.times.map { |i| box[i + 3] - box[i] }
      end

      def local_bounds
        box = (definition || entity).bounds
        return [] unless box.valid?

        [box.min, box.max].flat_map { |corner| corner.to_a.map { |n| n.to_f * MM } }
      end

      def in_view?
        view = @model.active_view
        camera = view.camera
        world = corners
        return false if world.empty?
        if camera.perspective?
          behind = world.count { |p| (p - camera.eye).dot(camera.direction) <= 0 }
          return false if behind == world.size
          return true if behind.positive?
        end
        points = world.map { |p| view.screen_coords(p) }
        [view.vpwidth, view.vpheight].each_with_index.all? do |size, axis|
          low, high = points.map { |p| p[axis].to_f }.minmax
          high >= 0 && low <= size
        end
      end

      def faces
        @shared[:faces] ||= if definition
                              definition.entities.grep(Sketchup::Face)
                            else
                              entity.is_a?(Sketchup::Face) ? [entity] : []
                            end
      end

      def edges
        @shared[:edges] ||= if definition
                              definition.entities.grep(Sketchup::Edge)
                            else
                              entity.is_a?(Sketchup::Edge) ? [entity] : []
                            end
      end

      def solid?
        return false unless definition

        # ComponentDefinition#manifold? arrived in 2026.2.
        @shared.fetch(:solid) do
          @shared[:solid] = definition.respond_to?(:manifold?) ? definition.manifold? : entity.manifold?
        end
      end

      def volume
        return 0.0 unless value('solid')

        # Instance#volume already includes the leaf transformation, but not its ancestors.
        factor = 1.0
        if parent
          m = parent.value('transform')
          factor = (m[0] * (m[5] * m[10] - m[9] * m[6]) -
                    m[4] * (m[1] * m[10] - m[9] * m[2]) +
                    m[8] * (m[1] * m[6] - m[5] * m[2])).abs
        end
        entity.volume * factor * METRES**3
      end

      def material_areas
        result = Hash.new(0.0)
        faces.each { |f| result[f.material&.name || value('material')] += f.area(transform) * METRES**2 }
        result
      end

      def front
        return faces unless definition

        @shared[:front] ||= faces.select do |face|
          face.normal.y.abs > 0.999999 && (face.bounds.min.y - definition.bounds.min.y).to_f.abs < 1e-5
        end
      end

      def opening_count
        return 0 if front.empty?

        return front.first.loops.size - 1 unless definition

        # A window can span many coplanar faces. Shared grid edges do not bound an opening.
        boundary = front.flat_map(&:edges).tally.filter_map { |edge, count| edge if count == 1 }
        neighbors = Hash.new { |hash, key| hash[key] = [] }
        boundary.each do |edge|
          a, b = edge.vertices
          neighbors[a] << b
          neighbors[b] << a
        end
        loops = 0
        until neighbors.empty?
          pending = [neighbors.each_key.first]
          pending.concat(neighbors.delete(pending.pop) || []) until pending.empty?
          loops += 1
        end
        # A door that meets the floor splits the bottom edge instead of creating a loop.
        z = definition.bounds.min.z.to_f
        spans = boundary.filter_map do |edge|
          points = edge.vertices.map(&:position)
          points.map { |p| p.x.to_f }.minmax if points.all? { |p| (p.z.to_f - z).abs < 1e-5 }
        end
        [loops - 1, 0].max + spans.sort.each_cons(2).count { |left, right| right.first - left.last > 1e-5 }
      end

      def duplicate_faces
        signatures = faces.map do |face|
          face.loops.map do |loop|
            loop.vertices.map { |v| v.position.to_a.map { |x| x.to_f.round(6) } }.sort
          end.sort
        end
        signatures.size - signatures.uniq.size
      end

      def paths_of(items)
        prefix = definition ? path : parent&.path
        items.map { |item| [prefix, item.persistent_id].compact.join('.') }
      end

      def points(vertices)
        vertices.map { |v| v.position.transform(transform).to_a.map { |x| x.to_f * MM } }
      end

      def vertices
        return points(entity.vertices) if entity.respond_to?(:vertices)

        points(edges.flat_map(&:vertices).uniq)
      end
    end

    def container?(entity)
      entity.is_a?(Sketchup::Group) || entity.is_a?(Sketchup::ComponentInstance)
    end
  end
end
