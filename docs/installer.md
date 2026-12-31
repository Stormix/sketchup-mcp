# Windows installer

`SketchUp-MCP-Setup-Windows-x64.exe` installs SketchUp MCP for the current user, without an administrator.

## What it changes

| | Where |
| --- | --- |
| Server, licences and guide | `%LOCALAPPDATA%\Programs\SketchUpMCP` |
| Extension and updater | `%APPDATA%\SketchUp\SketchUp 2026\SketchUp\Plugins` and the same folder for 2027, for each version it finds |
| Claude Desktop | A `sketchup` entry in `claude_desktop_config.json` |
| Codex | A marked block at the end of `.codex\config.toml` |
| Start menu | **Getting started**, **Connect AI apps** and **Uninstall SketchUp MCP** |

T3 Code keeps its own list of servers. The guide that opens after setup shows what to enter there.

The first time setup changes an AI app's settings, it keeps a copy beside the file, ending in `.before-sketchup-mcp`. If the app already has a different server named `sketchup`, setup leaves it alone and says so.

Setup asks you to close SketchUp. AI apps can stay open. Their running server is moved aside and keeps working until they restart, and a later run of setup deletes it.

If you install an AI app later, open **Connect AI apps** from the Start menu.

## Updates

SketchUp looks for a new version when it starts and asks before installing it, at most once a day for each version. To check yourself, choose **Extensions › Check for SketchUp MCP updates**. The updater runs a setup file only if its SHA-256 matches a release list signed with [the project's key](releasing.md#the-key).

## Removing it

Use **Installed apps** in Windows Settings. This removes the server, the extension and the entries in Claude Desktop and Codex. Remove the T3 Code entry by hand. Your models and the results of `Verify.ps1` stay.

## Without the installer

The [ZIP](https://github.com/stormixlabs/sketchup-mcp/releases/latest/download/SketchUp-MCP-Windows-x64.zip) has the server, the extension as an RBZ file, and scripts to set them up by hand. The [reference](reference.md#set-up-by-hand) explains them. That copy does not update itself. Use one method on each computer.

## For contributors

`packaging/installer.ps1` packs the files that `tools/build.ps1` leaves in `dist`, using [Inno Setup 6](https://jrsoftware.org/isinfo.php). The [release workflow](../.github/workflows/build.yml) then runs `packaging/check-installer.ps1`, which installs, updates and removes the real package. That script changes the current user's SketchUp and AI app settings, so it only runs in CI.
