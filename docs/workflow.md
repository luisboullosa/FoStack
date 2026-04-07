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

## Current implementation note

The WPF shell already models the workflow, but the native execution path is still a stub. The final native implementation should own CUVI initialization, GPU checks, alignment, stacking, and export.