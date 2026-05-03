param(
    [string]$Version = '1.0.0.0',
    [string]$PackageName = 'PcSpecViewer',
    [string]$Publisher = 'CN=PcSpecViewer',
    [string]$PublisherDisplayName = 'PC Spec Viewer',
    [string]$CertificatePath = '',
    [string]$CertificatePassword = ''
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $root 'dist'
$exe = Join-Path $dist 'PcSpecViewer.exe'
$template = Join-Path $root 'packaging\msix\AppxManifest.xml.template'
$stage = Join-Path $root 'build\msix-stage'
$assets = Join-Path $stage 'Assets'
$manifest = Join-Path $stage 'AppxManifest.xml'
$msix = Join-Path $dist "PcSpecViewer-$Version.msix"

if (-not (Test-Path -LiteralPath $exe)) {
    & (Join-Path $PSScriptRoot 'Build-Exe.ps1') -Version ($Version -replace '\.0$', '')
}

$makeAppx = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Recurse -Filter makeappx.exe -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match '\\x64\\makeappx\.exe$' } |
    Sort-Object FullName -Descending |
    Select-Object -First 1 -ExpandProperty FullName

if (-not $makeAppx) {
    throw 'makeappx.exe was not found. Install Windows SDK, or run this script in a GitHub Actions windows-latest runner.'
}

$signTool = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Recurse -Filter signtool.exe -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match '\\x64\\signtool\.exe$' } |
    Sort-Object FullName -Descending |
    Select-Object -First 1 -ExpandProperty FullName

if (-not (Test-Path -LiteralPath $stage)) {
    New-Item -ItemType Directory -Path $stage | Out-Null
}
if (-not (Test-Path -LiteralPath $assets)) {
    New-Item -ItemType Directory -Path $assets | Out-Null
}

Copy-Item -LiteralPath $exe -Destination (Join-Path $stage 'PcSpecViewer.exe') -Force

$manifestText = [System.IO.File]::ReadAllText($template, [System.Text.Encoding]::UTF8)
$manifestText = $manifestText.Replace('{{PACKAGE_NAME}}', $PackageName)
$manifestText = $manifestText.Replace('{{PUBLISHER}}', $Publisher)
$manifestText = $manifestText.Replace('{{PUBLISHER_DISPLAY_NAME}}', $PublisherDisplayName)
$manifestText = $manifestText.Replace('{{VERSION}}', $Version)
[System.IO.File]::WriteAllText($manifest, $manifestText, (New-Object System.Text.UTF8Encoding($true)))

Add-Type -AssemblyName System.Drawing
function New-LogoPng {
    param(
        [string]$Path,
        [int]$Width,
        [int]$Height,
        [int]$FontSize
    )

    $bmp = New-Object System.Drawing.Bitmap($Width, $Height)
    $graphics = [System.Drawing.Graphics]::FromImage($bmp)
    $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $brushBg = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.Rectangle(0, 0, $Width, $Height)),
        [System.Drawing.Color]::FromArgb(16, 19, 26),
        [System.Drawing.Color]::FromArgb(38, 56, 89),
        45
    )
    $graphics.FillRectangle($brushBg, 0, 0, $Width, $Height)
    $font = New-Object System.Drawing.Font('Segoe UI', $FontSize, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $format = New-Object System.Drawing.StringFormat
    $format.Alignment = [System.Drawing.StringAlignment]::Center
    $format.LineAlignment = [System.Drawing.StringAlignment]::Center
    $brushText = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(245, 247, 251))
    $graphics.DrawString('PC', $font, $brushText, (New-Object System.Drawing.RectangleF(0, 0, $Width, $Height)), $format)
    $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    $graphics.Dispose()
    $bmp.Dispose()
}

New-LogoPng -Path (Join-Path $assets 'Square44x44Logo.png') -Width 44 -Height 44 -FontSize 18
New-LogoPng -Path (Join-Path $assets 'Square150x150Logo.png') -Width 150 -Height 150 -FontSize 58
New-LogoPng -Path (Join-Path $assets 'StoreLogo.png') -Width 50 -Height 50 -FontSize 20

if (Test-Path -LiteralPath $msix) {
    Remove-Item -LiteralPath $msix -Force
}

& $makeAppx pack /d $stage /p $msix /overwrite
if ($LASTEXITCODE -ne 0) {
    throw "makeappx.exe failed with exit code $LASTEXITCODE"
}

if ($CertificatePath) {
    if (-not $signTool) {
        throw 'signtool.exe was not found. Install Windows SDK.'
    }
    if (-not (Test-Path -LiteralPath $CertificatePath)) {
        throw "Certificate file not found: $CertificatePath"
    }

    if ($CertificatePassword) {
        & $signTool sign /fd SHA256 /f $CertificatePath /p $CertificatePassword $msix
    } else {
        & $signTool sign /fd SHA256 /f $CertificatePath $msix
    }

    if ($LASTEXITCODE -ne 0) {
        throw "signtool.exe failed with exit code $LASTEXITCODE"
    }
} else {
    Write-Warning 'MSIX was created but not signed. Windows requires a signed MSIX for normal installation.'
}

$hash = Get-FileHash -Algorithm SHA256 -LiteralPath $msix
"$($hash.Hash)  $(Split-Path -Leaf $msix)" | Set-Content -LiteralPath (Join-Path $dist "PcSpecViewer-$Version.msix.sha256") -Encoding ASCII
Write-Host "Created: $msix"
Write-Host "SHA256: $($hash.Hash)"
