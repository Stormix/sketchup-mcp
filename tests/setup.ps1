#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Join-Path (Split-Path -Parent $PSScriptRoot) ('build\setup-' + [Guid]::NewGuid().ToString('N'))
$zip = Join-Path (Split-Path -Parent $PSScriptRoot) 'dist\SketchUp-MCP-Windows-x64.zip'
$package = Join-Path $root 'Unpacked package'
Expand-Archive -LiteralPath $zip -DestinationPath $package
$roaming = $env:APPDATA
$local = $env:LOCALAPPDATA
try {
    $env:APPDATA = Join-Path $root 'Roaming'
    $env:LOCALAPPDATA = Join-Path $root 'Local'
    foreach ($year in '2026','2027') {
        $plugins = Join-Path $env:APPDATA "SketchUp\SketchUp $year\SketchUp\Plugins"
        $null = [IO.Directory]::CreateDirectory($plugins)
        $other = Join-Path $plugins 'unrelated.rb'
        Set-Content -LiteralPath $other -Value 'preserve'
        $setup = Join-Path $package 'Setup.ps1'
        $config = & $setup -Version $year
        if (!($config -match 'sketchup-mcp.exe')) { throw 'Missing client configuration' }
        $main = Join-Path $plugins 'sketchup_mcp\main.rb'
        $original = (Get-FileHash $main).Hash
        & $setup -Version $year -Action Update | Out-Null
        if ((Get-FileHash $main).Hash -ne $original) { throw 'Unexpected extension change' }
        Add-Content -LiteralPath $main -Value '# manual'
        try {
            & $setup -Version $year -Action Remove
            throw 'Unexpected removal'
        } catch {
            if ($_.Exception.Message -notmatch 'Local changes') { throw }
        }
        Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'extension\sketchup_mcp\main.rb') -Destination $main
        & $setup -Version $year -Action Remove | Out-Null
        if ((Get-ChildItem $plugins -Force).Count -ne 1 -or (Get-Content $other) -ne 'preserve') { throw 'Removal failed' }
        Write-Output "Pass  $year isolated profile, installation, update, locally changed file refusal and removal"
    }
} finally {
    $env:APPDATA = $roaming
    $env:LOCALAPPDATA = $local
}
