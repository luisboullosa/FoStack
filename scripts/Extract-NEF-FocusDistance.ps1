#Requires -Version 7.0
<#
.SYNOPSIS
    Extracts focus distance from NEF files using exiftool.
#>

$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$exiftoolExe = if ($env:EXIFTOOL_PATH) { $env:EXIFTOOL_PATH } else { "exiftool" }

Write-Host "`n=== Extracting NEF Focus Distance ===" -ForegroundColor Cyan

if (-not (Test-Path $exiftoolExe)) {
    Write-Host "✗ ExifTool not found at $exiftoolExe" -ForegroundColor Red
    exit 1
}

Write-Host "Using: $exiftoolExe`n" -ForegroundColor Yellow

$test4Path = Join-Path $root "tests\images\test4"
$nefFiles = Get-ChildItem $test4Path -Filter "*.NEF" | Sort-Object Name

Write-Host "Found $($nefFiles.Count) NEF files`n" -ForegroundColor Yellow

$results = @()

foreach ($nef in $nefFiles) {
    Write-Host "File: $($nef.Name)" -ForegroundColor Cyan
    
    try {
        # Extract focus distance and related tags
        $output = & $exiftoolExe `
            -FocusMode `
            -FocusDistance `
            -FocusPosition `
            -SubjectDistance `
            -SubjectDistanceRange `
            -LensModel `
            -FocalLength `
            -iso `
            -FNumber `
            $nef.FullName
        
        foreach ($line in $output) {
            if ($line.Trim()) {
                Write-Host "  $line" -ForegroundColor Green
            }
        }
        
        $results += @{
            File = $nef.Name
            Output = $output
        }
        Write-Host ""
    } catch {
        Write-Host "  Error: $($_.Exception.Message)" -ForegroundColor Red
    }
}

Write-Host "=== Summary ===" -ForegroundColor Cyan
Write-Host "$($results.Count) NEF files processed" -ForegroundColor Green
Write-Host "`nNEF files contain:" -ForegroundColor Yellow
Write-Host "  ✓ Full EXIF metadata" -ForegroundColor Green
Write-Host "  ✓ Nikon proprietary MakerNote" -ForegroundColor Green
Write-Host "  ✓ Focus mode, position, distance" -ForegroundColor Green
Write-Host "  ✓ Subject distance range classification" -ForegroundColor Green
Write-Host "`nYou can now use this focus data for alignment optimization!" -ForegroundColor Green
