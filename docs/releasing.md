# Releasing SketchUp MCP

The server, the extension and the installer share one version.

## Prepare a release

1. Set the new version in `package.blood`, `extension/sketchup_mcp.rb` and both places in `src/main.blood`. The build stops if they differ.
2. Add a section at the top of [CHANGELOG.md](../CHANGELOG.md), such as `## 0.2.0 (2027-01-15)`. Write what the reader can do or what now works, under `### Features` or `### Fixes`.
3. Commit, for example with `git commit -m "chore(release): prepare SketchUp MCP 0.2.0"`.
4. **Run `git push origin main` to ship.** GitHub creates the tag for you.

## What happens after the push

[Build SketchUp MCP](../.github/workflows/build.yml) runs on every push to `main` and every pull request. It tests the extension on the Ruby versions of SketchUp 2026 and 2027, tests and builds the server, and installs, updates and removes the real package.

If the version in `package.blood` has no tag yet, the workflow then creates `vX.Y.Z` at that commit and publishes the setup file, the ZIP, `latest.json`, their checksums and the notes from the changelog. If a check fails, fix it and push again. The same version ships once everything passes.

SketchUp offers the new version the next time it starts.

## The key

Installed copies accept an update only if `latest.json` is signed with this project's Ed25519 key. The Actions secret `SKETCHUP_MCP_UPDATE_KEY` holds the private half. `packaging/update-key.pub` is the public half, and the installer puts it in the updater.

Never commit the private key. Anyone who has it and can publish a release can install programs on people's computers.

If it is lost, installed copies can't be updated any more, and everyone has to install the next version by hand. If it leaks, make a new key, release a version signed with the **old** key that contains the new `packaging/update-key.pub`, and then replace the secret.

To make a key for a fork, keep it outside the checkout and back it up:

```sh
openssl genpkey -algorithm ed25519 -out update-key.pem
openssl pkey -in update-key.pem -pubout -outform DER | openssl base64 -A > packaging/update-key.pub
gh secret set SKETCHUP_MCP_UPDATE_KEY < update-key.pem
```

Then change `RELEASE` in `packaging/updater.rb` to the fork's address. The repository must be public for updates to work.
