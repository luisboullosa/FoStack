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
$root     = Split-Path $PSScriptRoot -Parent
$testOut  = "$root\tests\output"
$runner   = "$root\tests\runner"
$imageSets = Get-ChildItem "$root\tests\images" -Directory

if ($imageSets.Count -eq 0) { Write-Error "No image sets in tests\images\. Add subfolders with ≥2 images."; return }

# Build runner
Push-Location $runner
dotnet build -c Release --nologo -v q 2>&1 | Out-Null
Pop-Location
$runnerExe = "$runner\bin\Release\net8.0\TestRunner.exe"

# Stage DLL
$dllSrc = "$root\artifacts\native-$($Backend.ToLower())\Release\FocusStacker.Native.dll"
if (-not (Test-Path $dllSrc)) { Write-Error "$Backend DLL not built. Run the build task first." ; return }
Copy-Item $dllSrc "$runner\bin\Release\net8.0\" -Force

if ($Backend -eq "CUVI") {
    $env:PATH = "D:\Development\Tools\cuvi\2.0.2.windows.x64\bin;" + $env:PATH
    Copy-Item "D:\Development\Tools\cuvi\2.0.2.windows.x64\bin\cuvi64_202.dll" "$runner\bin\Release\net8.0\" -Force
}

New-Item -ItemType Directory -Path $testOut -Force | Out-Null

Write-Host "`n=== Performance Benchmark ($Backend, $Runs runs per set) ===" -ForegroundColor Yellow

$results = @()
foreach ($set in $imageSets) {
    $imageCount = (Get-ChildItem $set.FullName -Include *.tif,*.tiff,*.dng,*.jpg,*.jpeg -File).Count
    if ($imageCount -lt 2) { Write-Host "  Skipping $($set.Name) — fewer than 2 images" -ForegroundColor DarkGray; continue }

    Write-Host "`n  Set: $($set.Name) ($imageCount images)" -ForegroundColor Cyan
    $times = @()

    for ($i = 1; $i -le $Runs; $i++) {
        $outFile = "$testOut\perf_$($set.Name)_run$i.tif"
        if (Test-Path $outFile) { Remove-Item $outFile }

        $output = & $runnerExe benchmark $set.FullName $outFile 2>&1
        if ($output -match "elapsed=(\d+)ms") {
            $ms = [double]$Matches[1]
            $times += $ms
            Write-Host "    Run $i`: $([math]::Round($ms))ms" -ForegroundColor DarkGray
        } else {
            Write-Host "    Run $i`: FAILED — $output" -ForegroundColor Red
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
