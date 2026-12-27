# Reference

One local stdio server and a SketchUp extension for Windows x64. The server plans geometry in Blood. SketchUp applies it to the selected desktop model. It supports SketchUp 2026 and 2027. The optional [file worker](offline.md) needs a separately licensed SketchUp C SDK.

## Set up by hand

The [Windows installer](installer.md) does all of this for you. Use these steps with the ZIP.

1. Start SketchUp once, then close it. Extract the complete ZIP to a persistent folder such as `C:\Tools\SketchupMCP`. Keep the server there. No developer tools or external interpreter are needed. The executable uses the Microsoft x64 C++ runtime. If Windows reports a missing VCRUNTIME140.dll, install the [x64 redistributable](https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist).
2. In PowerShell, enter that folder and run the command for your SketchUp version. The script checks the EXE and RBZ hashes, installs only the Ruby files under the current user's Plugins folder and prints the exact client settings for that location.

```powershell
.\Setup.ps1 -Version 2027
```

SketchUp's Extension Manager can also install `sketchup-mcp.rbz` manually. Use one installation method per host. The package is unsigned. Use the host's approval prompt where available. Check Extensions → SketchUp MCP → Start local bridge if discovery is empty.

3. Restart SketchUp. Run `.\Verify.ps1` for read-only discovery. The [verification guide](verification.md) covers the disposable-model test, cross-version handoff and offline checks. The command with `-SyntheticSession` writes to an empty model, creates exports under your local app data folder and leaves that model open.
4. Configure any stdio client. The executable takes no arguments and needs no specific working directory. Reprint the settings with `.\Setup.ps1 -Version 2027 -Action Config`. Substitute your actual install path below.

**Codex** can use this entry in `%USERPROFILE%\.codex\config.toml`.

```toml
[mcp_servers.sketchup]
command = "C:/Tools/SketchupMCP/sketchup-mcp.exe"
```

**T3 Code** can use a local MCP server named `sketchup` in the desired project or environment. Use the absolute executable path as the command and leave arguments empty. This is the server specification.

```json
{"command":"C:/Tools/SketchupMCP/sketchup-mcp.exe","args":[]}
```

**Other stdio clients** that accept an `mcpServers` map can use this configuration.

```json
{"mcpServers":{"sketchup":{"command":"C:/Tools/SketchupMCP/sketchup-mcp.exe","args":[]}}}
```

## Model workflow

| Tool | Example arguments or purpose |
| --- | --- |
| `sketchup_session` | `{"action":"list"}` then `{"action":"status","session":"SESSION"}` for revision and capabilities |
| `sketchup_search` | `{}` for the index, `{"query":"wall"}` for a complete operation schema |
| `sketchup_plan` | Preview a [drawing, calibrated trace or interpreted plan](drawings.md) |
| `sketchup_query` | [Read selected fields](query.md), measure objects, manage the agent selection or browse the catalog |
| `sketchup_edit` | Preview, then apply, a single batch of edits to a specific session |
| `sketchup_analyze` | `{"session":"SESSION","operation":{"op":"report","csv":true}}` or use `check` with measured intent |
| `sketchup_file` | `{"operation":{"op":"sdk_status"}}` or [inspect or generate a separate SKP](offline.md) |

Use mm for positions and lengths, degrees for angles, m² for areas and m³ for volumes. Matrices are column-major with translations in mm. Persistent paths are dot-separated IDs from the model root. In one batch, a creation with `"id":"post"` can be referenced by `"path":"$post"`. Keep stable semantic IDs distinct from the top-level request ID.

Preview this example with `sketchup_edit` using the session returned by discovery.

```json
{
  "session":"SESSION",
  "mode":"preview",
  "scope":"one",
  "ops":[{"op":"wall","id":"entry","length":3600,"height":2700,"thickness":150,
          "openings":[{"id":"D1","width":900,"height":2100}]}]
}
```

To apply, change `mode` to `apply`, include the returned integer `revision` and add a new unique top-level `id` such as a UUID. A batch commits as one Undo step. Pass the measured wall's `path` and `parameters` as `path` and `wall` to `opening` with `opening_id`, `width` and `height`. For a fitted panel, supply its `panel_path` too. Use `storey_height` with the queried paths and parameters of linked members. Explicitly placed floors and roofs keep their elevations. If the geometry changed manually, inspect the conflict before regenerating it.

- Choose `scope: "one"` for a single placement. Choose `"all"` explicitly to edit a shared definition. Locked paths, protected generated geometry and stale writes fail. Leave component editing before applying a batch. File writes and advanced Ruby run individually.
- Reconcile an interrupted write with `{"action":"receipt","session":"SESSION","id":"ORIGINAL_ID"}`. Retry only the identical payload with the same ID in the same model session. Receipts survive MCP restarts while the model session remains open. After session loss inspect the model before deciding whether to repeat an edit.
- Use `cancel` with the same agent, session and ID before commit. For `undo`, use the same server process, latest revision and a new ID. An intervening human or another agent's edit prevents Undo. A rollback can also advance the host revision.
- Portable geometry is the default. Request `native:true` on supported 2027 operations to keep native controls. `portable_copy` requires a fresh absolute path and explicit `acknowledge_loss:true` to detach controls in the new copy. Keep the original. Check newer-file warnings before acknowledging them.
- Query and inspect views before exporting. Use `capture` with `inline:true` only when image data is needed. A strong match from the collision check requires two filled boxes. Other overlaps are candidates for inspection. See [known limits](#known-limits).

## Named test runs

Select the intended session by title and PID. Verify `capabilities.test_run` in status. Add `"test_run":"Shell"` and `"diagnostics":true` at the top level of both `sketchup_edit` requests. The first successful batch zooms to the new instances. `diagnostics.first_view_ms` measures host processing through the first view refresh.

Use the same server process, session, name and current revision for each batch. Only create portable geometry. You can group, transform or instance new roots by their `$id` in the same batch. Use existing materials and tags. One active run can contain up to 4096 placed roots. File writes, cameras, existing model edits, Ruby and native procedures stay outside the run.

To remove its geometry, call `sketchup_session` with `{"action":"rollback_test","session":"SESSION","test_run":"Shell","revision":2,"id":"cleanup-1"}`, using the actual revision and a fresh ID. Cleanup is one undoable edit. It leaves unused component definitions and the current view intact. It refuses to erase across a model change, another agent's edit, Undo, Redo or an ownership change. After a client restart inspect the model. Use a fresh name for each new run.

For an interior view, query `{"op":"camera_visibility"}` in `sketchup_query.ops`. Optional `eye` and `target` use XYZ in mm. The response includes `blocked` and the nearest hit when present. This checks only the central ray. Glass may count as an obstruction.

## Local operation and limits

The server speaks MCP 2025-06-18, 2025-11-25 and 2026-07-28. Resources include `sketchup://guide`, `sketchup://operations` and `sketchup://sessions`. Standard output carries MCP frames only. Add `diagnostics:true` to live calls for local timings. Bridge round-trip time includes queueing and SketchUp execution. Blood time excludes that round trip. Image timing is included in host time.

The RBZ uses loopback TCP and a per-launch random token stored under `%LOCALAPPDATA%\SketchupMCP\sessions`. Never share this directory. Other software running under your Windows account can access it. The bridge sends no model data to an external service. Hosted AI clients may send tool results, paths or images to their providers. Advanced Ruby is disabled by default, carries full user privileges and needs both the local menu toggle and a confirmation in SketchUp for each request.

The host accepts 12 queued jobs, 16 client connections and 512 expanded operations per batch. Frames are capped at 4 MiB. A capture accepts eight views, 16 megapixels total and 1.5 MiB of inline image bytes. Page larger queries. A single native operation, image capture or exporter can occupy the SketchUp UI until it finishes.

## Known limits

- Live testing has covered SketchUp 27.0.300. SketchUp 2026 has only been tested with a simulated model.
- `fillet` and `chamfer` shape the corners of a flat profile before it is extruded. They do not round the edges of an existing solid.
- `loft` needs rings with matching points.
- DXF files need wall layers. A [vector PDF](drawings.md#vector-pdf) needs one known dimension, and its walls and openings are guesses to review. Scans and printed dimensions are not read.
- Overlap checks on bounding boxes report candidates to inspect.
- SketchUp 27.0.300 crashed once while closing after a test. The cause is unknown. Save your work before you close SketchUp.

## Update or remove a manual setup

Close your MCP client and SketchUp. For a managed installation, extract the new package and run `.\Setup.ps1 -Version 2027 -Action Update` or `.\Setup.ps1 -Version 2027 -Action Remove`. Use 2026 as appropriate. For a manual installation use Extension Manager. Remove the MCP server entry from each client when uninstalling. The scripts leave generated models, verification results and the extracted package in place.

See [building from source](build.md), [dependency notices](../NOTICES.md) and [verification](verification.md).
