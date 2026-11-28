# FoStack

[![Platform](https://img.shields.io/badge/platform-Windows%20x64-0078D6)](#prerequisites)
[![.NET](https://img.shields.io/badge/.NET-8.0%20WPF-512BD4)](#architecture)
[![Native](https://img.shields.io/badge/native-C%2B%2B20%20%7C%20CUDA%20%2B%20NPP-76B900)](#gpu-pipeline)
[![License: MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

**FoStack** is a GPU-accelerated Windows focus stacking desktop application built with **.NET 8 (WPF)** and a custom **C++20 / CUDA + NPP** native engine. It merges focus-bracketed macro and product photography stacks (16-bit TIFF / DNG) into a single deep-focus image, with real-time GPU telemetry, a side-by-side comparison viewer, and optional **local Vision LLM** workflows for frame curation and output quality review.

---

## Showcase

### Before & After (Single Frame vs. 62-Frame Stack)

![Before and after vertical wipe comparison](docs/images/before-after.gif)

### 1. Pre-Stack Input Slices (6 of 62 Frames)

Each macro capture has a razor-thin focal plane across the subject:

![Pre-stack input gallery showing 6 of 62 focus-bracketed frames](docs/images/pre-stack-gallery.jpg)

### 2. Desktop Interface

![FoStack WPF desktop interface with side-by-side comparison](docs/images/app-interface.jpg)

### 3. Stacked Result (`CUSTOM` CUDA + NPP Backend)

All 62 16-bit TIFF frames fused on GPU via Laplacian-pyramid weighted accumulation:

![Final focus-stacked macro result produced by FoStack](docs/images/stacked-result.jpg)

---

## Key Features

- **Custom CUDA + NPP Focus-Stacking Engine (`CUSTOM`):** In-repo 16-bit Laplacian-pyramid focus-stacking pipeline with planar float32 GPU buffers, weighted energy accumulation fusion, optional stack-order depth prior, and WIC-based 16-bit TIFF / JPG export.
- **Dual-Backend Architecture:** Builds standalone with the open-source `CUSTOM` backend by default, or against an optional local `CUVI` SDK install for side-by-side quality and performance benchmarking.
- **Stage-Level & VRAM Telemetry:** Tracks per-stage native timings (load, resize, pyramid build, focus measure, fusion, normalize, reconstruct, download, export) and peak GPU memory allocations via `FsBenchmarkTelemetry`.
- **Interactive WPF Desktop UI:** Stack validation, tunable fusion parameters (`EnergyRadius`, `BlendExponent`, `DepthPriorStrength`), runtime estimation, progress/cancellation, and a post-merge side-by-side comparison panel (selected input frame vs. stacked output).
- **Local-First Vision LLM Integration:** Provider-neutral vision model support (`llama.cpp` server default, Ollama fallback, or any OpenAI-compatible `/v1` endpoint) for automated stack curation, merged-output artifact review, and experimental parameter tuning.

---

## Architecture

```mermaid
flowchart LR
    UI["FocusStacker.App<br/>(.NET 8 WPF UI)"]
    Core["FocusStacker.Core<br/>(Models & Validation)"]
    ABI["NativeEngineService<br/>(P/Invoke C ABI)"]
    Custom["FocusStacker.Native.dll<br/>CUSTOM: CUDA + NPP + WIC"]
    Cuvi["FocusStacker.Native.dll<br/>CUVI (Optional Benchmark)"]
    LLM["Local Vision LLM<br/>(llama.cpp / Ollama / OpenAI-compat)"]

    UI --> Core
    UI --> ABI
    ABI --> Custom
    ABI -. optional .-> Cuvi
    UI -. curation & review .-> LLM
```

### GPU Pipeline (`CUSTOM` Backend)

1. **Image I/O (`ImageIO.cpp`):** Loads `.tif`, `.tiff`, and `.dng` frames via Windows Imaging Component (WIC) into 16-bit RGB buffers and exports 16-bit TIFF or JPG.
2. **GPU Upload & Pyramid Decomposition (`GpuPipeline.cu`):** Uploads interleaved `uint16` RGB to normalized planar `float32` GPU memory and builds Gaussian/Laplacian pyramids using NVIDIA Performance Primitives (NPP).
3. **Focus Energy & Weighted Fusion:** Computes local Laplacian focus energy over a configurable radius (`EnergyRadius`) and accumulates weighted pyramid coefficients using `energy^BlendExponent` with an optional stack-order depth prior (`UseStackOrderDepthPrior`, `DepthPriorStrength`).
4. **Reconstruction & Export:** Normalizes fused pyramid levels, collapses the Laplacian pyramid back to full resolution, clamps to `[0, 1]`, downloads to host, and writes the final image.

---

## Quick Start

### Prerequisites

- **OS:** Windows 10 / 11 (x64)
- **Managed:** [.NET 8 SDK](https://dotnet.microsoft.com/download/dotnet/8.0)
- **Native:** CMake 3.21+, Visual Studio 2022 Build Tools (C++), NVIDIA CUDA Toolkit (13.x or compatible), and a CUDA-capable GPU
- **Optional:**
  - `llama.cpp` (`llama-server`) or [Ollama](https://ollama.com/) with a vision model (e.g. `minicpm-v`, `gemma3`) for LLM curation & review
  - [ImageMagick](https://imagemagick.org/) for PSNR/SSIM metrics in comparison scripts
  - Local CUVI SDK install (`CUVI_ROOT` / `CUVI_PATH`) for `CUVI` benchmark comparisons

### Build & Run (`CUSTOM` Backend)

```powershell
# 1. Build the .NET solution
dotnet build .\FocusStacker.sln

# 2. Configure and build the custom CUDA + NPP native backend
cmake -S .\src\FocusStacker.Native -B .\artifacts\native-custom -DFS_BACKEND=CUSTOM
cmake --build .\artifacts\native-custom --config Release

# 3. Stage the native DLL alongside the WPF app
Copy-Item .\artifacts\native-custom\Release\FocusStacker.Native.dll .\src\FocusStacker.App\bin\Debug\net8.0-windows\ -Force

# 4. Launch FoStack
dotnet run --project .\src\FocusStacker.App\FocusStacker.App.csproj
```

> **VS Code users:** Pre-configured build, launch, and test tasks are included in [.vscode/tasks.json](.vscode/tasks.json).

### Optional: Build the `CUVI` Comparison Backend

The proprietary CUVI SDK is not redistributed with this repository. If you have a local install:

```powershell
$env:CUVI_ROOT = 'C:\path\to\cuvi-sdk'
$env:CUVI_PATH = 'C:\path\to\cuvi-sdk\bin'
.\scripts\Build-CuviBackend.ps1
```

### Optional: Local Vision LLM Setup

FoStack defaults to `llama.cpp` server at `http://127.0.0.1:8082/v1` (with Ollama and generic OpenAI-compatible endpoints configurable in **Settings**). See [docs/dependencies.md](docs/dependencies.md) and [scripts/Setup-LlamaCpp.example.ps1](scripts/Setup-LlamaCpp.example.ps1) for setup examples, including reusing GGUF blobs from an existing Ollama installation.

---

## Testing & Benchmarking

Test scripts run against user-supplied image stacks placed under `tests/images/<set-name>/` (ignored by git):

| Script | Purpose |
| --- | --- |
| `tests/Test-Smoke.ps1` | End-to-end native smoke test (`CUSTOM` or `CUVI`) |
| `tests/Test-Quality.ps1` | Stacking output quality checks |
| `tests/Test-Performance.ps1` | Multi-run timing & native stage telemetry benchmark |
| `tests/Test-Compare.ps1` | Side-by-side `CUSTOM` vs. `CUVI` comparison (with optional PSNR/SSIM) |
| `tests/Test-CustomTuning.ps1` | Parameter sweep & local LLM evaluation for `CUSTOM` tuning |
| `tests/Test-FullBenchmark.ps1` | Combined performance + LLM visual artifact benchmark |
| `tests/Test-QualityEval.ps1` | Local vision model evaluation of stacked outputs |

---

## Current Issues & Known Limitations

- **No GPU frame alignment in `CUSTOM` yet:** The `CUSTOM` CUDA/NPP backend currently stacks frames without geometric alignment. Tripod-mounted stacks with minimal focus breathing merge cleanly, while handheld or high-breathing sequences can show halos or ghosting.
- **`CUVI` ECC alignment bypassed:** Non-aligned `CUVI` stacking works for benchmarking, but `CUVI` ECC alignment is intentionally skipped (falling back to unaligned stacking) because isolated probing (`tests/Test-CuviAlignmentProbe.ps1`) reproduced vendor access violations on grayscale inputs.
- **RAW / `.dng` ingestion constraints:** Direct Nikon `.nef` decoding is deferred in v1 (convert to `.tif` or `.dng` first). Some `.dng` stacks can exhibit color or halo artifacts depending on Windows Imaging Component (WIC) codec decoding; 16-bit `.tif` exports currently produce the most consistent results.
- **Heuristic runtime estimator:** Preflight duration estimates in the UI are still heuristic-only rather than learning from persistent machine-local benchmark history (see [docs/performance.md](docs/performance.md)).
- **Platform & hardware scope:** Windows 10/11 (WPF + WIC) and an NVIDIA CUDA-capable GPU are required; there is no CPU fallback or cross-platform build yet.

---

## Repository Layout

```text
├── src/
│   ├── FocusStacker.App/       # WPF desktop UI, ViewModels, local LLM & native host services
│   ├── FocusStacker.Core/      # Shared job models, tuning settings, validation
│   └── FocusStacker.Native/    # C++20 / CUDA + NPP pipeline, WIC I/O, optional CUVI wrapper
├── tests/                      # PowerShell benchmark/eval suites + .NET native test runner
├── scripts/                    # Build, local llama.cpp server, and EXIF/focus-distance utilities
└── docs/                       # Workflow, performance, and dependency documentation
```

## Documentation

- [docs/workflow.md](docs/workflow.md) — Ingestion policy and desktop user flow
- [docs/performance.md](docs/performance.md) — Target scale, memory strategy, and estimation model
- [docs/dependencies.md](docs/dependencies.md) — Full dependency matrix and local LLM setup

## License

Released under the [MIT License](LICENSE).
