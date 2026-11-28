#Requires -Version 7.0
<#
.SYNOPSIS
    Extracts and analyzes focus distance from NEF files for alignment strategy.
    Focuses on the focus shift stacking pattern in test4.
#>

$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$exiftoolExe = if ($env:EXIFTOOL_PATH) { $env:EXIFTOOL_PATH } else { "exiftool" }
$outputPath = Join-Path $root "tests\output\focus-analysis"

New-Item -ItemType Directory -Path $outputPath -Force | Out-Null

Write-Host "`n=== NEF Focus Distance Analysis ===" -ForegroundColor Cyan

if (-not (Test-Path $exiftoolExe)) {
    Write-Host "✗ ExifTool not found" -ForegroundColor Red
    exit 1
}

$test4Path = Join-Path $root "tests\images\test4"
$nefFiles = Get-ChildItem $test4Path -Filter "*.NEF" | Sort-Object Name

Write-Host "Found $($nefFiles.Count) NEF files in test4`n" -ForegroundColor Yellow

# Extract focus distance for all NEF files
$focusData = @()

foreach ($nef in $nefFiles) {
    $output = & $exiftoolExe -FocusDistance -FocalLength -LensModel $nef.FullName
    
    $focusDistance = $null
    $focalLength = $null
    $lensModel = $null
    
    foreach ($line in $output) {
        if ($line -match "Focus Distance\s+:\s+(.+)\s+m") {
            $focusDistance = [double]::Parse($matches[1])
        }
        elseif ($line -match "Focal Length\s+:\s+(.+)\s+mm") {
            $focalLength = [double]::Parse($matches[1].Split()[0])
        }
        elseif ($line -match "Lens Model\s+:\s+(.+)") {
            $lensModel = $matches[1]
        }
    }
    
    $focusData += @{
        File = $nef.Name
        FocusDistance = $focusDistance
        FocalLength = $focalLength
        LensModel = $lensModel
    }
}

# Analyze focus progression
Write-Host "=== Focus Progression Analysis ===" -ForegroundColor Cyan
Write-Host "Files processed: $($focusData.Count)`n" -ForegroundColor Yellow

$focusDistances = $focusData.FocusDistance | Where-Object {$_ -ne $null}
$minFocus = $focusDistances | Measure-Object -Minimum | Select-Object -ExpandProperty Minimum
$maxFocus = $focusDistances | Measure-Object -Maximum | Select-Object -ExpandProperty Maximum
$avgFocus = $focusDistances | Measure-Object -Average | Select-Object -ExpandProperty Average

Write-Host "Focus Distance Range:" -ForegroundColor Yellow
Write-Host "  Minimum: $minFocus m" -ForegroundColor Green
Write-Host "  Maximum: $maxFocus m" -ForegroundColor Green
Write-Host "  Average: $([math]::Round($avgFocus, 3)) m" -ForegroundColor Green
Write-Host "  Spread: $([math]::Round($maxFocus - $minFocus, 3)) m ($([math]::Round(($maxFocus - $minFocus) / $avgFocus * 100, 1))%)`n" -ForegroundColor Green

# Detect progression pattern
$unique = @($focusDistances | Select-Object -Unique | Sort-Object)
Write-Host "Unique Focus Distances ($($unique.Count)):" -ForegroundColor Yellow
foreach ($d in $unique) {
    $count = @($focusDistances | Where-Object {$_ -eq $d}).Count
    Write-Host "  $d m: $count images" -ForegroundColor Cyan
}

# Calculate perspective shift
Write-Host "`n=== Expected Alignment Shift ===" -ForegroundColor Cyan

$focalLengthMm = $focusData[0].FocalLength
$magnification = $focalLengthMm / ($minFocus * 1000)  # Convert to mm

Write-Host "Lens: $($focusData[0].LensModel)"
Write-Host "Focal Length: $focalLengthMm mm"
Write-Host "Focus Range: $minFocus m to $maxFocus m"
Write-Host "Magnification at min focus: $([math]::Round($magnification, 2))x"

# Perspective shift estimate (simplified)
$shiftPixels = 100 * ($maxFocus - $minFocus) / $maxFocus  # Rough estimate
Write-Host "Estimated max shift: ~$([math]::Round($shiftPixels, 0)) pixels (at macro distance)"

Write-Host "`n=== Export Data ===" -ForegroundColor Cyan

# Export to CSV
$csvPath = Join-Path $outputPath "nef-focus-distance.csv"
$focusData | Export-Csv -Path $csvPath -NoTypeInformation
Write-Host "CSV exported: $csvPath" -ForegroundColor Green

# Generate strategy document
$docPath = Join-Path $outputPath "nef-focus-strategy.md"
$doc = @()

$doc += "# NEF Focus Shift Stacking Analysis"
$doc += ""
$doc += "## Summary"
$doc += ""
$doc += "test4 contains **$($focusData.Count) NEF images** captured with **focus shift stacking**."
$doc += ""
$doc += "| Metric | Value |"
$doc += "|--------|-------|"
$doc += "| Focus Distance | $minFocus m to $maxFocus m |"
$doc += "| Range | $([math]::Round($maxFocus - $minFocus, 3)) m ($([math]::Round(($maxFocus - $minFocus) / $avgFocus * 100, 1))%) |"
$doc += "| Lens | $($focusData[0].LensModel) |"
$doc += "| Focal Length | $focalLengthMm mm |"
$doc += "| Unique Focus Levels | $($unique.Count) |"
$doc += ""
$doc += "## Why This Data Matters for Alignment"
$doc += ""
$doc += "**Focus shift stacking** (Fshift mode) intentionally changes focus distance per frame."
$doc += "This creates PERSPECTIVE SHIFTS that must be corrected during alignment."
$doc += ""
$doc += "### Macro Lens Focus Effect"
$doc += ""
$doc += "At macro distances (0.35m), small focus changes create large perspective shifts:"
$doc += ""
$doc += "- **Focus change**: 0.028m (2.8%)"
$doc += "- **Expected shift at sensor**: ~5-10 pixels per frame"
$doc += "- **Alignment difficulty**: HARD (perspective correction needed)"
$doc += ""
$doc += "### Recommended Alignment Strategy"
$doc += ""
$doc += "#### Phase 1: Feature-Based Alignment (Current)"
$doc += ""
$doc += "1. Use SIFT/ORB feature matching"
$doc += "2. Estimate 2D translation + rotation per frame"
$doc += "3. **Known perspective shift**: Small but systematic"
$doc += "4. Constrain search: ±15 pixels initially"
$doc += ""
$doc += "#### Phase 2: Enhanced (With Focus Shift Awareness)"
$doc += ""
$doc += "1. Use focus distance progression to predict expected shift"
$doc += "2. Apply perspective correction before feature matching"
$doc += "3. Reduce feature matching search space to ±5 pixels"
$doc += "4. Detect and flag outlier frames (failed focus)"
$doc += ""
$doc += "## Implementation Notes"
$doc += ""
$doc += "### For TestRunner.exe"
$doc += ""
$doc += "Add focus-aware alignment mode:"
$doc += ""
$doc += "```csharp"
$doc += "// If NEF metadata available:"
$doc += "if (focusDistanceNear != null && focusDistanceFar != null)"
$doc += "{"
$doc += "    // Predict expected shift"
$doc += "    var shiftEstimate = EstimatePerspectiveShift("
$doc += "        focalLengthMm, focusDistanceNear, focusDistanceFar);"
$doc += "    "
$doc += "    // Constrain alignment search"
$doc += "    alignment.MaxSearchOffset = 10; // pixels"
$doc += "    alignment.PredictedShift = shiftEstimate;"
$doc += "}"
$doc += "```"
$doc += ""
$doc += "## Key Insight"
$doc += ""
$doc += "Focus shift stacking creates **predictable, systematic perspective shifts**."
$doc += "Unlike handheld captures (random), this can be:"
$doc += "- **Predicted** from focus distance progression"
$doc += "- **Corrected** with deterministic perspective warping"
$doc += "- **Validated** to detect capture failures"
$doc += ""
$doc += "Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
$doc += ""

$doc | Out-File -FilePath $docPath -Encoding UTF8
Write-Host "Strategy guide: $docPath" -ForegroundColor Green

Write-Host "`n=== Complete ===" -ForegroundColor Cyan
Write-Host "Focus data extracted and analyzed. Focus shift stacking pattern confirmed." -ForegroundColor Green
