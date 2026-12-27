# frozen_string_literal: true

require 'tmpdir'
require 'fileutils'

module SketchupMCP
  module Views
    FILE_OPS = %w[save_copy portable_copy capture export].freeze
    TEXTURES = %w[png jpg jpeg tif tiff bmp].freeze
    EXPORTERS = {
      'skp2acad' => %w[dwg dxf], 'skp23ds' => %w[3ds], 'skp2dae' => %w[dae],
      'skp2fbx' => %w[fbx], 'skp2ifc' => %w[ifc], 'skp2kmz' => %w[kmz],
      'skp2obj' => %w[obj], 'skp2simlab' => %w[glb], 'skp2stl' => %w[stl],
      'skp2usd' => %w[usdz], 'skp2vrml' => %w[wrl], 'skp2xsi' => %w[xsi]
    }.freeze
    IMPORTERS = {
      'dwg' => %w[dwg dxf], '3ds' => %w[3ds], 'dae' => %w[dae], 'stl' => %w[stl],
      'ifc' => %w[ifc], 'glb' => %w[glb], 'kmz' => %w[kmz], 'usd' => %w[usdz]
    }.freeze
    CAD_OPTIONS = %w[merge_coplanar_faces import_materials orient_faces preserve_origin].freeze
    EXPORT_OPTIONS = {
      'triangulated_faces' => %w[dae fbx obj xsi], 'texture_maps' => %w[dae fbx obj 3ds wrl xsi],
      'edges' => %w[dae dwg dxf obj 3ds wrl xsi], 'cameras' => %w[3ds wrl],
      'dimensions' => %w[dwg dxf], 'materials' => %w[dwg dxf], 'preserve_instancing' => %w[dae],
      'hidden_geometry' => %w[dae kmz ifc], 'ifc_version' => %w[ifc], 'format' => %w[stl],
      'units' => %w[3ds fbx obj stl xsi], 'full_scale' => %w[pdf], 'output_section_lines' => %w[pdf]
    }.freeze

    module_function

    def file?(name)
      FILE_OPS.include?(name)
    end

    def capabilities(model)
      exporters = EXPORTERS.flat_map do |plugin, types|
        Sketchup.find_support_file("#{plugin}.dll", 'Exporters/') ? types : []
      end
      importers = IMPORTERS.flat_map do |plugin, types|
        Sketchup.find_support_file("#{plugin}importer.dll", 'Importers/') ? types : []
      end
      {
        'exporters' => model.respond_to?(:export) ? exporters + ['pdf'] : [],
        'importers' => model.definitions.respond_to?(:import) ? importers + ['skp'] : ['skp'],
        'images' => model.active_view.respond_to?(:write_image) ? %w[png jpg jpeg] : [],
        'pbr' => Sketchup::Material.method_defined?(:metallic_factor=),
        'environments' => model.respond_to?(:environments),
        'save_copy' => model.respond_to?(:save_copy),
        'portable_procedures' => Sketchup::ComponentDefinition.method_defined?(:make_non_procedural),
        'format_detection' => 'Installed Windows plugins and built-ins. Model export/import confirms runtime support.'
      }
    end

    def local_path(path, formats)
      unless path.is_a?(String) && path.match?(%r{\A[a-zA-Z]:[\\/][^:*?"<>|\x00-\x1f]+\z})
        raise ArgumentError, 'Expected an absolute local Windows file path'
      end
      if path.split(/[\\\/]/).any? { |part| part.match?(/\A(?:con|prn|aux|nul|com\d|lpt\d)(?:\.|\z)|[. ]\z/i) }
        raise ArgumentError, 'Invalid Windows file name'
      end
      type = File.extname(path).downcase.delete_prefix('.')
      raise ArgumentError, "Expected a file of type #{formats.join(', ')}" unless formats.include?(type)

      File.expand_path(path)
    end

    def local_input(path, formats)
      file = local_path(path, formats)
      raise ArgumentError, "Input file does not exist: #{file}" unless File.file?(file)

      file
    end

    # Exporters can create material libraries and texture directories alongside
    # the main file. Stage them together and never replace an existing path.
    class Output
      def initialize
        @stages = {}
        @created = []
      end

      def stage(path)
        raise ArgumentError, "File exists: #{path}" if File.exist?(path)
        raise ArgumentError, "Duplicate file: #{path}" if @stages.key?(path.downcase)

        tmp = Dir.mktmpdir('sketchup-mcp-', File.dirname(path))
        @stages[path.downcase] = [tmp, File.dirname(path)]
        file = File.join(tmp, File.basename(path))
        raise IOError, "SketchUp could not write #{path}" unless yield(file) && File.size?(file)

        file
      end

      def publish
        @stages.each_value do |tmp, parent|
          Dir.children(tmp).each { |name| install(File.join(tmp, name), File.join(parent, name)) }
        end
        @created.map(&:first)
      rescue StandardError
        @created.reverse_each do |path, directory|
          directory ? Dir.rmdir(path) : File.delete(path)
        rescue SystemCallError
          next
        end
        raise
      end

      def close
        @stages.each_value { |tmp, _| FileUtils.remove_entry(tmp) }
      end

      private

      def install(source, path)
        raise IOError, 'Exporter produced a symbolic link' if File.symlink?(source)

        if File.directory?(source)
          Dir.mkdir(path)
          @created << [path, true]
          Dir.children(source).each { |name| install(File.join(source, name), File.join(path, name)) }
        else
          begin
            File.link(source, path)
            @created << [path, false]
          rescue NotImplementedError, Errno::EPERM, Errno::EACCES
            File.open(path, 'wbx') do |dest|
              @created << [path, false]
              IO.copy_stream(source, dest)
            end
          end
        end
      end
    end

    def import_file(session, op)
      model = session.model
      input = local_input(op.fetch('file'), TEXTURES + ['skp'] + IMPORTERS.values.flatten)
      type = File.extname(input).downcase.delete_prefix('.')
      origin = mm(op.fetch('origin', [0, 0, 0]))
      options = op.slice(*CAD_OPTIONS).transform_keys(&:to_sym)
      raise ArgumentError, 'CAD options require a DWG or DXF' if !options.empty? && !%w[dwg dxf].include?(type)

      if TEXTURES.include?(type)
        image = model.entities.add_image(input, origin, op.fetch('width') / 25.4, op.fetch('height', 0) / 25.4)
        raise IOError, 'SketchUp rejected this image' unless image

        return register(session, op, image)
      end
      raise ArgumentError, 'Width and height require a raster image' if op['width'] || op['height']

      definition = if type == 'skp'
                     model.definitions.load(input, allow_newer: false)
                   else
                     model.definitions.import(input, options.merge(show_summary: false))
                   end
      raise IOError, 'No definition from the installed importer' unless definition

      instance = model.entities.add_instance(definition, Geom::Transformation.translation(origin))
      register(session, op, instance)
    end

    def export(model, op)
      target = local_path(op.fetch('file'), EXPORTERS.values.flatten + ['pdf'])
      type = File.extname(target).downcase.delete_prefix('.')
      options = op.slice(*EXPORT_OPTIONS.keys)
      options.each_key do |key|
        raise ArgumentError, "#{key} does not apply to #{type}" unless EXPORT_OPTIONS[key].include?(type)
      end
      options['units'] = type == 'stl' ? 'feet' : 'foot' if %w[feet foot].include?(options['units'])
      output = Output.new
      with_camera(model, op) do
        output.stage(target) { |file| model.export(file, options.transform_keys(&:to_sym)) }
      end
      yield if block_given?
      { 'file' => target, 'files' => output.publish, 'bytes' => File.size(target) }
    ensure
      output&.close
    end

    def capture(session, op)
      views = op.fetch('views')
      width = op.fetch('width', 1280)
      height = op.fetch('height', 720)
      unless views.size.between?(1, 8) && [width, height].all? { |n| n.between?(16, 4096) } &&
             views.size * width * height <= 16_777_216
        raise ArgumentError, 'Capture limit is eight views and 16 megapixels combined'
      end

      output = Output.new
      remaining = 1_572_864
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
      images = views.map do |view|
        target = local_path(view.fetch('file'), %w[png jpg jpeg])
        mime_type = target.downcase.end_with?('.png') ? 'image/png' : 'image/jpeg'
        staged = output.stage(target) do |file|
          with_camera(session.model, view) do
            session.model.active_view.write_image(filename: file, width: width, height: height,
                                                  antialias: op.fetch('antialias', true),
                                                  transparent: op.fetch('transparent', false))
          end
        end
        size = File.size(staged)
        image = { 'file' => target, 'bytes' => size, 'mimeType' => mime_type }
        if op['inline']
          remaining -= size
          raise ArgumentError, 'Inline images exceed 1.5 MiB. Reduce resolution or omit inline.' if remaining.negative?

          image['data'] = [File.binread(staged)].pack('m0')
        end
        image
      end
      session.record_time('image_ms', Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond) - started)
      yield if block_given?
      output.publish
      { 'images' => images }
    ensure
      output&.close
    end

    # Sketchup.open_file(with_status: true) is unavailable for models already
    # opened by the designer. Check the version marker without reopening them.
    def version_warning(model)
      return if model.path.empty?

      header = File.binread(local_path(model.path, ['skp']), 128).delete("\x00")
      version = header[/\{(\d+\.\d+(?:\.\d+)*)\}/, 1]
      return 'Unknown source version. The copy may omit unsupported data.' unless version
      return if (version.split('.').map(&:to_i) <=> Sketchup.version.split('.').map(&:to_i)) <= 0

      "Newer source #{version}. Unsupported data may be absent from this copy."
    rescue ArgumentError, IOError, SystemCallError
      'Source version could not be read. The copy may omit unsupported data.'
    end

    def save_copy(model, op)
      target = local_path(op.fetch('file'), ['skp'])
      if !model.path.empty? && File.expand_path(model.path).casecmp?(target)
        raise ArgumentError, 'Choose a new path for the copy'
      end
      warning = version_warning(model)
      raise ArgumentError, "#{warning} Set acknowledge_newer to proceed." if warning && !op['acknowledge_newer']

      warnings = [warning].compact
      procedures = []
      if op['op'] == 'portable_copy'
        procedures = model.definitions.select { |d| d.respond_to?(:procedural?) && d.procedural? }
      end
      unless procedures.empty?
        message = "#{procedures.size} native procedures will lose their controls in the portable copy."
        raise ArgumentError, "#{message} Set acknowledge_loss to proceed." unless op['acknowledge_loss']

        warnings << message
      end
      output = Output.new
      output.stage(target) do |file|
        if procedures.empty?
          model.save_copy(file)
        else
          save_detached(model, file, procedures) { yield if block_given? }
        end
      end
      yield if procedures.empty? && block_given?
      output.publish
      { 'file' => target, 'bytes' => File.size(target), 'warnings' => warnings,
        'detached' => procedures.size, 'source_unchanged' => true }
    ensure
      output&.close
    end

    def save_detached(model, file, definitions)
      raise 'Exit component editing before portable handoff' if model.active_path
      definitions.each do |definition|
        raise 'Host cannot detach procedures' unless definition.respond_to?(:make_non_procedural)
        raise 'Procedure has no output. Regenerate it first.' if definition.entities.size.zero?
      end
      raise 'Could not start temporary handoff operation' unless model.start_operation('Portable SketchUp copy', true)

      begin
        definitions.each { |definition| definition.make_non_procedural(:keep_output) }
        raise 'A procedure remained in the copy' if definitions.any?(&:procedural?)

        written = model.save_copy(file)
        # Aborting the temporary operation can advance the host revision.
        yield if written && block_given?
        written
      ensure
        restored = model.abort_operation && definitions.all?(&:procedural?)
        raise 'Cannot verify restoration of native controls' unless restored
      end
    end
  end
end
