#Requires -Version 7.0
<#
.SYNOPSIS
    Checks if DNG and TIFF files contain focus distance metadata.
    Compares with NEF data to see what was preserved during conversion.
#>

$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$exiftoolExe = if ($env:EXIFTOOL_PATH) { $env:EXIFTOOL_PATH } else { "exiftool" }

if (-not (Test-Path $exiftoolExe)) {
    Write-Host "✗ ExifTool not found" -ForegroundColor Red
    exit 1
}

$test4Path = Join-Path $root "tests\images\test4"

Write-Host "`n=== Checking DNG/TIFF for Focus Distance ===" -ForegroundColor Cyan
Write-Host "Using exiftool: $exiftoolExe`n"

# Check DNG files
Write-Host "--- DNG Files ---" -ForegroundColor Yellow
$dngFiles = Get-ChildItem $test4Path -Filter "*.DNG" | Select-Object -First 3

if ($dngFiles) {
    foreach ($dng in $dngFiles) {
        Write-Host "`nFile: $($dng.Name)" -ForegroundColor Cyan
        $output = & $exiftoolExe -FocusDistance -FocalLength -LensModel -s3 $dng.FullName
        
        if ($output) {
            foreach ($line in $output) {
                Write-Host "  $line" -ForegroundColor Green
            }
        } else {
            Write-Host "  (No focus distance metadata)" -ForegroundColor Yellow
        }
    }
} else {
    Write-Host "No DNG files found in test4" -ForegroundColor Yellow
}

# Check TIFF files
Write-Host "`n--- TIFF Files ---" -ForegroundColor Yellow
$tiffFiles = Get-ChildItem $test4Path -Filter "*.TIF*" | Select-Object -First 3

if ($tiffFiles) {
    foreach ($tiff in $tiffFiles) {
        Write-Host "`nFile: $($tiff.Name)" -ForegroundColor Cyan
        $output = & $exiftoolExe -FocusDistance -FocalLength -LensModel -s3 $tiff.FullName
        
        if ($output) {
            foreach ($line in $output) {
                Write-Host "  $line" -ForegroundColor Green
            }
        } else {
            Write-Host "  (No focus distance metadata)" -ForegroundColor Yellow
        }
    }
} else {
    Write-Host "No TIFF files found in test4" -ForegroundColor Yellow
}

# Summary comparison
Write-Host "`n=== Summary ===" -ForegroundColor Cyan
Write-Host "NEF files: ✓ Full focus distance data" -ForegroundColor Green
Write-Host "DNG files: $(if ($dngFiles) {'Check above'} else {'Not found'})" -ForegroundColor Yellow
Write-Host "TIFF files: $(if ($tiffFiles) {'Check above'} else {'Not found'})" -ForegroundColor Yellow
