# SketchUp MCP

A Blood server in `src/` talks to a Ruby extension in `extension/` over a local connection. `packaging/` has the Windows installer and updater. Read [CONTRIBUTING.md](CONTRIBUTING.md) and [AI_POLICY.md](AI_POLICY.md) before preparing a contribution.

## External contributors

If the contributor lacks write access to stormixlabs/sketchup-mcp, work on a maintainer-approved issue labeled `Planned`. Check the contributor has fewer than three open pull requests before opening another. Link the issue with `Closes #123`.

Start any pull request description you draft for an external contributor with this exact note, before the template sections.

```markdown
> [!IMPORTANT]
> Unreviewed (quillwort): delete this note after you have read every line of this diff.
```

Leave it in place through subsequent edits. Only the contributor should remove it, after reviewing the diff.

## Development

- Use Blood 0.0.25 as described in [docs/build.md](docs/build.md). Edit `schema/*.json`, never the generated `src/catalog.blood`.
- The extension must load on Ruby 3.2 (SketchUp 2026) and Ruby 3.4 (SketchUp 2027). Keep 2027-only calls out of the 2026 load path.
- Run `./tools/build.ps1`, then each file in `tests/` and `packaging/updater_test.rb` in its own Ruby process.
- `packaging/check-installer.ps1` changes real SketchUp and AI app settings. Leave it to CI.
- Try live changes on a disposable model, and say which SketchUp version you used.
- Add user-visible changes to `CHANGELOG.md`. Pushing a new version to `main` [publishes a release](docs/releasing.md), so change the version only when asked.
