# FoStack

FoStack is a Windows focus stacking application with a WPF desktop UI, shared .NET contracts, and a native C++ backend that can be built in two modes:

- `CUSTOM`: a CUDA + NPP Laplacian-pyramid focus-stacking pipeline implemented in this repo
- `CUVI`: a CUVI-backed native pipeline for comparison, benchmarking, and evaluation

## Current implementation

- WPF desktop UI for loading image stacks, configuring merge options, and launching native processing
- Input stack management with validation for TIFF, DNG, and TIFF-derived workflows
- Output selection for TIFF and JPG
- Native diagnostics and runtime estimation in the UI
- Provider-aware local model integration with `llama.cpp` server as the default path, plus Ollama and generic OpenAI-compatible fallback modes
- Side-by-side comparison panel showing a selected input frame against the stacked result after a successful merge
- Custom native backend with GPU upload/download, Gaussian/Laplacian pyramids, weighted accumulation fusion, and WIC-based TIFF/JPG export
- CUVI native backend with optional ECC alignment, CUVI focus stacking, and export for comparison against the custom implementation
- Test scripts for smoke, quality, performance, backend comparison, and local model-based visual evaluation

## Input and output policy

- Preferred v1 inputs: `.dng`, `.tif`, `.tiff`
- NEF workflow: convert to DNG or TIFF before stacking
- Output formats: 16-bit TIFF or JPG selected in the UI

## Dependencies

See [docs/dependencies.md](docs/dependencies.md) for the full dependency matrix.

In short:

- Required for all development: .NET 8 SDK, CMake, Visual Studio 2022 Build Tools with C++
- Required for the custom backend: NVIDIA CUDA Toolkit and a CUDA-capable GPU
- Optional for the CUVI backend: a local CUVI SDK install configured via `CUVI_ROOT` and `CUVI_PATH`
- Optional for evaluation tooling: PowerShell 7, a local model-review provider (`llama.cpp` server recommended, Ollama supported), ImageMagick, and local image sets under `tests/images/`

## Local model providers

FoStack is moving toward a provider-neutral local model workflow for:

- stack curation
- merged-output review
- experimental parameter tuning

Current direction:

- default provider: `llama.cpp` server via an OpenAI-compatible `/v1` endpoint
- fallback provider: Ollama
- additional option: generic OpenAI-compatible endpoints

If you already downloaded local models with Ollama, those blobs are reusable for llama.cpp because the local model blobs are GGUF files. See `docs/dependencies.md` for setup examples.

## Build and run

### Build the managed solution

```powershell
dotnet build .\FocusStacker.sln
```

### Build the custom backend

```powershell
cmake -S .\src\FocusStacker.Native -B .\artifacts\native-custom -DFS_BACKEND=CUSTOM
cmake --build .\artifacts\native-custom --config Release
Copy-Item .\artifacts\native-custom\Release\FocusStacker.Native.dll .\src\FocusStacker.App\bin\Debug\net8.0-windows\ -Force
```

### Build the CUVI backend

Set the environment variables first:

```powershell
$env:CUVI_ROOT = 'C:\path\to\cuvi-sdk'
$env:CUVI_PATH = 'C:\path\to\cuvi-sdk\bin'
```

Then build:

```powershell
cmake -S .\src\FocusStacker.Native -B .\artifacts\native-cuvi -DFS_BACKEND=CUVI -DCUVI_ROOT=$env:CUVI_ROOT
cmake --build .\artifacts\native-cuvi --config Release
Copy-Item .\artifacts\native-cuvi\Release\FocusStacker.Native.dll .\src\FocusStacker.App\bin\Debug\net8.0-windows\ -Force
Copy-Item (Join-Path $env:CUVI_PATH 'cuvi64_202.dll') .\src\FocusStacker.App\bin\Debug\net8.0-windows\ -Force
```

### Launch the app

```powershell
dotnet run --project .\src\FocusStacker.App\FocusStacker.App.csproj
```

Or use the VS Code tasks in [.vscode/tasks.json](.vscode/tasks.json).

## Verification status

- The solution currently builds successfully with `dotnet build .\FocusStacker.sln`
- The custom native backend currently builds successfully with the CMake custom configuration
- End-to-end smoke, quality, performance, and Ollama evaluation scripts require local test image sets under `tests/images/`
- CUVI comparison and CUVI-backed tests additionally require a local CUVI SDK/runtime installation

## Developer note: CUVI alignment

CUVI-backed stacking is currently available for comparison and non-aligned execution, but CUVI alignment remains intentionally disabled in the main integration path.

Reason:

- a separate probe was added to isolate the vendor ECC path from the main stack flow
- on the local `test1` dataset, multiple grayscale/ECC input modes crash inside the CUVI alignment call with an access violation
- a float-converted probe mode avoids the crash but returns a normal CUVI "type not supported" error instead of producing a transform

Current policy:

- `CUVI` without alignment: supported
- `CUVI` with alignment requested: falls back to safe unaligned stacking instead of crashing the process

Related investigation tooling:

- `tests/Test-CuviAlignmentProbe.ps1`
- `tests/runner/Program.cs` via the `probe-align` command

## Repository layout

- `src/FocusStacker.App`: WPF UI and native host service
- `src/FocusStacker.Core`: shared contracts and job models
- `src/FocusStacker.Native`: native backends, image I/O, and CUDA pipeline code
- `tests`: PowerShell-based test and evaluation scripts plus a small .NET test runner
- `docs/workflow.md`: workflow and UI behavior notes
- `docs/performance.md`: performance and estimate notes
- `docs/dependencies.md`: build, runtime, and optional tool dependencies

## Notes for publishing

- The custom backend is implemented in-repo and can be built without CUVI
- The CUVI SDK is proprietary and is intentionally not included in this repository
- Local CUVI runtime binaries and local test images are ignored and should remain local-only unless you have redistribution rights