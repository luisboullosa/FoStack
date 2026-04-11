param()

$ErrorActionPreference = 'Stop'

$cuviRootCandidates = @(
    $env:CUVI_ROOT,
    'D:\Development\Tools\cuvi\2.0.2.windows.x64',
    'D:\Tools\cuvi\2.0.2.windows.x64',
    'C:\Development\Tools\cuvi\2.0.2.windows.x64'
) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

$cuviRoot = $cuviRootCandidates |
    Where-Object { Test-Path (Join-Path $_ 'include\cuvi.h') } |
    Select-Object -First 1

if ([string]::IsNullOrWhiteSpace($cuviRoot)) {
    throw 'CUVI SDK not found. Set CUVI_ROOT or install the SDK in a known local tools path.'
}

$cuviBin = if (
    -not [string]::IsNullOrWhiteSpace($env:CUVI_PATH) -and
    (Test-Path (Join-Path $env:CUVI_PATH 'cuvi64_202.dll'))
) {
    $env:CUVI_PATH
} else {
    Join-Path $cuviRoot 'bin'
}

$cuviDll = Join-Path $cuviBin 'cuvi64_202.dll'
if (-not (Test-Path $cuviDll)) {
    throw 'CUVI runtime DLL not found. Set CUVI_PATH to the CUVI bin directory or ensure CUVI_ROOT\bin contains cuvi64_202.dll.'
}

$env:CUVI_ROOT = $cuviRoot
$env:CUVI_PATH = $cuviBin

Write-Host "Using CUVI_ROOT=$cuviRoot"

dotnet build .\FocusStacker.sln
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

if (Test-Path .\artifacts\native-cuvi) {
    Remove-Item .\artifacts\native-cuvi -Recurse -Force
}

cmake -S .\src\FocusStacker.Native -B .\artifacts\native-cuvi -DFS_BACKEND=CUVI "-DCUVI_ROOT=$cuviRoot"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

cmake --build .\artifacts\native-cuvi --config Release
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Copy-Item .\artifacts\native-cuvi\Release\FocusStacker.Native.dll .\src\FocusStacker.App\bin\Debug\net8.0-windows\ -Force
Copy-Item $cuviDll .\src\FocusStacker.App\bin\Debug\net8.0-windows\ -Force