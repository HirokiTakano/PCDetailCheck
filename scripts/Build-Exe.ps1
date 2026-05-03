param(
    [string]$Configuration = 'Release',
    [string]$Platform = 'x64',
    [string]$Version = '1.0.0'
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$source = Join-Path $root 'src\PcSpecViewer\Program.cs'
$dist = Join-Path $root 'dist'
$out = Join-Path $dist 'PcSpecViewer.exe'

if (-not (Test-Path -LiteralPath $source)) {
    throw "Source file not found: $source"
}

if (-not (Test-Path -LiteralPath $dist)) {
    New-Item -ItemType Directory -Path $dist | Out-Null
}

$candidates = @(
    "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe",
    "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe"
)

$csc = $candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) {
    throw 'C# compiler was not found. Install .NET Framework 4.x Developer Pack or run on a standard Windows 10/11 machine.'
}

Write-Host "Building PcSpecViewer.exe with $csc"

& $csc `
    /nologo `
    /target:winexe `
    /platform:$Platform `
    /optimize+ `
    /codepage:65001 `
    /out:$out `
    /reference:System.dll `
    /reference:System.Core.dll `
    /reference:System.Management.dll `
    /reference:System.Net.dll `
    /reference:System.Windows.Forms.dll `
    $source

if ($LASTEXITCODE -ne 0) {
    throw "csc.exe failed with exit code $LASTEXITCODE"
}

$hash = Get-FileHash -Algorithm SHA256 -LiteralPath $out
$hashPath = Join-Path $dist 'PcSpecViewer.exe.sha256'
"$($hash.Hash)  PcSpecViewer.exe" | Set-Content -LiteralPath $hashPath -Encoding ASCII

Write-Host "Created: $out"
Write-Host "SHA256: $($hash.Hash)"
