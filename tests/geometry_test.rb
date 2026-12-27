# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../extension/sketchup_mcp/geometry'

# Small API doubles for checking the wire contract independently of a desktop.
module Geom
  class Transformation
    attr_reader :to_a

    def initialize(values)
      @to_a = values.dup
    end

    def inverse = self
  end

  class Point3d < Transformation; end
end

module Sketchup
  module Attributes
    def set_attribute(dictionary, key, value)
      @attrs ||= {}
      @attrs[[dictionary, key]] = value
    end

    def get_attribute(dictionary, key) = @attrs&.fetch([dictionary, key], nil)
  end

  class ComponentDefinition
    include Attributes
    attr_reader :instances, :entities

    def initialize
      @instances = []
      @entities = []
    end

    def invalidate_bounds = true
    def attach_procedure(_kind, parameters) = @parameters = parameters
    def procedural? = !@parameters.nil?
    def run_procedures(mode) = (raise unless mode == :force)
    def control_entities = []
    def get_procedure_parameters = @parameters
    def set_procedure_parameters(parameters) = @parameters.merge!(parameters)
  end

  class ComponentInstance
    include Attributes
    attr_reader :definition
    attr_accessor :name, :material, :layer, :transformation, :volume, :closed

    def initialize(definition = ComponentDefinition.new)
      @definition = definition
      definition.instances << self
      @transformation = Geom::Transformation.new([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])
      @closed = true
      @volume = 12.0
    end

    def manifold? = @closed
    def subtract(target) = self.class.new.tap { |item| item.volume = target.volume - volume }
  end

  class Group < ComponentInstance; end
  class Face; end

  class Edge
    attr_accessor :material
    attr_reader :vertices

    def initialize(x)
      @vertices = [Struct.new(:position).new([x, 0, 0]), Struct.new(:position).new([x, 0, 1])]
    end

    def typename = 'Edge'
    def layer = Struct.new(:name).new('Untagged')
    def hidden? = false
    def attribute_dictionaries = nil
    def soft? = false
    def smooth? = false
  end
end

class GeometryTest < Minitest::Test
  G = SketchupMCP::Geometry

  def setup
    @item = Sketchup::ComponentInstance.new
    @definition = @item.definition
    @definition.entities.concat([Sketchup::Edge.new(0), Sketchup::Edge.new(1)])
    @params = { 'id' => 'east', 'room' => 'Studio', 'kind' => 'wall', 'origin' => [500, 300, 10], 'angle' => 90 }
    G.mark_managed(@item, 'op' => 'mesh', 'parameters' => @params, 'definition_key' => 'module')
  end

  def test_catalogue_and_matrix_units
    schema = JSON.parse(File.read(File.join(__dir__, '../schema/native.json')))
    schema.each { |entry| assert G.handles?(entry.fetch('op')) }
    matrix = @item.transformation.to_a.dup
    matrix[12, 3] = [-254.0, 25.4, 50.8]
    assert_equal [-10.0, 1.0, 2.0], G.matrix(matrix).to_a[12, 3]
    assert_equal 25.4, matrix[13]
    matrix[3] = 2
    assert_raises(RuntimeError) { G.matrix(matrix) }
  end

  def test_manual_changes_reject_regeneration_but_entity_order_is_irrelevant
    @definition.entities.reverse!
    incoming = { 'kind' => 'wall', 'room' => '', 'id' => '' }
    G.verify_managed!(@item, 'parameters' => incoming)
    assert_equal @params, incoming
    @definition.entities.first.material = Struct.new(:name).new('New paint')
    assert_raises(RuntimeError) { G.verify_managed!(@item, 'parameters' => incoming) }
    @definition.entities.first.material = nil
    @definition.entities.first.vertices.first.position[1] = 0.1
    assert_raises(RuntimeError) { G.verify_managed!(@item, 'parameters' => incoming) }
  end

  def test_placement_identity_and_link_conflicts
    @item.transformation = Geom::Transformation.new(@item.transformation.to_a)
    @item.transformation.to_a[13] += 25.0
    assert_raises(RuntimeError) { G.verify_managed!(@item, 'parameters' => @params, 'matrix' => []) }
    assert_raises(RuntimeError) { G.verify_managed!(@item, 'parameters' => { 'kind' => 'roof' }) }
    params = { 'kind' => 'door', 'wall_id' => 'east', 'opening_id' => 'lobby' }
    G.mark_managed(@item, 'parameters' => params)
    %w[opening_id wall_id].each do |key|
      assert_raises(RuntimeError) { G.verify_managed!(@item, 'parameters' => params.merge(key => 'west')) }
    end
  end

  def test_reuse_and_all_copies_preserve_per_instance_identity
    model = Struct.new(:definitions).new([@definition])
    assert_same @definition, G.reusable(model, 'op' => 'mesh', 'definition_key' => 'module')
    assert_nil G.reusable(model, 'op' => 'mesh', 'definition_key' => 'module', 'faces' => [[0, 1, 2]])
    copy = Sketchup::ComponentInstance.new(@definition)
    copy.set_attribute(G::DICT, 'parameters', JSON.generate(@params.merge('id' => 'west', 'room' => 'Library')))
    G.mark_managed(@item, 'parameters' => @params.merge('height' => 3300))
    assert_equal ['west', 'Library', 3300], G.parameters_for(copy).values_at('id', 'room', 'height')
  end

  def test_shared_fitting_requires_an_isolated_edit
    panel = { 'kind' => 'window', 'wall_id' => 'north', 'opening_id' => 'W1' }
    G.mark_managed(@item, 'parameters' => panel)
    G.verify_managed!(@item, 'parameters' => panel.dup)
    Sketchup::ComponentInstance.new(@definition)
    error = assert_raises(RuntimeError) { G.verify_managed!(@item, 'parameters' => panel.dup) }
    assert_match(/scope one/, error.message)
  end

  def test_solid_check_and_cutter_order
    cutter = Sketchup::Group.new
    cutter.volume = 4.0
    @item.name = 'Frame'
    difference = G.boolean(nil, @item, cutter, 'subtract', false)
    assert_equal 8, difference.volume
    assert_equal 'Frame', difference.name
    cutter.closed = false
    assert_raises(RuntimeError) { G.boolean(nil, @item, cutter, 'subtract', false) }
    cutter.definition.define_singleton_method(:manifold?) { true }
    assert_same cutter, G.require_solid!(cutter)
  end

  def test_control_edit_targets_only_the_selected_input
    other = Sketchup::ComponentInstance.new
    controls = [@item, other]
    controls.define_singleton_method(:transform_entities) { |matrix, items| items == [other] && matrix.to_a[13] == 10.0 }
    matrix = @item.transformation.to_a.dup
    matrix[13] = 254.0
    op = { 'matrix' => matrix, 'control' => 'instance', 'index' => 1 }
    G.transform_control(controls, op)
    other.define_singleton_method(:locked?) { true }
    assert_raises(RuntimeError) { G.transform_control(controls, op) }
    assert_raises(RuntimeError) { G.transform_control(controls, op.merge('control' => 'rail')) }
    assert_raises(IndexError) { G.transform_control(controls, op.merge('index' => 2)) }
  end

  def test_2027_controls_are_optional_and_convert_units
    refute G.available?('copy_along')
    assert_raises(RuntimeError) { G.attach(@definition, 'copy_along', {}) }
    Sketchup.const_set(:PROCEDURE_ID_COPY_ALONG, 'native')
    assert G.capabilities(nil)['native']['copy_along']
    params = G.copy_parameters('distance' => 254, 'orientation' => 'stairlike', 'exact_spacing' => true)
    assert_equal ['distance', 10.0, 'stairlike', true], params.values_at('distribution', 'distance', 'orientation', 'exact_spacing')
    G.attach(@definition, 'copy_along', params)
    assert_equal 254, G.procedure_parameters(@definition)['distance']
    assert_raises(RuntimeError) { G.copy_parameters('distance' => 300, 'count' => 5) }
    assert_raises(RuntimeError) { G.copy_parameters('distribution' => 'gap', 'count' => 5) }
    @definition.entities.clear
    assert_raises(RuntimeError) { G.run!(@definition) }
  ensure
    Sketchup.send(:remove_const, :PROCEDURE_ID_COPY_ALONG) if Sketchup.const_defined?(:PROCEDURE_ID_COPY_ALONG)
  end
end
