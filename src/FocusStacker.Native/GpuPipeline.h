#pragma once

#include <cstdint>
#include <cuda_runtime.h>
#include <vector>

// A single pyramid level stored on the GPU (float32, 3 channels, planar RGB).
struct GpuLevel
{
    float* d_data = nullptr;   // GPU pointer, planar: R plane | G plane | B plane
    int width  = 0;
    int height = 0;
    int channels = 3;

    size_t planeBytes() const { return static_cast<size_t>(width) * height * sizeof(float); }
    size_t totalBytes() const { return planeBytes() * channels; }
    int    pitchBytes() const { return width * static_cast<int>(sizeof(float)); }
    void   free();
};

// Allocate a GpuLevel.
bool gpuAllocLevel(GpuLevel& level, int w, int h);
void gpuFreeLevel(GpuLevel& level);

// Tracked GPU allocation helpers for benchmark telemetry.
bool gpuTrackedAllocBytes(void** ptr, size_t bytes);
void gpuTrackedFreeBytes(void* ptr);
void gpuResetAllocationTelemetry();
void gpuGetAllocationTelemetry(std::uint64_t* currentBytes, std::uint64_t* peakBytes);

// Upload interleaved uint16 RGB host buffer to planar float32 GPU buffer (normalized 0..1).
bool gpuUploadU16(const uint16_t* hostRgb, int stride, int w, int h, GpuLevel& dst);

// Download planar float32 GPU buffer to interleaved uint16 RGB host buffer.
bool gpuDownloadU16(const GpuLevel& src, uint16_t* hostRgb, int stride);

// Gaussian blur (in-place-safe: src == dst is allowed when using separate allocation).
// Writes blurred result into dst.  Uses NPP 5x5 Gaussian per channel.
bool gpuGaussianBlur(const GpuLevel& src, GpuLevel& dst);

// Downsample by 2x (nearest to half resolution).
bool gpuDownsample2x(const GpuLevel& src, GpuLevel& dst);

// Upsample by 2x to target size.
bool gpuUpsample2x(const GpuLevel& src, GpuLevel& dst, int dstW, int dstH);

// Subtract: dst = a - b  (element-wise, per channel).
bool gpuSubtract(const GpuLevel& a, const GpuLevel& b, GpuLevel& dst);

// Add: dst = a + b  (element-wise, per channel, clamped to [0,1]).
bool gpuAdd(const GpuLevel& a, const GpuLevel& b, GpuLevel& dst);

// Resize src to match dst dimensions (bilinear).
bool gpuResize(const GpuLevel& src, GpuLevel& dst);

// Compute local focus energy from a Laplacian level (sum of absolute values in a window).
// Output: single-channel float energy map on GPU.
bool gpuComputeFocusEnergy(const GpuLevel& laplacian, float* d_energy, int windowRadius);

// Fuse two sets of Laplacian levels using weighted blending based on energy.
// blendSharpness controls transition hardness (higher = sharper, e.g. 8.0 = soft, 50.0 ≈ binary).
// Updates bestLaplacian and bestEnergy in-place.
bool gpuFuseBestLevel(GpuLevel& bestLaplacian, float* d_bestEnergy,
                      const GpuLevel& candidateLaplacian, const float* d_candidateEnergy,
                      float blendSharpness = 8.0f);

// Accumulate weighted Laplacian coefficients: accum += energy^exponent * candidate, sumW += energy^exponent.
// accumLevel and d_sumWeights must be pre-allocated and zeroed.
bool gpuAccumFusionLevel(GpuLevel& accumLevel, float* d_sumWeights,
                         const GpuLevel& candidateLaplacian, const float* d_candidateEnergy,
                         float exponent = 6.0f, float priorWeight = 1.0f);

// Normalize accumulated Laplacian: accum /= sumW (per-pixel division).
bool gpuNormalizeFusionLevel(GpuLevel& accumLevel, const float* d_sumWeights);

// Clamp all pixel values in a GpuLevel to [minVal, maxVal] range.
bool gpuClamp(GpuLevel& level, float minVal = 0.0f, float maxVal = 1.0f);
