#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('2026','2027')][string]$Version,
    [ValidateSet('Install','Update','Remove','Config')][string]$Action = 'Install'
)
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:APPDATA "SketchUp\SketchUp $Version\SketchUp\Plugins"
$archive = Join-Path $PSScriptRoot 'sketchup-mcp.rbz'
$exe = Join-Path $PSScriptRoot 'sketchup-mcp.exe'
$marker = Join-Path $env:LOCALAPPDATA "SketchupMCP\installed-$Version.json"
function Write-ClientExamples {
    $cmd = $exe.Replace('\','/')
    $spec = [ordered]@{command=$cmd;args=@()}
    Write-Output 'Codex'
    Write-Output '[mcp_servers.sketchup]'
    Write-Output ('command = ' + (ConvertTo-Json -InputObject $cmd -Compress))
    Write-Output 'T3 Code server named sketchup'
    Write-Output (ConvertTo-Json -InputObject $spec -Compress)
    Write-Output 'Other stdio clients'
    Write-Output (ConvertTo-Json -InputObject @{mcpServers=@{sketchup=$spec}} -Depth 6 -Compress)
}
if ($Action -eq 'Config') { Write-ClientExamples; return }
if (!(Test-Path -LiteralPath $root -PathType Container)) {
    throw "Start SketchUp $Version once to create $root"
}
$managed = @{}
if (Test-Path -LiteralPath $marker) {
    $files = Get-Content -LiteralPath $marker -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($f in $files) {
        if ($f.name -cnotmatch '^sketchup_mcp(\.rb|/[a-z_]+\.rb)$') { throw 'Invalid install manifest' }
        $managed[$f.name] = $f.hash
    }
}
if ($Action -ne 'Install' -and !$managed.Count) { throw 'No managed installation. Use Extension Manager for a manual installation.' }
if ($Action -eq 'Install' -and $managed.Count) { throw 'Already installed. Use -Action Update.' }
foreach ($name in $managed.Keys) {
    $path = Join-Path $root $name
    if ((Test-Path -LiteralPath $path) -and (Get-FileHash -LiteralPath $path).Hash -ne $managed[$name]) {
        throw "Local changes detected in $path"
    }
}
if ($Action -eq 'Remove') {
    foreach ($name in $managed.Keys) {
        $path = Join-Path $root $name
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path }
    }
    $dir = Join-Path $root 'sketchup_mcp'
    if ((Test-Path -LiteralPath $dir) -and !(Get-ChildItem -LiteralPath $dir -Force)) { [IO.Directory]::Delete($dir) }
    Remove-Item -LiteralPath $marker
    Write-Output "Removed the managed extension for $Version. The extracted server and verification results remain."
    return
}
foreach ($file in @('sketchup-mcp.rbz','sketchup-mcp.exe')) {
    $hash = (Get-FileHash -LiteralPath (Join-Path $PSScriptRoot $file)).Hash
    $sums = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'SHA256SUMS.txt')
    if ($sums -notcontains "$hash  $file") { throw "Checksum mismatch for $file" }
}
Add-Type -AssemblyName System.IO.Compression.FileSystem
$package = [IO.Compression.ZipFile]::OpenRead($archive)
try {
    $entries = @{}
    foreach ($item in $package.Entries) {
        $name = $item.FullName.Replace('\','/')
        if ($name -cnotmatch '^sketchup_mcp(\.rb|/[a-z_]+\.rb)$' -or $entries.ContainsKey($name)) { throw "Unexpected RBZ entry $name" }
        $dest = Join-Path $root $name
        if (!$managed.ContainsKey($name) -and (Test-Path -LiteralPath $dest)) {
            $stream = $item.Open()
            try { $expected = (Get-FileHash -InputStream $stream).Hash } finally { $stream.Dispose() }
            if ($Action -ne 'Install' -or (Get-FileHash -LiteralPath $dest).Hash -ne $expected) {
                throw "Existing manual plugin at $dest"
            }
            $managed[$name] = $expected
        }
        $entries[$name] = $item
    }
    if (!$entries['sketchup_mcp.rb'] -or !$entries['sketchup_mcp/main.rb']) { throw 'Missing extension entry' }
    $null = [IO.Directory]::CreateDirectory((Join-Path $root 'sketchup_mcp'))
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $marker))
    $records = foreach ($name in $entries.Keys) {
        $path = Join-Path $root $name
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entries[$name],$path,$managed.ContainsKey($name))
        @{name=$name;hash=(Get-FileHash -LiteralPath $path).Hash}
    }
    foreach ($name in $managed.Keys) {
        $path = Join-Path $root $name
        if (!$entries.ContainsKey($name) -and (Test-Path -LiteralPath $path)) { Remove-Item -LiteralPath $path }
    }
    ConvertTo-Json -InputObject @($records) | Set-Content -LiteralPath $marker -Encoding UTF8
} finally {
    $package.Dispose()
}
Write-Output "Installed SketchUp $Version extension in $root. Restart SketchUp to load it."
Write-ClientExamples
