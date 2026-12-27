#Requires -Version 7.2
# Installs, updates and removes the real package. Run it only on a disposable Windows machine.
[CmdletBinding()]
param([string]$Setup = (Join-Path $PSScriptRoot '../dist/SketchUp-MCP-Setup-Windows-x64.exe'))
$ErrorActionPreference = 'Stop'
if (!$env:CI) { throw 'This changes the SketchUp plugins and AI app settings of the current user. Run it in CI.' }
$app = Join-Path $env:LOCALAPPDATA 'Programs\SketchUpMCP'
$exe = Join-Path $app 'sketchup-mcp.exe'
$plugins = foreach ($year in 2026, 2027) { Join-Path $env:APPDATA "SketchUp\SketchUp $year\SketchUp\Plugins" }
$claude = Join-Path $env:APPDATA 'Claude\claude_desktop_config.json'
$codex = Join-Path $env:USERPROFILE '.codex\config.toml'

function Assert([bool]$Condition, [string]$Check) {
    if (!$Condition) { throw "Failed: $Check" }
    Write-Host "Pass  $Check"
}
function Invoke-Setup([string]$Path, [string[]]$Options) {
    $process = Start-Process -FilePath $Path -ArgumentList (@('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART') + $Options) -PassThru
    if (!$process.WaitForExit(180000)) { $process.Kill($true); throw "$Path did not finish" }
    $process.ExitCode
}

Assert ((Invoke-Setup $Setup) -ne 0) 'refuses to install without SketchUp'

$null = New-Item -ItemType Directory -Force ($plugins + (Split-Path $claude) + (Split-Path $codex))
Set-Content $claude '{"mcpServers":{"other":{"command":"other.exe"}},"theme":"dark"}'
Set-Content $codex 'model = "example"'
Assert ((Invoke-Setup $Setup "/LOG=$env:RUNNER_TEMP\install.log") -eq 0) 'installs'
foreach ($folder in $plugins) {
    Assert ((Test-Path "$folder\sketchup_mcp\main.rb") -and (Test-Path "$folder\sketchup_mcp_updater.rb")) "adds the extension to $folder"
}
$config = Get-Content -Raw $claude | ConvertFrom-Json
Assert ($config.mcpServers.sketchup.command -eq $exe -and $config.mcpServers.other.command -eq 'other.exe' -and $config.theme -eq 'dark') 'connects Claude Desktop and keeps its settings'
Assert ((Get-Content -Raw $codex) -match 'model = "example"[\s\S]+\[mcp_servers\.sketchup\]') 'connects Codex and keeps its settings'
Assert ((Get-Content -Raw "$app\Getting started.html").Contains("<code>$exe</code>")) 'fills in the T3 Code command'
& "$app\Verify.ps1"

$info = [Diagnostics.ProcessStartInfo]::new($exe)
$info.RedirectStandardInput = $info.RedirectStandardOutput = $true
$server = [Diagnostics.Process]::Start($info)
Set-Content "$($plugins[0])\sketchup_mcp\stale.rb" ''
Assert ((Invoke-Setup $Setup '/UPDATE=1') -eq 0) 'updates while an AI app is using the server'
Add-Content $codex "[mcp_servers.later]`ncommand = `"later.exe`""
Assert (!$server.HasExited -and (Test-Path "$app\sketchup-mcp.old-*.exe") -and (Test-Path $exe)) 'keeps the running server alive'
Assert (!(Test-Path "$($plugins[0])\sketchup_mcp\stale.rb")) 'clears files from older versions'

Assert ((Invoke-Setup "$app\unins000.exe") -eq 0) 'uninstalls'
# The uninstaller hands over to a temporary copy that can outlive the first process.
$deadline = [datetime]::UtcNow.AddSeconds(30)
while ((Test-Path $exe) -and [datetime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 500 }
Assert ($server.WaitForExit(5000) -and !(Test-Path $exe) -and !(Test-Path "$app\sketchup-mcp.old-*.exe")) 'stops and removes the server'
Assert (!(Test-Path "$($plugins[0])\sketchup_mcp") -and !(Test-Path "$($plugins[1])\sketchup_mcp_updater.rb")) 'removes the extension'
$config = Get-Content -Raw $claude | ConvertFrom-Json
Assert (!$config.mcpServers.sketchup -and $config.mcpServers.other -and (Get-Content -Raw $codex) -match '^model = "example"\s+\[mcp_servers\.later\]\s+command = "later\.exe"\s*$') 'disconnects the AI apps'
