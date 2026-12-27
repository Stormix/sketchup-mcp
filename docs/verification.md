# Verification

`Verify.ps1` checks an installation. Run it from the extracted package in Windows PowerShell 5.1 or PowerShell 7. Each run creates a new local folder under `%LOCALAPPDATA%\SketchupMCP\verification`. The last line prints its location. For a source checkout, append `-Executable .\dist\sketchup-mcp.exe` to each command. `-OutputRoot` selects another local folder. Each request has a 75-second deadline by default, configurable with `-TimeoutSeconds`.

## Check the executable and discover sessions

```powershell
.\Verify.ps1
```

This checks both MCP protocol eras, tool discovery, a guide resource, schema search, a dimensioned drawing and the SDK status. It lists session identifiers, process IDs, SketchUp builds and Ruby versions. It does not open or edit a model. Zero sessions is normal with SketchUp closed. If the licensed SDK is absent, the status should explain how to configure `SKETCHUP_SDK_DLL`.

## Exercise a live host

1. Open a new disposable drawing with the extension enabled. Remove the default scale figure and any other drawing elements. Exit component editing. Use a standard camera without Match Photo or two-point perspective.
2. Run discovery. Match the process ID to the intended SketchUp window using Task Manager. Copy the full 32-character session ID. Opening a different file changes the ID.
3. Run the command below with that ID. Leave the window idle during the test. The script refuses a nonempty drawing. It intentionally changes the selected model, leaves a synthetic building open and never saves over the original file.

```powershell
.\Verify.ps1 -SyntheticSession '<session-id>'
```

The script measures a 3600 x 2700 x 150 mm wall with a centered 900 x 2100 mm opening, widens it to 1000 mm, checks 7.62 m2 and 1.143 m3, then verifies one Undo restores 7.83 m2 and 1.1745 m3. It tests rollback, a stale write, separate selections, cancellation arriving before an edit, and recovery after intentionally discarding a response. The client closes stdin, drains the response without reading its contents, then starts another server and checks the receipt and duplicate retry. This simulates losing the result at the client.

The second drawing includes two floors, furnishings, a round column, a curved feature, stairs to the upper entrance, and a roof. The script checks the stair bounds against the door, corrects a collision between repeated seats, reconciles quantities, checks scene names, captures three PNGs, writes a portable SKP and requests an available export. Inspect the views and exported file visually. A valid image signature or nonzero file size alone cannot establish visual quality.

`evidence.json` records completed checks, the executable hash, host and Ruby builds, capabilities, per-call durations and available diagnostics. Rejected requests appear in the call log for negative checks. `completed` applies only to the selected run mode. After a failure, use a fresh disposable model for the next run. Do not retry an uncertain edit with a fresh ID on the same model.

## Check a file shared between 2027 and 2026

1. On 2027, keep `portable.skp` and `handoff.json` from a successful synthetic run together. Copy both files to the computer with SketchUp 2026. Use the same major version of PowerShell on both.
2. Open that copy on 2026. Record any newer-file warning. Run discovery for the new session, then compare without edits.

```powershell
.\Verify.ps1 -InspectSession '<session-id>' -Baseline '.\handoff.json'
```

3. The comparison uses ancestor relationships, object types and names, placed bounds rounded to 0.001 mm, direct face counts, volume rounded to 0.000001 m3, applied material and tag names, and scene names. Persistent IDs may change. It checks for remaining procedural instances. It does not compare every vertex, texture or scene property.
4. Disable the extension and restart SketchUp. Open the portable copy again. Edit a single seat using native tools and save to a new name. Reopen on 2027 and check the intended change. A comparison to the unedited baseline should report changes in `changed-objects.json`. Check only the intended seat moved. To test unchanged round trips separately, save a second unedited copy from 2026 and run the comparison again on 2027.
5. For a procedural 2027 model, make a separate portable copy with explicit approval of lost controls. Confirm the original still exposes adjustable procedure parameters. The standard synthetic fixture uses ordinary components on both builds.

## Check offline files

With SketchUp closed and a licensed standalone SDK configured per [offline.md](offline.md), run:

```powershell
.\Verify.ps1 -Offline
```

This creates `offline.skp`, checks worker readback, independently inspects it, rejects a second write to the same path and checks the file hash is unchanged. Open the result in SketchUp to confirm it looks right.
