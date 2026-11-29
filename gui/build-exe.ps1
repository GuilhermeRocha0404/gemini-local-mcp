$ErrorActionPreference = "Stop"
Push-Location $PSScriptRoot
try {
    $csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
    if (-not (Test-Path -LiteralPath $csc)) {
        throw "C# compiler csc.exe not found at $csc."
    }

    $rootDir = Split-Path -Parent $PSScriptRoot
    $icoPath = Join-Path $PSScriptRoot "gemini-mcp.ico"
    $srcPath = Join-Path $PSScriptRoot "GeminiMCPControl.cs"
    $outExe  = Join-Path $rootDir "GeminiMCPControl.exe"

    # Generate a crisp 64x64 PNG-in-ICO taskbar icon locally
    Add-Type -AssemblyName System.Drawing
    $bmp = New-Object System.Drawing.Bitmap(64, 64)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)

    # Dark rounded background
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $r = 14
    $path.AddArc(2, 2, $r, $r, 180, 90)
    $path.AddArc(62 - $r, 2, $r, $r, 270, 90)
    $path.AddArc(62 - $r, 62 - $r, $r, $r, 0, 90)
    $path.AddArc(2, 62 - $r, $r, $r, 90, 90)
    $path.CloseFigure()

    $bgBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.Point(0, 0)),
        (New-Object System.Drawing.Point(64, 64)),
        [System.Drawing.Color]::FromArgb(255, 17, 24, 39),
        [System.Drawing.Color]::FromArgb(255, 30, 58, 138)
    )
    $g.FillPath($bgBrush, $path)

    $borderPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(255, 56, 189, 248), 2.5)
    $g.DrawPath($borderPen, $path)

    # Center Gemini-style star with cyan-to-emerald gradient
    $star = @(
        (New-Object System.Drawing.PointF(32, 12)),
        (New-Object System.Drawing.PointF(38, 26)),
        (New-Object System.Drawing.PointF(52, 32)),
        (New-Object System.Drawing.PointF(38, 38)),
        (New-Object System.Drawing.PointF(32, 52)),
        (New-Object System.Drawing.PointF(26, 38)),
        (New-Object System.Drawing.PointF(12, 32)),
        (New-Object System.Drawing.PointF(26, 26))
    )
    $starBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.Point(12, 12)),
        (New-Object System.Drawing.Point(52, 52)),
        [System.Drawing.Color]::FromArgb(255, 56, 189, 248),
        [System.Drawing.Color]::FromArgb(255, 16, 185, 129)
    )
    $g.FillPolygon($starBrush, $star)

    $g.Dispose()

    # Wrap PNG payload in a valid Windows ICO container
    $pngStream = New-Object System.IO.MemoryStream
    $bmp.Save($pngStream, [System.Drawing.Imaging.ImageFormat]::Png)
    $pngBytes = $pngStream.ToArray()
    $bmp.Dispose()
    $pngStream.Dispose()

    $icoStream = New-Object System.IO.FileStream($icoPath, [System.IO.FileMode]::Create)
    $bw = New-Object System.IO.BinaryWriter($icoStream)
    $bw.Write([UInt16]0)                   # Reserved
    $bw.Write([UInt16]1)                   # Type = ICO
    $bw.Write([UInt16]1)                   # Image count = 1
    $bw.Write([Byte]64)                    # Width
    $bw.Write([Byte]64)                    # Height
    $bw.Write([Byte]0)                     # ColorCount
    $bw.Write([Byte]0)                     # Reserved
    $bw.Write([UInt16]1)                   # Planes
    $bw.Write([UInt16]32)                  # BitCount
    $bw.Write([UInt32]$pngBytes.Length)    # BytesInRes
    $bw.Write([UInt32]22)                  # ImageOffset (6 + 16)
    $bw.Write($pngBytes)
    $bw.Close()
    $icoStream.Close()

    Write-Host "[OK] Icon generated: $icoPath" -ForegroundColor Green

    # Compile native WinForms executable (/target:winexe -> no console window)
    & $csc `
        /nologo `
        /codepage:65001 `
        /target:winexe `
        /optimize+ `
        /win32icon:"$icoPath" `
        /out:"$outExe" `
        /reference:System.dll `
        /reference:System.Drawing.dll `
        /reference:System.Windows.Forms.dll `
        "$srcPath"

    if ($LASTEXITCODE -ne 0) {
        throw "Failed to compile GeminiMCPControl.exe."
    }

    $info = Get-Item -LiteralPath $outExe
    Write-Host "[OK] Executable compiled: $($info.FullName) ($([Math]::Round($info.Length / 1KB, 1)) KB)" -ForegroundColor Green
} finally {
    Pop-Location
}
