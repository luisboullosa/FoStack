# FoStack

FoStack is a Windows focus stacking prototype with a WPF desktop shell and a native C++ engine boundary intended for CUVI integration.

## Current scope

- WPF desktop shell for loading image stacks and configuring a merge job.
- TIFF and DNG are the preferred v1 inputs.
- NEF is treated as a Lightroom-assisted workflow for v1: convert to DNG or TIFF before stacking.
- Output choices are 16-bit TIFF and JPG.
- Runtime estimates are available now through a managed fallback and a native stub entry point.
- The native DLL boundary is scaffolded but the actual CUVI pipeline is still a placeholder.

## Project layout

- `src/FocusStacker.App`: WPF UI.
- `src/FocusStacker.Core`: shared contracts and job models.
- `src/FocusStacker.Native`: C++ DLL stub with the future CUVI integration points.
- `docs/workflow.md`: end-user workflow assumptions.
- `docs/performance.md`: performance and estimation notes.

## Build

### Managed app

```powershell
& 'C:\Program Files\dotnet\dotnet.exe' build .\FocusStacker.sln
```

### Native stub

```powershell
cmake -S .\src\FocusStacker.Native -B .\artifacts\native
cmake --build .\artifacts\native --config Release
Copy-Item .\artifacts\native\Release\FocusStacker.Native.dll .\src\FocusStacker.App\bin\Debug\net8.0-windows\ -Force
```

That copy step stages `FocusStacker.Native.dll` next to the WPF app executable so the UI can call into the native stub.

## Next implementation steps

1. Replace the native stub with CUVI bootstrap, image loading, optional `findTransformECC` alignment, `focusStack`, and TIFF/JPG export.
2. Extend validation to inspect image dimensions and bit depth before launch.
3. Refine the estimate model using measured timings from the first aligned and unaligned sample runs.

## Debug launch

Use the VS Code launch profile in `.vscode/launch.json` to build and run the WPF app with one command from Run and Debug.