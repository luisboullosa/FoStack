#Requires -Version 7.0
<#
.SYNOPSIS
    Extracts focus distance metadata from NEF (Nikon RAW) files using ExifTool.
    Checks if focus distance data is preserved in original RAW files.
#>

$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$outputPath = Join-Path $root "tests\output\metadata"
$test4Path = Join-Path $root "tests\images\test4"

New-Item -ItemType Directory -Path $outputPath -Force | Out-Null

Write-Host "`n=== NEF Focus Distance Check ===" -ForegroundColor Cyan
Write-Host "Checking Nikon RAW files for focus distance metadata`n"

# ExifTool path
$exiftoolPath = if ($env:EXIFTOOL_DIR) { $env:EXIFTOOL_DIR } else { "exiftool" }
$perlScript = Join-Path $exiftoolPath "exiftool"

# Check if exiftool is available
if (-not (Test-Path $exiftoolPath)) {
    Write-Host "ExifTool not found at $exiftoolPath" -ForegroundColor Red
    exit 1
}

# Find NEF files in test4
$nefFiles = Get-ChildItem $test4Path -File | Where-Object {
    $_.Extension -eq '.NEF'
} | Select-Object -First 5

if (-not $nefFiles) {
    Write-Host "No NEF files found in test4" -ForegroundColor Yellow
    exit 0
}

Write-Host "Found $($nefFiles.Count) NEF files in test4`n"

$results = @()

foreach ($nef in $nefFiles) {
    Write-Host "Extracting metadata from: $($nef.Name)" -ForegroundColor Yellow
    
    try {
        # Try to invoke exiftool using perl
        $output = & perl (Join-Path $exiftoolPath "exiftool") `
            -FocusDistance `
            -FocalLength `
            -LensModel `
            -FNumber `
            -ISO `
            -ShutterSpeed `
            $nef.FullName 2>&1
        
        if ($output -match "error|warning" -and $null -eq $output[0]) {
            Write-Host "  ✗ Could not read metadata" -ForegroundColor Red
            continue
        }
        
        Write-Host "  ✓ Metadata extracted" -ForegroundColor Green
        foreach ($line in $output) {
            if ($line.Trim()) {
                Write-Host "    $line" -ForegroundColor Cyan
            }
        }
        
        $results += @{
            File = $nef.Name
            Data = $output -join "`n"
        }
    } catch {
        Write-Host "  ✗ Error: $($_.Exception.Message)" -ForegroundColor Red
    }
}

# Generate report
Write-Host "`n=== Summary ===" -ForegroundColor Cyan

if ($results.Count -gt 0) {
    Write-Host "✓ Successfully extracted metadata from $($results.Count) NEF file(s)" -ForegroundColor Green
    
    # Check if focus distance found in any
    $hasFocusDistance = $results | Where-Object { $_.Data -match "Focus Distance" }
    
    if ($hasFocusDistance) {
        Write-Host "✓ FOCUS DISTANCE DATA FOUND IN NEF FILES!" -ForegroundColor Green
        Write-Host "   This can be used for alignment strategy optimization." -ForegroundColor Green
    } else {
        Write-Host "✗ Focus distance metadata not found in NEF files" -ForegroundColor Yellow
    }
} else {
    Write-Host "✗ Could not extract metadata from any NEF files" -ForegroundColor Red
}
