<#
.SYNOPSIS
    Performance benchmark: runs each image set through the backend and reports timing.
.PARAMETER Backend
    CUVI or CUSTOM.
.PARAMETER Runs
    Number of runs per set for averaging (default: 3).
#>
param(
    [ValidateSet("CUVI","CUSTOM")][string]$Backend = "CUSTOM",
    [int]$Runs = 3
)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false
$root     = Split-Path $PSScriptRoot -Parent
$testOut  = "$root\tests\output"
$runner   = "$root\tests\runner"
$imagesRoot = "$root\tests\images"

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

# Stage DLL
$dllSrc = "$root\artifacts\native-$($Backend.ToLower())\Release\FocusStacker.Native.dll"
if (-not (Test-Path $dllSrc)) { Write-Error "$Backend DLL not built. Run the build task first." ; return }
Copy-Item $dllSrc "$runnerBin\" -Force

if ($Backend -eq "CUVI") {
    Add-CuviRuntime "$runnerBin\"
}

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
    param([string[]]$BaseArguments)

    if ($Backend -eq "CUVI") {
        return $BaseArguments + @("--max-dimension", "1000")
    }

    return $BaseArguments
}

Write-Host "`n=== Performance Benchmark ($Backend, $Runs runs per set) ===" -ForegroundColor Yellow

$results = @()
foreach ($set in $imageSets) {
    $imageCount = $set.ImageCount
    if ($imageCount -lt 2) { Write-Host (("  Skipping {0} - fewer than 2 images" -f $set.Name)) -ForegroundColor DarkGray; continue }

    Write-Host (("`n  Set: {0} ({1} images)" -f $set.Name, $imageCount)) -ForegroundColor Cyan
    $times = @()

    for ($i = 1; $i -le $Runs; $i++) {
        $outFile = "$testOut\perf_$($set.Name)_run$i.tif"
        if (Test-Path $outFile) { Remove-Item $outFile }

        $result = Invoke-Runner (Get-RunnerArgs -BaseArguments @("benchmark", $set.FullName, $outFile))
        $outputText = ($result.Output -join " ")
        $match = [regex]::Match($outputText, 'elapsed=([\d.]+)ms')
        if ($result.ExitCode -eq 0 -and $match.Success) {
            $ms = [double]$match.Groups[1].Value
            $times += $ms
            Write-Host (("    Run {0}: {1}ms" -f $i, [math]::Round($ms))) -ForegroundColor DarkGray
        } else {
            Write-Host (("    Run {0}: FAILED - {1}" -f $i, $outputText)) -ForegroundColor Red
        }
    }

    if ($times.Count -gt 0) {
        $avg = ($times | Measure-Object -Average).Average
        $min = ($times | Measure-Object -Minimum).Minimum
        $max = ($times | Measure-Object -Maximum).Maximum
        Write-Host "    Avg: $([math]::Round($avg))ms  Min: $([math]::Round($min))ms  Max: $([math]::Round($max))ms" -ForegroundColor Green
        $results += [PSCustomObject]@{
            Set = $set.Name; Images = $imageCount; Backend = $Backend
            AvgMs = [math]::Round($avg); MinMs = [math]::Round($min); MaxMs = [math]::Round($max)
        }
    }
}

Write-Host "`n=== Summary ===" -ForegroundColor Yellow
$results | Format-Table -AutoSize
