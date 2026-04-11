<#
.SYNOPSIS
    Runs both CUVI and CUSTOM backends on every image set and produces
    a side-by-side table of timing and output-size results.
.NOTES
    Requires both backends to be built first.
    Image sets live under tests\images\<setname>\*.
#>
$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false
$root     = Split-Path $PSScriptRoot -Parent
$testOut  = "$root\tests\output"
$runner   = "$root\tests\runner"
$imagesRoot = "$root\tests\images"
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

New-Item -ItemType Directory -Path $testOut -Force | Out-Null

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
    param(
        [string]$BackendName,
        [string[]]$BaseArguments
    )

    # Keep the benchmark resolution consistent across backends.
    return $BaseArguments + @("--max-dimension", "$benchmarkMaxDimension")
}

$backends = @("CUVI","CUSTOM")
$results  = @()

foreach ($set in $imageSets) {
    $imageCount = $set.ImageCount
    if ($imageCount -lt 2) { continue }

    $row = [ordered]@{ Set = $set.Name; Images = $imageCount }

    foreach ($be in $backends) {
        $dllSrc = "$root\artifacts\native-$($be.ToLower())\Release\FocusStacker.Native.dll"
        if (-not (Test-Path $dllSrc)) {
            $row["${be}_ms"]   = "N/A (not built)"
            $row["${be}_size"] = "-"
            continue
        }
        Copy-Item $dllSrc "$runnerBin\" -Force

        if ($be -eq "CUVI") {
            Add-CuviRuntime "$runnerBin\"
        }

        $outFile = "$testOut\compare_${be}_$($set.Name).tif"
        if (Test-Path $outFile) { Remove-Item $outFile }

        $result = Invoke-Runner (Get-RunnerArgs -BackendName $be -BaseArguments @("benchmark", $set.FullName, $outFile))
        if ($result.ExitCode -eq 0) {
            $match = ($result.Output | Select-String -Pattern "elapsed=([\d.]+)ms").Matches | Select-Object -First 1
            $ms = if ($match) { $match.Groups[1].Value } else { "?" }
            $sizeKB = if (Test-Path $outFile) { [math]::Round((Get-Item $outFile).Length / 1KB) } else { 0 }
            $row["${be}_ms"]   = "$ms ms"
            $row["${be}_size"] = "${sizeKB} KB"
        } else {
            $row["${be}_ms"]   = "FAIL"
            $row["${be}_size"] = "-"
        }
    }

    $results += [pscustomobject]$row
}

Write-Host "`n=== Backend Comparison ===" -ForegroundColor Yellow
$results | Format-Table -AutoSize

# PSNR between outputs (if ImageMagick available)
$hasMagick = $null -ne (Get-Command magick -ErrorAction SilentlyContinue)
if ($hasMagick -and ($results | Where-Object { $_.CUVI_ms -ne "N/A (not built)" -and $_.CUVI_ms -ne "FAIL" }).Count -gt 0) {
    Write-Host "=== Cross-Backend PSNR ===" -ForegroundColor Yellow
    foreach ($set in $imageSets) {
        $a = "$testOut\compare_CUVI_$($set.Name).tif"
        $b = "$testOut\compare_CUSTOM_$($set.Name).tif"
        if ((Test-Path $a) -and (Test-Path $b)) {
            $psnr = & magick compare -metric PSNR $a $b null: 2>&1
            Write-Host "  $($set.Name): PSNR = $psnr dB"
        }
    }
}
