# frozen_string_literal: true

module SketchupMCP
  module Geometry
    # A copied definition receives new persistent IDs. Compare geometry and
    # appearance independently of SketchUp's entity order and generated IDs.
    def fingerprint(definition, depth = 0)
      raise 'unexpected nesting inside managed geometry' if depth > 2

      rows = definition.entities.map do |child|
        attributes = [child.typename, child.layer.name, child.material&.name, child.hidden?]
        if (dictionaries = child.attribute_dictionaries)
          attributes << dictionaries.map { |dict| [dict.name, dict.to_a.sort_by(&:first)] }.sort_by(&:first)
        end
        case child
        when Sketchup::Face
          loops = child.loops.map { |loop| loop.vertices.map { |v| v.position.to_a.map(&:to_f) }.sort }.sort
          attributes.push(child.back_material&.name, child.normal.to_a, loops)
        when Sketchup::Edge
          attributes.push(child.soft?, child.smooth?, child.vertices.map { |v| v.position.to_a.map(&:to_f) }.sort)
        when Sketchup::Group, Sketchup::ComponentInstance
          raise 'managed child is locked' if child.locked?

          attributes.push(child.name, child.transformation.to_a, fingerprint(child.definition, depth + 1))
        else raise 'manual additions inside managed geometry, refusing to regenerate'
        end
        JSON.generate(attributes)
      end
      Digest::SHA256.hexdigest(rows.sort.join("\n"))
    end

    def geometry_key(op)
      fields = op.slice('op', 'parts', 'vertices', 'faces')
      Digest::SHA256.hexdigest(JSON.generate(fields))
    end

    def verify_fingerprint!(definition)
      previous = definition.get_attribute(DICT, 'fingerprint')
      raise 'target is not managed by SketchupMCP' unless previous
      raise 'manual geometry changes detected, refusing to regenerate' unless fingerprint(definition) == previous
    end

    def parameters_for(instance)
      raw = instance.get_attribute(DICT, 'parameters') || instance.definition.get_attribute(DICT, 'parameters')
      raise 'target has no managed parameters' unless raw

      JSON.parse(raw)
    end

    def verify_managed!(instance, op)
      previous = parameters_for(instance)
      incoming = op.fetch('parameters')
      raise 'target kind does not match the requested edit' unless incoming.fetch('kind') == previous.fetch('kind')
      if %w[door window].include?(incoming['kind']) && instance.definition.instances.size > 1
        raise 'use scope one to edit a fitted panel without changing other walls'
      end

      %w[id wall_id opening_id].each do |key|
        old = previous[key]
        next if old.to_s.empty? || incoming[key].to_s.empty?

        raise "linked #{key} does not match the requested target" unless old == incoming[key]
      end
      %w[id room storey wall_id opening_id].each do |key|
        incoming[key] = previous[key] if incoming[key].to_s.empty? && previous.key?(key)
      end
      unless op['matrix']
        incoming.merge!(previous.slice('origin', 'angle'))
      end
      if op['matrix']
        recorded = instance.get_attribute(DICT, 'placement')
        if recorded && recorded.zip(instance.transformation.to_a).any? { |a, b| (a - b).abs > 1e-8 }
          raise 'managed instance was moved manually, refusing to replace its placement'
        end
      end
      verify_fingerprint!(instance.definition)
    end

    def reusable(model, op)
      key = op['definition_key']
      return unless key

      digest = geometry_key(op)
      definition = model.definitions.find do |candidate|
        candidate.get_attribute(DICT, 'definition_key') == key && candidate.get_attribute(DICT, 'geometry') == digest
      end
      return unless definition

      verify_fingerprint!(definition)
      definition
    end

    def mark_managed(instance, op)
      definition = instance.definition
      parameters = op.fetch('parameters')
      raw = JSON.generate(parameters)
      definition.set_attribute(DICT, 'parameters', raw)
      definition.set_attribute(DICT, 'fingerprint', fingerprint(definition))
      definition.set_attribute(DICT, 'definition_key', op['definition_key']) if op['definition_key']
      definition.set_attribute(DICT, 'geometry', geometry_key(op)) if definition.get_attribute(DICT, 'definition_key')
      definition.instances.each do |item|
        identity = {}
        if item != instance && item.get_attribute(DICT, 'parameters')
          identity = parameters_for(item).slice('id', 'room', 'storey', 'origin', 'angle')
        end
        item.set_attribute(DICT, 'parameters', identity.empty? ? raw : JSON.generate(parameters.merge(identity)))
      end
      if op['matrix'] || !instance.get_attribute(DICT, 'placement')
        instance.set_attribute(DICT, 'placement', instance.transformation.to_a)
      end
    end
  end
end
