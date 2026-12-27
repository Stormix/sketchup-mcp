# frozen_string_literal: true

require_relative 'files'

module SketchupMCP
  module Views
    EDITS = %w[material tag paint environment camera scene dimension section import].freeze
    PBR_MAPS = %w[metallic_texture roughness_texture normal_texture ao_texture].freeze
    ENVIRONMENT_OPTIONS = %w[rotation reflection_exposure skydome_exposure
                             use_as_skydome use_for_reflections linked_sun].freeze
    PRESETS = {
      'top' => [0, 0, 1], 'front' => [0, -1, 0], 'back' => [0, 1, 0],
      'left' => [-1, 0, 0], 'right' => [1, 0, 0], 'iso' => [1, -1, 1]
    }.freeze

    module_function

    def handles?(name)
      name == 'catalog' || name == 'camera_visibility' || write?(name)
    end

    def write?(name)
      EDITS.include?(name) || file?(name)
    end

    def apply(session, op, &before_publish)
      model = session.model
      case op.fetch('op')
      when 'catalog' then catalog(model, op)
      when 'camera_visibility' then camera_visibility(model, op)
      when 'material' then material(model, op)
      when 'tag' then tag(model, op)
      when 'paint' then paint(session, op)
      when 'environment' then environment(model, op)
      when 'camera'
        set_camera(model, op)
        camera_data(model.active_view.camera)
      when 'scene' then scene(model, op)
      when 'dimension' then dimension(session, op)
      when 'section' then section(session, op)
      when 'import' then import_file(session, op)
      when 'capture' then capture(session, op, &before_publish)
      when 'export' then export(model, op, &before_publish)
      when 'save_copy', 'portable_copy' then save_copy(model, op, &before_publish)
      else raise ArgumentError, 'Unknown view operation'
      end
    end

    def catalog(model, op)
      kind = op.fetch('kind')
      collection = case kind
                   when 'camera' then return camera_data(model.active_view.camera)
                   when 'capabilities' then return capabilities(model)
                   when 'materials' then model.materials
                   when 'tags' then model.layers
                   when 'scenes' then model.pages
                   when 'environments' then model.environments
                   else raise ArgumentError, 'Unknown catalog kind'
                   end
      offset = op.fetch('offset', 0)
      limit = op.fetch('limit', 100)
      raise ArgumentError, 'Invalid page' unless offset >= 0 && limit.between?(1, 250)

      rows = collection.lazy.drop(offset).take(limit).map do |item|
        case kind
        when 'materials' then material_data(item)
        when 'tags' then tag_data(item)
        when 'scenes' then scene_data(item)
        when 'environments' then environment_data(model, item)
        end
      end.to_a
      total = kind == 'materials' ? collection.count : collection.size
      { 'items' => rows, 'total' => total, 'offset' => offset }
    end

    def decorate(session, entity, op)
      model = session.model
      entity.name = op['name'] if op['name'] && entity.respond_to?(:name=)
      entity.layer = model.layers.add(op['tag']) if op['tag']
      if (name = op['material'])
        entity.material = model.materials[name] || model.materials.add(name)
      end
      entity
    end

    def paint(session, op)
      raise ArgumentError, 'Specify a material, back_material or tag' unless op['material'] || op['back_material'] || op['tag']

      entity = session.target(op)
      decorate(session, entity, op)
      if (name = op['back_material'])
        raise ArgumentError, 'Back material requires a face' unless entity.respond_to?(:back_material=)

        materials = session.model.materials
        entity.back_material = materials[name] || materials.add(name)
      end
      { 'path' => session.pid(entity), 'tag' => entity.layer.name, 'material' => entity.material&.name }
    end

    def material(model, op)
      name = op.fetch('name')
      mat = model.materials[name] || model.materials.add(name)
      mat.name = op['rename'] if op['rename']
      if op['texture']
        image = local_input(op['texture'], TEXTURES)
        if op['texture_height'] && !op['texture_width']
          raise ArgumentError, 'texture_height requires texture_width'
        end
        size = op.values_at('texture_width', 'texture_height').compact.map { |n| n / 25.4 }
        mat.texture = size.empty? ? image : [image, *size]
      elsif op['texture_width'] || op['texture_height']
        raise ArgumentError, 'Texture size requires a texture file'
      end
      mat.color = Sketchup::Color.new(*op['color']) if op['color']
      mat.alpha = op['alpha'] if op['alpha']
      PBR_MAPS.each do |key|
        next unless op[key]

        mat.public_send("#{key}=", local_input(op[key], TEXTURES))
      end
      if op['metallic'] || op['metallic_texture']
        mat.metalness_enabled = true
        mat.metallic_factor = op['metallic'] if op['metallic']
      end
      if op['roughness'] || op['roughness_texture']
        mat.roughness_enabled = true
        mat.roughness_factor = op['roughness'] if op['roughness']
      end
      mat.normal_enabled = true if op['normal_texture']
      mat.ao_enabled = true if op['ao_texture']
      if op['normal_scale']
        raise ArgumentError, 'normal_scale requires a normal texture' unless mat.normal_enabled?

        mat.normal_scale = op['normal_scale']
      end
      if op['ao_strength']
        raise ArgumentError, 'ao_strength requires an ambient occlusion texture' unless mat.ao_enabled?

        mat.ao_strength = op['ao_strength']
      end
      material_data(mat)
    end

    def material_data(mat)
      result = { 'name' => mat.name, 'color' => mat.color.to_a.first(3), 'alpha' => mat.alpha,
                 'texture' => mat.texture&.filename }
      if mat.texture
        result['texture_width'] = mat.texture.width.to_f * 25.4
        result['texture_height'] = mat.texture.height.to_f * 25.4
      end
      PBR_MAPS.each do |key|
        next unless mat.respond_to?(key)

        texture = mat.public_send(key)
        result[key] = texture.filename if texture
      end
      result['metallic'] = mat.metallic_factor if mat.respond_to?(:metalness_enabled?) && mat.metalness_enabled?
      result['roughness'] = mat.roughness_factor if mat.respond_to?(:roughness_enabled?) && mat.roughness_enabled?
      result['normal_scale'] = mat.normal_scale if mat.respond_to?(:normal_enabled?) && mat.normal_enabled?
      result['ao_strength'] = mat.ao_strength if mat.respond_to?(:ao_enabled?) && mat.ao_enabled?
      result
    end

    def tag(model, op)
      layers = model.layers
      layer = layers.add(op.fetch('name'))
      layer.name = op['rename'] if op['rename']
      layer.visible = op['visible'] if op.key?('visible')
      layer.color = Sketchup::Color.new(*op['color']) if op['color']
      if (name = op['folder'])
        layer.folder = layers.folders.find { |folder| folder.name == name } || layers.add_folder(name)
      end
      tag_data(layer)
    end

    def tag_data(layer)
      { 'name' => layer.name, 'visible' => layer.visible?, 'color' => layer.color.to_a.first(3),
        'folder' => layer.folder&.name }
    end

    def environment(model, op)
      environments = model.environments
      name = op.fetch('name')
      env = environments[name]
      raise ArgumentError, 'Use a new environment name to load a file' if env && op['file']
      raise ArgumentError, 'New environment requires file' unless env || op['file']

      env ||= environments.add(name, local_input(op['file'], %w[hdr exr ske]))
      ENVIRONMENT_OPTIONS.each do |key|
        env.public_send("#{key}=", op[key]) if op.key?(key)
      end
      environments.current = env if op['current']
      environments.current = nil if op['current'] == false && environments.current == env
      environment_data(model, env)
    end

    def environment_data(model, env)
      { 'name' => env.name, 'file' => env.path, 'current' => model.environments.current == env,
        'rotation' => env.rotation, 'reflection_exposure' => env.reflection_exposure,
        'skydome_exposure' => env.skydome_exposure, 'use_as_skydome' => env.use_as_skydome?,
        'use_for_reflections' => env.use_for_reflections?, 'linked_sun' => env.linked_sun? }
    end

    def mm(point)
      raise ArgumentError, 'Expected a three-coordinate point in mm' unless point.is_a?(Array) && point.size == 3

      point.map { |value| value / 25.4 }
    end

    def dimension(session, op)
      start = mm(op.fetch('start'))
      finish = mm(op.fetch('end'))
      offset = mm(op.fetch('offset'))
      raise ArgumentError, 'Dimension needs distinct endpoints and a nonzero offset' if start == finish || offset.all?(&:zero?)

      entity = session.model.entities.add_dimension_linear(start, finish, offset)
      entity.text = op['text'] if op.key?('text')
      register(session, op, entity)
    end

    def section(session, op)
      model = session.model
      plane = model.entities.add_section_plane(mm(op.fetch('origin')), op.fetch('normal'))
      raise ArgumentError, 'Invalid section plane' unless plane

      if op['active']
        model.entities.active_section_plane = plane
        model.rendering_options['DisplaySectionCuts'] = true
      end
      plane.symbol = op['symbol'] if op['symbol']
      register(session, op, plane)
    end

    def register(session, op, entity)
      decorate(session, entity, op)
      session.register(op, entity)
      { 'path' => session.pid(entity), 'type' => entity.typename }
    end

    def point_mm(point)
      point.to_a.map { |v| v.to_f * 25.4 }
    end

    def camera_visibility(model, op)
      camera = model.active_view.camera
      eye = op['eye'] ? Geom::Point3d.new(mm(op['eye'])) : camera.eye
      target = op['target'] ? Geom::Point3d.new(mm(op['target'])) : camera.target
      distance = eye.distance(target).to_f * 25.4
      tolerance = op.fetch('tolerance_mm', 1.0)
      raise ArgumentError, 'Eye and target must be distinct' unless distance.positive?
      unless tolerance >= 0 && tolerance < distance
        raise ArgumentError, 'tolerance_mm must be nonnegative and smaller than the eye-to-target distance'
      end

      result = { 'eye' => point_mm(eye), 'target' => point_mm(target), 'target_distance_mm' => distance,
                 'tolerance_mm' => tolerance, 'blocked' => false }
      point, path = model.raytest([eye, eye.vector_to(target)], true)
      return result unless point

      result['hit_point'] = point_mm(point)
      result['hit_distance_mm'] = eye.distance(point).to_f * 25.4
      result['blocked'] = result['hit_distance_mm'] + tolerance < distance
      ids = path.to_a.map { |entity| entity.persistent_id if entity.respond_to?(:persistent_id) }
      result['hit_path'] = ids.join('.') if !ids.empty? && ids.all? { |id| id.is_a?(Integer) && id.positive? }
      result
    end

    def camera_data(camera)
      { 'eye' => point_mm(camera.eye), 'target' => point_mm(camera.target),
        'up' => camera.up.to_a.map(&:to_f), 'perspective' => camera.perspective?,
        'fov' => camera.perspective? ? camera.fov : nil,
        'ortho_height' => camera.perspective? ? nil : camera.height.to_f * 25.4 }
    end

    def set_camera(model, spec)
      view = model.active_view
      if [spec['preset'], spec['scene'], spec['eye'] || spec['target']].compact.size > 1
        raise ArgumentError, 'Choose one of preset, scene or eye and target'
      end
      raise ArgumentError, 'Choose either fov or ortho_height' if spec['fov'] && spec['ortho_height']

      if spec['scene']
        page = model.pages[spec['scene']]
        raise ArgumentError, 'Scene missing or has no camera' unless page&.use_camera?

        view.camera = page.camera
      elsif spec['eye'] || spec['target']
        view.camera = Sketchup::Camera.new(mm(spec.fetch('eye')), mm(spec.fetch('target')),
                                           spec.fetch('up', [0, 0, 1]))
      elsif spec['preset'] && spec['preset'] != 'current'
        preset = spec['preset']
        direction = PRESETS.fetch(preset)
        center = model.bounds.center
        eye = center.offset(Geom::Vector3d.new(direction), [model.bounds.diagonal * 2.0, 1.0].max)
        up = preset == 'top' ? [0, 1, 0] : [0, 0, 1]
        view.camera = Sketchup::Camera.new(eye, center, up, false)
        view.zoom_extents
      end
      if spec['ortho_height']
        view.camera.perspective = false
        view.camera.height = spec['ortho_height'] / 25.4
      elsif spec['fov']
        view.camera.perspective = true
        view.camera.fov = spec['fov']
      end
    end

    def snapshot_camera(model)
      camera = model.active_view.camera
      # SketchUp has no setters for the two-point perspective offset and scale.
      raise ArgumentError, 'Switch out of Match Photo or two-point perspective first' if camera.is_2d?

      saved = Sketchup::Camera.new(camera.eye, camera.target, camera.up, camera.perspective?)
      saved.aspect_ratio = camera.aspect_ratio
      saved.image_width = camera.image_width if camera.image_width.positive?
      if camera.perspective?
        saved.fov = camera.fov
      else
        saved.height = camera.height
      end
      saved
    end

    def with_camera(model, spec)
      if (spec.keys & %w[eye target scene fov ortho_height]).empty? && spec.fetch('preset', 'current') == 'current'
        return yield
      end
      saved = snapshot_camera(model)
      begin
        set_camera(model, spec)
        yield
      ensure
        model.active_view.camera = saved
      end
    end

    def scene(model, op)
      name = op.fetch('name')
      page = model.pages[name]
      mode = op.fetch('mode', 'add')
      raise ArgumentError, 'Scene exists, use mode update' if mode == 'add' && page
      raise ArgumentError, 'Scene does not exist' if mode != 'add' && !page

      if mode == 'remove'
        raise 'Could not remove scene' unless model.pages.erase(page)

        return { 'removed' => name }
      end
      with_camera(model, op) do
        if page
          raise 'Could not update scene' unless page.update(PAGE_USE_ALL)
        else
          page = model.pages.add(name)
        end
        %w[description transition_time delay_time].each do |key|
          page.public_send("#{key}=", op[key]) if op.key?(key)
        end
        scene_data(page)
      end
    end

    def scene_data(page)
      { 'name' => page.name, 'description' => page.description,
        'transition_time' => page.transition_time, 'delay_time' => page.delay_time,
        'camera' => page.use_camera? ? camera_data(page.camera) : nil }
    end
  end
end
