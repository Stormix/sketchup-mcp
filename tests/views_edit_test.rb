# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../extension/sketchup_mcp/views'

module Sketchup
  Color = Struct.new(:r, :g, :b)

  class Material
    attr_accessor :name, :color, :alpha, :texture, :metalness_enabled, :metallic_factor,
                  :roughness_enabled, :roughness_factor

    def initialize(name)
      @name = name
      @color = Color.new(0, 0, 0)
    end

    def metalness_enabled? = @metalness_enabled
    def roughness_enabled? = @roughness_enabled
    def normal_enabled? = false
    def ao_enabled? = false
  end
end

class ViewsEditTest < Minitest::Test
  Tag = Struct.new(:name, :color, :visible, :folder) do
    def visible? = visible
  end
  Face = Struct.new(:material, :back_material, :layer)

  class Collection
    include Enumerable
    attr_reader :folders

    def initialize(type)
      @type = type
      @items = {}
      @folders = []
    end

    def [](name) = @items[name]
    def add(name) = @items[name] ||= @type.new(name)
    def each(&block) = @items.each_value(&block)
    def size = @items.size

    def add_folder(name)
      @folders << Tag.new(name)
      @folders.last
    end
  end

  Model = Struct.new(:materials, :layers)
  Session = Struct.new(:model, :face) do
    def target(op)
      raise unless op.fetch('path') == '4.11'

      face
    end

    def pid(_entity) = '4.11'
  end

  def setup
    model = Model.new(Collection.new(Sketchup::Material), Collection.new(Tag))
    @session = Session.new(model, Face.new)
  end

  def apply(op)
    SketchupMCP::Views.apply(@session, op)
  end

  def test_material_update_and_tag_visibility
    apply('op' => 'material', 'name' => 'Steel', 'metallic' => 1.0, 'roughness' => 0.1)
    apply('op' => 'material', 'name' => 'Steel', 'roughness' => 0.0, 'color' => [4, 17, 200])
    metals = apply('op' => 'catalog', 'kind' => 'materials')
    assert_equal 1, metals['total']
    assert_equal [1.0, 0.0, [4, 17, 200]], metals['items'].first.values_at('metallic', 'roughness', 'color')
    tag = apply('op' => 'tag', 'name' => 'Railings', 'color' => [255, 0, 0], 'visible' => false,
                'folder' => 'Landing')
    assert_equal ['Landing', false], tag.values_at('folder', 'visible')
    result = apply('op' => 'paint', 'path' => '4.11', 'material' => 'Steel', 'back_material' => 'White',
                   'tag' => 'Railings')
    assert_equal ['4.11', 'Railings', 'Steel'], result.values_at('path', 'tag', 'material')
    assert_equal 'White', @session.face.back_material.name
    assert_equal ['White'], apply('op' => 'catalog', 'kind' => 'materials', 'offset' => 1)['items'].map { |m| m['name'] }
  end

  def test_bad_material_map_and_dimension
    assert_raises(ArgumentError) { apply('op' => 'material', 'name' => 'Oak', 'normal_scale' => 1.0) }
    assert_raises(ArgumentError) do
      apply('op' => 'dimension', 'start' => [0, 0, 0], 'end' => [0, 0, 0], 'offset' => [25.4, 0, 0])
    end
    assert_equal [1.0, 0.0, -2.0], SketchupMCP::Views.mm([25.4, 0, -50.8])
  end
end
