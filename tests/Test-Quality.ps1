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
$root     = Split-Path $PSScriptRoot -Parent
$testOut  = "$root\tests\output"
$runner   = "$root\tests\runner"
$imageSets = Get-ChildItem "$root\tests\images" -Directory

if ($imageSets.Count -eq 0) { Write-Error "No image sets in tests\images\."; return }

# Build runner
Push-Location $runner
dotnet build -c Release --nologo -v q 2>&1 | Out-Null
Pop-Location
$runnerExe = "$runner\bin\Release\net8.0\TestRunner.exe"

# Stage DLL
$dllSrc = "$root\artifacts\native-$($Backend.ToLower())\Release\FocusStacker.Native.dll"
if (-not (Test-Path $dllSrc)) { Write-Error "$Backend DLL not built." ; return }
Copy-Item $dllSrc "$runner\bin\Release\net8.0\" -Force

if ($Backend -eq "CUVI") {
    $env:PATH = "D:\Development\Tools\cuvi\2.0.2.windows.x64\bin;" + $env:PATH
    Copy-Item "D:\Development\Tools\cuvi\2.0.2.windows.x64\bin\cuvi64_202.dll" "$runner\bin\Release\net8.0\" -Force
}

New-Item -ItemType Directory -Path $testOut -Force | Out-Null
$pass = 0; $fail = 0
$hasMagick = $null -ne (Get-Command magick -ErrorAction SilentlyContinue)

Write-Host "`n=== Quality Tests ($Backend) ===" -ForegroundColor Yellow

foreach ($set in $imageSets) {
    $imageCount = (Get-ChildItem $set.FullName -Include *.tif,*.tiff,*.dng,*.jpg,*.jpeg -File).Count
    if ($imageCount -lt 2) { continue }

    Write-Host "`n  Set: $($set.Name)" -ForegroundColor Cyan

    # Produce TIFF output
    $outTif = "$testOut\quality_$($set.Name).tif"
    if (Test-Path $outTif) { Remove-Item $outTif }
    $output = & $runnerExe smoke $set.FullName $outTif 2>&1

    if ($LASTEXITCODE -ne 0) {
        Write-Host "    Stack: FAIL — $output" -ForegroundColor Red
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
    $output = & $runnerExe smoke $set.FullName $outJpg 2>&1

    if ($LASTEXITCODE -eq 0 -and (Test-Path $outJpg)) {
        $jpgKB = [math]::Round((Get-Item $outJpg).Length / 1KB)
        Write-Host "    JPEG:   OK (${jpgKB}KB)" -ForegroundColor Green
        $pass++
    } else {
        Write-Host "    JPEG:   FAIL — $output" -ForegroundColor Red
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
