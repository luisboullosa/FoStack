<#
.SYNOPSIS
    Basic smoke tests: load DLL, call version/estimate, run a small stack.
.PARAMETER Backend
    CUVI or CUSTOM (default: whichever DLL is currently staged).
#>
param(
    [ValidateSet("CUVI","CUSTOM","Current")][string]$Backend = "Current"
)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false
$root     = Split-Path $PSScriptRoot -Parent
$testOut  = "$root\tests\output"
$runner   = "$root\tests\runner"
$imagesRoot = "$root\tests\images"

function Get-TestImages($path) {
    Get-ChildItem $path -File | Where-Object { $_.Extension -in '.tif', '.tiff', '.dng', '.jpg', '.jpeg' }
}

function Get-DefaultImageDir {
    $imageSets = Get-ChildItem $imagesRoot -Directory
    if ($imageSets.Count -gt 0) {
        return $imageSets[0].FullName
    }

    $rootImages = Get-TestImages $imagesRoot
    if ($rootImages.Count -ge 2) {
        return $imagesRoot
    }

    Write-Error "No usable test images found in tests\images\. Add at least 2 images directly there or place them in a subfolder."
}

$imageDir = Get-DefaultImageDir

# Build runner
Write-Host "`n=== Building test runner ===" -ForegroundColor Cyan
Push-Location $runner
dotnet build -c Release --nologo -v q 2>&1 | Out-Null
Pop-Location
$runnerBin = "$runner\bin\Release\net8.0-windows"
$runnerExe = "$runnerBin\TestRunner.exe"

# Stage backend DLL
if ($Backend -ne "Current")
{
    $dllSrc = if ($Backend -eq "CUVI") {
        "$root\artifacts\native-cuvi\Release\FocusStacker.Native.dll"
    } else {
        "$root\artifacts\native-custom\Release\FocusStacker.Native.dll"
    }

    if (-not (Test-Path $dllSrc)) {
        Write-Error "$Backend backend DLL not found at $dllSrc. Build it first."
        return
    }
    Copy-Item $dllSrc "$runnerBin\" -Force

    if ($Backend -eq "CUVI") {
        $env:PATH = "D:\Development\Tools\cuvi\2.0.2.windows.x64\bin;" + $env:PATH
        Copy-Item "D:\Development\Tools\cuvi\2.0.2.windows.x64\bin\cuvi64_202.dll" "$runnerBin\" -Force
    }
}
else
{
    # Copy whatever is currently staged for the app
    $appBin = "$root\src\FocusStacker.App\bin\Debug\net8.0-windows"
    if (Test-Path "$appBin\FocusStacker.Native.dll") {
        Copy-Item "$appBin\FocusStacker.Native.dll" "$runnerBin\" -Force
    }
}

New-Item -ItemType Directory -Path $testOut -Force | Out-Null
$pass = 0; $fail = 0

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

function Run-Test($name, $expr) {
    Write-Host -NoNewline "  $name ... "
    try {
        $result = & $expr
        if ($result.ExitCode -eq 0) {
            Write-Host "PASS" -ForegroundColor Green
            Write-Host "    $($result.Output)" -ForegroundColor DarkGray
            $script:pass++
        } else {
            Write-Host "FAIL (exit $($result.ExitCode))" -ForegroundColor Red
            Write-Host "    $($result.Output)" -ForegroundColor DarkGray
            $script:fail++
        }
    } catch {
        Write-Host "FAIL (exception)" -ForegroundColor Red
        Write-Host "    $_" -ForegroundColor DarkGray
        $script:fail++
    }
}

# --- Tests ---
Write-Host "`n=== Smoke Tests ===" -ForegroundColor Yellow

Run-Test "Version" { Invoke-Runner @("version") }
Run-Test "Estimate" { Invoke-Runner @("estimate") }

if ($imageDir) {
    $outFile = "$testOut\smoke_result.tif"
    if (Test-Path $outFile) { Remove-Item $outFile }
    Run-Test "Stack (no align)" { Invoke-Runner (Get-RunnerArgs -BaseArguments @("smoke", $imageDir, $outFile)) }

    $outFileAlign = "$testOut\smoke_result_aligned.tif"
    if (Test-Path $outFileAlign) { Remove-Item $outFileAlign }
    Run-Test "Stack (with align)" { Invoke-Runner (Get-RunnerArgs -BaseArguments @("smoke", $imageDir, $outFileAlign, "--align")) }
} else {
    Write-Host "  (skipping stack tests — no image sets in tests\images\)" -ForegroundColor DarkGray
}

Write-Host "`n--- Results: $pass passed, $fail failed ---" -ForegroundColor $(if ($fail -gt 0) { "Red" } else { "Green" })
exit $fail
