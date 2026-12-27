# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../extension/sketchup_mcp/query'

# Synthetic SketchUp objects. Coordinates, areas and volumes use native inches.
module Sketchup
  Label = Struct.new(:name)
  Point = Struct.new(:x, :y, :z) do
    def transform(matrix)
      Point.new(*3.times.map { |i| self[i] * matrix[i * 5] + matrix[12 + i] })
    end
  end
  Vertex = Struct.new(:position)
  Bounds = Struct.new(:min, :max) do
    def valid? = true
    def corner(index) = Point.new(*3.times.map { |i| self[index[i]][i] })
  end
  Definition = Struct.new(:entities, :bounds, :name, :instances, :persistent_id, :parameters) do
    def get_attribute(*) = parameters
  end
  InstancePath = Struct.new(:chain) do
    def transformation
      factors = [1.0, 1.0, 1.0]
      translation = 0.0
      chain.each do |node|
        next unless node.respond_to?(:scale)

        translation += node.translation * factors.first
        3.times { |i| factors[i] *= node.scale[i] }
      end
      [factors[0], 0, 0, 0, 0, factors[1], 0, 0, 0, 0, factors[2], 0, translation, 0, 0, 1]
    end
  end

  class Drawingelement
    attr_accessor :name, :material, :layer, :hidden, :persistent_id

    def initialize(id)
      @persistent_id, @name, @layer = id, '', Label.new('Walls')
    end

    def get_attribute(*) = nil
    def typename = self.class.name.split('::').last
  end

  class Group < Drawingelement
    attr_accessor :definition, :scale, :translation, :volume, :locked

    def initialize(id, definition)
      super(id)
      @definition, @scale, @translation, @volume = definition, [1.0, 1.0, 1.0], 0, 0
      definition.instances << self
    end

    def manifold? = volume.positive?
    def locked? = @locked
  end

  class ComponentInstance < Group; end

  class Edge < Drawingelement
    attr_accessor :vertices, :faces

    def bounds = Bounds.new(*vertices.map(&:position))

    def length(matrix)
      a, b = vertices.map { |v| v.position.transform(matrix) }
      Math.hypot(a.x - b.x, a.z - b.z)
    end
  end

  class Face < Drawingelement
    attr_accessor :vertices, :edges, :back_material

    def bounds = Bounds.new(vertices.first.position, vertices[2].position)
    def normal = Point.new(0, -1, 0)
    def loops = [self]

    def area(matrix)
      a, b = [bounds.min, bounds.max].map { |p| p.transform(matrix) }
      ((b.x - a.x) * (b.z - a.z)).abs
    end
  end
end

class QueryTest < Minitest::Test
  include Sketchup
  Query = SketchupMCP::Query
  Model = Struct.new(:entities, :selection, :active_path) do
    def drawing_element_visible?(chain) = chain.none?(&:hidden)
    def active_view = self
    def camera = self
    def perspective? = false
    def screen_coords(point) = point
    def vpwidth = 200
    def vpheight = 200
  end
  Session = Struct.new(:model, :cache, :revision, :hits, :agent_selection) do
    def cache_hit = self.hits += 1

    def path(reference)
      entities = model.entities
      reference.split('.').map do |pid|
        item = entities.detect { |e| e.persistent_id.to_s == pid } || raise('stale target')
        entities = item.definition.entities if item.respond_to?(:definition)
        item
      end
    end
  end

  def tiled_front(xs, zs, voids)
    points = {}
    edges = {}
    faces = []
    xs.each_cons(2).with_index do |(x0, x1), i|
      zs.each_cons(2).with_index do |(z0, z1), j|
        next if voids.include?([i, j])

        f = Face.new(100 + faces.size)
        f.vertices = [[x0, z0], [x1, z0], [x1, z1], [x0, z1]].map do |x, z|
          points[[x, z]] ||= Vertex.new(Point.new(x / 25.4, 0, z / 25.4))
        end
        f.edges = f.vertices.zip(f.vertices.rotate).map do |a, b|
          key = [a.object_id, b.object_id].sort
          edge = edges[key] ||= Edge.new(1000 + edges.size)
          edge.vertices = [a, b]
          edge.faces ||= []
          edge.faces << f
          edge
        end
        faces << f
      end
    end
    faces + edges.values
  end

  def setup
    box = Bounds.new(Point.new(0, 0, 0), Point.new(3600 / 25.4, 150 / 25.4, 2700 / 25.4))
    front = tiled_front([0, 1300, 2300, 3600], [0, 2100, 2700], [[1, 0]])
    data = JSON.generate(kind: 'wall', room: 'Study', id: 'W1', openings: [])
    @wall = ComponentInstance.new(7, Definition.new(front, box, 'East wall', [], 901, data))
    @wall.volume = 1.143 / (0.0254**3)
    assembly = Definition.new([@wall], box, 'Assembly', [], 902)
    @first = Group.new(20, assembly)
    @first.material = Label.new('Oak')
    @second = Group.new(21, assembly)
    @second.translation = 1000
    @second.scale = [-2.0, 3.0, 0.5]
    @second.locked = true
    model = Model.new([@first, @second], [@wall], [@first])
    @session = Session.new(model, {}, 5, 0, ['21.7'])
  end

  def query(**options) = Query.apply(@session, options.transform_keys(&:to_s))

  def test_projection_pagination_and_revision
    first = query(limit: 1, fields: %w[path], kind: 'WALL')
    assert_equal [{ 'path' => '20.7' }], first['items']
    assert_equal 2, first['next_cursor']
    second = query(limit: 1, fields: %w[path], kind: 'wall', revision: 5, cursor: first['next_cursor'])
    assert_equal [{ 'path' => '21.7' }], second['items']
    assert_nil second['next_cursor']
    assert_operator @session.hits, :>, 0
    @session.cache.clear
    @session.revision = 6
    @session.model.entities.delete(@first)
    assert_raises(RuntimeError) { query(revision: 5, cursor: first['next_cursor']) }
    assert_equal ['21', '21.7'], query(fields: ['path'])['items'].map { |row| row['path'] }
  end

  def test_volume_bounds_and_shared_transforms
    fields = %w[volume_m3 net_front_area_m2 dimensions_mm local_bounds_mm transform locked direct_faces opening_count]
    a, b = query(type: 'component', fields: fields)['items']
    assert_in_delta 1.143, a['volume_m3']
    assert_in_delta 7.62, a['net_front_area_m2']
    assert_equal 1, a['opening_count']
    assert_equal 5, a['direct_faces']
    assert_in_delta 3.429, b['volume_m3']
    assert_in_delta 7.62, b['net_front_area_m2']
    assert_equal [7200, 450, 1350], b['dimensions_mm'].map(&:round)
    assert_equal [0, 0, 0, 3600, 150, 2700], b['local_bounds_mm'].map(&:round)
    assert_in_delta 25_400, b['transform'][12]
    assert b['locked']
    refute a['locked']
    assert_equal 0, Query.measure(@session, '20', ['direct_faces'])['direct_faces']
  end

  def test_human_and_agent_selections_are_distinct
    human = query(selection: 'human', material: 'oak', tag: 'walls', name: 'East', room: 'study', fields: %w[path])
    assert_equal [{ 'path' => '20.7' }], human['items']
    assert_equal [{ 'path' => '21.7' }], query(selection: 'agent', fields: ['path'])['items']
    assert_empty query(selection: 'agent', paths: ['20.7'])['items']
    assert_equal [@wall], @session.model.selection
  end

  def test_visibility_and_world_region
    assert_equal ['20.7'], query(type: 'component', in_view: true, fields: %w[path])['items'].map { |x| x['path'] }
    @first.hidden = true
    assert_empty query(in_view: true)['items']
    assert_equal 2, query(visible: false, region_mm: [50, 0, 0, 100, 25, 50])['items'].size
    assert_raises(ArgumentError) { query(region_mm: [1, 0, 0, 0, 1, 1]) }
  end

  def test_tiled_staggered_windows_and_duplicate_faces
    geometry = tiled_front([0, 100, 200, 300, 400, 500, 600, 700], [0, 100, 200, 300, 400],
                           [[1, 1], [3, 2], [5, 0], [5, 1]])
    @wall.definition.entities = geometry
    fields = %w[opening_count duplicate_faces boundary_edges nonmanifold_edges]
    row = Query.measure(@session, '20.7', fields)
    assert_equal 3, row['opening_count']
    assert_equal 0, row['nonmanifold_edges']
    assert_operator row['boundary_edges'], :>, 0
    assert_equal 0, row['duplicate_faces']
    geometry << geometry.first.dup
    @session.cache.clear
    assert_equal 1, Query.measure(@session, '20.7', ['duplicate_faces'])['duplicate_faces']
  end

  def test_schema_projection_and_face_topology
    schema = JSON.parse(File.read(File.join(__dir__, '../schema/query.json'))).first
    fields = schema.dig('properties', 'fields', 'items', 'enum')
    row = query(path: '20.7', fields: fields)['items'].first
    assert_equal fields.sort, row.keys.sort
    assert_in_delta 7.62, row['material_areas_m2']['Oak']
    assert_equal '20.7.100', row['face_paths'].first
    face = query(type: 'face', fields: fields)['items'].first
    assert_equal '20.7.100', face['path']
    assert_equal 4, face['edge_paths'].size
    assert_equal 0, face['length_m']
    edge = query(path: face['edge_paths'].first, fields: fields)['items'].first
    assert_in_delta 1.3, edge['length_m']
    assert_equal ['20.7.100'], edge['face_paths']
    assert_raises(ArgumentError) { query(fields: ['unknown']) }
  end
end
