# frozen_string_literal: true

module SketchupMCP
  module Geometry
    PROCEDURES = { 'copy_along' => :PROCEDURE_ID_COPY_ALONG, 'sweep' => :PROCEDURE_ID_FOLLOW_ME,
                   'solid_tools' => :PROCEDURE_ID_SOLID_TOOLS }.freeze

    def available?(kind)
      Sketchup.const_defined?(PROCEDURES.fetch(kind), false) &&
        %i[attach_procedure procedural? control_entities run_procedures get_procedure_parameters set_procedure_parameters].all? do |name|
          Sketchup::ComponentDefinition.method_defined?(name)
        end
    end

    def procedural?(definition)
      definition.respond_to?(:procedural?) && definition.procedural?
    end

    def run!(definition)
      definition.run_procedures(:force)
      raise 'procedure returned no output, check input geometry and parameters' if definition.entities.size.zero?
    end

    def attach(definition, kind, parameters)
      raise "#{kind} procedure unavailable, choose portable geometry" unless available?(kind)

      definition.attach_procedure(Sketchup.const_get(PROCEDURES.fetch(kind), false), parameters)
      raise 'native procedure rejected the supplied controls' unless procedural?(definition)

      run!(definition)
    end

    def procedure_parameters(definition)
      parameters = definition.get_procedure_parameters.transform_keys(&:to_s)
      %w[distance gap].each { |key| parameters[key] *= 25.4 if parameters.key?(key) }
      parameters
    end

    def native_units(parameters)
      result = parameters.dup
      %w[distance gap].each { |key| result[key] /= 25.4 if result.key?(key) }
      result
    end

    def change_parameters(session, op)
      target = instance!(session.target(op, definition: true, native: true))
      definition = target.definition
      raise 'target is not a native procedure' unless procedural?(definition)

      values = op.fetch('parameters', {})
      if op['control'] || op['matrix'] || op['index']
        transform_control(definition.control_entities, op)
      elsif values.empty?
        raise 'provide procedure parameters or a control and matrix'
      end
      unless values.empty?
        previous = procedure_parameters(definition)
        previous = previous.except('count', 'distance', 'gap') if values.key?('distribution')
        definition.set_procedure_parameters(native_units(previous.merge(values)))
      end
      run!(definition)
      target
    end

    def transform_control(entities, op)
      if op.key?('index') && op['control'] != 'instance'
        raise 'index selects a control instance only'
      end
      targets = case op.fetch('control')
                when 'instance'
                  items = entities.select { |e| e.is_a?(Sketchup::ComponentInstance) || e.is_a?(Sketchup::Group) }
                  [items.fetch(op.fetch('index', 0))]
                when 'profile' then entities.grep(Sketchup::Face)
                when 'rail' then entities.grep(Sketchup::Edge).select { |edge| edge.faces.empty? }
                else raise 'choose an instance, profile or rail control'
                end
      raise 'no matching controls' if targets.empty?
      raise 'control is locked' if targets.any? { |e| e.respond_to?(:locked?) && e.locked? }

      ok = entities.transform_entities(matrix(op.fetch('matrix')), targets)
      raise 'could not transform procedure controls' unless ok
    end

    def copy_parameters(params)
      modes = params.keys & %w[count distance gap]
      raise 'specify only one of count, distance or gap' if modes.size > 1

      mode = params.fetch('distribution', modes.first || 'count')
      raise 'parameter does not match the requested distribution' if modes.first && modes.first != mode
      raise "provide #{mode} in mm" unless mode == 'count' || params.key?(mode)

      defaults = { 'distribution' => mode, 'orientation' => 'none', 'placement_mode' => 'entire_curve',
                   'margin_mode' => 'absolute', 'smooth_corners' => false }
      defaults['count'] = 2 if mode == 'count'
      native_units(defaults.merge(params))
    end

    def native_array(session, op)
      raise 'expected portable copies or an explicit native request' unless op['native']

      source = instance!(session.target(op))
      definition = session.model.definitions.add('Copy Along')
      controls = definition.entities
      duplicate(controls, source, source.transformation)
      curve(controls, op.fetch('rail'))
      result = source.parent.entities.add_instance(definition, Geom::Transformation.new)
      attach(definition, 'copy_along', copy_parameters(op.fetch('parameters', {})))
      source.erase!
      result
    end

    def native_boolean(session, target, cutter, operation)
      definition = session.model.definitions.add('Solid Tools')
      controls = definition.entities
      # Native subtraction takes the first solid out of the second.
      [cutter, target].each { |item| duplicate(controls, item, item.transformation) }
      result = target.parent.entities.add_instance(definition, Geom::Transformation.new)
      result.layer = target.layer
      result.name = target.name
      attach(definition, 'solid_tools', { 'operation' => operation })
      target.erase!
      cutter.erase!
      result
    end

    def sweep(definition, op)
      entities = definition.entities
      face = profile(entities, op.fetch('points'))
      rail = curve(entities, op.fetch('rail'))
      if op['native']
        attach(definition, 'sweep', {})
      else
        raise 'Follow Me failed, check rail and profile alignment' unless face.followme(rail)

        loose = rail.select { |edge| edge.valid? && edge.faces.empty? }
        entities.erase_entities(loose) unless loose.empty?
      end
    end
  end
end
