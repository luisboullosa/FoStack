param(
    [int]$Port = 8082,
    [string]$ServerPath = $(if ($env:LLAMA_SERVER_PATH) { $env:LLAMA_SERVER_PATH } else { "llama-server" }),
    [string]$ModelPath = $env:LLAMA_MODEL_PATH,
    [string]$MmprojPath = $env:LLAMA_MMPROJ_PATH,
    [int]$ReadyTimeoutSeconds = 60
)

$ErrorActionPreference = "Stop"
$modelsUrl = "http://127.0.0.1:$Port/v1/models"

function Test-EvalEndpointReady {
    param([string]$Url)

    try {
        $null = Invoke-RestMethod -Uri $Url -TimeoutSec 2
        return $true
    } catch {
        return $false
    }
}

if (Test-EvalEndpointReady -Url $modelsUrl) {
    Write-Host "llama.cpp server already running at $modelsUrl" -ForegroundColor Green
    exit 0
}

$resolvedServer = if (Test-Path $ServerPath) {
    $ServerPath
} else {
    $cmd = Get-Command $ServerPath -ErrorAction SilentlyContinue
    if ($cmd) { $cmd.Source } else { $null }
}

if ([string]::IsNullOrWhiteSpace($resolvedServer)) {
    throw "llama-server executable not found ('$ServerPath'). Add llama-server to PATH, pass -ServerPath, or set LLAMA_SERVER_PATH."
}

if ([string]::IsNullOrWhiteSpace($ModelPath) -or -not (Test-Path $ModelPath)) {
    throw "Model GGUF not found ('$ModelPath'). Pass -ModelPath or set LLAMA_MODEL_PATH."
}

$listeners = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
if ($listeners) {
    throw "Port $Port is already in use by another process, and the llama endpoint is not responding at $modelsUrl"
}

$llamaArgs = @(
    "--model", $ModelPath,
    "--host", "127.0.0.1",
    "--port", "$Port",
    "--no-warmup"
)

if (-not [string]::IsNullOrWhiteSpace($MmprojPath) -and (Test-Path $MmprojPath)) {
    $llamaArgs += @("--mmproj", $MmprojPath)
}

Start-Process -FilePath $resolvedServer -ArgumentList $llamaArgs -WindowStyle Minimized | Out-Null

$deadline = (Get-Date).AddSeconds($ReadyTimeoutSeconds)
while ((Get-Date) -lt $deadline) {
    if (Test-EvalEndpointReady -Url $modelsUrl) {
        Write-Host "llama.cpp server ready at $modelsUrl" -ForegroundColor Green
        exit 0
    }
    Start-Sleep -Milliseconds 500
}

throw "llama.cpp server did not become ready on port $Port within $ReadyTimeoutSeconds seconds"
