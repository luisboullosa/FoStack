#include "GpuPipeline.h"

#include <cuda_runtime.h>
#include <npp.h>
#include <nppi_geometry_transforms.h>
#include <nppi_filtering_functions.h>
#include <nppi_arithmetic_and_logical_operations.h>
#include <nppi_data_exchange_and_initialization.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <mutex>
#include <unordered_map>

namespace
{
    std::mutex g_allocationMutex;
    std::unordered_map<void*, std::uint64_t> g_allocationSizes;
    std::uint64_t g_currentTrackedGpuBytes = 0;
    std::uint64_t g_peakTrackedGpuBytes = 0;
}

// Default NPP stream context (uses device 0 default stream).
static NppStreamContext getNppCtx()
{
    NppStreamContext ctx = {};
    ctx.hStream = nullptr;  // default stream
    cudaGetDevice(&ctx.nCudaDeviceId);
    cudaDeviceGetAttribute(&ctx.nMultiProcessorCount, cudaDevAttrMultiProcessorCount, ctx.nCudaDeviceId);
    cudaDeviceGetAttribute(&ctx.nMaxThreadsPerMultiProcessor, cudaDevAttrMaxThreadsPerMultiProcessor, ctx.nCudaDeviceId);
    cudaDeviceGetAttribute(&ctx.nMaxThreadsPerBlock, cudaDevAttrMaxThreadsPerBlock, ctx.nCudaDeviceId);
    cudaDeviceGetAttribute(reinterpret_cast<int*>(&ctx.nSharedMemPerBlock), cudaDevAttrMaxSharedMemoryPerBlock, ctx.nCudaDeviceId);
    cudaDeviceGetAttribute(&ctx.nCudaDevAttrComputeCapabilityMajor, cudaDevAttrComputeCapabilityMajor, ctx.nCudaDeviceId);
    cudaDeviceGetAttribute(&ctx.nCudaDevAttrComputeCapabilityMinor, cudaDevAttrComputeCapabilityMinor, ctx.nCudaDeviceId);
    return ctx;
}

// ---------------------------------------------------------------------------
//  CUDA error helper
// ---------------------------------------------------------------------------
#define CUDA_CHECK(call)                          \
    do {                                          \
        cudaError_t err = (call);                 \
        if (err != cudaSuccess) return false;     \
    } while (0)

#define NPP_CHECK(call)                           \
    do {                                          \
        NppStatus st = (call);                    \
        if (st != NPP_SUCCESS) return false;      \
    } while (0)

// ---------------------------------------------------------------------------
//  GPU allocation
// ---------------------------------------------------------------------------
bool gpuTrackedAllocBytes(void** ptr, size_t bytes)
{
    if (ptr == nullptr)
    {
        return false;
    }

    cudaError_t error = cudaMalloc(ptr, bytes);
    if (error != cudaSuccess)
    {
        return false;
    }

    std::lock_guard<std::mutex> lock(g_allocationMutex);
    g_allocationSizes[*ptr] = static_cast<std::uint64_t>(bytes);
    g_currentTrackedGpuBytes += static_cast<std::uint64_t>(bytes);
    g_peakTrackedGpuBytes = std::max(g_peakTrackedGpuBytes, g_currentTrackedGpuBytes);
    return true;
}

void gpuTrackedFreeBytes(void* ptr)
{
    if (ptr == nullptr)
    {
        return;
    }

    cudaError_t error = cudaFree(ptr);
    if (error != cudaSuccess)
    {
        return;
    }

    std::lock_guard<std::mutex> lock(g_allocationMutex);
    auto it = g_allocationSizes.find(ptr);
    if (it != g_allocationSizes.end())
    {
        g_currentTrackedGpuBytes -= it->second;
        g_allocationSizes.erase(it);
    }
}

void gpuResetAllocationTelemetry()
{
    std::lock_guard<std::mutex> lock(g_allocationMutex);
    g_allocationSizes.clear();
    g_currentTrackedGpuBytes = 0;
    g_peakTrackedGpuBytes = 0;
}

void gpuGetAllocationTelemetry(std::uint64_t* currentBytes, std::uint64_t* peakBytes)
{
    std::lock_guard<std::mutex> lock(g_allocationMutex);
    if (currentBytes)
    {
        *currentBytes = g_currentTrackedGpuBytes;
    }
    if (peakBytes)
    {
        *peakBytes = g_peakTrackedGpuBytes;
    }
}

bool gpuAllocLevel(GpuLevel& level, int w, int h)
{
    level.width    = w;
    level.height   = h;
    level.channels = 3;
    level.d_data   = nullptr;
    if (!gpuTrackedAllocBytes(reinterpret_cast<void**>(&level.d_data), level.totalBytes()))
        return false;
    CUDA_CHECK(cudaMemset(level.d_data, 0, level.totalBytes()));
    return true;
}

void gpuFreeLevel(GpuLevel& level)
{
    if (level.d_data)
    {
        gpuTrackedFreeBytes(level.d_data);
        level.d_data = nullptr;
    }
}

void GpuLevel::free()
{
    gpuFreeLevel(*this);
}

// ---------------------------------------------------------------------------
//  Upload / Download kernels
// ---------------------------------------------------------------------------

// Kernel: interleaved uint16 RGB → planar float32 (normalized 0..1)
__global__ void kernelU16ToFloat(const uint16_t* __restrict__ src, int srcStride,
                                  float* __restrict__ dstR,
                                  float* __restrict__ dstG,
                                  float* __restrict__ dstB,
                                  int width, int height)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    const uint16_t* row = reinterpret_cast<const uint16_t*>(
        reinterpret_cast<const uint8_t*>(src) + static_cast<size_t>(y) * srcStride);
    int idx = y * width + x;

    dstR[idx] = static_cast<float>(row[x * 3 + 0]) / 65535.0f;
    dstG[idx] = static_cast<float>(row[x * 3 + 1]) / 65535.0f;
    dstB[idx] = static_cast<float>(row[x * 3 + 2]) / 65535.0f;
}

bool gpuUploadU16(const uint16_t* hostRgb, int stride, int w, int h, GpuLevel& dst)
{
    if (!gpuAllocLevel(dst, w, h)) return false;

    // Upload host buffer to a temporary GPU buffer
    size_t hostBytes = static_cast<size_t>(stride) * h;
    uint16_t* d_src = nullptr;
    if (!gpuTrackedAllocBytes(reinterpret_cast<void**>(&d_src), hostBytes))
        return false;
    CUDA_CHECK(cudaMemcpy(d_src, hostRgb, hostBytes, cudaMemcpyHostToDevice));

    size_t planePixels = static_cast<size_t>(w) * h;
    float* dstR = dst.d_data;
    float* dstG = dst.d_data + planePixels;
    float* dstB = dst.d_data + planePixels * 2;

    dim3 block(16, 16);
    dim3 grid((w + 15) / 16, (h + 15) / 16);
    kernelU16ToFloat<<<grid, block>>>(d_src, stride, dstR, dstG, dstB, w, h);
    CUDA_CHECK(cudaGetLastError());
    CUDA_CHECK(cudaDeviceSynchronize());

    gpuTrackedFreeBytes(d_src);
    return true;
}

// Kernel: planar float32 → interleaved uint16 RGB
__global__ void kernelFloatToU16(const float* __restrict__ srcR,
                                  const float* __restrict__ srcG,
                                  const float* __restrict__ srcB,
                                  uint16_t* __restrict__ dst, int dstStride,
                                  int width, int height)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    uint16_t* row = reinterpret_cast<uint16_t*>(
        reinterpret_cast<uint8_t*>(dst) + static_cast<size_t>(y) * dstStride);
    int idx = y * width + x;

    auto clampU16 = [](float v) -> uint16_t {
        return static_cast<uint16_t>(fminf(fmaxf(v * 65535.0f + 0.5f, 0.0f), 65535.0f));
    };

    row[x * 3 + 0] = clampU16(srcR[idx]);
    row[x * 3 + 1] = clampU16(srcG[idx]);
    row[x * 3 + 2] = clampU16(srcB[idx]);
}

bool gpuDownloadU16(const GpuLevel& src, uint16_t* hostRgb, int stride)
{
    size_t hostBytes = static_cast<size_t>(stride) * src.height;
    uint16_t* d_dst = nullptr;
    if (!gpuTrackedAllocBytes(reinterpret_cast<void**>(&d_dst), hostBytes))
        return false;

    size_t planePixels = static_cast<size_t>(src.width) * src.height;
    const float* srcR = src.d_data;
    const float* srcG = src.d_data + planePixels;
    const float* srcB = src.d_data + planePixels * 2;

    dim3 block(16, 16);
    dim3 grid((src.width + 15) / 16, (src.height + 15) / 16);
    kernelFloatToU16<<<grid, block>>>(srcR, srcG, srcB, d_dst, stride, src.width, src.height);
    CUDA_CHECK(cudaGetLastError());
    CUDA_CHECK(cudaDeviceSynchronize());

    CUDA_CHECK(cudaMemcpy(hostRgb, d_dst, hostBytes, cudaMemcpyDeviceToHost));
    gpuTrackedFreeBytes(d_dst);
    return true;
}

// ---------------------------------------------------------------------------
//  NPP wrappers (per-channel, planar layout)
// ---------------------------------------------------------------------------

// Helper: get pointer to channel c within a planar level.
static inline float* channelPtr(const GpuLevel& lev, int c)
{
    return lev.d_data + static_cast<size_t>(lev.width) * lev.height * c;
}

bool gpuGaussianBlur(const GpuLevel& src, GpuLevel& dst)
{
    if (dst.d_data == nullptr && !gpuAllocLevel(dst, src.width, src.height))
        return false;

    NppiSize roi = { src.width, src.height };
    NppiPoint offset = { 0, 0 };
    int step = src.pitchBytes();
    auto ctx = getNppCtx();

    for (int c = 0; c < 3; ++c)
    {
        NPP_CHECK(nppiFilterGaussBorder_32f_C1R_Ctx(
            channelPtr(src, c), step, roi, offset,
            channelPtr(dst, c), step, roi,
            NPP_MASK_SIZE_5_X_5, NPP_BORDER_REPLICATE, ctx));
    }
    return true;
}

bool gpuDownsample2x(const GpuLevel& src, GpuLevel& dst)
{
    int dw = (src.width  + 1) / 2;
    int dh = (src.height + 1) / 2;
    if (dst.d_data == nullptr && !gpuAllocLevel(dst, dw, dh))
        return false;

    NppiSize srcSize = { src.width, src.height };
    NppiRect srcRect = { 0, 0, src.width, src.height };
    NppiSize dstSize = { dw, dh };
    NppiRect dstRect = { 0, 0, dw, dh };
    auto ctx = getNppCtx();

    for (int c = 0; c < 3; ++c)
    {
        NPP_CHECK(nppiResize_32f_C1R_Ctx(
            channelPtr(src, c), src.pitchBytes(), srcSize, srcRect,
            channelPtr(dst, c), dst.pitchBytes(), dstSize, dstRect,
            NPPI_INTER_LINEAR, ctx));
    }
    return true;
}

bool gpuUpsample2x(const GpuLevel& src, GpuLevel& dst, int dstW, int dstH)
{
    if (dst.d_data == nullptr && !gpuAllocLevel(dst, dstW, dstH))
        return false;

    NppiSize srcSize = { src.width, src.height };
    NppiRect srcRect = { 0, 0, src.width, src.height };
    NppiSize dstSize = { dstW, dstH };
    NppiRect dstRect = { 0, 0, dstW, dstH };
    auto ctx = getNppCtx();

    for (int c = 0; c < 3; ++c)
    {
        NPP_CHECK(nppiResize_32f_C1R_Ctx(
            channelPtr(src, c), src.pitchBytes(), srcSize, srcRect,
            channelPtr(dst, c), dst.pitchBytes(), dstSize, dstRect,
            NPPI_INTER_LINEAR, ctx));
    }
    return true;
}

bool gpuSubtract(const GpuLevel& a, const GpuLevel& b, GpuLevel& dst)
{
    if (dst.d_data == nullptr && !gpuAllocLevel(dst, a.width, a.height))
        return false;

    NppiSize roi = { a.width, a.height };
    int step = a.pitchBytes();
    auto ctx = getNppCtx();

    for (int c = 0; c < 3; ++c)
    {
        NPP_CHECK(nppiSub_32f_C1R_Ctx(
            channelPtr(b, c), step,
            channelPtr(a, c), step,
            channelPtr(dst, c), step,
            roi, ctx));
    }
    return true;
}

bool gpuAdd(const GpuLevel& a, const GpuLevel& b, GpuLevel& dst)
{
    if (dst.d_data == nullptr && !gpuAllocLevel(dst, a.width, a.height))
        return false;

    NppiSize roi = { a.width, a.height };
    int step = a.pitchBytes();
    auto ctx = getNppCtx();

    for (int c = 0; c < 3; ++c)
    {
        NPP_CHECK(nppiAdd_32f_C1R_Ctx(
            channelPtr(a, c), step,
            channelPtr(b, c), step,
            channelPtr(dst, c), step,
            roi, ctx));
    }
    return true;
}

bool gpuResize(const GpuLevel& src, GpuLevel& dst)
{
    NppiSize srcSize = { src.width, src.height };
    NppiRect srcRect = { 0, 0, src.width, src.height };
    NppiSize dstSize = { dst.width, dst.height };
    NppiRect dstRect = { 0, 0, dst.width, dst.height };
    auto ctx = getNppCtx();

    for (int c = 0; c < 3; ++c)
    {
        NPP_CHECK(nppiResize_32f_C1R_Ctx(
            channelPtr(src, c), src.pitchBytes(), srcSize, srcRect,
            channelPtr(dst, c), dst.pitchBytes(), dstSize, dstRect,
            NPPI_INTER_LINEAR, ctx));
    }
    return true;
}

// ---------------------------------------------------------------------------
//  Custom CUDA kernels for Laplacian focus fusion
// ---------------------------------------------------------------------------

// Compute local energy: sum of |Laplacian| values in a (2*R+1)^2 window
// across all 3 channels.  Output is a single-channel energy map.
__global__ void kernelFocusEnergy(const float* __restrict__ planeR,
                                   const float* __restrict__ planeG,
                                   const float* __restrict__ planeB,
                                   float* __restrict__ energy,
                                   int width, int height, int radius)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    float sum = 0.0f;
    for (int dy = -radius; dy <= radius; ++dy)
    {
        int yy = min(max(y + dy, 0), height - 1);
        for (int dx = -radius; dx <= radius; ++dx)
        {
            int xx = min(max(x + dx, 0), width - 1);
            int idx = yy * width + xx;
            sum += fabsf(planeR[idx]) + fabsf(planeG[idx]) + fabsf(planeB[idx]);
        }
    }

    energy[y * width + x] = sum;
}

bool gpuComputeFocusEnergy(const GpuLevel& laplacian, float* d_energy, int windowRadius)
{
    size_t pp = static_cast<size_t>(laplacian.width) * laplacian.height;
    const float* pR = laplacian.d_data;
    const float* pG = laplacian.d_data + pp;
    const float* pB = laplacian.d_data + pp * 2;

    dim3 block(16, 16);
    dim3 grid((laplacian.width + 15) / 16, (laplacian.height + 15) / 16);
    kernelFocusEnergy<<<grid, block>>>(pR, pG, pB, d_energy, laplacian.width, laplacian.height, windowRadius);

    cudaError_t err = cudaGetLastError();
    if (err != cudaSuccess) return false;
    err = cudaDeviceSynchronize();
    return err == cudaSuccess;
}

// Select best focus per pixel: if candidate energy > best energy, replace.
// Keeps the Laplacian coefficients from the image with highest local focus energy.
__global__ void kernelFuseBest(float* __restrict__ bestR,
                                float* __restrict__ bestG,
                                float* __restrict__ bestB,
                                float* __restrict__ bestEnergy,
                                const float* __restrict__ candR,
                                const float* __restrict__ candG,
                                const float* __restrict__ candB,
                                const float* __restrict__ candEnergy,
                                int totalPixels,
                                float /*blendSharpness - reserved*/)
{
    int idx = blockIdx.x * blockDim.x + threadIdx.x;
    if (idx >= totalPixels) return;

    if (candEnergy[idx] > bestEnergy[idx])
    {
        bestR[idx]      = candR[idx];
        bestG[idx]      = candG[idx];
        bestB[idx]      = candB[idx];
        bestEnergy[idx] = candEnergy[idx];
    }
}

bool gpuFuseBestLevel(GpuLevel& bestLaplacian, float* d_bestEnergy,
                      const GpuLevel& candidateLaplacian, const float* d_candidateEnergy,
                      float blendSharpness)
{
    int total = bestLaplacian.width * bestLaplacian.height;
    size_t pp = static_cast<size_t>(total);

    int threads = 256;
    int blocks  = (total + threads - 1) / threads;

    kernelFuseBest<<<blocks, threads>>>(
        bestLaplacian.d_data,
        bestLaplacian.d_data + pp,
        bestLaplacian.d_data + pp * 2,
        d_bestEnergy,
        candidateLaplacian.d_data,
        candidateLaplacian.d_data + pp,
        candidateLaplacian.d_data + pp * 2,
        d_candidateEnergy,
        total,
        blendSharpness);

    cudaError_t err = cudaGetLastError();
    if (err != cudaSuccess) return false;
    err = cudaDeviceSynchronize();
    return err == cudaSuccess;
}

// ---------------------------------------------------------------------------
//  Weighted accumulation fusion (all images accumulated, then normalized)
// ---------------------------------------------------------------------------

// Accumulate weighted Laplacian coefficients: accum += weight * candidate, sumW += weight.
// weight = energy^exponent (higher exponent → harder selection).
__global__ void kernelAccumFusion(float* __restrict__ accumR,
                                   float* __restrict__ accumG,
                                   float* __restrict__ accumB,
                                   float* __restrict__ sumW,
                                   const float* __restrict__ candR,
                                   const float* __restrict__ candG,
                                   const float* __restrict__ candB,
                                   const float* __restrict__ candEnergy,
                                   int totalPixels,
                                   float exponent,
                                   float priorWeight)
{
    int idx = blockIdx.x * blockDim.x + threadIdx.x;
    if (idx >= totalPixels) return;

    float w = powf(fmaxf(candEnergy[idx], 1e-12f), exponent) * priorWeight;
    accumR[idx] += w * candR[idx];
    accumG[idx] += w * candG[idx];
    accumB[idx] += w * candB[idx];
    sumW[idx]   += w;
}

// Normalize accumulated result: accum /= sumW.
__global__ void kernelNormalizeFusion(float* __restrict__ accumR,
                                      float* __restrict__ accumG,
                                      float* __restrict__ accumB,
                                      const float* __restrict__ sumW,
                                      int totalPixels)
{
    int idx = blockIdx.x * blockDim.x + threadIdx.x;
    if (idx >= totalPixels) return;

    float denom = fmaxf(sumW[idx], 1e-12f);
    accumR[idx] /= denom;
    accumG[idx] /= denom;
    accumB[idx] /= denom;
}

bool gpuAccumFusionLevel(GpuLevel& accumLevel, float* d_sumWeights,
                         const GpuLevel& candidateLaplacian, const float* d_candidateEnergy,
                         float exponent,
                         float priorWeight)
{
    int total = accumLevel.width * accumLevel.height;
    size_t pp = static_cast<size_t>(total);

    int threads = 256;
    int blocks  = (total + threads - 1) / threads;

    kernelAccumFusion<<<blocks, threads>>>(
        accumLevel.d_data,
        accumLevel.d_data + pp,
        accumLevel.d_data + pp * 2,
        d_sumWeights,
        candidateLaplacian.d_data,
        candidateLaplacian.d_data + pp,
        candidateLaplacian.d_data + pp * 2,
        d_candidateEnergy,
        total,
        exponent,
        priorWeight);

    cudaError_t err = cudaGetLastError();
    if (err != cudaSuccess) return false;
    err = cudaDeviceSynchronize();
    return err == cudaSuccess;
}

bool gpuNormalizeFusionLevel(GpuLevel& accumLevel, const float* d_sumWeights)
{
    int total = accumLevel.width * accumLevel.height;
    size_t pp = static_cast<size_t>(total);

    int threads = 256;
    int blocks  = (total + threads - 1) / threads;

    kernelNormalizeFusion<<<blocks, threads>>>(
        accumLevel.d_data,
        accumLevel.d_data + pp,
        accumLevel.d_data + pp * 2,
        d_sumWeights,
        total);

    cudaError_t err = cudaGetLastError();
    if (err != cudaSuccess) return false;
    err = cudaDeviceSynchronize();
    return err == cudaSuccess;
}

// ---------------------------------------------------------------------------
//  Clamp all pixel values in a GpuLevel to [minVal, maxVal]
// ---------------------------------------------------------------------------
__global__ void kernelClamp(float* __restrict__ data, int totalElements,
                            float minVal, float maxVal)
{
    int idx = blockIdx.x * blockDim.x + threadIdx.x;
    if (idx >= totalElements) return;
    data[idx] = fminf(fmaxf(data[idx], minVal), maxVal);
}

bool gpuClamp(GpuLevel& level, float minVal, float maxVal)
{
    int totalElements = level.width * level.height * level.channels;
    int threads = 256;
    int blocks  = (totalElements + threads - 1) / threads;

    kernelClamp<<<blocks, threads>>>(level.d_data, totalElements, minVal, maxVal);

    cudaError_t err = cudaGetLastError();
    if (err != cudaSuccess) return false;
    err = cudaDeviceSynchronize();
    return err == cudaSuccess;
}
