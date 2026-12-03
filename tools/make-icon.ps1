# Generates assets/app.ico (16..256 px, PNG-compressed entries).
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

function New-IconBitmap([int]$size, [int[]]$c1 = @(84,144,255), [int[]]$c2 = @(122,82,240)) {
    $bmp = New-Object System.Drawing.Bitmap $size, $size
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.Clear([System.Drawing.Color]::Transparent)

    $r = [single]($size * 0.22)
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $r * 2; $m = [single]($size * 0.02); $w = $size - 2 * $m
    $path.AddArc($m, $m, $d, $d, 180, 90)
    $path.AddArc($m + $w - $d, $m, $d, $d, 270, 90)
    $path.AddArc($m + $w - $d, $m + $w - $d, $d, $d, 0, 90)
    $path.AddArc($m, $m + $w - $d, $d, $d, 90, 90)
    $path.CloseFigure()
    $rect = New-Object System.Drawing.RectangleF 0, 0, $size, $size
    $grad = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect, ([System.Drawing.Color]::FromArgb($c1[0],$c1[1],$c1[2])), ([System.Drawing.Color]::FromArgb($c2[0],$c2[1],$c2[2])), 45
    $g.FillPath($grad, $path)

    $heights = 0.30, 0.62, 0.92, 0.50, 0.78, 0.40
    $n = $heights.Count
    $barW = [single]($size * 0.085); $gap = [single]($size * 0.055)
    $total = $n * $barW + ($n - 1) * $gap
    $x = ($size - $total) / 2; $cy = $size / 2; $maxH = $size * 0.58
    $white = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
    foreach ($k in $heights) {
        $bh = [Math]::Max($barW, $maxH * $k)
        $bp = New-Object System.Drawing.Drawing2D.GraphicsPath
        $bd = $barW
        $top = $cy - $bh / 2
        $bp.AddArc($x, $top, $bd, $bd, 180, 180)
        $bp.AddArc($x, $top + $bh - $bd, $bd, $bd, 0, 180)
        $bp.CloseFigure()
        $g.FillPath($white, $bp)
        $x += $barW + $gap
    }
    $g.Dispose()
    return $bmp
}

$sizes = 16, 24, 32, 48, 64, 128, 256
$pngs = foreach ($s in $sizes) {
    $bmp = New-IconBitmap $s
    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    ,$ms.ToArray()
}

$out = Join-Path $PSScriptRoot '..\assets\app.ico'
New-Item -ItemType Directory -Force (Split-Path $out) | Out-Null
$fs = [System.IO.File]::Create($out)
$bw = New-Object System.IO.BinaryWriter $fs
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $s = $sizes[$i]; $len = $pngs[$i].Length
    $bw.Write([byte]($(if ($s -ge 256) { 0 } else { $s })))
    $bw.Write([byte]($(if ($s -ge 256) { 0 } else { $s })))
    $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32)
    $bw.Write([uint32]$len); $bw.Write([uint32]$offset)
    $offset += $len
}
foreach ($p in $pngs) { $bw.Write($p) }
$bw.Dispose()
Write-Host "OK: $out"

# macOS: 1024 canvas, 824 px tile centered (Apple icon grid).
$mac = New-Object System.Drawing.Bitmap 1024, 1024
$g = [System.Drawing.Graphics]::FromImage($mac)
$g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'
$g.Clear([System.Drawing.Color]::Transparent)
$tile = New-IconBitmap 824
$g.DrawImage($tile, 100, 100, 824, 824)
$g.Dispose(); $tile.Dispose()
$macOut = Join-Path $PSScriptRoot '..\mac\AppIcon.png'
$mac.Save($macOut, [System.Drawing.Imaging.ImageFormat]::Png); $mac.Dispose()
Write-Host "OK: $macOut"

# AC3 Converter (macOS): same glyph, warm orange -> red tile.
$mac = New-Object System.Drawing.Bitmap 1024, 1024
$g = [System.Drawing.Graphics]::FromImage($mac)
$g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'
$g.Clear([System.Drawing.Color]::Transparent)
$tile = New-IconBitmap 824 @(255,159,64) @(232,62,92)
$g.DrawImage($tile, 100, 100, 824, 824)
$g.Dispose(); $tile.Dispose()
$ac3Out = Join-Path $PSScriptRoot '..\mac-ac3\AppIcon.png'
$mac.Save($ac3Out, [System.Drawing.Imaging.ImageFormat]::Png); $mac.Dispose()
Write-Host "OK: $ac3Out"
