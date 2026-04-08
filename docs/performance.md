# Performance Notes

## Target

The first implementation target is reliable handling of at least 100 images in a single stack on a CUDA-capable Windows machine.

The current custom pipeline has been exercised through the native build plus local evaluation scripts, with CUVI used as a comparison baseline when available.

## Estimate model

The current estimate is heuristic and uses:

- image count
- approximate megapixel size inferred from file size
- alignment enabled or disabled
- total disk footprint of the stack

The estimate shown in the UI is still heuristic-first. It is not yet backed by persistent machine-local benchmark history.

## Planned refinement

Replace the heuristic-only model with machine-local benchmark learning:

1. Capture measured timings for aligned and unaligned runs.
2. Store timing samples keyed by GPU model and rough megapixel bucket.
3. Blend the sample history into the preflight estimate shown in the UI.

## Native memory strategy

The native engine should avoid loading all full-resolution frames into managed memory. Reuse GPU buffers, batch transfers, and stream intermediate state where possible.

## Current verification constraints

- The custom backend can be built independently of CUVI and is the default native path in the repo
- End-to-end quality and performance validation require local image sets under `tests/images/`
- CUVI-backed comparisons require a separate local CUVI SDK/runtime configuration