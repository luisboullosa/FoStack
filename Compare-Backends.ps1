<#
.SYNOPSIS
    Compare CUVI vs Custom (NPP+CUDA) focus stacking backends.

.DESCRIPTION
    Builds both backends, runs the same focus stacking job through each,
    and reports wall-clock time, output file size, and (if ImageMagick is
    available) PSNR/SSIM quality metrics between the two results.

.PARAMETER InputDir
    Directory containing the input images (TIFF/DNG/JPEG).

.PARAMETER OutputDir
    Directory for comparison output files. Created if it doesn't exist.

.PARAMETER Align
    Whether to enable alignment before stacking.

.EXAMPLE
    .\Compare-Backends.ps1 -InputDir .\tests\images\test1 -OutputDir .\artifacts\compare
#>
param(
    [Parameter(Mandatory)][string]$InputDir,
    [string]$OutputDir = "$PSScriptRoot\artifacts\compare",
    [switch]$Align
)

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot

function Resolve-CuviBinPath {
    if ($env:CUVI_PATH -and (Test-Path $env:CUVI_PATH)) {
        return $env:CUVI_PATH
    }

    if ($env:CUVI_ROOT) {
        $candidate = Join-Path $env:CUVI_ROOT "bin"
        if (Test-Path $candidate) {
            return $candidate
        }
    }

    return $null
}

function Stage-CuviRuntime([string]$destinationDir) {
    $cuviBin = Resolve-CuviBinPath
    if (-not $cuviBin) {
        Write-Error "CUVI runtime not found. Set CUVI_PATH to the CUVI bin directory or CUVI_ROOT to the SDK root."
        return
    }

    $cuviDll = Join-Path $cuviBin "cuvi64_202.dll"
    if (-not (Test-Path $cuviDll)) {
        Write-Error "CUVI runtime DLL not found at $cuviDll."
        return
    }

    $env:PATH = "$cuviBin;$env:PATH"
    Copy-Item $cuviDll $destinationDir -Force
}

# ---------------------------------------------------------------------------
#  Build both backends
# ---------------------------------------------------------------------------
Write-Host "`n=== Building CUVI backend ===" -ForegroundColor Cyan
$cuviRoot = $env:CUVI_ROOT
if ([string]::IsNullOrWhiteSpace($cuviRoot)) { Write-Error "Set CUVI_ROOT to the CUVI SDK install root before running this comparison."; return }
cmake -S "$root\src\FocusStacker.Native" -B "$root\artifacts\native-cuvi" -DFS_BACKEND=CUVI -DCUVI_ROOT="$cuviRoot" 2>&1 | Out-Null
cmake --build "$root\artifacts\native-cuvi" --config Release 2>&1 | Out-Null
$cuviDll = "$root\artifacts\native-cuvi\Release\FocusStacker.Native.dll"
if (-not (Test-Path $cuviDll)) { Write-Error "CUVI backend build failed."; return }

Write-Host "=== Building CUSTOM backend ===" -ForegroundColor Cyan
cmake -S "$root\src\FocusStacker.Native" -B "$root\artifacts\native-custom" -DFS_BACKEND=CUSTOM 2>&1 | Out-Null
cmake --build "$root\artifacts\native-custom" --config Release 2>&1 | Out-Null
$customDll = "$root\artifacts\native-custom\Release\FocusStacker.Native.dll"
if (-not (Test-Path $customDll)) { Write-Error "CUSTOM backend build failed."; return }

# ---------------------------------------------------------------------------
#  Prepare manifest
# ---------------------------------------------------------------------------
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null

$images = Get-ChildItem $InputDir -Include *.tif, *.tiff, *.dng, *.jpg, *.jpeg -File
if ($images.Count -lt 2) { Write-Error "Need at least 2 images in $InputDir"; return }

Write-Host "`nFound $($images.Count) images in $InputDir" -ForegroundColor Green

$outputCuvi   = Join-Path $OutputDir "result_cuvi.tif"
$outputCustom = Join-Path $OutputDir "result_custom.tif"

$manifestBase = @{
    inputs          = @($images | ForEach-Object { $_.FullName })
    outputFormat    = "Tiff"
    alignBeforeStack = [bool]$Align
    totalInputBytes = ($images | Measure-Object -Property Length -Sum).Sum
}

$manifestCuvi   = $manifestBase.Clone(); $manifestCuvi["output"]   = $outputCuvi
$manifestCustom = $manifestBase.Clone(); $manifestCustom["output"] = $outputCustom

$manifestCuviPath   = Join-Path $OutputDir "manifest_cuvi.json"
$manifestCustomPath = Join-Path $OutputDir "manifest_custom.json"

$manifestCuvi   | ConvertTo-Json -Depth 3 | Set-Content $manifestCuviPath   -Encoding utf8
$manifestCustom | ConvertTo-Json -Depth 3 | Set-Content $manifestCustomPath -Encoding utf8

# ---------------------------------------------------------------------------
#  Run comparison via a small inline C# harness
# ---------------------------------------------------------------------------
$compareCs = @"
using System;
using System.Runtime.InteropServices;
using System.Text;

class Program
{
    [DllImport("FocusStacker.Native.dll", CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode)]
    static extern int FsBenchmarkRun(string manifestPath, StringBuilder errorBuffer, int errorBufferChars, out double elapsedMs);

    [DllImport("FocusStacker.Native.dll", CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode)]
    static extern int FsGetVersion(StringBuilder buffer, int bufferChars);

    static int Main(string[] args)
    {
        if (args.Length < 1) { Console.Error.WriteLine("Usage: CompareRunner <manifestPath>"); return 1; }

        var vBuf = new StringBuilder(256);
        FsGetVersion(vBuf, vBuf.Capacity);
        Console.WriteLine($"Backend: {vBuf}");

        var eBuf = new StringBuilder(1024);
        int rc = FsBenchmarkRun(args[0], eBuf, eBuf.Capacity, out double ms);

        Console.WriteLine($"Result code: {rc}");
        Console.WriteLine($"Elapsed ms:  {ms:F1}");
        if (eBuf.Length > 0) Console.WriteLine($"Message:     {eBuf}");
        return rc;
    }
}
"@

$runnerDir = Join-Path $OutputDir "runner"
New-Item -ItemType Directory -Path $runnerDir -Force | Out-Null
$compareCs | Set-Content (Join-Path $runnerDir "CompareRunner.cs") -Encoding utf8

# Compile inline harness
$csc = "dotnet-script"  # Fallback: compile as single-file
$runnerCsproj = @"
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net8.0</TargetFramework>
    <AllowUnsafeBlocks>true</AllowUnsafeBlocks>
  </PropertyGroup>
</Project>
"@
$runnerCsproj | Set-Content (Join-Path $runnerDir "CompareRunner.csproj") -Encoding utf8
Push-Location $runnerDir
dotnet build -c Release --nologo -v q 2>&1 | Out-Null
Pop-Location

$runnerExe = Join-Path $runnerDir "bin\Release\net8.0\CompareRunner.exe"
if (-not (Test-Path $runnerExe)) { Write-Error "Failed to compile comparison runner."; return }

# ---------------------------------------------------------------------------
#  Run CUVI backend
# ---------------------------------------------------------------------------
Write-Host "`n=== Running CUVI backend ===" -ForegroundColor Yellow

# Add CUVI bin to PATH
Stage-CuviRuntime "$runnerDir\bin\Release\net8.0\"
Copy-Item $cuviDll $runnerDir\bin\Release\net8.0\ -Force

$cuviOutput = & $runnerExe $manifestCuviPath 2>&1
Write-Host ($cuviOutput -join "`n")

# ---------------------------------------------------------------------------
#  Run CUSTOM backend
# ---------------------------------------------------------------------------
Write-Host "`n=== Running CUSTOM backend ===" -ForegroundColor Yellow

Copy-Item $customDll $runnerDir\bin\Release\net8.0\FocusStacker.Native.dll -Force

$customOutput = & $runnerExe $manifestCustomPath 2>&1
Write-Host ($customOutput -join "`n")

# ---------------------------------------------------------------------------
#  Quality comparison (if ImageMagick is available)
# ---------------------------------------------------------------------------
Write-Host "`n=== Quality Comparison ===" -ForegroundColor Cyan

if ((Test-Path $outputCuvi) -and (Test-Path $outputCustom))
{
    $cuviSize   = (Get-Item $outputCuvi).Length / 1MB
    $customSize = (Get-Item $outputCustom).Length / 1MB
    Write-Host "CUVI output:   $([math]::Round($cuviSize, 2)) MB"
    Write-Host "Custom output: $([math]::Round($customSize, 2)) MB"

    $magick = Get-Command magick -ErrorAction SilentlyContinue
    if ($magick)
    {
        Write-Host "`nPSNR and SSIM (Custom vs CUVI as reference):"
        $psnr = & magick compare -metric PSNR $outputCuvi $outputCustom null: 2>&1
        Write-Host "  PSNR: $psnr dB"
        $ssim = & magick compare -metric SSIM $outputCuvi $outputCustom null: 2>&1
        Write-Host "  SSIM: $ssim"
    }
    else
    {
        Write-Host "(Install ImageMagick for PSNR/SSIM comparison)" -ForegroundColor DarkGray
    }
}
else
{
    Write-Host "One or both outputs missing — skipping quality comparison."
}

Write-Host "`n=== Done ===" -ForegroundColor Green
