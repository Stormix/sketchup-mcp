#Requires -Version 5.1
[CmdletBinding()]
param([switch]$Remove, [switch]$Show)
$ErrorActionPreference = 'Stop'
$exe = Join-Path $PSScriptRoot 'sketchup-mcp.exe'
$utf8 = [Text.UTF8Encoding]::new($false)

function Save-Config([string]$Path, [string]$Text) {
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    $backup = "$Path.before-sketchup-mcp"
    if ((Test-Path -LiteralPath $Path) -and !(Test-Path -LiteralPath $backup)) { Copy-Item -LiteralPath $Path $backup }
    $temp = "$Path.sketchup-mcp.tmp"
    [IO.File]::WriteAllText($temp, $Text, $utf8)
    Move-Item -LiteralPath $temp $Path -Force
}

function Get-ClaudeConfigs {
    $roaming = Join-Path $env:APPDATA 'Claude'
    # The Microsoft Store package reads its own copy of AppData when one exists.
    $package = Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'Packages\Claude_*') -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
    $folders = @($roaming)
    if ($package) { $folders = @((Join-Path $package.FullName 'LocalCache\Roaming\Claude'), $roaming) }
    $files = @($folders | ForEach-Object { Join-Path $_ 'claude_desktop_config.json' })
    $existing = @($files | Where-Object { Test-Path -LiteralPath $_ })
    if ($existing) { return $existing }
    $folder = $folders | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if ($folder) { return Join-Path $folder 'claude_desktop_config.json' }
    if ($package) { return $files[0] }
}

function Update-Claude([string]$Path) {
    $config = [pscustomobject]@{}
    if (Test-Path -LiteralPath $Path) {
        $text = [IO.File]::ReadAllText($Path)
        if ($text.Trim()) { $config = ConvertFrom-Json -InputObject $text }
        if ($config -isnot [pscustomobject]) { throw 'its settings file is not valid' }
    }
    $servers = $config.mcpServers
    $entry = if ($servers) { $servers.sketchup }
    if ($entry -and $entry.command -ne $exe) { return 'already has its own sketchup server, left unchanged' }
    if ($Remove) {
        if (!$entry) { return }
        $servers.PSObject.Properties.Remove('sketchup')
    } else {
        if ($entry) { return 'connected' }
        if (!$servers) {
            $servers = [pscustomobject]@{}
            $config | Add-Member -NotePropertyName mcpServers -NotePropertyValue $servers -Force
        }
        $servers | Add-Member -NotePropertyName sketchup -NotePropertyValue ([pscustomobject]@{ command = $exe; args = @() })
    }
    Save-Config $Path (ConvertTo-Json -InputObject $config -Depth 100)
    'connected'
}

function Update-Codex([string]$Path) {
    $text = if (Test-Path -LiteralPath $Path) { [IO.File]::ReadAllText($Path) } else { '' }
    # Codex may add other servers after ours, so match only our own tables.
    $ours = '(?ms)^# SketchUp MCP installer\r?\n(?:\s*\[mcp_servers\.sketchup[.\]].*?(?=^\s*[#\[]|\z))+'
    if ($Remove) {
        $rest = [regex]::Replace($text, $ours, '')
        if ($rest -cne $text) { Save-Config $Path $rest }
        return
    }
    if ($text -match $ours) { return 'connected' }
    if ($text -match '(?m)^\s*(\[\s*mcp_servers\s*\.\s*["'']?sketchup\b|mcp_servers\s*[.=]|["'']?sketchup["'']?\s*=)') {
        return 'already has its own server settings, left unchanged'
    }
    if ($text -and !$text.EndsWith("`n")) { $text += "`n" }
    Save-Config $Path "$text# SketchUp MCP installer`n[mcp_servers.sketchup]`ncommand = $(ConvertTo-Json -InputObject $exe.Replace('\', '/'))`n"
    'connected'
}

$report = [Collections.Generic.List[string]]::new()
function Add-Report([string]$App, [scriptblock]$Action) {
    try { $status = & $Action } catch { $status = "not connected, $($_.Exception.Message)" }
    if ($status) { $report.Add("${App}: $status") }
}

foreach ($file in Get-ClaudeConfigs) { Add-Report 'Claude Desktop' { Update-Claude $file } }
$codex = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
if (Test-Path -LiteralPath $codex) { Add-Report 'Codex' { Update-Codex (Join-Path $codex 'config.toml') } }
if ($Remove) { return }

if (!$report.Count) { $report.Add('No AI app found. Install Claude Desktop or Codex, then open "Connect AI apps" from the Start menu.') }
$message = ($report | Select-Object -Unique) -join "`r`n"
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'connections.txt'), $message, [Text.UTF8Encoding]::new($true))
if ($Show) {
    Add-Type -AssemblyName System.Windows.Forms
    $null = [Windows.Forms.MessageBox]::Show("$message`n`nClose and reopen the AI app to use it.", 'SketchUp MCP')
}
