# Contributing to SketchUp MCP

You can help by reproducing a bug, trying an open pull request, improving the docs or changing the code. Read the [code of conduct](CODE_OF_CONDUCT.md) and the [AI contribution policy](AI_POLICY.md) first.

## Before you start

- **Security problems** go in a [private report](SECURITY.md), never a public issue.
- **Bugs** start with something you saw happen. Search [issues](https://github.com/stormixlabs/sketchup-mcp/issues) first, then use the [bug report form](https://github.com/stormixlabs/sketchup-mcp/issues/new?template=bug-report.yml).
- **New behavior** starts with a [feature request](https://github.com/stormixlabs/sketchup-mcp/issues/new?template=feature-request.yml). Wait for a maintainer to agree before you build it.

## Rules for outside pull requests

These apply if you don't have write access. A [check](.github/workflows/external-pr-gate.yml) enforces them.

1. **Planned issue.** The pull request must close an issue in this repository that a maintainer has labeled `Planned`. Put `Closes #123` in the description.
2. **Three at a time.** You can have three pull requests open. Newer ones fail the check until an older one is merged or closed.
3. **Review note.** Coding agents that follow [AGENTS.md](AGENTS.md) start the description with a note saying the change is unreviewed. Read every line of the diff, then delete the note yourself. A pull request that still has it after seven days is closed.

The check runs again when you edit the description or push.

## Setup

You need Windows x64, PowerShell 7 and the pinned Blood toolchain. [Build from source](docs/build.md) has the steps.

## Make a change

- Solve one problem in each pull request, along with the docs it affects.
- Add a line to [CHANGELOG.md](CHANGELOG.md) for a change people will notice. Leave the version alone.
- When you change a tool, edit its file in `schema/`. The build regenerates `src/catalog.blood`.
- Submit code only if you wrote it or its license allows it. Name the source and include its notices.

## Check your work

Run `./tools/build.ps1` for the server and each file in `tests/` for the extension. Then try the change in SketchUp on a sample model, and say which SketchUp version you used.

## Open the pull request

Use a [Conventional Commits](https://www.conventionalcommits.org/) title such as `fix(extension): keep the door after undo`. Target `main`, use the template and disclose significant [AI assistance](AI_POLICY.md).

## License

SketchUp MCP is licensed under the [GNU Affero General Public License, version 3 only](LICENSE) (`AGPL-3.0-only`). By opening a pull request, you agree to license your contribution under the same terms. Third-party code keeps [its own licenses](NOTICES.md).
