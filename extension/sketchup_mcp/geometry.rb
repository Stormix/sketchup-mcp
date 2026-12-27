# frozen_string_literal: true

require 'json'
require 'digest/sha2'
require_relative 'procedures'
require_relative 'managed'

module SketchupMCP
  module Geometry
    extend self

    DICT = 'SketchupMCP'
    BUILD = %w[mesh assembly box profile curve sweep].freeze
    OPS = (BUILD + %w[push_pull transform array instance group union subtract intersect joinery copy_along procedure erase]).freeze

    def handles?(name)
      OPS.include?(name)
    end

    def capabilities(_model)
      { 'native' => PROCEDURES.keys.to_h { |key| [key, available?(key)] },
        'solid_tools' => %w[subtract union intersect].to_h do |name|
          [name, !!(defined?(Sketchup::ComponentInstance) && defined?(Sketchup::Group) &&
                    Sketchup::ComponentInstance.method_defined?(name) && Sketchup::Group.method_defined?(name))]
        end }
    end

    def apply(session, op)
      ref = op['path']
      result = case op.fetch('op')
               when *BUILD then build(session, op)
               when 'transform'
                 entity = instance!(session.target(op))
                 entity.transformation = matrix(op.fetch('matrix')) * entity.transformation
                 entity
               when 'array', 'instance' then return repeat(session, op)
               when 'push_pull' then return push_pull(session, op)
               when 'group'
                 ref = op.fetch('paths').first
                 siblings = op['paths'].map { |path| instance!(session.target(op.merge('path' => path))) }
                 sibling_context!(siblings).add_group(siblings)
               when 'union', 'subtract', 'intersect'
                 a = instance!(session.target(op))
                 b = instance!(session.target(op, 'other'))
                 sibling_context!([a, b])
                 boolean(session, a, b, op['op'], op['native'])
               when 'joinery'
                 a = instance!(session.target(op))
                 cutter = a.parent.entities.add_group
                 box(cutter.entities, op)
                 boolean(session, a, cutter, op.fetch('kind') == 'tenon' ? 'union' : 'subtract', false)
               when 'procedure' then change_parameters(session, op)
               when 'copy_along' then native_array(session, op)
               when 'erase'
                 entity = instance!(session.target(op))
                 deleted = session.pid(entity)
                 entity.erase!
                 return { 'erased' => deleted }
               else raise "unsupported geometry operation #{op['op']}"
               end
      finish(session, op, result, ref)
    end

    def finish(session, op, entity, ref)
      Views.decorate(session, entity, op)
      entity.definition.invalidate_bounds
      path = session.pid(entity, relative_to: ref)
      session.path(path) if path.include?('.') && op['id']
      session.register(op, entity)
      session.cache.delete(:query)
      row = Query.measure(session, path)
      row['id'] = op['id'] if op['id']
      if procedural?(entity.definition)
        row['parameters'] = procedure_parameters(entity.definition)
      elsif op['parameters']
        row['parameters'] = op['parameters']
      end
      row
    end

    def instance!(entity)
      return entity if entity.is_a?(Sketchup::Group) || entity.is_a?(Sketchup::ComponentInstance)

      raise 'target must be a group or component instance'
    end

    def sibling_context!(entities)
      raise 'select distinct siblings' if entities.empty? || entities.uniq.size != entities.size
      raise 'targets must share a parent' unless entities.map(&:parent).uniq.one?

      entities.first.parent.entities
    end

    def matrix(values)
      raise 'expected 16 matrix entries' unless values.size == 16

      data = values.map { |value| Float(value) }
      unless data.all?(&:finite?) && data.values_at(3, 7, 11, 15) == [0, 0, 0, 1]
        raise 'expected a finite affine matrix'
      end
      (12..14).each { |i| data[i] /= 25.4 }
      transform = Geom::Transformation.new(data)
      transform.inverse # Reject a non-invertible matrix before editing on 2026+.
      transform
    end

    def point(values)
      raise 'expected XYZ coordinates in mm' unless values.size == 3

      Geom::Point3d.new(values.map { |v| v.to_f / 25.4 })
    end

    def repeat(session, op)
      source = instance!(session.target(op))
      transforms = op['op'] == 'instance' ? [op.fetch('matrix')] : op.fetch('matrices')
      raise 'provide 1 to 512 copies' unless transforms.size.between?(1, 512)

      copies = transforms.map do |values|
        copy = duplicate(source.parent.entities, source, matrix(values) * source.transformation)
        Views.decorate(session, copy, op)
        copy
      end
      result = finish(session, op, copies.first, op['path'])
      result['paths'] = copies.map { |copy| session.pid(copy, relative_to: op['path']) }
      result
    end

    def duplicate(entities, source, transform)
      copy = entities.add_instance(source.definition, transform)
      copy.name = source.name
      copy.material = source.material
      copy.layer = source.layer
      params = source.get_attribute(DICT, 'parameters')
      if params
        copy.set_attribute(DICT, 'parameters', params)
        copy.set_attribute(DICT, 'placement', transform.to_a)
      end
      copy
    end

    def push_pull(session, op)
      distance = op.fetch('distance') / 25.4
      raise 'push/pull must be at least 0.0254 mm' if distance.abs < 0.001

      item = session.target(op, definition: true)
      path = session.pid(item)
      if item.is_a?(Sketchup::Face)
        face = item
        path = path.rpartition('.').first
      else
        faces = instance!(item).definition.entities.grep(Sketchup::Face)
        raise 'select a specific face on this object' unless faces.one?

        face = faces.first
      end
      face.pushpull(distance)
      return { 'distance_mm' => distance * 25.4, 'faces' => session.model.entities.grep(Sketchup::Face).size } if path.empty?

      session.resolve(path).definition.invalidate_bounds
      session.cache.delete(:query)
      Query.measure(session, path)
    end

    def boolean(session, a, b, operation, native)
      require_solid!(a)
      require_solid!(b)
      return native_boolean(session, a, b, operation) if native

      raise "#{operation} unavailable on this host" unless b.respond_to?(operation)

      name, material, layer = a.name, a.material, a.layer
      # SketchUp's subtract receiver is the cutter, the argument is the target.
      result = b.public_send(operation, a)
      raise "#{operation} failed, check for overlapping manifold volumes" unless result

      result.name = name
      result.material = material
      result.layer = layer
      require_solid!(result)
    end

    def require_solid!(entity)
      definition = entity.definition
      definition.invalidate_bounds
      solid = definition.respond_to?(:manifold?) ? definition.manifold? : entity.manifold?
      unless solid && entity.volume.positive?
        raise "#{entity.name} is not a closed solid. Check for holes, internal faces, stray edges or collapsed dimensions."
      end
      entity
    end

    def build(session, op)
      model = session.model
      transform = op['matrix'] && matrix(op['matrix'])
      if op['path']
        instance = instance!(session.target(op, definition: true))
        definition = instance.definition
        verify_managed!(instance, op)
        definition.entities.clear!
        instance.transformation = transform if transform
      else
        if (definition = reusable(model, op))
          instance = model.entities.add_instance(definition, transform || Geom::Transformation.new)
          instance.set_attribute(DICT, 'parameters', JSON.generate(op.fetch('parameters')))
          instance.set_attribute(DICT, 'placement', instance.transformation.to_a)
          return instance
        end
        definition = model.definitions.add(op['name'] || op.dig('parameters', 'kind') || op['op'])
        instance = model.entities.add_instance(definition, transform || Geom::Transformation.new)
      end
      entities = definition.entities
      case op['op']
      when 'mesh' then mesh(entities, op)
      when 'assembly'
        op.fetch('parts').each do |part|
          group = entities.add_group
          mesh(group.entities, part)
          require_solid!(group)
          Views.decorate(session, group, part)
        end
      when 'curve' then curve(entities, op.fetch('points'), op['closed'])
      when 'box' then box(entities, op)
      when 'profile'
        face = profile(entities, op.fetch('points'))
        face.pushpull(op['height'] / 25.4) if op['height'] && !op['height'].zero?
      when 'sweep' then sweep(definition, op)
      end
      raise 'no geometry produced' if definition.entities.size.zero?
      if op['op'] == 'box' || (op['op'] == 'sweep' && !op['native']) ||
         (op['op'] == 'mesh' && op.fetch('solid', true)) ||
         (op['op'] == 'profile' && op.fetch('height', 0) != 0)
        require_solid!(instance)
      end
      mark_managed(instance, op) if op['parameters']
      instance
    end

    def curve(entities, coords, closed = false)
      points = coords.map { |p| point(p) }
      points << points.first if closed && points.first != points.last
      edges = entities.add_curve(points)
      raise 'curve has collapsed or duplicate segments' unless edges && edges.size == points.size - 1

      edges
    end

    def profile(entities, coords)
      points = coords.map { |p| point(p) }
      face = entities.add_face(points)
      raise 'invalid profile, check planarity and intersections' unless face

      # Ground-plane faces initially point down even for counter-clockwise input.
      normal = Geom::Vector3d.new(0, 0, 0)
      points.each_with_index do |p, i|
        normal += (p - points.first).cross(points[(i + 1) % points.size] - points.first)
      end
      face.reverse! if normal.dot(face.normal).negative?
      face
    end

    def box(entities, op)
      x, y, z = op.fetch('origin', [0, 0, 0])
      w, d, h = op.fetch('size')
      raise 'box dimensions must be positive' unless [w, d, h].all?(&:positive?)

      face = profile(entities, [[x, y, z], [x + w, y, z], [x + w, y + d, z], [x, y + d, z]])
      face.pushpull(h / 25.4)
    end

    def mesh(entities, op)
      vertices = op.fetch('vertices').map { |v| point(v) }
      faces = op.fetch('faces')
      entities.build do |builder|
        faces.each do |indices|
          points = indices.map { |i| vertices.fetch(i) }
          raise 'SketchUp rejected a mesh polygon' unless builder.add_face(points)
        end
      end
      raise 'mesh lost faces during import' unless entities.grep(Sketchup::Face).size == faces.size
    end
  end
end
