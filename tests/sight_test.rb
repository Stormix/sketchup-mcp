# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../extension/sketchup_mcp/views'

module Geom
  class Point3d
    attr_reader :to_a

    def initialize(coordinates) = @to_a = coordinates.freeze
    def vector_to(other) = other.to_a.zip(to_a).map { |a, b| a - b }
    def distance(other) = Math.sqrt(vector_to(other).sum { |v| v * v })
  end
end

class SightTest < Minitest::Test
  Views = SketchupMCP::Views
  Entity = Struct.new(:persistent_id)
  Camera = Struct.new(:eye, :target)
  Session = Struct.new(:model)
  Model = Struct.new(:camera, :hit, :ray) do
    def active_view = self

    def raytest(ray, visible_only)
      raise unless visible_only

      self.ray = ray
      hit
    end
  end

  def setup
    @model = Model.new(Camera.new(Geom::Point3d.new([1, 0, 0]), Geom::Point3d.new([1, 10, 0])).freeze)
    @session = Session.new(@model)
  end

  def check(args = {})
    Views.apply(@session, { 'op' => 'camera_visibility' }.merge(args))
  end

  def test_read_only_current_view_and_no_hit
    assert Views.handles?('camera_visibility')
    refute Views.write?('camera_visibility')
    result = check
    refute result['blocked']
    refute result.key?('hit_distance_mm')
    assert_in_delta 254, result['target_distance_mm']
    assert_equal [@model.camera.eye, [0, 10, 0]], @model.ray
  end

  def test_proposed_view_hits_nested_geometry_without_changing_camera
    @model.hit = [Geom::Point3d.new([2, 0, 1]), [Entity.new(72), Entity.new(12), Entity.new(9)]]
    result = check('eye' => [0, 0, 25.4], 'target' => [254, 0, 25.4])
    assert result['blocked']
    assert_equal '72.12.9', result['hit_path']
    assert_equal [50.8, 0, 25.4], result['hit_point']
    assert_in_delta 50.8, result['hit_distance_mm']
    assert_equal [10, 0, 0], @model.ray.last
    assert_equal [1, 0, 0], @model.camera.eye.to_a
    assert_equal [1, 10, 0], @model.camera.target.to_a
  end

  def test_tolerance_and_hits_beyond_target
    @model.hit = [Geom::Point3d.new([1, 9.98, 0]), [Entity.new(1), Object.new]]
    result = check
    refute result['blocked']
    refute result.key?('hit_path')
    assert check('tolerance_mm' => 0.1)['blocked']
    refute check('target' => [25.4, 127, 0])['blocked']
    @model.hit = [@model.camera.target, []]
    refute check('tolerance_mm' => 0)['blocked']
  end

  def test_invalid_rays_never_reach_the_model
    assert_raises(ArgumentError) { check('target' => [25.4, 0, 0]) }
    assert_raises(ArgumentError) { check('tolerance_mm' => -1) }
    assert_raises(ArgumentError) { check('tolerance_mm' => 254) }
    assert_nil @model.ray
  end
end
