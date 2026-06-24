# Generates cpm.ico — a clean flat icon: indigo rounded square with two overlapping window cards.
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File make-icon.ps1
Add-Type -AssemblyName System.Drawing

function New-RoundRect([single]$x,[single]$y,[single]$w,[single]$h,[single]$r) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    $p.AddArc($x,            $y,            $d, $d, 180, 90)
    $p.AddArc($x + $w - $d,  $y,            $d, $d, 270, 90)
    $p.AddArc($x + $w - $d,  $y + $h - $d,  $d, $d,   0, 90)
    $p.AddArc($x,            $y + $h - $d,  $d, $d,  90, 90)
    $p.CloseFigure()
    return $p
}

function New-RoundRectTop([single]$x,[single]$y,[single]$w,[single]$h,[single]$r) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    $p.AddArc($x,           $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddLine($x + $w, $y + $r, $x + $w, $y + $h)
    $p.AddLine($x + $w, $y + $h, $x,      $y + $h)
    $p.CloseFigure()
    return $p
}

$size = 256
$bmp  = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$g    = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.Clear([System.Drawing.Color]::Transparent)

# 背景：圆角方块 + 竖向渐变（靛蓝）
$bg     = New-RoundRect 8 8 240 240 52
$bgRect = New-Object System.Drawing.Rectangle(8, 8, 240, 240)
$grad   = New-Object System.Drawing.Drawing2D.LinearGradientBrush($bgRect,
            [System.Drawing.Color]::FromArgb(255,124,131,253),
            [System.Drawing.Color]::FromArgb(255, 79, 70,229), 90)
$g.FillPath($grad, $bg)

# 后窗卡片（半透明白，向左上偏移）
$back  = New-RoundRect 58 66 116 96 18
$g.FillPath((New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(125,255,255,255))), $back)

# 前窗卡片（纯白）+ 标题栏（深靛蓝）
$front = New-RoundRect 92 96 116 96 18
$g.FillPath((New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)), $front)
$bar   = New-RoundRectTop 92 96 116 30 18
$g.FillPath((New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255,67,56,202))), $bar)

# 标题栏上两个小圆点
$g.FillEllipse((New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255,255,255,255))), 104, 106, 10, 10)
$g.FillEllipse((New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(160,255,255,255))), 120, 106, 10, 10)

# 前窗卡片内两行“列表项”
$rowBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255,79,70,229))
$g.FillPath($rowBrush, (New-RoundRect 104 140 88 12 6))
$g.FillPath((New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(120,79,70,229))), (New-RoundRect 104 162 70 12 6))

$g.Dispose()

# 转 PNG 字节
$ms = New-Object System.IO.MemoryStream
$bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
$png = $ms.ToArray()
$ms.Dispose(); $bmp.Dispose()

# 写 ICO（内嵌单张 256x256 PNG，Vista+ 支持，会自动缩放到各尺寸）
# tools/ 的上一级是仓库根，图标输出到 assets\cpm.ico
$repoRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$out = Join-Path $repoRoot 'assets\cpm.ico'
$fs  = [System.IO.File]::Create($out)
$bw  = New-Object System.IO.BinaryWriter($fs)
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]1)   # ICONDIR: reserved, type=icon, count=1
$bw.Write([byte]0); $bw.Write([byte]0)                              # 0,0 => 256x256
$bw.Write([byte]0); $bw.Write([byte]0)                              # colors, reserved
$bw.Write([uint16]1); $bw.Write([uint16]32)                         # planes, bpp
$bw.Write([uint32]$png.Length); $bw.Write([uint32]22)              # size, offset
$bw.Write($png)
$bw.Flush(); $fs.Close()
Write-Output ("ICON OK: {0} ({1} bytes)" -f $out, $png.Length)
