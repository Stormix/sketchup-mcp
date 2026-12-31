# Security policy

## Report a vulnerability privately

Email [hello@stormix.co](mailto:hello@stormix.co) with “SketchUp MCP security” in the subject. If the [Security tab](https://github.com/stormixlabs/sketchup-mcp/security) shows **Report a vulnerability**, you can use that form instead.

Keep the details out of public issues and pull requests until you and the maintainer have agreed on disclosure. Include what you can of the following.

- The SketchUp MCP version, or the commit you built.
- Your Windows and SketchUp versions, and the AI app if one is involved.
- What an attacker needs and what they gain.
- Steps to reproduce with a sample model, and logs with private data removed.

Don't send live credentials or private models. If a secret leaked, revoke it before you report.

## Supported versions

Fixes go into the latest release and `main`. Older releases do not get separate updates.

## What SketchUp MCP trusts

These are the boundaries it intends to keep. A way around one of them is worth reporting.

- **Local connections.** The extension listens on `127.0.0.1` only and expects a random token made for each SketchUp session. The token is in `%LOCALAPPDATA%\SketchupMCP\sessions`. Any program you run as the same Windows user can read it.
- **AI apps.** A connected app can read and edit the open model, and can send what it reads to its model provider.
- **Ruby.** A connected AI app can run arbitrary Ruby in SketchUp with your full user permissions. There is no setting or confirmation, so connect only apps you trust with your computer.
- **Updates.** The updater runs a setup file only if its SHA-256 is in a list signed with the project's key.
- **Models and drawings.** Imported files can contain text written to steer an AI app. Review what it proposes after it reads something from another person.

## Downloads

Get SketchUp MCP from [GitHub Releases](https://github.com/stormixlabs/sketchup-mcp/releases) and compare the file with `SHA256SUMS.txt`. The Windows programs are unsigned, so a system warning is expected. The checksums detect a damaged or altered download, but they do not prove who built it.
