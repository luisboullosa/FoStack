<#
.SYNOPSIS
    Quality test: validates output images exist, are non-zero, and optionally
    computes PSNR/SSIM against a reference image.
.PARAMETER Backend
    CUVI or CUSTOM.
.PARAMETER ReferenceDir
    Optional directory with reference outputs named <setname>.tif.
    If provided, PSNR/SSIM are computed (requires ImageMagick).
#>
param(
    [ValidateSet("CUVI","CUSTOM")][string]$Backend = "CUSTOM",
    [string]$ReferenceDir
)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false
$root     = Split-Path $PSScriptRoot -Parent
$testOut  = "$root\tests\output"
$runner   = "$root\tests\runner"
$imagesRoot = "$root\tests\images"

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
    if (-not $cuviBin) { Write-Error "CUVI runtime not found. Set CUVI_PATH or CUVI_ROOT."; return }
    $cuviDll = Join-Path $cuviBin "cuvi64_202.dll"
    if (-not (Test-Path $cuviDll)) { Write-Error "CUVI runtime DLL not found at $cuviDll."; return }
    $env:PATH = "$cuviBin;$env:PATH"
    Copy-Item $cuviDll "$destinationDir" -Force
}

function Get-TestImages($path) {
    Get-ChildItem $path -File | Where-Object { $_.Extension -in '.tif', '.tiff', '.dng', '.jpg', '.jpeg' }
}

function Get-ImageSets {
    if (-not (Test-Path $imagesRoot)) {
        return @()
    }

    $sets = @()
    $subdirs = Get-ChildItem $imagesRoot -Directory
    foreach ($dir in $subdirs) {
        $count = (Get-TestImages $dir.FullName).Count
        if ($count -ge 2) {
            $sets += [pscustomobject]@{ Name = $dir.Name; FullName = $dir.FullName; ImageCount = $count }
        }
    }

    $rootCount = (Get-TestImages $imagesRoot).Count
    if ($rootCount -ge 2) {
        $sets = @([pscustomobject]@{ Name = "root"; FullName = $imagesRoot; ImageCount = $rootCount }) + $sets
    }

    return $sets
}

$imageSets = Get-ImageSets

if ($imageSets.Count -eq 0) { Write-Error "No usable image sets in tests\images\. Add at least 2 images directly there or in a subfolder."; return }

# Build runner
Push-Location $runner
dotnet build -c Release --nologo -v q 2>&1 | Out-Null
Pop-Location
$runnerBin = "$runner\bin\Release\net8.0-windows"
$runnerExe = "$runnerBin\TestRunner.exe"

# Stage DLL
$dllSrc = "$root\artifacts\native-$($Backend.ToLower())\Release\FocusStacker.Native.dll"
if (-not (Test-Path $dllSrc)) { Write-Error "$Backend DLL not built." ; return }
Copy-Item $dllSrc "$runnerBin\" -Force

if ($Backend -eq "CUVI") {
    Stage-CuviRuntime "$runnerBin\"
}

New-Item -ItemType Directory -Path $testOut -Force | Out-Null
$pass = 0; $fail = 0
$hasMagick = $null -ne (Get-Command magick -ErrorAction SilentlyContinue)

function Invoke-Runner {
    param([string[]]$Arguments)

    try {
        $output = & $runnerExe @Arguments 2>&1 | ForEach-Object { "$_" }
        return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
    } catch {
        return [pscustomobject]@{ ExitCode = 1; Output = @("$_") }
    }
}

function Get-RunnerArgs {
    param([string[]]$BaseArguments)

    if ($Backend -eq "CUVI") {
        return $BaseArguments + @("--max-dimension", "1000")
    }

    return $BaseArguments
}

Write-Host "`n=== Quality Tests ($Backend) ===" -ForegroundColor Yellow

foreach ($set in $imageSets) {
    $imageCount = $set.ImageCount
    if ($imageCount -lt 2) { continue }

    Write-Host "`n  Set: $($set.Name)" -ForegroundColor Cyan

    # Produce TIFF output
    $outTif = "$testOut\quality_$($set.Name).tif"
    if (Test-Path $outTif) { Remove-Item $outTif }
    $result = Invoke-Runner (Get-RunnerArgs -BaseArguments @("smoke", $set.FullName, $outTif))

    if ($result.ExitCode -ne 0) {
        Write-Host "    Stack: FAIL — $($result.Output)" -ForegroundColor Red
        $fail++; continue
    }

    # Check file exists and has reasonable size
    if (-not (Test-Path $outTif)) {
        Write-Host "    Output: FAIL (file missing)" -ForegroundColor Red
        $fail++; continue
    }

    $sizeKB = [math]::Round((Get-Item $outTif).Length / 1KB)
    if ($sizeKB -lt 10) {
        Write-Host "    Output: FAIL (only ${sizeKB}KB — suspiciously small)" -ForegroundColor Red
        $fail++; continue
    }

    Write-Host "    Output: OK (${sizeKB}KB)" -ForegroundColor Green
    $pass++

    # Produce JPEG output
    $outJpg = "$testOut\quality_$($set.Name).jpg"
    if (Test-Path $outJpg) { Remove-Item $outJpg }
    $result = Invoke-Runner (Get-RunnerArgs -BaseArguments @("smoke", $set.FullName, $outJpg))

    if ($result.ExitCode -eq 0 -and (Test-Path $outJpg)) {
        $jpgKB = [math]::Round((Get-Item $outJpg).Length / 1KB)
        Write-Host "    JPEG:   OK (${jpgKB}KB)" -ForegroundColor Green
        $pass++
    } else {
        Write-Host "    JPEG:   FAIL — $($result.Output)" -ForegroundColor Red
        $fail++
    }

    # PSNR/SSIM against reference (if available)
    if ($ReferenceDir -and $hasMagick) {
        $refFile = Join-Path $ReferenceDir "$($set.Name).tif"
        if (Test-Path $refFile) {
            $psnr = & magick compare -metric PSNR $refFile $outTif null: 2>&1
            $ssim = & magick compare -metric SSIM $refFile $outTif null: 2>&1
            Write-Host "    vs Reference: PSNR=$psnr dB  SSIM=$ssim" -ForegroundColor Magenta
        } else {
            Write-Host "    (no reference file $($set.Name).tif found)" -ForegroundColor DarkGray
        }
    }
}

Write-Host "`n--- Results: $pass passed, $fail failed ---" -ForegroundColor $(if ($fail -gt 0) { "Red" } else { "Green" })
exit $fail
