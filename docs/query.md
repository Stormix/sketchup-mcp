# Inspect a live model

Pass these arguments to `sketchup_query`. If multiple SketchUp sessions are open, also pass the session identifier returned by `sketchup_session` in the tool's `session` field.

```json
{
  "ops": [
    {
      "op": "query",
      "kind": "wall",
      "in_view": true,
      "fields": ["path", "name", "room", "parameters", "opening_count", "net_front_area_m2", "volume_m3"],
      "limit": 20
    }
  ]
}
```

Each result contains `items`, `revision` and `next_cursor`. A page can end early to let SketchUp handle UI events. Even an empty page can have a continuation. Repeat the same query with its `cursor` set to the returned `next_cursor` and `revision` set to the returned revision. Stop on a null cursor. Restart from the beginning after a revision change. Keep the camera and selection fixed when paging a view or selection filter.

Use the complete dot-separated persistent path for a particular placement. Two instances of a shared definition can contain the same leaf ID. To inspect one placed face and its neighbors, pass its path from `face_paths`.

```json
{
  "ops": [
    {
      "op": "query",
      "path": "433.501.828",
      "fields": ["path", "parent", "area_m2", "loops_mm", "edge_paths", "material", "back_material"]
    }
  ]
}
```

## Filters and measurements

- The default walk visits groups, components and loose root geometry. Use `geometry: true` to include children such as faces and edges. A `type` of `face` or `edge` also enables this. Root depth is zero.
- `selection` can be `human` or `agent`. Use the separate `select` operation to update the agent's selection. Reads leave the designer's selection untouched.
- `visible` checks SketchUp's display options, including hidden elements and tag visibility. `in_view` also checks the camera and viewport against projected bounding boxes. Objects hidden behind other geometry can still match. `region_mm` tests world bounds against two opposite corners in `[xmin,ymin,zmin,xmax,ymax,zmax]` order.
- `bounds_mm` encloses transformed local bounds in world coordinates. `dimensions_mm` reports its X, Y and Z spans. For a rotated part, use `local_bounds_mm` with the column-major `transform` to locate the oriented box. Transform translation uses millimetres. `scale` gives the lengths of its three basis vectors.
- `area_m2`, `length_m`, `direct_faces` and `direct_edges` cover geometry owned directly by the placement. Inspect child placements separately for assemblies. `material_areas_m2` uses each face's front material, falling back to the effective instance material. `volume_m3` is zero when `solid` is false.
- For a generated wall, `net_front_area_m2` measures faces on its local minimum-Y plane. `opening_count` counts holes in that plane and gaps along its bottom edge, including openings split across multiple faces. Compare both area and volume with the intended values to distinguish a through-opening from a recess.
- `boundary_edges`, `loose_edges` and `nonmanifold_edges` count edges with one, zero and more than two incident faces respectively. `duplicate_faces` compares full loop vertex sets in a single definition, independent of winding. Use `sketchup_analyze` with the `check` operation to investigate overlaps between separate placements.
