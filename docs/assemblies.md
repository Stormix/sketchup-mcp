# Repeating a detail

Use `place_assembly` in `sketchup_plan` when you want several copies of a detail built from rectangular solids. Planning returns an edit batch and leaves SketchUp untouched.

This example builds two frames from one definition. The 40 mm uprights keep their width when you change the frame size. The rails stretch between them.

```json
{
  "operation": {
    "op": "place_assembly",
    "id": "frame",
    "name": "Frame",
    "size": [1200, 80, 900],
    "parts": [
      {"name":"Left", "size":[40,80,0], "span":[0,0,1]},
      {"name":"Right", "anchor":[1,0,0], "offset":[-40,0,0], "size":[40,80,0], "span":[0,0,1]},
      {"name":"Bottom", "offset":[40,0,0], "size":[-80,80,40], "span":[1,0,0]},
      {"name":"Top", "anchor":[0,0,1], "offset":[40,0,-40], "size":[-80,80,40], "span":[1,0,0]}
    ],
    "placements": [
      {"origin":[100,200,0]},
      {"origin":[3000,400,0], "angle":90}
    ]
  }
}
```

The overall `size` is width, depth and height in mm. Each part uses XYZ values. On each axis the lower corner is `offset + anchor × overall size` and the length is `size + span × overall size`. The optional `offset`, `anchor` and `span` default to zero. A fraction of 1 uses the full dimension. In this example the rails are 1,120 mm long because they use the frame width minus 80 mm.

Supply 1–128 parts and 1–256 placements. Every part must fit inside the assembly and exceed 0.0254 mm on every axis. Each placement rotates around local Z in degrees counterclockwise, then translates to its world origin in mm. Duplicate placements are rejected.

Preview the complete returned `ops` in `sketchup_edit`, then apply the same batch against the preview revision with a new request ID. Keep the order so every reference resolves. Here the original group uses `$frame` and the second placement uses `$frame-2` within the batch. Query the model for persistent paths after the edit.

Keep the input JSON to plan another size. Applying another batch creates new geometry. Existing copies share a SketchUp definition within their original batch. The planner does not install a live formula in SketchUp.
