#Requires -Version 7.2
# Packs the output of tools/build.ps1 into the Windows installer.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $root 'dist'
$stage = Join-Path $root 'build/installer'
$app = Join-Path $stage 'app'
$plugins = Join-Path $stage 'plugins'

$version = [regex]::Match((Get-Content -Raw "$root/package.blood"), '(?m)^\s*version: "(\d+\.\d+\.\d+)"').Groups[1].Value
$extension = [regex]::Match((Get-Content -Raw "$root/extension/sketchup_mcp.rb"), "extension\.version = '([^']+)'").Groups[1].Value
$server = & "$dist/sketchup-mcp.exe" --version 2>&1 | Out-String
if (!$version -or $extension -ne $version -or !$server.StartsWith("sketchup-mcp $version ")) {
    throw "Versions differ. package.blood has '$version', the extension '$extension' and the server '$($server.Trim())'"
}

if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
$null = New-Item -ItemType Directory $app, $plugins
Copy-Item "$dist/sketchup-mcp.exe", "$PSScriptRoot/connect.ps1", "$root/Verify.ps1", "$root/LICENSE", "$root/NOTICES.md" $app
# SketchUp normally brings this Microsoft runtime. A private copy covers computers where it is missing.
Copy-Item "$env:SystemRoot/System32/vcruntime140.dll" $app
Copy-Item "$PSScriptRoot/getting-started.html" "$app/Getting started.html"
Copy-Item -Recurse "$root/notices" $app
[IO.File]::WriteAllText("$app/VERSION", $version)
Copy-Item -Recurse "$root/extension/*" $plugins

$key = (Get-Content -Raw "$PSScriptRoot/update-key.pub").Trim()
$updater = (Get-Content -Raw "$PSScriptRoot/updater.rb").Replace('@UPDATE_KEY@', $key)
[IO.File]::WriteAllText("$plugins/sketchup_mcp_updater.rb", $updater)

$iscc = "$env:LOCALAPPDATA/Programs/Inno Setup 6/ISCC.exe", "${env:ProgramFiles(x86)}/Inno Setup 6/ISCC.exe" | Where-Object { Test-Path $_ } | Select-Object -First 1
if (!$iscc) { throw 'Install Inno Setup 6 first' }
& $iscc /Q "/DVersion=$version" "/DStage=$stage" "/DOutput=$dist" "$PSScriptRoot/sketchup-mcp.iss"
if ($LASTEXITCODE) { throw 'Inno Setup failed' }
Get-Item "$dist/SketchUp-MCP-Setup-Windows-x64.exe"
