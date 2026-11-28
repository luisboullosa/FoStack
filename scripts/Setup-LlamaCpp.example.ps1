param(
    [string]$LlamaServerPath = "llama-server",
    [string]$ModelPath = "C:\path\to\models\minicpm-v.gguf",
    [string]$MmprojPath = "C:\path\to\models\minicpm-v-mmproj.gguf",
    [int]$Port = 8082
)

$ErrorActionPreference = "Stop"

Write-Host "Example llama.cpp setup for FoStack" -ForegroundColor Cyan
Write-Host ""
Write-Host "1. Copy a GGUF model out of the local Ollama store or place your own GGUF model in a local models folder." -ForegroundColor Yellow
Write-Host "2. If the model is multimodal, also copy the projector GGUF used by llama.cpp." -ForegroundColor Yellow
Write-Host "3. Launch llama-server with an OpenAI-compatible endpoint." -ForegroundColor Yellow
Write-Host ""

$arguments = @(
    "--model", $ModelPath,
    "--host", "127.0.0.1",
    "--port", $Port
)

if (Test-Path $MmprojPath) {
    $arguments += @("--mmproj", $MmprojPath)
}

Write-Host "Command:" -ForegroundColor Green
Write-Host "$LlamaServerPath $($arguments -join ' ')"
Write-Host ""
Write-Host "FoStack settings:" -ForegroundColor Green
Write-Host "- Provider: llama.cpp server"
Write-Host "- Base URL: http://127.0.0.1:$Port/v1"
Write-Host "- Model: choose from the FoStack provider model dropdown after refresh"