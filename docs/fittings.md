# Optional door, window and floor details

Add fitted panels to a wall or the front wall of a room. All lengths are in millimetres. Preview these operations with `sketchup_edit` before applying them.

## Door swing and window panes

```json
{
  "op": "wall", "id": "entry", "length": 4800, "height": 2700, "thickness": 150,
  "openings": [
    {"id": "D1", "kind": "door", "x": 400, "width": 900, "height": 2100,
     "hand": "left", "swing": 75},
    {"id": "W1", "kind": "window", "x": 2000, "width": 1600, "height": 1250,
     "sill": 850, "frame_width": 50, "mullions": 2, "glass_material": "Glass",
     "definition_key": "three-pane-1600"}
  ]
}
```

- Look along the wall from start to end. Local X runs along the wall and local Y points left of that line in plan. `hand: "left"` puts the hinge at the smaller X, nearest the start. `"right"` puts it at the larger X. The default is left.
- A closed door has `swing: 0` and sits in the middle of the opening. Positive angles open toward local +Y and negative angles toward −Y, up to 90° in either direction. A swung leaf pivots at the corresponding wall face and allows clearance for its thickness at the opposite jamb. This gives one fixed position. It does not check the sweep for obstacles.
- The window has four frame members. `frame_width` defaults to 5% of the smaller opening dimension. Use 0 to 16 vertical `mullions` to divide the remaining space into equal panes. The opening's `material` covers the frame. `glass_material` overrides it on each pane. Set the named material's transparency separately.
- To edit a panel, pass fresh wall `parameters` as `wall` to the `door` or `window` operation. Include the wall `path`, `panel_path`, `opening_id`, `width` and `height`. Omit `x` to center it. Preserve an off-center position by supplying the existing `x`. Omitted sill, materials, hand, swing, frame width and mullion count carry over. Set `swing` or `mullions` to zero to close the door or remove the dividers.

## Irregular floor slab

```json
{
  "op": "floor", "thickness": 150, "origin": [0, 0, -150],
  "footprint": [[0, 0], [4000, 0], [4000, 2000], [2000, 2000], [2000, 3000], [0, 3000]]
}
```

Provide one continuous outline of 3 to 256 local XY points in either winding. Omit the repeated closing point. The outline may be concave, with no holes, crossings or touching edges. The slab extends upward from its origin. Use `angle` to rotate the outline around that origin. The rectangular form uses `width` and `depth` in place of `footprint`.

To change the thickness of a managed slab, send its `path`, new `thickness` and stored `footprint` together. Omitting `origin` and `angle` on a replacement preserves its placement.

Use the same `definition_key` to reuse identical slab or fitting geometry. The panel geometry includes the opening's position within the wall. A changed jamb position, sill or pane material can therefore produce a different definition. Use `scope: "one"` for edits to a fitted panel so other walls retain their own opening dimensions.
