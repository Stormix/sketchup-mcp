# Local SKP files

The `sketchup_file` tool uses an optional, separately licensed [SketchUp C SDK for Windows x64](https://extensions.sketchup.com/sketchup-sdk). The live RBZ, geometry planner and MCP server work without it. No Trimble library, header, import library or installer ships with this project.

This tool has been tested with a simulated SDK only. Check its files in SketchUp before you rely on them.

## License

You need your own licensed copy of the SDK. [Trimble's developer terms](https://www.trimble.com/en/legal/developer-terms) (sections 2.7.1 and 2.7.2) may require written approval before you give an SDK-enabled setup to someone else, even if you leave out the DLLs.

## Set up the SDK

1. Keep the vendor’s x64 runtime files together, including `SketchUpAPI.dll` and `SketchUpCommonPreferences.dll`. Install the [Microsoft x64 Visual C++ redistributable](https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist) if required by the [SDK runtime instructions](https://extensions.sketchup.com/developers/sketchup_c_api/sketchup/index.html).
2. In your MCP client's server environment set `SKETCHUP_SDK_DLL` to an absolute path such as `C:\SDK\SketchUp\binaries\sketchup\x64\SketchUpAPI.dll`. Restart the server. Choose a trusted installation you are licensed to use. The worker does not search SketchUp Desktop, the current folder or PATH.
3. In the packaged directory, close SketchUp and run this check in PowerShell with a fresh output directory.

```powershell
$env:SKETCHUP_SDK_DLL = 'C:\SDK\SketchUp\binaries\sketchup\x64\SketchUpAPI.dll'
.\Verify.ps1 -Offline
```

The check generates a synthetic 3,600 mm wall, reopens and inspects it, verifies its width and confirms the existing file cannot be overwritten. Open that file separately in both hosts to verify compatibility. A missing SDK, load error or unsupported symbol leaves the live tools available.

## MCP arguments

Pass one of these objects as the arguments to `sketchup_file`. The output directory must already exist.

```json
{"operation":{"op":"sdk_status"}}
```

```json
{
  "operation": {
    "op": "generate",
    "path": "C:/Models/sample.skp",
    "operations": [
      {"op":"box","name":"Panel","size":[600,30,900],"material":"Oak","tag":"Joinery"}
    ]
  }
}
```

```json
{"operation":{"op":"inspect","path":"C:/Models/sample.skp"}}
```

The worker starts a separate process of the same executable for each request. The request travels over a pipe, with an 8 MiB limit and a 60-second deadline. Only the child loads the configured DLL. Paths must be drive-qualified and end in `.skp`. The DLL path comes from the environment, outside the tool arguments.

- `inspect` uses [SUModelCreateFromFileWithStatus](https://extensions.sketchup.com/developers/sketchup_c_api/sketchup/struct_s_u_model_ref.html), never saves, and flags newer model versions. `root_and_definitions` counts the root and every group/component definition once, including unused definitions. Repeated instances do not multiply their definition's geometry. `bounds_mm` is [min_x, min_y, min_z, max_x, max_y, max_z] or an empty array when no geometric bounds were read. Use the live quantity report for placed parts.
- `generate` plans operations in Blood, then builds ordinary groups from boxes, profiles, curves, meshes and nested assemblies in the SDK’s current format. It preserves transforms, labels, tag and material names, and supplied architectural parameters. It creates independent groups for repeated parts. It does not create PBR textures, native procedure controls, or live edit fingerprints. Use the live host to author managed components that need later automatic regeneration. Offline groups remain manually editable.
- Each save goes into a newly reserved sibling directory. The worker closes the model, reopens the staged file, checks the load status, group and face counts, nonempty edges and bounds, then moves the verified file into place without replacing an existing path. Failed saves discard the staged file. A process crash or forced termination may leave a `.skp-mcp-*` staging directory. Check the destination before retrying an interrupted request.
