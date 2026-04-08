# Workflow

## V1 ingestion policy

- Preferred inputs: `.dng`, `.tif`, `.tiff`
- Deferred native raw path: `.nef`
- Lightroom workaround: export NEF source frames to DNG or TIFF before bringing them into FoStack

## User flow

1. Load a sequence of focus-bracketed images.
2. Choose whether alignment should run before stacking.
3. Choose output format: TIFF for archive quality or JPG for delivery.
4. Pick an output file.
5. Review the runtime estimate.
6. Start the merge.
7. Review the stacked result in the comparison panel against a selected input frame.

## Current implementation note

The WPF shell is connected to a working native execution path. The application currently supports:

- runtime estimates and native diagnostics in the UI
- merge execution through the staged native DLL
- a custom CUDA + NPP focus-stacking backend
- an optional CUVI backend for comparison and evaluation
- post-merge comparison preview in the UI

The remaining workflow constraint is test data and proprietary runtime availability, not a missing native integration boundary.

## Developer note: aligned CUVI requests

Aligned CUVI requests are currently downgraded to unaligned CUVI stacking in the native integration layer.

This is deliberate. A separate alignment probe showed that the vendor ECC path crashes on several practical grayscale input modes for the local test dataset, while a float-converted probe path fails with a supported-type error rather than returning a usable transform. Until that vendor path is understood or replaced, the application keeps aligned CUVI requests process-safe by skipping CUVI alignment.