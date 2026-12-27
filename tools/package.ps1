#Requires -Version 7.2
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $root 'dist'
$exe = Join-Path $dist 'sketchup-mcp.exe'
if (!(Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Build the release executable first' }
$rbz = Join-Path $dist 'sketchup-mcp.rbz'
$staging = "$rbz.tmp"
[IO.Compression.ZipFile]::CreateFromDirectory((Join-Path $root 'extension'),$staging)
[IO.File]::Move($staging,$rbz,$true)
$files = @('sketchup-mcp.exe','sketchup-mcp.rbz','Setup.ps1','Verify.ps1','README.md','NOTICES.md','LICENSE')
foreach ($guide in 'assemblies','build','drawings','fittings','installer','interfaces','offline','query','reference','releasing','verification') {
    $files += "docs/$guide.md"
}
foreach ($file in Get-ChildItem (Join-Path $root 'notices') -File -Recurse) {
    $files += [IO.Path]::GetRelativePath($root, $file.FullName)
}
foreach ($name in $files | Select-Object -Skip 2) {
    $output = Join-Path $dist $name
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $output))
    Copy-Item -LiteralPath (Join-Path $root $name) -Destination $output
}
$sums = foreach ($name in $files) {
    $hash = (Get-FileHash -LiteralPath (Join-Path $dist $name)).Hash
    "$hash  $name"
}
$sums | Set-Content -LiteralPath (Join-Path $dist 'SHA256SUMS.txt') -Encoding ascii
$zip = Join-Path $dist 'SketchUp-MCP-Windows-x64.zip'
$archive = [IO.Compression.ZipFile]::Open("$zip.tmp", [IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($name in $files + 'SHA256SUMS.txt') {
        $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, (Join-Path $dist $name), $name.Replace('\','/'))
    }
} finally { $archive.Dispose() }
[IO.File]::Move("$zip.tmp",$zip,$true)
Get-FileHash -LiteralPath $zip
