# Dependencies

## Required for all development

- Windows 10/11
- .NET 8 SDK
- CMake 3.21+
- Visual Studio 2022 Build Tools with C++ support

## Required for the custom backend

- NVIDIA GPU with CUDA support
- NVIDIA CUDA Toolkit 13.x or a compatible installed toolkit
- CUDA libraries used by the custom backend build:
  - `cudart`
  - `nppc`
  - `nppial`
  - `nppif`
  - `nppig`
  - `nppicc`
  - `nppidei`
  - `nppist`
- Windows Imaging Component via `windowscodecs.lib`
- COM support via `ole32.lib`

## Optional for the CUVI backend

- A local CUVI SDK install
- Environment variables:
  - `CUVI_ROOT`: CUVI SDK root directory
  - `CUVI_PATH`: CUVI runtime `bin` directory

Recommended Windows setup:

```powershell
setx CUVI_ROOT "D:\Development\Tools\cuvi\2.0.2.windows.x64"
setx CUVI_PATH "D:\Development\Tools\cuvi\2.0.2.windows.x64\bin"
```

Notes:

- `setx` persists these variables at the user scope for future terminals and future VS Code launches
- after running `setx`, restart VS Code or open a new shell before building or launching the app
- keep the CUVI SDK outside the repository and point `CUVI_ROOT`/`CUVI_PATH` at that local install
- do not commit machine-specific path files; if you want a convenience setup script, keep it in an untracked file such as `scripts/Set-DevEnvironment.local.ps1`, which is ignored by this repo

CUVI is used for:

- building the `CUVI` native backend
- running backend comparisons against the custom backend
- CUVI smoke, quality, and performance test scripts
- Ollama-based CUVI-vs-custom quality evaluation

Current limitation:

- CUVI focus stacking is usable in this repo
- CUVI alignment is not currently relied on in production flow because isolated ECC probing showed process crashes for multiple grayscale input modes on the local test dataset
- the separate investigation script for this is `tests/Test-CuviAlignmentProbe.ps1`

The CUVI SDK and runtime are not redistributed by this repository.

## Optional for tests and evaluation

- Local image sets under `tests/images/`
- PowerShell 7 for `tests/Test-QualityEval.ps1`
- A local model-review provider:
  - `llama.cpp` server exposing an OpenAI-compatible API, recommended default
  - or Ollama running locally on `http://localhost:11434`
  - or another OpenAI-compatible endpoint
- A local vision-capable model such as `gemma3:12b`, `gemma4:4b`, or `minicpm-v:latest`
- ImageMagick if you want PSNR/SSIM comparisons in the comparison and quality scripts

### llama.cpp setup example

Recommended default provider for the app:

- `llama.cpp` `llama-server` running with an OpenAI-compatible endpoint, typically `http://127.0.0.1:8080/v1`

If `llama.cpp` is not already installed, download or build it separately and make `llama-server` available on your `PATH`, or store its full path in the app Settings tab.

You can reuse local Ollama-downloaded models because the model blobs under `C:\Users\<user>\.ollama\models\blobs\` are GGUF files.

Typical workflow:

1. Copy the GGUF model blob from the local Ollama store into a dedicated llama.cpp models folder and rename it with a `.gguf` extension.
2. For multimodal models such as `minicpm-v`, also copy the projector blob required by llama.cpp multimodal builds.
3. Launch `llama-server` against that model and point FoStack at the resulting OpenAI-compatible base URL.

Example launch shape:

```powershell
llama-server --model D:\Models\minicpm-v.gguf --mmproj D:\Models\minicpm-v-mmproj.gguf --host 127.0.0.1 --port 8080
```

Example FoStack provider settings:

- Provider: `llama.cpp server`
- Base URL: `http://127.0.0.1:8080/v1`
- Model: the model id reported by `GET /v1/models`

FoStack's Settings refresh now validates the local `llama.cpp` setup by checking:

- whether `llama-server` is discoverable on `PATH` or at the configured explicit path
- whether the configured model directory exists and contains `.gguf` files
- whether local Ollama manifests and blob files are present for potential reuse
- whether the running server is returning models for the selected `/v1` endpoint

The repo includes a reference setup script example at `scripts/Setup-LlamaCpp.example.ps1`.

### OpenAI-compatible endpoint example

FoStack can also call generic OpenAI-compatible endpoints for curation, merged-output review, and experimental tuning evaluation.

Example environment setup:

```powershell
setx OPENAI_API_KEY "replace-with-your-api-key"
```

Example FoStack provider settings:

- Provider: `OpenAI-compatible endpoint`
- Base URL: your endpoint root ending in `/v1`
- API key env var: `OPENAI_API_KEY`

### Ollama fallback example

Ollama remains supported as a fallback provider.

Example FoStack provider settings:

- Provider: `Ollama`
- Base URL: `http://localhost:11434`
- Model: `minicpm-v:latest`, `gemma3:4b`, or another installed vision-capable model

## Current build/test matrix

- `CUSTOM` build: supported without CUVI
- `CUVI` build: requires `CUVI_ROOT`
- WPF app launch with custom backend: supported after staging `FocusStacker.Native.dll`
- WPF app launch with CUVI backend: requires staging both `FocusStacker.Native.dll` and `cuvi64_202.dll`
- Smoke/quality/performance scripts: require local test images