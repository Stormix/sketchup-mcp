# frozen_string_literal: true

require_relative '../extension/sketchup_mcp/views'

module Sketchup
  def self.version = '26.0.1'

  class Camera
    attr_accessor :eye, :target, :up, :perspective, :fov, :height, :aspect_ratio, :image_width

    def initialize(eye, target, up, perspective = true)
      @eye, @target, @up, @perspective = eye, target, up, perspective
      @fov, @aspect_ratio, @image_width = 42.0, 0.0, 36.0
    end

    def perspective? = @perspective
    def is_2d? = false
  end
end

module ViewsChecks
  Views = SketchupMCP::Views

  class Procedure
    attr_accessor :procedural

    def initialize = @procedural = true
    def procedural? = @procedural
    def entities = [:output]

    def make_non_procedural(retain)
      raise unless retain == :keep_output

      @procedural = false
    end
  end

  class Model
    attr_accessor :camera, :path, :fail_save, :image_bytes
    attr_reader :definitions, :operations

    def initialize
      @camera = Sketchup::Camera.new([0, 2, 0], [0, 0, 0], [0, 0, 1])
      @definitions = [Procedure.new]
      @operations = []
      @path = ''
      @image_bytes = 12
    end

    def active_path = nil
    def active_view = self

    def start_operation(_name, disable_ui)
      raise unless disable_ui

      @operations << :start
      true
    end

    def abort_operation
      @operations << :abort
      @definitions.first.procedural = true
    end

    def save_copy(file)
      File.binwrite(file, @definitions.first.procedural? ? 'native' : 'ordinary')
      !fail_save
    end

    def write_image(options)
      File.binwrite(options.fetch(:filename), 'x' * image_bytes)
      true
    end

    def export(file, options)
      raise unless options[:triangulated_faces]

      File.binwrite(file, 'model')
      File.binwrite(File.join(File.dirname(file), 'model.mtl'), 'library')
      true
    end
  end

  Session = Struct.new(:model, :timings) do
    def record_time(name, ms)
      timings[name] = ms
    end
  end

  module_function

  def rejects(message)
    yield
    raise "Expected failure containing #{message}"
  rescue ArgumentError, IOError, SystemCallError => e
    raise unless e.message.include?(message)
  end

  def run(dir)
    session = Session.new(Model.new, {})
    model = session.model
    %w[relative.skp //host/x.skp C:/dir/test:ads.skp C:/NUL.skp].each do |bad|
      rejects('Windows') { Views.local_path(bad, ['skp']) }
    end

    copy = File.join(dir, 'house.skp')
    op = { 'op' => 'portable_copy', 'file' => copy }
    rejects('acknowledge_loss') { Views.apply(session, op) }
    raise unless model.operations.empty? && !File.exist?(copy)

    op['acknowledge_loss'] = true
    model.fail_save = true
    rejects('could not write') { Views.apply(session, op) }
    raise unless model.operations == %i[start abort] && !File.exist?(copy)
    raise unless model.definitions.first.procedural?

    model.fail_save = false
    rejects('cancelled') { Views.apply(session, op) { raise IOError, 'cancelled' } }
    raise unless model.definitions.first.procedural? && !File.exist?(copy)
    result = Views.apply(session, op)
    raise unless File.binread(copy) == 'ordinary' && result['detached'] == 1
    raise unless model.definitions.first.procedural? && model.operations == %i[start abort] * 3
    rejects('File exists') { Views.apply(session, op) }

    model.path = File.join(dir, 'newer.skp')
    File.binwrite(model.path, "SketchUp Model{27.0.3}".encode('UTF-16LE'))
    native = File.join(dir, 'native.skp')
    op = { 'op' => 'save_copy', 'file' => native }
    rejects('acknowledge_newer') { Views.apply(session, op) }
    result = Views.apply(session, op.merge('acknowledge_newer' => true))
    raise unless result['warnings'].first.include?('27.0.3') && File.binread(native) == 'native'
    rejects('new path') { Views.apply(session, op.merge('file' => model.path)) }

    file = File.join(dir, 'model.obj')
    sidecar = File.join(dir, 'model.mtl')
    op = { 'op' => 'export', 'file' => file, 'triangulated_faces' => true }
    File.binwrite(sidecar, 'designer')
    begin
      Views.apply(session, op)
      raise 'Should reject an existing material library'
    rescue Errno::EEXIST, Errno::EACCES
      raise unless File.binread(sidecar) == 'designer' && !File.exist?(file)
    end
    File.delete(sidecar)
    raise unless Views.apply(session, op)['files'].sort == [file, sidecar].sort

    first = File.join(dir, 'view.png')
    second = File.join(dir, 'another.jpg')
    op = { 'op' => 'capture', 'inline' => true,
           'views' => [{ 'file' => first, 'eye' => [254, 0, 0], 'target' => [0, 0, 0] },
                       { 'file' => second, 'ortho_height' => 508 }] }
    model.image_bytes = 800_000
    rejects('1.5 MiB') { Views.apply(session, op) }
    raise if File.exist?(first) || File.exist?(second)
    raise unless model.camera.eye == [0, 2, 0] && model.camera.perspective? && model.camera.fov == 42

    model.image_bytes = 12
    rejects('cancelled') { Views.apply(session, op) { raise IOError, 'cancelled' } }
    raise if File.exist?(first) || File.exist?(second)
    images = Views.apply(session, op)['images']
    raise unless images.map { |image| image['mimeType'] } == %w[image/png image/jpeg]
    raise unless images.first['data'].unpack1('m0') == File.binread(first)
    raise unless session.timings['image_ms'] >= 0
    raise unless Dir.children(dir).none? { |name| name.start_with?('sketchup-mcp-') }
  end
end

Dir.mktmpdir { |dir| ViewsChecks.run(dir) }
puts "PASS Ruby #{RUBY_VERSION} simulated capture, export sidecars, version checks and portable rollback"
