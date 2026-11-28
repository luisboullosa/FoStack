#Requires -Version 7.0
<#
.SYNOPSIS
    Explores EXIF metadata in test images using ExifTool.
    Focuses on depth/focus distance data available in TIFF, DNG, and other formats.
    
.NOTES
    Requires ExifTool (https://exiftool.org/)
    By default uses $env:EXIFTOOL_PATH or `exiftool` on PATH.
    
.PARAMETER ExifToolPath
    Path to exiftool executable (or script). Can be exiftool.exe or perl script.
    Defaults to $env:EXIFTOOL_PATH or `exiftool`.
    
.PARAMETER OutputPath
    Path to save metadata exploration report. Defaults to tests\output\metadata
#>
param(
    [string]$ExifToolPath = $(if ($env:EXIFTOOL_PATH) { $env:EXIFTOOL_PATH } else { "exiftool" }),
    [string]$OutputPath = $null
)

$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
if (-not $OutputPath) {
    $OutputPath = Join-Path $root "tests\output\metadata"
}

if (-not ((Test-Path $ExifToolPath) -or (Test-Path "$ExifToolPath.exe"))) {
    Write-Error "ExifTool not found at $ExifToolPath"
    return
}

$imagesRoot = Join-Path $root "tests\images"
if (-not (Test-Path $imagesRoot)) {
    Write-Error "Test images directory not found at $imagesRoot"
    return
}

New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null

# -----------------------------------------------------------------------
#  Gather all test images
# -----------------------------------------------------------------------
function Get-AllTestImages {
    param([string]$BasePath)
    
    $images = @()
    
    # Images in root
    Get-ChildItem $BasePath -File -Filter "*.tif"  -ErrorAction SilentlyContinue | ForEach-Object { $images += $_ }
    Get-ChildItem $BasePath -File -Filter "*.tiff" -ErrorAction SilentlyContinue | ForEach-Object { $images += $_ }
    Get-ChildItem $BasePath -File -Filter "*.dng"  -ErrorAction SilentlyContinue | ForEach-Object { $images += $_ }
    Get-ChildItem $BasePath -File -Filter "*.jpg"  -ErrorAction SilentlyContinue | ForEach-Object { $images += $_ }
    Get-ChildItem $BasePath -File -Filter "*.jpeg" -ErrorAction SilentlyContinue | ForEach-Object { $images += $_ }
    
    # Images in subdirectories
    Get-ChildItem $BasePath -Directory | ForEach-Object {
        Get-ChildItem $_.FullName -File -Filter "*.tif"  -ErrorAction SilentlyContinue | ForEach-Object { $images += $_ }
        Get-ChildItem $_.FullName -File -Filter "*.tiff" -ErrorAction SilentlyContinue | ForEach-Object { $images += $_ }
        Get-ChildItem $_.FullName -File -Filter "*.dng"  -ErrorAction SilentlyContinue | ForEach-Object { $images += $_ }
        Get-ChildItem $_.FullName -File -Filter "*.jpg"  -ErrorAction SilentlyContinue | ForEach-Object { $images += $_ }
        Get-ChildItem $_.FullName -File -Filter "*.jpeg" -ErrorAction SilentlyContinue | ForEach-Object { $images += $_ }
    }
    
    return $images
}

function Invoke-ExifTool {
    param([string]$ImagePath, [string[]]$Options = @())
    
    try {
        $exePath = if (Test-Path "$ExifToolPath.exe") { "$ExifToolPath.exe" } else { $ExifToolPath }
        
        if ($exePath -like "*.exe") {
            # Windows executable
            $args = @($ImagePath) + $Options
            $output = & $exePath $args 2>&1 | ForEach-Object { "$_" }
        } else {
            # Perl script - invoke with perl
            $args = @($exePath, $ImagePath) + $Options
            $output = & perl $args 2>&1 | ForEach-Object { "$_" }
        }
        
        return [pscustomobject]@{ 
            Success = $LASTEXITCODE -eq 0
            Output = $output
        }
    } catch {
        return [pscustomobject]@{ 
            Success = $false
            Output = @("Error: $_")
        }
    }
}

# -----------------------------------------------------------------------
#  Key metadata fields to look for (depth/focus related)
# -----------------------------------------------------------------------
$focusFields = @(
    "SubjectDistance",
    "FocusDistance",
    "FocalLength",
    "FNumber",
    "FocusMode",
    "AFMode",
    "AutoFocus",
    "Hyperfocal",
    "DepthOfField",
    "LensModel",
    "InternalSerialNumber",
    "DateTimeOriginal",
    "ImageWidth",
    "ImageHeight",
    "ExposureTime",
    "ISO",
    "FocalLengthIn35mmFormat"
)

Write-Host "`n=== Image Metadata Exploration ===" -ForegroundColor Cyan
Write-Host "ExifTool: $ExifToolPath"
Write-Host "Images root: $imagesRoot"
Write-Host "Output: $OutputPath`n"

$allImages = Get-AllTestImages -BasePath $imagesRoot
Write-Host "Found $($allImages.Count) images total`n"

$byFormat = $allImages | Group-Object { [System.IO.Path]::GetExtension($_.Name).ToLower() }

# -----------------------------------------------------------------------
#  Summary by format
# -----------------------------------------------------------------------
Write-Host "=== Distribution by Format ===" -ForegroundColor Yellow
foreach ($group in $byFormat) {
    Write-Host ("  {0}: {1} images" -f $group.Name, $group.Count) -ForegroundColor White
}

# -----------------------------------------------------------------------
#  Sample metadata from each format
# -----------------------------------------------------------------------
Write-Host "`n=== Sample Metadata by Format ===" -ForegroundColor Yellow
$reports = @()

foreach ($format in @(".tif", ".tiff", ".dng", ".jpg", ".jpeg")) {
    $sampleImages = $allImages | Where-Object { [System.IO.Path]::GetExtension($_.Name).ToLower() -eq $format }
    if ($sampleImages.Count -eq 0) {
        continue
    }
    
    $sample = if ($sampleImages -is [array]) { $sampleImages[0] } else { $sampleImages }
    Write-Host "`n  Format: $format"
    Write-Host "  Sample: $($sample.Name) from $($sample.Directory.Name)"
    Write-Host "  Size: $(($sample.Length / 1MB).ToString('F2')) MB"
    
    # Get all metadata
    $allMeta = Invoke-ExifTool -ImagePath $sample.FullName
    if ($allMeta.Success) {
        Write-Host "  Metadata fields available:" -ForegroundColor Green
        
        $metaLines = $allMeta.Output | Where-Object { $_ -match '^[^:]+:\s+' }
        $fieldList = @()
        foreach ($line in $metaLines) {
            $match = [regex]::Match($line, '^(?<field>[^:]+):\s+(?<value>.*)$')
            if ($match.Success) {
                $field = $match.Groups['field'].Value.Trim()
                $value = $match.Groups['value'].Value.Trim()
                
                # Truncate long values
                if ($value.Length -gt 60) {
                    $value = $value.Substring(0, 57) + "..."
                }
                
                $fieldList += @{ Field = $field; Value = $value }
                
                # Highlight focus-related fields
                if ($field -match "(Subject|Focus|Focal|Depth|Hyperfocal|AF)" -or $field -in $focusFields) {
                    Write-Host ("    * {0}: {1}" -f $field, $value) -ForegroundColor Cyan
                }
            }
        }
        
        Write-Host ("    ... ({0} total fields)" -f $fieldList.Count) -ForegroundColor Gray
        
        # Store for report
        $reports += [pscustomobject]@{
            Format = $format
            Sample = $sample.Name
            SetName = $sample.Directory.Name
            TotalFields = $fieldList.Count
            Fields = $fieldList
            RawOutput = $allMeta.Output
        }
    } else {
        Write-Host "  ERROR: Could not extract metadata" -ForegroundColor Red
    }
}

# -----------------------------------------------------------------------
#  Deep dive: Check for focus distance across all image sets
# -----------------------------------------------------------------------
Write-Host "`n=== Focus Distance Availability ===" -ForegroundColor Yellow

$focusDataSummary = @()

Get-ChildItem $imagesRoot -Directory | ForEach-Object {
    $setName = $_.Name
    $setImages = Get-ChildItem $_.FullName -File | Where-Object { 
        $_.Extension -in '.tif', '.tiff', '.dng', '.jpg', '.jpeg' 
    }
    
    if ($setImages.Count -eq 0) {
        return
    }
    
    Write-Host "`n  Set: $setName ($($setImages.Count) images)"
    
    $hasFocusData = 0
    $focusValues = @()
    $focusFields = @()
    
    foreach ($img in $setImages | Select-Object -First 3) {
        $meta = Invoke-ExifTool -ImagePath $img.FullName
        if ($meta.Success) {
            $lines = $meta.Output
            
            # Look for focus/subject distance fields
            $focusLine = $lines | Where-Object { 
                $_ -match "(Subject Distance|Focus Distance|Hyperfocal)" 
            } | Select-Object -First 1
            
            if ($focusLine) {
                $hasFocusData++
                $focusValues += $focusLine
                
                $field = ($focusLine -split ':')[0].Trim()
                if ($field -notin $focusFields) {
                    $focusFields += $field
                }
            }
        }
    }
    
    if ($hasFocusData -gt 0) {
        Write-Host ("    ✓ Focus data found in {0}/{1} sampled images" -f $hasFocusData, [math]::Min(3, $setImages.Count)) -ForegroundColor Green
        foreach ($val in $focusValues | Select-Object -Unique) {
            Write-Host ("      {0}" -f $val.Trim()) -ForegroundColor Cyan
        }
    } else {
        Write-Host ("    ✗ No focus distance metadata found in sampled images") -ForegroundColor DarkYellow
    }
    
    $focusDataSummary += [pscustomobject]@{
        Set = $setName
        ImageCount = $setImages.Count
        FocusDataAvailable = $hasFocusData -gt 0
        SampledFocusCount = $hasFocusData
        Fields = @($focusFields)
    }
}

# -----------------------------------------------------------------------
#  Documentation: What we can use for stacking
# -----------------------------------------------------------------------
$docPath = Join-Path $OutputPath "metadata-exploration.md"
$docLines = New-Object System.Collections.Generic.List[string]

$docLines.Add("# Image Metadata Exploration Report")
$docLines.Add("")
$docLines.Add("Generated: $(Get-Date)")
$docLines.Add("")
$docLines.Add("## Overview")
$docLines.Add("")
$docLines.Add("This report documents the EXIF metadata available in test images,")
$docLines.Add("with focus on depth/focus distance data useful for focus stacking.")
$docLines.Add("")
$docLines.Add("## Metadata Fields Summary")
$docLines.Add("")
$docLines.Add("### By Format")
$docLines.Add("")
foreach ($group in $byFormat) {
    $docLines.Add("- **$($group.Name)**: $($group.Count) images")
}
$docLines.Add("")

$docLines.Add("## Depth/Focus Distance Availability")
$docLines.Add("")
$docLines.Add("| Set | Images | Has Focus Data | Fields |")
$docLines.Add("|-----|--------|----------------|--------|")
foreach ($summary in $focusDataSummary) {
    $fields = if ($summary.Fields.Count -gt 0) { ($summary.Fields -join ", ") } else { "N/A" }
    $hasData = if ($summary.FocusDataAvailable) { "✓ Yes" } else { "✗ No" }
    $docLines.Add("| $($summary.Set) | $($summary.ImageCount) | $hasData | $fields |")
}
$docLines.Add("")

$docLines.Add("## Key Metadata Fields for Focus Stacking")
$docLines.Add("")
$docLines.Add("### Primary Focus Indicators")
$docLines.Add("- **SubjectDistance** / **FocusDistance**: Actual focus distance in meters")
$docLines.Add("- **FocalLength**: Lens focal length in mm (affects depth of field)")
$docLines.Add("- **FNumber**: Aperture f-number (affects depth of field)")
$docLines.Add("")

$docLines.Add("### Supporting Information")
$docLines.Add("- **FocusMode**: Manual vs Auto focus")
$docLines.Add("- **AFMode**: Auto-focus area mode")
$docLines.Add("- **DateTimeOriginal**: Capture timestamp")
$docLines.Add("- **ImageWidth/Height**: Resolution (affects focus map precision)")
$docLines.Add("- **LensModel**: Lens information")
$docLines.Add("")

$docLines.Add("## How Focus Data Could Be Used")
$docLines.Add("")
$docLines.Add("### 1. Focus Stack Depth Prediction")
$docLines.Add("If SubjectDistance varies across images, we can predict:")
$docLines.Add("- Which images are likely in-focus at which scene depths")
$docLines.Add("- Expected transition zones between focus planes")
$docLines.Add("")

$docLines.Add("### 2. Validation & QA")
$docLines.Add("Compare detected focus planes (from Laplacian pyramid) with metadata-indicated focus distances")
$docLines.Add("")

$docLines.Add("### 3. Parameter Tuning")
$docLines.Add("- Use FNumber (aperture) to estimate theoretical depth of field")
$docLines.Add("- Validate focus-energy window size against actual DOF range")
$docLines.Add("")

$docLines.Add("## Technical Notes")
$docLines.Add("")
$docLines.Add("### TIFF Files")
$docLines.Add("- Often preserve EXIF from source (camera originals)")
$docLines.Add("- May lose some metadata if saved without EXIF preservation")
$docLines.Add("- Best source for original focus/capture metadata")
$docLines.Add("")

$docLines.Add("### DNG Files")
$docLines.Add("- Adobe Digital Negative format")
$docLines.Add("- Usually preserves raw demosaicing metadata")
$docLines.Add("- May include original camera EXIF")
$docLines.Add("- Good for understanding raw processing pipeline")
$docLines.Add("")

$docLines.Add("### JPEG Files")
$docLines.Add("- More likely to have complete EXIF if from cameras")
$docLines.Add("- May be compressed/lost if re-exported")
$docLines.Add("")

$docLines.Add("## Recommended Next Steps")
$docLines.Add("")
$docLines.Add("1. **Extract focus distance CSV**: Run ExifTool to extract SubjectDistance from all test sets")
$docLines.Add("2. **Correlate with focus maps**: Compare metadata focus distances with detected focus in stacked output")
$docLines.Add("3. **Build validation dataset**: Use focus metadata to verify stacking algorithm correctness")
$docLines.Add("")

$docLines | Set-Content -Path $docPath -Encoding UTF8

Write-Host "`n=== Summary ===" -ForegroundColor Cyan
Write-Host "Total images scanned: $($allImages.Count)"
Write-Host "Sets with focus metadata: $($focusDataSummary | Where-Object { $_.FocusDataAvailable } | Measure-Object | Select-Object -ExpandProperty Count)"
Write-Host ""
Write-Host "Report saved to: $docPath" -ForegroundColor Green

# -----------------------------------------------------------------------
#  Export sample raw metadata
# -----------------------------------------------------------------------
$allFormats = @(".tif", ".tiff", ".dng", ".jpg", ".jpeg")
foreach ($format in $allFormats) {
    $sample = $allImages | Where-Object { [System.IO.Path]::GetExtension($_.Name).ToLower() -eq $format } | Select-Object -First 1
    if ($sample) {
        $rawPath = Join-Path $OutputPath ("sample-metadata$format.txt")
        $rawMeta = Invoke-ExifTool -ImagePath $sample.FullName
        if ($rawMeta.Success) {
            $rawMeta.Output | Set-Content -Path $rawPath -Encoding UTF8
            Write-Host "  Raw metadata sample ($format): $rawPath" -ForegroundColor Gray
        }
    }
}

Write-Host ""
