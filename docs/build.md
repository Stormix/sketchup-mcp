# Build on Windows x64

The native Windows Blood 0.0.25 toolchain is experimental. Use PowerShell 7.2+, LLVM Clang 16 or newer, lld-link, Microsoft C++ Build Tools, a Windows SDK and Git.

## Install the toolchain

This command checks the [v0.0.25 Windows release](https://github.com/anomalyco/blood/releases/tag/v0.0.25) against the published SHA-256. It leaves any other Blood installation and your PATH unchanged.

```powershell
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:LOCALAPPDATA 'Programs\Blood-0.0.25'
if (Test-Path -LiteralPath $root) { throw 'Target already exists' }
$name = 'blood-0.0.25-windows-x86_64.zip'
$archive = Join-Path $env:TEMP $name
Invoke-WebRequest "https://github.com/anomalyco/blood/releases/download/v0.0.25/$name" -OutFile $archive
if ((Get-FileHash $archive).Hash -ne '5a1b0c39c73243f5371d05e60f9f9880255f1d8e3b5069a86c4c77f4bf81b914') { throw 'Bad checksum' }
Expand-Archive -LiteralPath $archive -DestinationPath $root
& "$root\bin\blood.exe" --version
```

Keep `bin`, `share\blood\std-store` and `share\blood\skill` together. The lockfile uses commit `427981f4d5a53da52eaa1f70b75170bd23c2de46` for MCP, stdio, JSON-RPC, PDF, image and verification packages.

## Build and test

Run `.\tools\build.ps1` from the checkout with the packaged server stopped. It generates `src/catalog.blood` from `schema/*.json`, fetches the locked packages, runs Blood test, check, lint and the release build with `BLOOD_CPU=x86-64`, then packages the EXE, Ruby files, scripts, checksums and documentation in `dist`. The first dependency fetch needs network access. No external runtime is needed for the resulting server.

Run each Ruby test in a separate process with Ruby 3.2.2 and 3.4.9. The host doubles use real loopback sockets and simulated model objects. The checked-in recovery trace is compared with the Blood state model.

```powershell
foreach ($ruby in $ruby32, $ruby34) {
    foreach ($test in Get-ChildItem tests -Filter *.rb) {
        & $ruby $test.FullName
        if ($LASTEXITCODE) { throw "Failed $test" }
    }
}
```

Set `$ruby32` and `$ruby34` to the corresponding absolute ruby.exe paths first. For live host and SDK checks see [verification](verification.md).
