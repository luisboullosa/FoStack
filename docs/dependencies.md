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
- Ollama running locally on `http://localhost:11434`
- A local vision-capable Ollama model such as `gemma3:12b` or `minicpm-v:latest`
- ImageMagick if you want PSNR/SSIM comparisons in the comparison and quality scripts

## Current build/test matrix

- `CUSTOM` build: supported without CUVI
- `CUVI` build: requires `CUVI_ROOT`
- WPF app launch with custom backend: supported after staging `FocusStacker.Native.dll`
- WPF app launch with CUVI backend: requires staging both `FocusStacker.Native.dll` and `cuvi64_202.dll`
- Smoke/quality/performance scripts: require local test images