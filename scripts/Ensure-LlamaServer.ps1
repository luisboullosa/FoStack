param(
    [int]$Port = 8082,
    [string]$ServerPath = "D:\Tools\llama.cpp-cuda\build-cuda\bin\Release\llama-server.exe",
    [string]$ModelPath = "D:\Models\MiniCPM-V-4\ggml-model-Q5_K_M.gguf",
    [string]$MmprojPath = "D:\Models\MiniCPM-V-4\mmproj-model-f16.gguf",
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

if (-not (Test-Path $ServerPath)) {
    throw "llama-server.exe not found at $ServerPath"
}

if (-not (Test-Path $ModelPath)) {
    throw "Model GGUF not found at $ModelPath"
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

if (Test-Path $MmprojPath) {
    $llamaArgs += @("--mmproj", $MmprojPath)
}

Start-Process -FilePath $ServerPath -ArgumentList $llamaArgs -WindowStyle Minimized | Out-Null

$deadline = (Get-Date).AddSeconds($ReadyTimeoutSeconds)
while ((Get-Date) -lt $deadline) {
    if (Test-EvalEndpointReady -Url $modelsUrl) {
        Write-Host "llama.cpp server ready at $modelsUrl" -ForegroundColor Green
        exit 0
    }
    Start-Sleep -Milliseconds 500
}

throw "llama.cpp server did not become ready on port $Port within $ReadyTimeoutSeconds seconds"
