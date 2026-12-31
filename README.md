<div align="center">
  <h1>SketchUp MCP</h1>
  <p>Ask your AI app to look at, measure and edit the model you have open in SketchUp.</p>

[![Build SketchUp MCP](https://github.com/stormixlabs/sketchup-mcp/actions/workflows/build.yml/badge.svg)](https://github.com/stormixlabs/sketchup-mcp/actions/workflows/build.yml)
[![License: AGPL v3](https://img.shields.io/badge/license-AGPL--3.0-998cfc)](LICENSE)
[![MCP server](https://img.shields.io/badge/MCP-server-7dd3fc)](docs/reference.md)

</div>

Works with SketchUp 2026 and 2027 on Windows, and with Claude Desktop, Codex and T3 Code. It has been tested live on SketchUp 2027 only.

## Install

1. If you have never opened SketchUp, open it once. Then save your work and close it.
2. **[Download the installer](https://github.com/stormixlabs/sketchup-mcp/releases/latest/download/SketchUp-MCP-Setup-Windows-x64.exe)** and open it.
3. Windows may say it protected your PC, because the installer is unsigned. Choose **More info**, then **Run anyway**.
4. Quit your AI app completely and open it again. For Claude Desktop, right-click its icon near the clock and choose **Quit**.

The installer connects Claude Desktop and Codex. For T3 Code, follow the short guide that opens at the end.

## Try it

Open a model in SketchUp. Use a copy the first time. Then ask your AI app:

```text
What is in my open SketchUp model?
```

```text
Build a 4 by 3 metre room with a door and a window.
```

Press **Ctrl+Z** in SketchUp to undo a change.

## Updates

SketchUp looks for a new version when it starts and asks before installing it. To check yourself, choose **Extensions › Check for SketchUp MCP updates**.

To remove SketchUp MCP, open Windows **Settings › Apps › Installed apps**.

## If something goes wrong

- **The AI app can't see SketchUp.** Check that SketchUp is open, then quit and reopen the AI app. In SketchUp, choose **Extensions › SketchUp MCP › Start local bridge**.
- **You installed the AI app after SketchUp MCP.** Open **Connect AI apps** from the Start menu.
- **Anything else.** [Report a problem](https://github.com/stormixlabs/sketchup-mcp/issues/new?template=bug-report.yml).

## Privacy

SketchUp MCP runs on your computer and accepts connections only from it. Your AI app sends what it reads from the model to its provider. The update check contacts GitHub and sends nothing from your model.

## Documentation

| I want to… | Guides |
| --- | --- |
| Know what the installer changes | [Windows installer](docs/installer.md) |
| Set it up by hand or connect another MCP client | [Reference](docs/reference.md) |
| Start from a DXF file or a floor plan | [Drawings](docs/drawings.md) |
| Check that it works | [Verification](docs/verification.md) and [known limits](docs/reference.md#known-limits) |
| Work on the code | [Build from source](docs/build.md), [interfaces](docs/interfaces.md) and [releasing](docs/releasing.md) |

Each [release](https://github.com/stormixlabs/sketchup-mcp/releases/latest) has notes and [SHA-256 checksums](https://github.com/stormixlabs/sketchup-mcp/releases/latest/download/SHA256SUMS.txt).

## Contributing

Read the [contribution guide](CONTRIBUTING.md), [AI policy](AI_POLICY.md) and [code of conduct](CODE_OF_CONDUCT.md). Report vulnerabilities [privately](SECURITY.md).

## Acknowledgements

These SketchUp projects informed the design: [sketchup-mcp](https://github.com/mhyrr/sketchup-mcp), [sketchup-mcp2](https://github.com/zinin/sketchup-mcp2), [2ez4gcx/sketchup-mcp](https://github.com/2ez4gcx/sketchup-mcp), [Plomada](https://github.com/Mats2208/sketchup-mcp-plomada), [SAIE](https://github.com/iamahsanmehmood/saie) and [Local MCP for SketchUp](https://github.com/dtzhlq/local-mcp-for-sketchup).

## License

Copyright © 2026 [Stormix](https://github.com/Stormix) and SketchUp MCP contributors. Licensed under the [GNU Affero General Public License, version 3 only](LICENSE) (`AGPL-3.0-only`). See [third-party notices](NOTICES.md).

SketchUp is a trademark of Trimble Inc. This is an independent project.
