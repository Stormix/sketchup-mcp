# From a drawing to editable SketchUp geometry

`sketchup_plan` reads one local input and returns a proposed list of operations. It runs without a SketchUp session. Check `uncertainties`, `scale_mm` and `wall_lengths_mm` before using the proposal.

1. Pick a session with `sketchup_session`. Get the current revision with `status`.
2. Send the proposed `ops` to `sketchup_edit` with that session, revision and `mode` set to `preview`.
3. If the geometry and measurements match the drawing, use the same session, revision and operations with `mode` set to `apply` and a fresh request `id`. If the revision changed, inspect the model and preview again.

## Vector PDF

Export the plan as a vector PDF from the drawing program. This proposes walls and empty openings only.

Use `sketchup_plan` with just `op: "pdf_plan"`, `file` and an optional 1-based `page` to see the source vectors, page size and a sample of paint styles. This inspection produces no edits. With known dimensions you can go straight to a proposal.

```json
{
  "operation": {
    "op": "pdf_plan",
    "file": "C:\\Drawings\\synthetic.pdf",
    "page": 1,
    "reference": {"a": [40,90], "b": [320,90], "distance_mm": 5600},
    "checks": [
      {"a": [100,90], "b": [145,90], "distance_mm": 900},
      {"a": [205,90], "b": [265,90], "distance_mm": 1200}
    ],
    "height": 2700
  }
}
```

Coordinates use the displayed page in PDF points, with the origin at bottom left and Y up. Use `scale_mm` instead of `reference` when you know the mm per point. For instance, 5600 mm across 280 points gives 20 mm per point. `dimensions[].error_mm` is measured minus expected. Check each residual over `tolerance_mm` (default 5 mm) before applying. Neither printed dimensions nor text labels are read automatically.

The PNG shows source vectors in gray, inferred walls in teal and proposed openings in orange. Set `overlay: false` to omit the image. Only the extracted linework appears in the background. The overlay uses the entire displayed page, including paths excluded from inference. The longest side is 1200 pixels. Convert image positions to page coordinates using the page size and invert Y.

- Use `stroke_rgb` or `fill_rgb` as packed RGB integers (black 0, red 16711680, absent −1). Filter by `min_width_pt` or `max_width_pt` to exclude fine symbols. A filter may also exclude a door arc.
- Parallel faces 70–400 mm apart suggest walls. Override `min_thickness`, `max_thickness` and `min_length` (default 250 mm) in mm. The matcher keeps sloping runs and short piers during pairing. It looks for a quarter-circle cubic swing or parallel glazing lines between sections. Unmarked gaps stay separate. Walls that meet at a right angle are joined at the corner. Other angled corners stay open and are reported. Hidden PDF layers are read like visible ones. Parallel symbols can cause false positives.
- `assumptions` distinguishes inferred values. Set `height`, `door_height`, `window_height` and `sill` in mm to replace defaults of 2700, 2100, 1200 and 900. Each proposed opening is an empty cut. Use [fittings and slabs](fittings.md) or [repeatable assemblies](assemblies.md) only when requested.
- Use a local vector PDF up to 32 MiB. Content decoding is bounded to 32 MiB and 100,000 path segments. Complex clips can be approximated. Unsupported filters, inline images and scans may require a vector export or a calibrated trace. No OCR runs.

## Check layout before applying

The proposal includes a `layout` report for supported operations. To check a revised list, pass `{"operation":{"op":"layout_check","ops":[...],"tolerance_mm":25}}` to `sketchup_plan`. This tolerance is the search distance for near misses. Check `findings`, `skipped` and `truncated`. The check compares projected perimeters of top-level walls, slabs and horizontal or vertical profiles at overlapping elevations. It flags gaps and lateral wall offsets. Tilted profiles, nested storeys and edits to existing paths are outside its scope. Passing this check establishes neither drawing fidelity nor clearance.

For a reversible test, use the same `test_run` name on preview and apply. See [named test runs](reference.md#named-test-runs).

## Dimensioned plans

These are complete arguments to `sketchup_plan`. Coordinates and dimensions are millimetres. This example proposes a wall with a centered door and a separate floor.

```json
{
  "operation": {
    "op": "dimensioned_plan",
    "height": 2700,
    "thickness": 150,
    "paths": [
      {
        "id": "entry",
        "kind": "wall",
        "points": [[0, 0], [3600, 0]],
        "openings": [{"id": "D1", "kind": "door", "width": 900, "height": 2100}]
      }
    ],
    "ops": [
      {"op": "floor", "width": 3600, "depth": 3000, "thickness": 150, "origin": [0, 0, -150]}
    ]
  }
}
```

Each path can use XY or XYZ points. `origin` offsets paths in mm. Additional creation `ops` already use world coordinates. Use `closed: true` without repeating the first point. The default `wall` creates one managed wall per segment. A path with multiple segments gets numbered IDs such as `entry-1`. Give a wall with openings its own two-point path. Use `kind: "curve"` for linework. A missing wall height or thickness produces a warning and proposes 2,700 or 150 mm respectively.

An agent can use `interpret_plan` with the same fields and add `uncertainties` such as `["Confirm north window sill"]`. Set `length_mm` on a path to compare a dimension label with the total traced length. A difference above 0.1 mm appears in the review.

## Image traces

Trace image XY coordinates first. The image field identifies the source for review. The planner uses the supplied trace and never opens or uploads the image.

```json
{
  "operation": {
    "op": "trace_image",
    "image": "synthetic-entry.png",
    "reference": {"a": [0, 0], "b": [200, 0], "distance_mm": 2000},
    "paths": [
      {"kind": "wall", "points": [[0, 0], [360, 0]], "height": 2700, "thickness": 150},
      {"kind": "curve", "points": [[0, 0], [0, 300], [360, 300]]}
    ]
  }
}
```

This calibration yields 10 mm per pixel. Supply either `reference` or `scale_mm`. XY image coordinates start at the supplied `origin` and positive Y points down unless `y_down` is false. Elevations, heights, thicknesses and openings remain in mm. Use the separate `import` operation to place a local image as a visual reference.

## DXF and DWG

```json
{
  "operation": {
    "op": "dxf",
    "file": "C:\\Drawings\\synthetic.dxf",
    "layers": ["Walls", "Detail"],
    "wall_layers": ["Walls"],
    "height": 2700,
    "thickness": 150
  }
}
```

Use one local drive path or supply `text` containing an ASCII DXF encoded as UTF-8. The reader uses `$INSUNITS` when available. `scale_mm` explicitly replaces the inferred millimetres per drawing unit. Unknown units produce a warning and a 1 mm proposal. Omit `layers` to see all model-space layers. Layer matching ignores ASCII case. The proposal reports discovered layers, block names and insertion count.

The reader expands nested block inserts and insertion arrays with base points, scale and rotation. It reads lines, lightweight and legacy polylines, circular bulges, arcs and circles. Straight segments on `wall_layers` become walls. Curved segments remain editable curves. Nonuniform scales produce segmented elliptical arcs. The `dimensions` list compares linear and aligned dimension records with the distances computed from their extension points. Review any overridden labels.

The reader skips paper space, reports unsupported entities and flags nonstandard extrusion directions. It accepts up to 8 MiB or 600,000 lines per local file, 1,024 points per path and 512 proposed operations. Filter by layer or split large drawings. For DWG, binary DXF or geometry outside this subset, check the host's available importers and use `sketchup_edit` with a local `import` operation.
