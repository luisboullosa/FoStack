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

function Stage-CuviRuntime([string]$destinationDir) {
    $cuviBin = Resolve-CuviBinPath
    if (-not $cuviBin) {
        Write-Error "CUVI runtime not found. Set CUVI_PATH to the CUVI bin directory or CUVI_ROOT to the SDK root."
        return
    }

    $cuviDll = Join-Path $cuviBin "cuvi64_202.dll"
    if (-not (Test-Path $cuviDll)) {
        Write-Error "CUVI runtime DLL not found at $cuviDll."
        return
    }

    $env:PATH = "$cuviBin;$env:PATH"
    Copy-Item $cuviDll $destinationDir -Force
}

function Get-TestImages($path) {
    Get-ChildItem $path -File | Where-Object { $_.Extension -in '.tif', '.tiff', '.dng', '.jpg', '.jpeg' }
}

function Get-DefaultImageDir {
    if (-not (Test-Path $imagesRoot)) {
        return $null
    }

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
        Stage-CuviRuntime "$runnerBin\"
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
    Write-Host "  (skipping stack tests — add local image sets under tests\images\ to exercise end-to-end stacking)" -ForegroundColor DarkGray
}

Write-Host "`n--- Results: $pass passed, $fail failed ---" -ForegroundColor $(if ($fail -gt 0) { "Red" } else { "Green" })
exit $fail
