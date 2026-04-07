<#
.SYNOPSIS
    Runs both CUVI and CUSTOM backends on every image set and produces
    a side-by-side table of timing and output-size results.
.NOTES
    Requires both backends to be built first.
    Image sets live under tests\images\<setname>\*.
#>
$ErrorActionPreference = "Stop"
$root     = Split-Path $PSScriptRoot -Parent
$testOut  = "$root\tests\output"
$runner   = "$root\tests\runner"
$imageSets = Get-ChildItem "$root\tests\images" -Directory

if ($imageSets.Count -eq 0) { Write-Error "No image sets in tests\images\."; return }

# Build runner
Push-Location $runner
dotnet build -c Release --nologo -v q 2>&1 | Out-Null
Pop-Location
$runnerExe = "$runner\bin\Release\net8.0\TestRunner.exe"

New-Item -ItemType Directory -Path $testOut -Force | Out-Null

$backends = @("CUVI","CUSTOM")
$results  = @()

foreach ($set in $imageSets) {
    $imageCount = (Get-ChildItem $set.FullName -Include *.tif,*.tiff,*.dng,*.jpg,*.jpeg -File).Count
    if ($imageCount -lt 2) { continue }

    $row = [ordered]@{ Set = $set.Name; Images = $imageCount }

    foreach ($be in $backends) {
        $dllSrc = "$root\artifacts\native-$($be.ToLower())\Release\FocusStacker.Native.dll"
        if (-not (Test-Path $dllSrc)) {
            $row["${be}_ms"]   = "N/A (not built)"
            $row["${be}_size"] = "-"
            continue
        }
        Copy-Item $dllSrc "$runner\bin\Release\net8.0\" -Force

        if ($be -eq "CUVI") {
            $env:PATH = "D:\Development\Tools\cuvi\2.0.2.windows.x64\bin;" + $env:PATH
            Copy-Item "D:\Development\Tools\cuvi\2.0.2.windows.x64\bin\cuvi64_202.dll" `
                "$runner\bin\Release\net8.0\" -Force
        }

        $outFile = "$testOut\compare_${be}_$($set.Name).tif"
        if (Test-Path $outFile) { Remove-Item $outFile }

        $output = & $runnerExe benchmark $set.FullName $outFile 2>&1
        if ($LASTEXITCODE -eq 0) {
            $ms = ($output | Select-String -Pattern "Elapsed:\s*([\d.]+)").Matches[0].Groups[1].Value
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
