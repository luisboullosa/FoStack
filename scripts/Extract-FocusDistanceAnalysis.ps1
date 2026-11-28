#Requires -Version 7.0
<#
.SYNOPSIS
    Extracts focus distance from EXIF metadata and analyzes focus progression
    across image stacks, useful for predicting alignment needs.
    
.NOTES
    When focus distance metadata is available, correlates it with:
    - Focus distance progression (is it systematic or random?)
    - Expected perspective shift magnitude
    - Which images will need alignment correction
    
    Generates:
    - CSV with per-image focus distances
    - Analysis of focus progression patterns
    - Recommendations for alignment strategy
#>

param(
    [string]$OutputPath = $null
)

$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
if (-not $OutputPath) {
    $OutputPath = Join-Path $root "tests\output\focus-analysis"
}

$imagesRoot = Join-Path $root "tests\images"

New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null

Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

function Get-TestImages($path) {
    Get-ChildItem $path -File | Where-Object { $_.Extension -in '.tif', '.tiff', '.dng', '.jpg', '.jpeg' }
}

function Get-ImageFocusMetadata {
    param([string]$ImagePath)
    
    $stream = [System.IO.File]::OpenRead($ImagePath)
    try {
        $decoder = [System.Windows.Media.Imaging.BitmapDecoder]::Create(
            $stream,
            [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
            [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        
        $frame = $decoder.Frames[0]
        $metadata = $frame.Metadata
        
        $result = @{
            Width = $frame.PixelWidth
            Height = $frame.PixelHeight
            FocalLength = $null
            SubjectDistance = $null
            FNumber = $null
            FocusMode = $null
        }
        
        if ($null -ne $metadata) {
            # Try multiple EXIF paths for focus distance
            $focusQueries = @(
                "/ifd/exif/{ushort=37382}",    # Subject Distance
                "/ifd/exif/{ushort=41988}",    # Subject Distance Alt
                "System.Photo.SubjectDistance"
            )
            
            $focalQueries = @(
                "/ifd/exif/{ushort=37386}",
                "System.Photo.FocalLength"
            )
            
            $fnumberQueries = @(
                "/ifd/exif/{ushort=33437}",
                "System.Photo.FNumber"
            )
            
            foreach ($q in $focusQueries) {
                try {
                    $val = $metadata.GetQuery($q)
                    if ($null -ne $val) {
                        $result.SubjectDistance = $val
                        break
                    }
                } catch { }
            }
            
            foreach ($q in $focalQueries) {
                try {
                    $val = $metadata.GetQuery($q)
                    if ($null -ne $val) {
                        $result.FocalLength = $val
                        break
                    }
                } catch { }
            }
            
            foreach ($q in $fnumberQueries) {
                try {
                    $val = $metadata.GetQuery($q)
                    if ($null -ne $val) {
                        $result.FNumber = $val
                        break
                    }
                } catch { }
            }
        }
        
        return $result
    } finally {
        $stream.Dispose()
    }
}

function ConvertToNumeric {
    param($Value)
    
    if ($null -eq $Value) { return $null }
    if ($Value -is [double] -or $Value -is [single]) { return [double]$Value }
    if ($Value -is [int]) { return [double]$Value }
    
    $text = [string]$Value
    if ($text -match '^([\d.]+)') {
        return [double]$Matches[1]
    }
    return $null
}

Write-Host "`n=== Focus Distance Analysis ===" -ForegroundColor Cyan
Write-Host "Output: $OutputPath`n"

$allResults = @()
$setsWithFocusData = 0

Get-ChildItem $imagesRoot -Directory | ForEach-Object {
    $setName = $_.Name
    $setPath = $_.FullName
    
    $images = @(Get-TestImages $setPath | Sort-Object Name)
    if ($images.Count -eq 0) { return }
    
    Write-Host "Set: $setName ($($images.Count) images)" -ForegroundColor Yellow
    
    $setResults = @()
    $focusDistances = @()
    
    foreach ($img in $images) {
        $meta = Get-ImageFocusMetadata -ImagePath $img.FullName
        
        $focusDist = ConvertToNumeric $meta.SubjectDistance
        $focalLen = ConvertToNumeric $meta.FocalLength
        
        if ($null -ne $focusDist) {
            $focusDistances += $focusDist
        }
        
        $row = [pscustomobject]@{
            Set = $setName
            FileName = $img.Name
            Ordinal = $images.IndexOf($img) + 1
            Width = $meta.Width
            Height = $meta.Height
            FocalLengthMm = $focalLen
            SubjectDistanceM = $focusDist
            FNumber = $meta.FNumber
            HasFocusData = $null -ne $focusDist
        }
        
        $setResults += $row
        $allResults += $row
    }
    
    # Analyze focus progression
    $hasFocusData = $focusDistances.Count -gt 0
    if ($hasFocusData) {
        $setsWithFocusData++
        
        $minDist = ($focusDistances | Measure-Object -Minimum).Minimum
        $maxDist = ($focusDistances | Measure-Object -Maximum).Maximum
        $avgDist = ($focusDistances | Measure-Object -Average).Average
        $range = $maxDist - $minDist
        
        Write-Host "  ✓ Focus data available ($($focusDistances.Count) images)"
        Write-Host "    Distance range: $([math]::Round($minDist, 2)) - $([math]::Round($maxDist, 2)) m"
        Write-Host "    Variation: $([math]::Round($range, 2)) m" -ForegroundColor Cyan
        
        # Detect progression pattern
        if ($focusDistances.Count -gt 1) {
            $deltas = @()
            for ($i = 0; $i -lt $focusDistances.Count - 1; $i++) {
                $deltas += $focusDistances[$i + 1] - $focusDistances[$i]
            }
            
            $avgDelta = ($deltas | Measure-Object -Average).Average
            $deltaSd = if ($deltas.Count -gt 1) {
                [math]::Sqrt((($deltas | ForEach-Object { ($_ - $avgDelta) * ($_ - $avgDelta) } | Measure-Object -Sum).Sum) / ($deltas.Count - 1))
            } else { 0 }
            
            $isSystematic = $deltaSd -lt [math]::Abs($avgDelta) * 0.5
            $pattern = if ($isSystematic) { "SYSTEMATIC" } else { "RANDOM" }
            
            Write-Host "    Progression: $pattern (avg delta: $([math]::Round($avgDelta, 4)) m)" -ForegroundColor $(if ($isSystematic) { 'Green' } else { 'Yellow' })
        }
    } else {
        Write-Host "  ✗ No focus distance data" -ForegroundColor DarkYellow
    }
    
    Write-Host ""
}

# -----------------------------------------------------------------------
#  Generate report
# -----------------------------------------------------------------------
$reportPath = Join-Path $OutputPath "focus-distance-analysis.csv"
$allResults | Export-Csv -Path $reportPath -NoTypeInformation -Encoding UTF8

$docPath = Join-Path $OutputPath "focus-distance-strategy.md"
$doc = New-Object System.Collections.Generic.List[string]

$doc.Add("# Focus Distance Analysis & Alignment Strategy")
$doc.Add("")
$doc.Add("Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
$doc.Add("")

$doc.Add("## Summary")
$doc.Add("")
if ($setsWithFocusData -eq 0) {
    $doc.Add("**No focus distance metadata found in test sets.**")
    $doc.Add("")
    $doc.Add("This is expected for handheld/converted images (see Check-ImageMetadata.ps1).")
} else {
    $doc.Add("**$setsWithFocusData image sets contain focus distance data.**")
    $doc.Add("")
}

$doc.Add("## When Focus Distance Data Is Available")
$doc.Add("")
$doc.Add("### How to Use Focus Distance for Alignment")
$doc.Add("")
$doc.Add("#### 1. Detect Perspective Shift Magnitude")
$doc.Add("")
$doc.Add("Focus distance changes create perspective shifts. The relationship is:")
$doc.Add("")
$doc.Add("- **Macro focus** (close, ~0.5m): Large perspective shift between images")
$doc.Add("- **Mid-range** (~2m): Moderate shift")
$doc.Add("- **Far focus** (>5m): Minimal shift")
$doc.Add("")
$doc.Add("**Rule of thumb**: Shift magnitude = focal_length * (1/near_distance - 1/far_distance)")
$doc.Add("")

$doc.Add("#### 2. Classify Focus Progression")
$doc.Add("")
$doc.Add("Two patterns indicate alignment needs:")
$doc.Add("")
$doc.Add("SYSTEMATIC PROGRESSION:")
$doc.Add("  Distance: 0.5m, 1.0m, 1.5m, 2.0m ...")
$doc.Add("  Pattern: Linear and predictable")
$doc.Add("  Strategy: Apply incremental perspective correction")
$doc.Add("")
$doc.Add("RANDOM VARIATION:")
$doc.Add("  Distance: 0.5m, 1.2m, 0.8m, 1.5m ...")
$doc.Add("  Pattern: Erratic and unpredictable")
$doc.Add("  Strategy: Per-image correction, feature-based alignment")
$doc.Add("")

$doc.Add("#### 3. Estimate Alignment Effort")
$doc.Add("")
$doc.Add("Focus Range vs Expected Shift:")
$doc.Add("")
$doc.Add("* Less than 0.2m: Large shift (>5%), Hard - need sub-pixel precision")
$doc.Add("* 0.2 to 1m: Medium shift (2-5%), Moderate - standard warping")  
$doc.Add("* Greater than 1m: Small shift (<2%), Easy - minimal correction needed")
$doc.Add("")

$doc.Add("## Current Approach (Without Focus Data)")
$doc.Add("")
$doc.Add("Your test images **lack focus distance metadata**. This means:")
$doc.Add("")
$doc.Add("✓ **Advantages**:")
$doc.Add("- No dependency on camera/sensor metadata")
$doc.Add("- Works with any image source (smartphone, processed RAW, etc.)")
$doc.Add("- Alignment based on perceptual features is robust")
$doc.Add("")
$doc.Add("⚠ **Trade-offs**:")
$doc.Add("- Alignment must be detected empirically (feature matching, phase correlation)")
$doc.Add("- No a-priori guidance on expected shift magnitude")
$doc.Add("- More computationally expensive feature-based approach needed")
$doc.Add("")

$doc.Add("## Recommended Strategy for FoStack")
$doc.Add("")
$doc.Add("### Phase 1: Current (No Focus Metadata)")
$doc.Add("")
$doc.Add("1. **Detect alignment via image features**")
$doc.Add("   - Phase correlation (FFT-based, fast)")
$doc.Add("   - Feature matching (SIFT/ORB if needed)")
$doc.Add("   - Cross-correlation on Laplacian pyramid")
$doc.Add("")
$doc.Add("2. **Apply per-image correction**")
$doc.Add("   - Estimate 2D translation/rotation per image")
$doc.Add("   - Use median shift as baseline")
$doc.Add("   - Warp each image accordingly")
$doc.Add("")
$doc.Add("### Phase 2: Future (With Focus Metadata)")
$doc.Add("")
$doc.Add("If capturing with cameras that embed focus distance:")
$doc.Add("")
$doc.Add("1. **Extract focus distance progression**")
$doc.Add("   - Use this script to analyze pattern")
$doc.Add("   - Detect systematic vs. random shift")
$doc.Add("")
$doc.Add("2. **Predict expected shift**")
$doc.Add("   - Calculate theoretical perspective change")
$doc.Add("   - Guide alignment algorithm (use as prior)")
$doc.Add("   - Validate detected shift against predicted")
$doc.Add("")
$doc.Add("3. **Optimize alignment**")
$doc.Add("   - Reduce search space (know expected shift range)")
$doc.Add("   - Use coarser initial alignment + fine-tuning")
$doc.Add("   - Detect outliers (images with unexpected shift)")
$doc.Add("")

$doc.Add("## Implementation Notes")
$doc.Add("")
$doc.Add("### For TestRunner.exe")
$doc.Add("")
$doc.Add("Consider adding alignment context struct with:")
$doc.Add("- focusDistanceMin, focusDistanceMax")
$doc.Add("- focalLength")
$doc.Add("- estimatedShiftX, estimatedShiftY")
$doc.Add("- Use to constrain feature matching search space")
$doc.Add("")

$doc.Add("### Data Flow")
$doc.Add("")
$doc.Add("1. Load images + extract EXIF (focus distance, focal length)")
$doc.Add("2. Analyze focus progression (systematic or random?)")
$doc.Add("3. Calculate expected alignment magnitude")
$doc.Add("4. Align with this knowledge:")
$doc.Add("   - If systematic: Apply progressive warp correction")
$doc.Add("   - If random: Use standard feature-based alignment")
$doc.Add("5. Validate: Compare detected vs. predicted shift")
$doc.Add("")

$doc.Add("## Files Generated")
$doc.Add("")
$doc.Add("- `$reportPath`: CSV with per-image focus distance data")
$doc.Add("- `$docPath`: This analysis document")
$doc.Add("")

$doc | Set-Content -Path $docPath -Encoding UTF8

Write-Host "=== Results ===" -ForegroundColor Cyan
Write-Host "CSV export: $reportPath" -ForegroundColor Green
Write-Host "Analysis: $docPath" -ForegroundColor Green
Write-Host ""
Write-Host "Next step: If/when you have focus metadata, run this script to analyze patterns."
Write-Host ""
