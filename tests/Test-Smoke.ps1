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
$root     = Split-Path $PSScriptRoot -Parent
$testOut  = "$root\tests\output"
$runner   = "$root\tests\runner"
$imageDir = Get-ChildItem "$root\tests\images" -Directory | Select-Object -First 1

# Build runner
Write-Host "`n=== Building test runner ===" -ForegroundColor Cyan
Push-Location $runner
dotnet build -c Release --nologo -v q 2>&1 | Out-Null
Pop-Location
$runnerExe = "$runner\bin\Release\net8.0\TestRunner.exe"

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
    Copy-Item $dllSrc "$runner\bin\Release\net8.0\" -Force

    if ($Backend -eq "CUVI") {
        $env:PATH = "D:\Development\Tools\cuvi\2.0.2.windows.x64\bin;" + $env:PATH
        Copy-Item "D:\Development\Tools\cuvi\2.0.2.windows.x64\bin\cuvi64_202.dll" "$runner\bin\Release\net8.0\" -Force
    }
}
else
{
    # Copy whatever is currently staged for the app
    $appBin = "$root\src\FocusStacker.App\bin\Debug\net8.0-windows"
    if (Test-Path "$appBin\FocusStacker.Native.dll") {
        Copy-Item "$appBin\FocusStacker.Native.dll" "$runner\bin\Release\net8.0\" -Force
    }
}

New-Item -ItemType Directory -Path $testOut -Force | Out-Null
$pass = 0; $fail = 0

function Run-Test($name, $expr) {
    Write-Host -NoNewline "  $name ... "
    try {
        $result = & $expr
        if ($LASTEXITCODE -eq 0) {
            Write-Host "PASS" -ForegroundColor Green
            Write-Host "    $result" -ForegroundColor DarkGray
            $script:pass++
        } else {
            Write-Host "FAIL (exit $LASTEXITCODE)" -ForegroundColor Red
            Write-Host "    $result" -ForegroundColor DarkGray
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

Run-Test "Version" { & $runnerExe version 2>&1 }
Run-Test "Estimate" { & $runnerExe estimate 2>&1 }

if ($imageDir) {
    $outFile = "$testOut\smoke_result.tif"
    if (Test-Path $outFile) { Remove-Item $outFile }
    Run-Test "Stack (no align)" { & $runnerExe smoke $imageDir.FullName $outFile 2>&1 }

    $outFileAlign = "$testOut\smoke_result_aligned.tif"
    if (Test-Path $outFileAlign) { Remove-Item $outFileAlign }
    Run-Test "Stack (with align)" { & $runnerExe smoke $imageDir.FullName $outFileAlign --align 2>&1 }
} else {
    Write-Host "  (skipping stack tests — no image sets in tests\images\)" -ForegroundColor DarkGray
}

Write-Host "`n--- Results: $pass passed, $fail failed ---" -ForegroundColor $(if ($fail -gt 0) { "Red" } else { "Green" })
exit $fail
