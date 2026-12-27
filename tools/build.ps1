#Requires -Version 7.2
[CmdletBinding()]
param([string]$Blood = (Join-Path $env:LOCALAPPDATA 'Programs\Blood-0.0.25\bin\blood.exe'))

$ErrorActionPreference = 'Stop'
Push-Location (Split-Path -Parent $PSScriptRoot)
$previous = $env:BLOOD_CPU
try {
    $version = & $Blood --version 2>&1
    if ("$version" -notmatch '^blood 0\.0\.25\b') { throw "Use the pinned Windows toolchain. Found $version" }
    $env:BLOOD_CPU = 'x86-64'
    & "$PSScriptRoot\schemas.ps1"
    & $Blood pkg fetch
    if ($LASTEXITCODE) { throw 'Could not fetch the locked packages' }
    $null = [IO.Directory]::CreateDirectory((Join-Path $PWD 'dist'))
    foreach ($verb in 'test','check','lint') {
        & $Blood $verb
        if ($LASTEXITCODE) { throw "blood $verb failed" }
    }
    & $Blood build --release -o dist/sketchup-mcp.exe
    if ($LASTEXITCODE) { throw 'Release build failed' }
    & "$PSScriptRoot\package.ps1"
} finally {
    $env:BLOOD_CPU = $previous
    Pop-Location
}
