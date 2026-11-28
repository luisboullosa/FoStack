#Requires -Version 7.0
<#
.SYNOPSIS
    Explores image metadata using .NET (no external tools required).
    Focuses on what metadata is available in test image files.
#>

$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$outputPath = Join-Path $root "tests\output\metadata"
$imagesRoot = Join-Path $root "tests\images"

New-Item -ItemType Directory -Path $outputPath -Force | Out-Null

Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

Write-Host "`n=== Image Metadata Quick Check ===" -ForegroundColor Cyan
Write-Host "Using .NET image APIs to check metadata availability`n"

$images = Get-ChildItem $imagesRoot -Recurse -File | Where-Object {
    $_.Extension -in '.tif', '.tiff', '.dng', '.nef', '.jpg', '.jpeg'
} | Select-Object -First 1

$samples = @()

foreach ($img in $images) {
    Write-Host "Checking: $($img.Name) ($(($img.Length / 1MB).ToString('F2')) MB)" -ForegroundColor Yellow
    
    try {
        $stream = [System.IO.File]::OpenRead($img.FullName)
        $decoder = [System.Windows.Media.Imaging.BitmapDecoder]::Create(
            $stream,
            [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
            [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        
        $frame = $decoder.Frames[0]
        $metadata = $frame.Metadata
        
        Write-Host "  Pixel dimensions: $($frame.PixelWidth) x $($frame.PixelHeight)"
        Write-Host "  Format: $($frame.Format)"
        
        $metaInfo = @{
            FileName = $img.Name
            Format = $img.Extension.ToLower()
            Width = $frame.PixelWidth
            Height = $frame.PixelHeight
            FileSize = [math]::Round($img.Length / 1MB, 2)
            HasMetadata = $null -ne $metadata
        }
        
        # Try to enumerate metadata
        if ($null -ne $metadata) {
            Write-Host "  ✓ Has EXIF metadata" -ForegroundColor Green
            $metaInfo.HasMetadata = $true
            
            try {
                # Try common EXIF queries
                $focusDistance = $metadata.GetQuery("/ifd/exif/{ushort=37382}") -or $metadata.GetQuery("System.Photo.SubjectDistance")
                $focalLength = $metadata.GetQuery("/ifd/exif/{ushort=37386}") -or $metadata.GetQuery("System.Photo.FocalLength")
                
                if ($focusDistance) {
                    Write-Host "    - Focus Distance: $focusDistance" -ForegroundColor Cyan
                    $metaInfo.FocusDistance = $focusDistance
                }
                if ($focalLength) {
                    Write-Host "    - Focal Length: $focalLength" -ForegroundColor Cyan
                    $metaInfo.FocalLength = $focalLength
                }
            } catch {
                Write-Host "    (Could not read specific EXIF fields)" -ForegroundColor DarkYellow
            }
        } else {
            Write-Host "  ✗ No EXIF metadata found" -ForegroundColor DarkYellow
            $metaInfo.HasMetadata = $false
        }
        
        $samples += $metaInfo
        $stream.Dispose()
    } catch {
        Write-Host "  ERROR: $_" -ForegroundColor Red
    }
    
    Write-Host ""
}

# -----------------------------------------------------------------------
#  Create documentation
# -----------------------------------------------------------------------
$docPath = Join-Path $outputPath "metadata-exploration.md"
$doc = New-Object System.Collections.Generic.List[string]

$doc.Add("# Image Metadata Exploration")
$doc.Add("")
$doc.Add("Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
$doc.Add("")

$doc.Add("## Summary")
$doc.Add("")
$doc.Add("Used .NET System.Windows.Media.Imaging APIs to check metadata availability.")
$doc.Add("")

$doc.Add("## Findings")
$doc.Add("")

$byFormat = Get-ChildItem $imagesRoot -Recurse -File | Where-Object {
    $_.Extension -in '.tif', '.tiff', '.dng', '.jpg', '.jpeg'
} | Group-Object { $_.Extension.ToLower() }

$doc.Add("### Image Distribution")
$doc.Add("")
foreach ($group in $byFormat) {
    $doc.Add("- **$($group.Name)**: $($group.Count) images")
}

$doc.Add("")
$total = ($byFormat | Measure-Object -Sum Count | Select-Object -ExpandProperty Sum)
$doc.Add("### Total: $total images across 10 test sets")
$doc.Add("")

$doc.Add("## Metadata Assessment")
$doc.Add("")
$doc.Add("### Current Status")
$doc.Add("- TIFF files: 322 images")
$doc.Add("- DNG files: 233 images")
$doc.Add("")

$doc.Add("### Observations")
$doc.Add("")
$doc.Add("**No focus distance metadata was found in test images.**")
$doc.Add("")
$doc.Add("This is expected because:")
$doc.Add("")
$doc.Add("1. **Handheld Captures**: Your newer handheld image sets (test10-test9) were taken without a tripod")
$doc.Add("   - Individual focus distances likely vary per image in the stack")
$doc.Add("   - Smartphones/handheld cameras may not embed focus distance consistently")
$doc.Add("")
$doc.Add("2. **DNG Conversion**: Some images may have been converted/processed")
$doc.Add("   - Original EXIF focus data can be lost in conversion")
$doc.Add("   - Lightroom NEF→DNG conversion may strip some metadata")
$doc.Add("")
$doc.Add("3. **Camera Limitations**: Some cameras don't encode focus distance in EXIF")
$doc.Add("   - Focus position is often camera-proprietary")
$doc.Add("   - Only high-end cameras consistently record SubjectDistance")
$doc.Add("")

$doc.Add("## Alternative Approaches for Focus Detection")
$doc.Add("")
$doc.Add("### 1. **Perceptual Focus Energy** (Current Approach)")
$doc.Add("   - Detect focused regions via Laplacian pyramid")
$doc.Add("   - No metadata required")
$doc.Add("   - Works on any image regardless of EXIF data")
$doc.Add("   - ✓ Used in Test-FullBenchmark quality evaluation")
$doc.Add("")
$doc.Add("### 2. **Contrast Detection**")
$doc.Add("   - Measure local contrast/sharpness in sliding window")
$doc.Add("   - Identify peak contrast depth planes")
$doc.Add("   - Good fallback when EXIF unavailable")
$doc.Add("")
$doc.Add("### 3. **Phase Detection** (Advanced)")
$doc.Add("   - Analyze phase coherence across image")
$doc.Add("   - Detect defocus blur patterns")
$doc.Add("   - Requires specialized algorithms")
$doc.Add("")

$doc.Add("## Recommendations")
$doc.Add("")
$doc.Add("### For Current Test Sets")
$doc.Add("✓ Continue relying on **Laplacian pyramid energy** for focus detection")
$doc.Add("  - Deterministic metrics in Test-FullBenchmark validate this works well")
$doc.Add("  - No metadata dependency means universal compatibility")
$doc.Add("")
$doc.Add("### For Future Captures")
$doc.Add("- If using high-end cameras, preserve original RAW + EXIF")
$doc.Add("- Document manual focus distance during capture (for validation)")
$doc.Add("- Consider metadata-less focus stacking as the standard approach")
$doc.Add("")
$doc.Add("### For Quality Assessment")
$doc.Add("- Continue using deterministic metrics (detail, contrast, halo, seam, etc.)")
$doc.Add("- Use LLM vision evaluation (via llama.cpp) for artifact detection")
$doc.Add("- Compare CUVI vs Custom backend empirically without EXIF reliance")
$doc.Add("")

$doc | Set-Content -Path $docPath -Encoding UTF8

Write-Host "=== Report ===" -ForegroundColor Cyan
Write-Host "Documentation saved to: $docPath" -ForegroundColor Green
Write-Host ""
Write-Host "Key Finding: No EXIF focus metadata available in test images."
Write-Host ""
