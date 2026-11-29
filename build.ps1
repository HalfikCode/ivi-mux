# Builds dist\IVI MUX.exe with the Windows built-in C# compiler (.NET Framework 4.x).
# ffmpeg.exe from vendor\ffmpeg is gzip-compressed and embedded as a resource.
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$csc  = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$obj  = Join-Path $root 'obj'
$dist = Join-Path $root 'dist'
$ff   = Join-Path $root 'vendor\ffmpeg\ffmpeg.exe'
$ico  = Join-Path $root 'assets\app.ico'

if (-not (Test-Path $ff))  { throw "Missing $ff - build FFmpeg first (tools/build-ffmpeg.sh)." }
if (-not (Test-Path $ico)) { & (Join-Path $root 'tools\make-icon.ps1') }
New-Item -ItemType Directory -Force $obj, $dist | Out-Null

$gz = Join-Path $obj 'ffmpeg.exe.gz'
$src = [IO.File]::OpenRead($ff)
$dst = [IO.File]::Create($gz)
$zip = New-Object IO.Compression.GZipStream($dst, [IO.Compression.CompressionLevel]::Optimal)
$src.CopyTo($zip); $zip.Dispose(); $dst.Dispose(); $src.Dispose()

$exe = Join-Path $dist 'IVI MUX.exe'
& $csc /nologo /codepage:65001 /target:winexe /optimize+ /platform:anycpu "/out:$exe" `
    "/win32icon:$ico" "/win32manifest:$(Join-Path $root 'src\app.manifest')" `
    "/resource:$gz,ffmpeg.exe.gz" `
    /r:System.dll /r:System.Core.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll `
    (Join-Path $root 'src\*.cs')
if ($LASTEXITCODE -ne 0) { throw "Compilation failed" }

Write-Host ("OK: {0} ({1:N1} MB)" -f $exe, ((Get-Item $exe).Length / 1MB))
