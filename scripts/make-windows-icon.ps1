# Makes the Windows icons from the desktop app's icon.png: the rounded tile alone, filling the square,
# with transparent corners instead of the dark square around it.
#   .\scripts\make-windows-icon.ps1 -Source sonora-desktop\src\main\resources\icon.png `
#       -PngOut sonora-desktop\src\main\resources\icon-windows.png -IcoOut sonora-desktop\src\main\resources\icon.ico
# Paths must be absolute, or relative to the current folder ($PWD is resolved below).
param([string]$Source, [string]$PngOut, [string]$IcoOut)
$Source = (Resolve-Path $Source).Path
$PngOut = [System.IO.Path]::GetFullPath($PngOut, $PWD.Path)
$IcoOut = [System.IO.Path]::GetFullPath($IcoOut, $PWD.Path)
Add-Type -AssemblyName System.Drawing
$ErrorActionPreference = 'Stop'

# The rounded tile inside the source, measured from icon.png (512x512).
$tileX = 16; $tileSize = 480; $radius = 109

function New-RoundedPath([float]$x, [float]$y, [float]$s, [float]$r) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = 2 * $r
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $s - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $s - $d, $y + $s - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $s - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    $p
}

$src = [System.Drawing.Bitmap]::FromFile($Source)

# Draws the tile alone, filling the whole square, with everything past its rounded corners transparent.
function New-Icon([int]$size) {
    $out = New-Object System.Drawing.Bitmap $size, $size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($out)
    $g.Clear([System.Drawing.Color]::Transparent)
    $g.SmoothingMode = 'AntiAlias'
    $g.InterpolationMode = 'HighQualityBicubic'
    $g.PixelOffsetMode = 'HighQuality'
    $g.CompositingQuality = 'HighQuality'
    $scale = $size / $tileSize
    # Scale the tile once, then paint it through the rounded shape so the corners are smooth.
    $scaled = New-Object System.Drawing.Bitmap $size, $size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $sg = [System.Drawing.Graphics]::FromImage($scaled)
    $sg.InterpolationMode = 'HighQualityBicubic'; $sg.PixelOffsetMode = 'HighQuality'
    $attrs = New-Object System.Drawing.Imaging.ImageAttributes
    $attrs.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
    $sg.DrawImage($src, (New-Object System.Drawing.Rectangle 0, 0, $size, $size), $tileX, $tileX, $tileSize, $tileSize, [System.Drawing.GraphicsUnit]::Pixel, $attrs)
    $sg.Dispose()
    $brush = New-Object System.Drawing.TextureBrush $scaled
    $path = New-RoundedPath 0 0 $size ($radius * $scale)
    $g.FillPath($brush, $path)
    $brush.Dispose(); $path.Dispose(); $scaled.Dispose(); $g.Dispose()
    $out
}

$big = New-Icon 512
$big.Save($PngOut, [System.Drawing.Imaging.ImageFormat]::Png)
$big.Dispose()

# An .ico of PNG images at every size Windows asks for, from 16 px up to 256 px.
$sizes = 16, 20, 24, 32, 40, 48, 64, 96, 128, 256
$blobs = foreach ($s in $sizes) {
    $bmp = New-Icon $s
    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    , $ms.ToArray()
}
$fs = [System.IO.File]::Create($IcoOut)
$w = New-Object System.IO.BinaryWriter $fs
$w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $s = $sizes[$i]; $len = $blobs[$i].Length
    $dim = if ($s -ge 256) { 0 } else { $s }
    $w.Write([byte]$dim); $w.Write([byte]$dim); $w.Write([byte]0); $w.Write([byte]0)
    $w.Write([uint16]1); $w.Write([uint16]32); $w.Write([uint32]$len); $w.Write([uint32]$offset)
    $offset += $len
}
foreach ($b in $blobs) { $w.Write($b) }
$w.Dispose(); $fs.Dispose()
$src.Dispose()
"wrote $PngOut and $IcoOut"
