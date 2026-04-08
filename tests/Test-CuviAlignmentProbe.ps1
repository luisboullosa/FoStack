<#
.SYNOPSIS
    Probes CUVI ECC alignment separately from the main stack flow.

.DESCRIPTION
    Runs the CUVI alignment path on isolated image pairs and probe modes so
    vendor ECC/warp behavior can be investigated without re-enabling aligned
    CUVI stacking in the main pipeline.

.PARAMETER ImageDir
    Directory containing at least two images. Defaults to the first image set
    found under tests\images.

.PARAMETER PairCount
    Number of consecutive image pairs to probe. Default: 3.
#>
param(
    [string]$ImageDir,
    [int]$PairCount = 3
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$root = Split-Path $PSScriptRoot -Parent
$runner = "$root\tests\runner"
$imagesRoot = "$root\tests\images"

function Resolve-CuviBinPath {
    if ($env:CUVI_PATH -and (Test-Path $env:CUVI_PATH)) { return $env:CUVI_PATH }
    if ($env:CUVI_ROOT) {
        $candidate = Join-Path $env:CUVI_ROOT 'bin'
        if (Test-Path $candidate) { return $candidate }
    }
    return $null
}

function Get-TestImages($path) {
    Get-ChildItem $path -File | Where-Object { $_.Extension -in '.tif', '.tiff', '.dng', '.jpg', '.jpeg' } | Sort-Object Name
}

if (-not $ImageDir) {
    $firstDir = Get-ChildItem $imagesRoot -Directory | Select-Object -First 1
    if (-not $firstDir) { throw 'No image set found under tests\images.' }
    $ImageDir = $firstDir.FullName
}

$images = Get-TestImages $ImageDir
if ($images.Count -lt 2) { throw "Need at least two images in $ImageDir." }

$cuviBin = Resolve-CuviBinPath
if (-not $cuviBin) { throw 'Set CUVI_PATH or CUVI_ROOT before running the CUVI alignment probe.' }
$cuviDll = Join-Path $cuviBin 'cuvi64_202.dll'
if (-not (Test-Path $cuviDll)) { throw "CUVI runtime DLL not found at $cuviDll." }

Push-Location $runner
dotnet build -c Release --nologo -v q 2>&1 | Out-Null
Pop-Location

$runnerBin = "$runner\bin\Release\net8.0-windows"
$runnerExe = "$runnerBin\TestRunner.exe"
Copy-Item "$root\artifacts\native-cuvi\Release\FocusStacker.Native.dll" "$runnerBin\" -Force
Copy-Item $cuviDll "$runnerBin\" -Force
$env:PATH = "$cuviBin;$env:PATH"

$modes = @(
    @{ Mode = 0; Name = 'color->rgb2gray' },
    @{ Mode = 1; Name = 'direct grayscale 8-bit' },
    @{ Mode = 2; Name = 'direct grayscale keep-depth' },
    @{ Mode = 3; Name = 'color->rgb2gray->32FC1' }
)

$results = @()
$pairsToRun = [Math]::Min($PairCount, $images.Count - 1)

Write-Host "`n=== CUVI Alignment Probe ===" -ForegroundColor Yellow
Write-Host "Image set: $ImageDir" -ForegroundColor Cyan

for ($pairIndex = 0; $pairIndex -lt $pairsToRun; $pairIndex++) {
    $reference = $images[$pairIndex].FullName
    $inputImage = $images[$pairIndex + 1].FullName

    Write-Host "`nPair $($pairIndex + 1): $(Split-Path $reference -Leaf) vs $(Split-Path $inputImage -Leaf)" -ForegroundColor Cyan

    foreach ($mode in $modes) {
        Write-Host -NoNewline "  Mode $($mode.Mode) [$($mode.Name)] ... "
        try {
            $output = & $runnerExe probe-align $reference $inputImage $mode.Mode --max-dimension 1000 2>&1 | ForEach-Object { "$_" }
            $exitCode = $LASTEXITCODE
        } catch {
            $output = @("$_")
            $exitCode = 1
        }

        if ($exitCode -eq 0) {
            Write-Host 'PASS' -ForegroundColor Green
        } else {
            Write-Host "FAIL (exit $exitCode)" -ForegroundColor Red
        }

        $message = ($output -join ' ')
        Write-Host "    $message" -ForegroundColor DarkGray

        $results += [pscustomobject]@{
            Pair = $pairIndex + 1
            Mode = $mode.Mode
            Name = $mode.Name
            ExitCode = $exitCode
            Message = $message
        }
    }
}

Write-Host "`n=== Probe Summary ===" -ForegroundColor Yellow
$results | Select-Object Pair, Mode, Name, ExitCode | Format-Table -AutoSize

$failures = ($results | Where-Object { $_.ExitCode -ne 0 }).Count
exit $failures