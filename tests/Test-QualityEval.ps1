#Requires -Version 7.0
<#
.SYNOPSIS
    Uses a local Llama.cpp vision model (gemma3:12b) to evaluate focus-
    stacking output quality, comparing CUVI (reference) and Custom
    backend results. Provides structured feedback useful for
    parameter tuning of the custom pipeline.
.NOTES
    Requires:
      - PowerShell 7+ (pwsh)
      - Llama.cpp running locally on port 8082 with a vision model
      - Both backends built (artifacts\native-cuvi, artifacts\native-custom)
      - Image sets under tests\images\<setname>\
    Usage:
      .\Test-QualityEval.ps1 [-Model gemma3:12b] [-MaxTokens 2048]
#>
param(
    [string]$Model     = "gemma3:12b",
    [int]   $MaxTokens = 2048
)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false
$root       = Split-Path $PSScriptRoot -Parent
$evalOut    = "$root\tests\output\eval"
$runner     = "$root\tests\runner"
$imagesRoot = "$root\tests\images"
$llamaCppUrl = "http://127.0.0.1:8082/v1"
$benchmarkMaxDimension = 1000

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

function Add-CuviRuntime([string]$destinationDir) {
    $cuviBin = Resolve-CuviBinPath
    if (-not $cuviBin) { Write-Error "CUVI runtime not found. Set CUVI_PATH or CUVI_ROOT."; return }
    $cuviDll = Join-Path $cuviBin "cuvi64_202.dll"
    if (-not (Test-Path $cuviDll)) { Write-Error "CUVI runtime DLL not found at $cuviDll."; return }
    $env:PATH = "$cuviBin;$env:PATH"
    Copy-Item $cuviDll -Destination $destinationDir -Force
}

# -----------------------------------------------------------------------
#  Helpers (shared patterns from other test scripts)
# -----------------------------------------------------------------------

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
    param([string]$BackendName, [string[]]$BaseArguments)

    # Keep the evaluation resolution consistent across backends.
    return $BaseArguments + @("--max-dimension", "$benchmarkMaxDimension")
}

# -----------------------------------------------------------------------
#  Image conversion: TIFF → JPEG for Ollama vision input
# -----------------------------------------------------------------------

function Convert-ToJpeg {
    param([string]$TiffPath, [string]$JpegPath, [int]$MaxDimension = 1024)

    Add-Type -AssemblyName PresentationCore
    $stream = [System.IO.File]::OpenRead($TiffPath)
    try {
        $decoder = [System.Windows.Media.Imaging.BitmapDecoder]::Create(
            $stream,
            [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
            [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        $frame = $decoder.Frames[0]

        # Resize if larger than MaxDimension to ensure consistent scale for LLM analysis
        $source = $frame
        $w = $frame.PixelWidth
        $h = $frame.PixelHeight
        if ([Math]::Max($w, $h) -gt $MaxDimension) {
            $scale = $MaxDimension / [Math]::Max($w, $h)
            $transformed = New-Object System.Windows.Media.Imaging.TransformedBitmap(
                $frame,
                (New-Object System.Windows.Media.ScaleTransform($scale, $scale)))
            $source = $transformed
        }

        $encoder = New-Object System.Windows.Media.Imaging.JpegBitmapEncoder
        $encoder.QualityLevel = 95
        $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($source))

        $outStream = [System.IO.File]::Create($JpegPath)
        try {
            $encoder.Save($outStream)
        } finally {
            $outStream.Dispose()
        }
    } finally {
        $stream.Dispose()
    }
}

# -----------------------------------------------------------------------
#  Ollama vision API
# -----------------------------------------------------------------------

function Invoke-LlamaCppVision {
    param(
        [string]   $Prompt,
        [string[]] $ImagePaths,
        [string]   $ModelName = $Model,
        [int]      $MaxTok    = $MaxTokens
    )

    # Build content array with text and images
    $content = @(
        @{
            type = 'text'
            text = $Prompt
        }
    )

    # Encode images as base64 and add to content
    foreach ($imagePath in $ImagePaths) {
        $bytes = [System.IO.File]::ReadAllBytes($imagePath)
        $content += @{
            type = 'image_url'
            image_url = @{
                url = "data:image/jpeg;base64,$([Convert]::ToBase64String($bytes))"
            }
        }
    }

    # Use OpenAI-compatible chat/completions format
    $body = @{
        model = $ModelName
        messages = @(
            @{
                role = 'user'
                content = $content
            }
        )
        max_tokens = $MaxTok
        temperature = 0.3
    } | ConvertTo-Json -Depth 10

    $response = Invoke-RestMethod -Uri "$llamaCppUrl/chat/completions" -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 300

    return $response.choices[0].message.content
}

# -----------------------------------------------------------------------
#  Quality evaluation prompts
# -----------------------------------------------------------------------

$singleImagePrompt = @"
You are an expert computational photography analyst evaluating focus-stacked images.

Analyze this focus-stacked output image for the following quality aspects.
Rate each on a scale of 1-10 and provide specific observations:

1. **Overall Sharpness**: Is the image uniformly sharp across the depth of field?
2. **Haloing / Fringing**: Are there bright or dark halos around edges where focus planes transition?
3. **Blending Smoothness**: Are there visible seams or abrupt transitions between differently-focused regions?
4. **Color Fidelity**: Are colors natural and consistent, or are there color shifts at blend boundaries?
5. **Detail Preservation**: Are fine details (textures, edges) well-preserved or smeared/softened?
6. **Noise / Artifacts**: Any unusual patterns, banding, or noise introduced by the stacking process?

At the end, provide an OVERALL QUALITY SCORE (1-10) and a one-line summary.

Format your response as:
SHARPNESS: <score>/10 - <observation>
HALOING: <score>/10 - <observation>
BLENDING: <score>/10 - <observation>
COLOR: <score>/10 - <observation>
DETAIL: <score>/10 - <observation>
ARTIFACTS: <score>/10 - <observation>
OVERALL: <score>/10 - <summary>
"@

$comparisonPrompt = @"
You are an expert computational photography analyst comparing two focus-stacked images
produced from the same input images but by different algorithms.

Image 1 (REFERENCE): Produced by a commercial GPU focus-stacking library (CUVI).
Image 2 (CUSTOM): Produced by our custom Laplacian pyramid pipeline.

The custom pipeline uses:
- Laplacian pyramid decomposition with Gaussian blur (5x5 kernel)
- Focus energy: sum of abs(Laplacian) in an 11x11 window (radius 5), across RGB channels
- Per-pixel binary selection (no blending/cross-fade) at each pyramid level
- Pyramid levels auto-computed (min dimension > 32)

Compare the two images on these specific aspects. For each, indicate which is better
and describe the difference:

1. **Sharpness**: Which has better overall sharpness? Are there soft regions in the custom output?
2. **Haloing**: Which shows more halo artifacts at focus transitions? Describe where you see them.
3. **Blending Quality**: Which has smoother transitions between focus planes?
4. **Edge Fidelity**: Are edges sharper or more ragged in either output?
5. **Color Consistency**: Any color shifts between the two?
6. **Fine Detail**: Which preserves textures and micro-contrast better?

Then provide ACTIONABLE PARAMETER TUNING SUGGESTIONS for the custom pipeline.
Consider these adjustable parameters:
- Energy window radius (currently 5, giving 11x11 window). Larger = smoother selection but less precise.
- Gaussian blur kernel size (currently 5x5). Affects pyramid smoothing.
- Fusion strategy: currently binary per-pixel. Could add weighted blending or feathering.
- Pyramid minimum dimension (currently 32). Affects number of pyramid levels.

Format your response as:

COMPARISON:
SHARPNESS: <reference|custom|tie> - <observation>
HALOING: <reference|custom|tie> - <observation>
BLENDING: <reference|custom|tie> - <observation>
EDGES: <reference|custom|tie> - <observation>
COLOR: <reference|custom|tie> - <observation>
DETAIL: <reference|custom|tie> - <observation>

REFERENCE_SCORE: <score>/10
CUSTOM_SCORE: <score>/10

PARAMETER_SUGGESTIONS:
- <suggestion 1>
- <suggestion 2>
- ...
"@

# -----------------------------------------------------------------------
#  Main
# -----------------------------------------------------------------------

Write-Host "`n=== Focus Stack Quality Evaluation (Llama.cpp: $Model) ===" -ForegroundColor Cyan

# Verify llama.cpp is reachable
try {
    $null = Invoke-RestMethod -Uri "$llamaCppUrl/models" -TimeoutSec 5
} catch {
    Write-Error "llama.cpp not reachable at $llamaCppUrl. Is it running?"
    return
}

$imageSets = Get-ImageSets
if ($imageSets.Count -eq 0) {
    Write-Error "No usable image sets in tests\images\."
    return
}

# Build runner
Push-Location $runner
dotnet build -c Release --nologo -v q 2>&1 | Out-Null
Pop-Location
$runnerBin = "$runner\bin\Release\net8.0-windows"
$runnerExe = "$runnerBin\TestRunner.exe"

New-Item -ItemType Directory -Path $evalOut -Force | Out-Null

$backends = @("CUVI", "CUSTOM")
$allResults = @()

foreach ($set in $imageSets) {
    Write-Host "`n--- Image Set: $($set.Name) ($($set.ImageCount) images) ---" -ForegroundColor Yellow

    $stackedTiffs = @{}
    $stackedJpegs = @{}

    # Stack with both backends
    foreach ($be in $backends) {
        $dllSrc = "$root\artifacts\native-$($be.ToLower())\Release\FocusStacker.Native.dll"
        if (-not (Test-Path $dllSrc)) {
            Write-Host "  [$be] Not built — skipping" -ForegroundColor DarkYellow
            continue
        }
        Copy-Item $dllSrc -Destination $runnerBin -Force

        if ($be -eq "CUVI") {
            Add-CuviRuntime $runnerBin
        }

        $tiffOut = "$evalOut\eval_${be}_$($set.Name).tif"
        if (Test-Path $tiffOut) { Remove-Item $tiffOut }

        Write-Host "  [$be] Stacking..." -NoNewline
        $result = Invoke-Runner (Get-RunnerArgs -BackendName $be -BaseArguments @("smoke", $set.FullName, $tiffOut))

        if ($result.ExitCode -eq 0 -and (Test-Path $tiffOut)) {
            $sizeKB = [math]::Round((Get-Item $tiffOut).Length / 1KB)
            Write-Host (" OK ($sizeKB KB)") -ForegroundColor Green

            # Convert to JPEG for Ollama vision
            $jpgOut = "$evalOut\eval_${be}_$($set.Name).jpg"
            Convert-ToJpeg -TiffPath $tiffOut -JpegPath $jpgOut
            $stackedTiffs[$be] = $tiffOut
            $stackedJpegs[$be] = $jpgOut
        } else {
            Write-Host " FAILED" -ForegroundColor Red
            $result.Output | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkRed }
        }
    }

    # Individual evaluations
    foreach ($be in $stackedJpegs.Keys) {
        Write-Host "  [$be] Evaluating with $Model..." -NoNewline
        $eval = Invoke-LlamaCppVision -Prompt $singleImagePrompt -ImagePaths @($stackedJpegs[$be])
        Write-Host " done" -ForegroundColor Green

        $evalFile = "$evalOut\eval_${be}_$($set.Name)_single.txt"
        $eval | Out-File -FilePath $evalFile -Encoding utf8

        Write-Host ""
        Write-Host "  [$be] Evaluation:" -ForegroundColor Cyan
        $eval -split "`n" | ForEach-Object { Write-Host "    $_" }

        # Parse overall score
        $scoreMatch = [regex]::Match($eval, 'OVERALL:\s*(\d+)/10')
        $score = if ($scoreMatch.Success) { [int]$scoreMatch.Groups[1].Value } else { $null }

        $allResults += [pscustomobject]@{
            Set      = $set.Name
            Backend  = $be
            Score    = $score
            EvalFile = $evalFile
        }
    }

    # Side-by-side comparison (if both backends produced output)
    if ($stackedJpegs.ContainsKey("CUVI") -and $stackedJpegs.ContainsKey("CUSTOM")) {
        Write-Host "`n  [COMPARISON] Analyzing CUVI vs CUSTOM..." -NoNewline
        $compEval = Invoke-LlamaCppVision `
            -Prompt $comparisonPrompt `
            -ImagePaths @($stackedJpegs["CUVI"], $stackedJpegs["CUSTOM"])
        Write-Host " done" -ForegroundColor Green

        $compFile = "$evalOut\eval_comparison_$($set.Name).txt"
        $compEval | Out-File -FilePath $compFile -Encoding utf8

        Write-Host ""
        Write-Host "  [COMPARISON] CUVI vs CUSTOM:" -ForegroundColor Magenta
        $compEval -split "`n" | ForEach-Object { Write-Host "    $_" }

        # Extract parameter suggestions block
        $sugMatch = [regex]::Match($compEval, 'PARAMETER_SUGGESTIONS:\s*\n((?:- .+\n?)+)', [System.Text.RegularExpressions.RegexOptions]::Multiline)
        if ($sugMatch.Success) {
            $suggestions = $sugMatch.Groups[1].Value.Trim()
            Write-Host ""
            Write-Host "  [TUNING SUGGESTIONS]:" -ForegroundColor Yellow
            $suggestions -split "`n" | ForEach-Object { Write-Host "    $_" -ForegroundColor White }
        }
    }
}

# -----------------------------------------------------------------------
#  Summary table
# -----------------------------------------------------------------------
Write-Host "`n=== Quality Evaluation Summary ===" -ForegroundColor Cyan
$allResults | Format-Table -AutoSize

# Report location
Write-Host "Detailed evaluations saved to: $evalOut" -ForegroundColor DarkGray
Write-Host ""
