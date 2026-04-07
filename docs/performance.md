# Performance Notes

## Target

The first implementation target is reliable handling of at least 100 images in a single stack on a CUDA-capable Windows machine.

## Estimate model

The current estimate is heuristic and uses:

- image count
- approximate megapixel size inferred from file size
- alignment enabled or disabled
- total disk footprint of the stack

## Planned refinement

Replace the heuristic-only model with machine-local benchmark learning:

1. Capture measured timings for aligned and unaligned runs.
2. Store timing samples keyed by GPU model and rough megapixel bucket.
3. Blend the sample history into the preflight estimate shown in the UI.

## Native memory strategy

The native engine should avoid loading all full-resolution frames into managed memory. Reuse GPU buffers, batch transfers, and stream intermediate state where possible.