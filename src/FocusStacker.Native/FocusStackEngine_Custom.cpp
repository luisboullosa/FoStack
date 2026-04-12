#include "FocusStackEngine.h"
#include "ImageIO.h"
#include "GpuPipeline.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cwchar>
#include <filesystem>
#include <fstream>
#include <regex>
#include <string>
#include <vector>

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <Windows.h>

#include <cuda_runtime.h>

namespace
{
    // -----------------------------------------------------------------------
    //  Helpers (shared with CUVI backend — same manifest format)
    // -----------------------------------------------------------------------

    void copy_message(const std::wstring& message, wchar_t* buffer, int buffer_chars)
    {
        if (!buffer || buffer_chars <= 0) return;
        int len = std::min(static_cast<int>(message.size()), buffer_chars - 1);
        std::wmemcpy(buffer, message.c_str(), len);
        buffer[len] = L'\0';
    }

    std::wstring read_file_text(const wchar_t* path)
    {
        std::wifstream stream{ std::filesystem::path(path) };
        stream.imbue(std::locale(".UTF-8"));
        return { std::istreambuf_iterator<wchar_t>(stream), {} };
    }

    std::wstring extract_value(const std::wstring& src, const std::wregex& expr)
    {
        std::wsmatch m;
        if (std::regex_search(src, m, expr) && m.size() > 1) return m[1].str();
        return {};
    }

    std::string to_narrow(const std::wstring& wide)
    {
        if (wide.empty()) return {};
        int n = WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()), nullptr, 0, nullptr, nullptr);
        std::string s(n, '\0');
        WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()), s.data(), n, nullptr, nullptr);
        return s;
    }

    std::wstring to_wide(const std::string& narrow)
    {
        if (narrow.empty()) return {};
        int n = MultiByteToWideChar(CP_UTF8, 0, narrow.c_str(), static_cast<int>(narrow.size()), nullptr, 0);
        std::wstring w(n, L'\0');
        MultiByteToWideChar(CP_UTF8, 0, narrow.c_str(), static_cast<int>(narrow.size()), w.data(), n);
        return w;
    }

    std::vector<std::wstring> collect_input_paths(const std::wstring& manifest)
    {
        std::wregex arr_re(LR"json("inputs"\s*:\s*\[([\s\S]*?)\])json", std::regex::icase);
        std::wsmatch m;
        if (!std::regex_search(manifest, m, arr_re) || m.size() <= 1) return {};

        auto block = m[1].str();
        std::wregex path_re(LR"json("([^"]+)")json");
        std::vector<std::wstring> paths;
        for (auto it = std::wsregex_iterator(block.begin(), block.end(), path_re);
             it != std::wsregex_iterator(); ++it)
        {
            paths.push_back((*it)[1].str());
        }
        return paths;
    }

    int extract_int_or_default(const std::wstring& src, const std::wstring& key, int defaultValue)
    {
        auto value = extract_value(src, std::wregex(L"\"" + key + L"\"\\s*:\\s*(-?\\d+)", std::regex::icase));
        if (value.empty()) return defaultValue;
        try { return std::stoi(value); } catch (...) { return defaultValue; }
    }

    float extract_float_or_default(const std::wstring& src, const std::wstring& key, float defaultValue)
    {
        auto value = extract_value(src, std::wregex(L"\"" + key + L"\"\\s*:\\s*(-?\\d+(?:\\.\\d+)?)", std::regex::icase));
        if (value.empty()) return defaultValue;
        try { return std::stof(value); } catch (...) { return defaultValue; }
    }

    bool extract_bool_or_default(const std::wstring& src, const std::wstring& key, bool defaultValue)
    {
        auto value = extract_value(src, std::wregex(L"\"" + key + L"\"\\s*:\\s*(true|false)", std::regex::icase));
        if (value.empty()) return defaultValue;
        return _wcsicmp(value.c_str(), L"true") == 0;
    }

    std::wstring extract_string_or_default(const std::wstring& src, const std::wstring& key, const std::wstring& defaultValue)
    {
        auto value = extract_value(src, std::wregex(L"\"" + key + L"\"\\s*:\\s*\"([^\"]+)\"", std::regex::icase));
        return value.empty() ? defaultValue : value;
    }

    float compute_stack_order_prior_weight(int imageIndex,
                                           int imageCount,
                                           int level,
                                           int numLevels,
                                           bool enabled,
                                           bool nearToFar,
                                           float strength)
    {
        if (!enabled || imageCount <= 1 || strength <= 0.0f || level >= numLevels)
        {
            return 1.0f;
        }

        float normalizedIndex = static_cast<float>(imageIndex) / static_cast<float>(imageCount - 1);
        float orderPosition = nearToFar ? normalizedIndex : (1.0f - normalizedIndex);
        float fineLevelFactor = 1.0f - (static_cast<float>(level) / static_cast<float>(std::max(numLevels, 1)));
        fineLevelFactor *= fineLevelFactor;
        return std::exp(-strength * fineLevelFactor * orderPosition);
    }

    // -----------------------------------------------------------------------
    //  Laplacian pyramid helpers
    // -----------------------------------------------------------------------

    int computeNumLevels(int w, int h)
    {
        int minDim = std::min(w, h);
        int levels = 0;
        while (minDim > 32) { minDim /= 2; ++levels; }
        return std::max(levels, 1);
    }

    // Build the Gaussian pyramid for a single image.
    // gaussian[0] = original, gaussian[l] = blur + downsample of [l-1].
    bool buildGaussianPyramid(const GpuLevel& original, std::vector<GpuLevel>& gaussian, int numLevels)
    {
        gaussian.resize(numLevels + 1);

        // Level 0 = copy of input
        if (!gpuAllocLevel(gaussian[0], original.width, original.height)) return false;
        cudaMemcpy(gaussian[0].d_data, original.d_data, original.totalBytes(), cudaMemcpyDeviceToDevice);

        for (int l = 1; l <= numLevels; ++l)
        {
            GpuLevel blurred;
            if (!gpuGaussianBlur(gaussian[l - 1], blurred)) return false;
            if (!gpuDownsample2x(blurred, gaussian[l]))     return false;
            blurred.free();
        }
        return true;
    }

    // Build the Laplacian pyramid from a Gaussian pyramid.
    // laplacian[l] = gaussian[l] - upsample(gaussian[l+1])  for l < L
    // laplacian[L] = gaussian[L]   (coarsest level is a copy of the Gaussian base)
    // Consumes the Gaussian pyramid (frees all levels).
    bool buildLaplacianPyramid(std::vector<GpuLevel>& gaussian, std::vector<GpuLevel>& laplacian, int numLevels)
    {
        laplacian.resize(numLevels + 1);

        // Coarsest level is the Gaussian base
        laplacian[numLevels] = gaussian[numLevels];
        gaussian[numLevels].d_data = nullptr;  // Transfer ownership

        // Build Laplacian levels: L[l] = G[l] - upsample(G[l+1])
        // We must keep gaussian[l+1] alive for the upsample, so iterate
        // top-down and defer freeing gaussian[l].
        for (int l = numLevels - 1; l >= 0; --l)
        {
            // For l == numLevels-1, gaussian[l+1] was transferred to laplacian.
            // For all other l, gaussian[l+1] is still valid.
            const GpuLevel& coarser = (l == numLevels - 1)
                ? laplacian[numLevels]
                : gaussian[l + 1];

            GpuLevel upsampled;
            if (!gpuUpsample2x(coarser, upsampled, gaussian[l].width, gaussian[l].height))
                return false;
            if (!gpuSubtract(gaussian[l], upsampled, laplacian[l]))
                return false;
            upsampled.free();
        }

        // Free all consumed Gaussian levels (except numLevels, already transferred)
        for (int l = 0; l < numLevels; ++l)
            gaussian[l].free();

        return true;
    }

    // Reconstruct image from Laplacian pyramid.
    bool reconstructFromPyramid(std::vector<GpuLevel>& laplacian, int numLevels, GpuLevel& result)
    {
        // Start from coarsest
        result = laplacian[numLevels];
        laplacian[numLevels].d_data = nullptr;

        for (int l = numLevels - 1; l >= 0; --l)
        {
            GpuLevel upsampled;
            if (!gpuUpsample2x(result, upsampled, laplacian[l].width, laplacian[l].height))
                return false;
            result.free();
            if (!gpuAdd(upsampled, laplacian[l], result))
                return false;
            upsampled.free();
            laplacian[l].free();
        }

        // Clamp final result to [0,1] — fusion of Laplacian coefficients from
        // different source images can push sums outside the valid range.
        return gpuClamp(result);
    }

    struct ScopedStageTimer
    {
        explicit ScopedStageTimer(double* targetMs)
            : m_targetMs(targetMs), m_started(std::chrono::steady_clock::now())
        {
        }

        ~ScopedStageTimer()
        {
            if (!m_targetMs)
            {
                return;
            }

            const auto elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - m_started).count();
            *m_targetMs += elapsed;
        }

    private:
        double* m_targetMs;
        std::chrono::steady_clock::time_point m_started;
    };

    struct BenchmarkTelemetryFinalizer
    {
        explicit BenchmarkTelemetryFinalizer(FsBenchmarkTelemetry* telemetry)
            : m_telemetry(telemetry)
        {
        }

        ~BenchmarkTelemetryFinalizer()
        {
            if (!m_telemetry)
            {
                return;
            }

            std::uint64_t currentBytes = 0;
            std::uint64_t peakBytes = 0;
            gpuGetAllocationTelemetry(&currentBytes, &peakBytes);
            m_telemetry->trackedGpuPeakBytes = static_cast<unsigned long long>(peakBytes);
            m_telemetry->trackedGpuBytesAtExit = static_cast<unsigned long long>(currentBytes);
        }

    private:
        FsBenchmarkTelemetry* m_telemetry;
    };

    int run_focus_stack_internal(const wchar_t* manifestPath,
                                 wchar_t* errorBuffer,
                                 int errorBufferChars,
                                 FsBenchmarkTelemetry* telemetry)
    {
        if (telemetry)
        {
            *telemetry = {};
            telemetry->stageTelemetryAvailable = 1;
            gpuResetAllocationTelemetry();
        }
        BenchmarkTelemetryFinalizer telemetryFinalizer(telemetry);

        if (!manifestPath)
        {
            copy_message(L"Manifest path was not provided.", errorBuffer, errorBufferChars);
            return FsResultInvalidArgument;
        }

        auto manifest = read_file_text(manifestPath);
        if (manifest.empty())
        {
            copy_message(L"Could not read the stack manifest.", errorBuffer, errorBufferChars);
            return FsResultInvalidArgument;
        }

        auto output_wide  = extract_value(manifest, std::wregex(LR"json("output"\s*:\s*"([^"]+)")json", std::regex::icase));
        auto output_fmt   = extract_value(manifest, std::wregex(LR"json("outputFormat"\s*:\s*"([^"]+)")json", std::regex::icase));
        auto input_paths  = collect_input_paths(manifest);

        if (input_paths.size() < 2)
        {
            copy_message(L"At least two input images are required.", errorBuffer, errorBufferChars);
            return FsResultInvalidArgument;
        }
        if (output_wide.empty())
        {
            copy_message(L"No output path in manifest.", errorBuffer, errorBufferChars);
            return FsResultInvalidArgument;
        }

        bool wants_jpg = (output_fmt == L"Jpg");
        const int kEnergyRadius = std::clamp(extract_int_or_default(manifest, L"energyRadius", 7), 1, 15);
        const float kBlendExponent = std::clamp(extract_float_or_default(manifest, L"blendExponent", 6.0f), 0.5f, 20.0f);
        const bool kUseStackOrderDepthPrior = extract_bool_or_default(manifest, L"useStackOrderDepthPrior", false);
        const std::wstring depthDirection = extract_string_or_default(manifest, L"stackOrderDirection", L"NearToFar");
        const bool kNearToFarOrder = _wcsicmp(depthDirection.c_str(), L"FarToNear") != 0;
        const float kDepthPriorStrength = std::clamp(extract_float_or_default(manifest, L"depthPriorStrength", 1.5f), 0.0f, 8.0f);

        int deviceCount = 0;
        cudaGetDeviceCount(&deviceCount);
        if (deviceCount <= 0)
        {
            copy_message(L"No CUDA GPU detected.", errorBuffer, errorBufferChars);
            return FsResultGpuNotAvailable;
        }
        cudaSetDevice(0);

        int n = static_cast<int>(input_paths.size());
        if (telemetry)
        {
            telemetry->imageCount = n;
        }

        std::vector<GpuLevel> gpuImages(n);
        int refW = 0, refH = 0;

        {
            ScopedStageTimer timer(telemetry ? &telemetry->loadImagesMs : nullptr);
            for (int i = 0; i < n; ++i)
            {
                HostImage host;
                std::wstring loadErr;
                if (!LoadImageWic(input_paths[i].c_str(), host, loadErr))
                {
                    copy_message(L"Failed to load image " + std::to_wstring(i + 1) + L": " + loadErr,
                                 errorBuffer, errorBufferChars);
                    for (int j = 0; j < i; ++j) gpuImages[j].free();
                    return FsResultImageLoadFailed;
                }

                if (!gpuUploadU16(reinterpret_cast<const uint16_t*>(host.data.data()),
                                  host.stride, host.width, host.height, gpuImages[i]))
                {
                    copy_message(L"GPU upload failed for image " + std::to_wstring(i + 1) + L".",
                                 errorBuffer, errorBufferChars);
                    for (int j = 0; j <= i; ++j) gpuImages[j].free();
                    return FsResultImageLoadFailed;
                }

                if (i == 0) { refW = host.width; refH = host.height; }
            }
        }

        {
            ScopedStageTimer timer(telemetry ? &telemetry->resizeImagesMs : nullptr);
            for (int i = 1; i < n; ++i)
            {
                if (gpuImages[i].width != refW || gpuImages[i].height != refH)
                {
                    GpuLevel resized;
                    if (!gpuAllocLevel(resized, refW, refH) || !gpuResize(gpuImages[i], resized))
                    {
                        copy_message(L"Resize failed for image " + std::to_wstring(i + 1) + L".",
                                     errorBuffer, errorBufferChars);
                        for (auto& g : gpuImages) g.free();
                        return FsResultImageLoadFailed;
                    }
                    gpuImages[i].free();
                    gpuImages[i] = resized;
                    if (telemetry)
                    {
                        telemetry->resizedImageCount += 1;
                    }
                }
            }
        }

        int numLevels = computeNumLevels(refW, refH);
        if (telemetry)
        {
            telemetry->pyramidLevels = numLevels;
        }

        std::vector<GpuLevel> accumLaplacian(numLevels + 1);
        std::vector<float*>   accumSumW(numLevels + 1, nullptr);

        {
            std::vector<GpuLevel> gaussian, laplacian;
            {
                ScopedStageTimer timer(telemetry ? &telemetry->pyramidBuildMs : nullptr);
                if (!buildGaussianPyramid(gpuImages[0], gaussian, numLevels))
                {
                    copy_message(L"Failed to build Gaussian pyramid for image 1.", errorBuffer, errorBufferChars);
                    for (auto& g : gpuImages) g.free();
                    return FsResultStackFailed;
                }
                gpuImages[0].free();

                if (!buildLaplacianPyramid(gaussian, laplacian, numLevels))
                {
                    copy_message(L"Failed to build Laplacian pyramid for image 1.", errorBuffer, errorBufferChars);
                    for (auto& g : gpuImages) g.free();
                    return FsResultStackFailed;
                }
            }

            for (int l = 0; l <= numLevels; ++l)
            {
                if (!gpuAllocLevel(accumLaplacian[l], laplacian[l].width, laplacian[l].height))
                {
                    copy_message(L"Accumulator alloc failed.", errorBuffer, errorBufferChars);
                    for (auto& g : gpuImages) g.free();
                    for (auto& a : accumLaplacian) a.free();
                    return FsResultStackFailed;
                }
                size_t levelPixels = static_cast<size_t>(laplacian[l].width) * laplacian[l].height;
                if (!gpuTrackedAllocBytes(reinterpret_cast<void**>(&accumSumW[l]), levelPixels * sizeof(float)))
                {
                    copy_message(L"Accumulator weight-map alloc failed.", errorBuffer, errorBufferChars);
                    for (auto& g : gpuImages) g.free();
                    for (auto& a : accumLaplacian) a.free();
                    for (auto& w : accumSumW) { if (w) gpuTrackedFreeBytes(w); }
                    return FsResultStackFailed;
                }
                cudaMemset(accumSumW[l], 0, levelPixels * sizeof(float));

                float* candEnergy = nullptr;
                if (!gpuTrackedAllocBytes(reinterpret_cast<void**>(&candEnergy), levelPixels * sizeof(float)))
                {
                    copy_message(L"Focus-energy alloc failed.", errorBuffer, errorBufferChars);
                    for (auto& g : gpuImages) g.free();
                    for (auto& a : accumLaplacian) a.free();
                    for (auto& w : accumSumW) { if (w) gpuTrackedFreeBytes(w); }
                    return FsResultStackFailed;
                }

                {
                    ScopedStageTimer timer(telemetry ? &telemetry->focusMeasureMs : nullptr);
                    if (!gpuComputeFocusEnergy(laplacian[l], candEnergy, kEnergyRadius))
                    {
                        gpuTrackedFreeBytes(candEnergy);
                        copy_message(L"Focus-energy pass failed for image 1.", errorBuffer, errorBufferChars);
                        for (auto& g : gpuImages) g.free();
                        for (auto& a : accumLaplacian) a.free();
                        for (auto& w : accumSumW) { if (w) gpuTrackedFreeBytes(w); }
                        return FsResultStackFailed;
                    }
                }
                float levelExponent = (l == numLevels) ? 0.0f : kBlendExponent;
                float priorWeight = compute_stack_order_prior_weight(0, n, l, numLevels, kUseStackOrderDepthPrior, kNearToFarOrder, kDepthPriorStrength);
                {
                    ScopedStageTimer timer(telemetry ? &telemetry->fusionMs : nullptr);
                    if (!gpuAccumFusionLevel(accumLaplacian[l], accumSumW[l], laplacian[l], candEnergy, levelExponent, priorWeight))
                    {
                        gpuTrackedFreeBytes(candEnergy);
                        copy_message(L"Fusion accumulation failed for image 1.", errorBuffer, errorBufferChars);
                        for (auto& g : gpuImages) g.free();
                        for (auto& a : accumLaplacian) a.free();
                        for (auto& w : accumSumW) { if (w) gpuTrackedFreeBytes(w); }
                        return FsResultStackFailed;
                    }
                }
                gpuTrackedFreeBytes(candEnergy);
                laplacian[l].free();
            }
        }

        for (int i = 1; i < n; ++i)
        {
            std::vector<GpuLevel> gPyr, lPyr;
            {
                ScopedStageTimer timer(telemetry ? &telemetry->pyramidBuildMs : nullptr);
                if (!buildGaussianPyramid(gpuImages[i], gPyr, numLevels) ||
                    !buildLaplacianPyramid(gPyr, lPyr, numLevels))
                {
                    copy_message(L"Pyramid failed for image " + std::to_wstring(i + 1) + L".",
                                 errorBuffer, errorBufferChars);
                    for (auto& g : gpuImages) g.free();
                    for (auto& a : accumLaplacian) a.free();
                    for (auto& w : accumSumW) { if (w) gpuTrackedFreeBytes(w); }
                    return FsResultStackFailed;
                }
            }
            gpuImages[i].free();

            for (int l = 0; l <= numLevels; ++l)
            {
                size_t levelPixels = static_cast<size_t>(lPyr[l].width) * lPyr[l].height;
                float* candEnergy = nullptr;
                if (!gpuTrackedAllocBytes(reinterpret_cast<void**>(&candEnergy), levelPixels * sizeof(float)))
                {
                    copy_message(L"Focus-energy alloc failed.", errorBuffer, errorBufferChars);
                    for (auto& g : gpuImages) g.free();
                    for (auto& a : accumLaplacian) a.free();
                    for (auto& w : accumSumW) { if (w) gpuTrackedFreeBytes(w); }
                    return FsResultStackFailed;
                }

                {
                    ScopedStageTimer timer(telemetry ? &telemetry->focusMeasureMs : nullptr);
                    if (!gpuComputeFocusEnergy(lPyr[l], candEnergy, kEnergyRadius))
                    {
                        gpuTrackedFreeBytes(candEnergy);
                        copy_message(L"Focus-energy pass failed for image " + std::to_wstring(i + 1) + L".", errorBuffer, errorBufferChars);
                        for (auto& g : gpuImages) g.free();
                        for (auto& a : accumLaplacian) a.free();
                        for (auto& w : accumSumW) { if (w) gpuTrackedFreeBytes(w); }
                        return FsResultStackFailed;
                    }
                }
                float levelExponent = (l == numLevels) ? 0.0f : kBlendExponent;
                float priorWeight = compute_stack_order_prior_weight(i, n, l, numLevels, kUseStackOrderDepthPrior, kNearToFarOrder, kDepthPriorStrength);
                {
                    ScopedStageTimer timer(telemetry ? &telemetry->fusionMs : nullptr);
                    if (!gpuAccumFusionLevel(accumLaplacian[l], accumSumW[l], lPyr[l], candEnergy, levelExponent, priorWeight))
                    {
                        gpuTrackedFreeBytes(candEnergy);
                        copy_message(L"Fusion accumulation failed for image " + std::to_wstring(i + 1) + L".", errorBuffer, errorBufferChars);
                        for (auto& g : gpuImages) g.free();
                        for (auto& a : accumLaplacian) a.free();
                        for (auto& w : accumSumW) { if (w) gpuTrackedFreeBytes(w); }
                        return FsResultStackFailed;
                    }
                }

                gpuTrackedFreeBytes(candEnergy);
                lPyr[l].free();
            }
        }

        {
            ScopedStageTimer timer(telemetry ? &telemetry->normalizeMs : nullptr);
            for (int l = 0; l <= numLevels; ++l)
            {
                if (!gpuNormalizeFusionLevel(accumLaplacian[l], accumSumW[l]))
                {
                    copy_message(L"Fusion normalization failed.", errorBuffer, errorBufferChars);
                    for (auto& a : accumLaplacian) a.free();
                    for (auto& w : accumSumW) { if (w) gpuTrackedFreeBytes(w); }
                    return FsResultStackFailed;
                }
                gpuTrackedFreeBytes(accumSumW[l]);
                accumSumW[l] = nullptr;
            }
        }

        GpuLevel result;
        {
            ScopedStageTimer timer(telemetry ? &telemetry->reconstructionMs : nullptr);
            if (!reconstructFromPyramid(accumLaplacian, numLevels, result))
            {
                copy_message(L"Pyramid reconstruction failed.", errorBuffer, errorBufferChars);
                for (auto& a : accumLaplacian) a.free();
                return FsResultStackFailed;
            }
        }

        HostImage output;
        output.width          = result.width;
        output.height         = result.height;
        output.channels       = 3;
        output.bitsPerChannel = 16;
        output.stride         = result.width * 3 * 2;
        output.data.resize(static_cast<size_t>(output.stride) * output.height);

        {
            ScopedStageTimer timer(telemetry ? &telemetry->downloadMs : nullptr);
            if (!gpuDownloadU16(result, reinterpret_cast<uint16_t*>(output.data.data()), output.stride))
            {
                copy_message(L"GPU download failed.", errorBuffer, errorBufferChars);
                result.free();
                return FsResultExportFailed;
            }
        }
        result.free();

        std::wstring saveErr;
        bool saved = false;
        {
            ScopedStageTimer timer(telemetry ? &telemetry->exportMs : nullptr);
            saved = wants_jpg
                ? SaveJpegWic(output_wide.c_str(), output, 95, saveErr)
                : SaveTiffWic(output_wide.c_str(), output, saveErr);
        }

        if (!saved)
        {
            copy_message(L"Export failed: " + saveErr, errorBuffer, errorBufferChars);
            return FsResultExportFailed;
        }

        copy_message(L"Focus stack completed successfully.", errorBuffer, errorBufferChars);
        return FsResultSuccess;
    }
}

// ===========================================================================
//  Exported C API — same signatures as the CUVI backend
// ===========================================================================

int FsEstimateRuntime(const FsEstimateRequest* request, FsEstimateResult* result)
{
    if (!request || !result || request->imageCount <= 0)
        return FsResultInvalidArgument;

    double mp    = std::max(request->averageMegapixelsTimes100, 1200) / 100.0;
    double secs  = 4.0 + (request->imageCount * mp * 0.10);
    if (request->alignImages) secs *= 1.5;

    result->estimatedSeconds  = static_cast<int>(secs);
    result->confidencePercent = 60;
    return FsResultSuccess;
}

int FsGetVersion(wchar_t* buffer, int bufferChars)
{
    copy_message(L"FocusStacker.Native 1.0.0 (Custom: NPP + CUDA)", buffer, bufferChars);
    return FsResultSuccess;
}

int FsRunFocusStack(const wchar_t* manifestPath, wchar_t* errorBuffer, int errorBufferChars)
{
    return run_focus_stack_internal(manifestPath, errorBuffer, errorBufferChars, nullptr);
}

int FsBenchmarkRun(const wchar_t* manifestPath,
                   wchar_t* errorBuffer, int errorBufferChars,
                   double* elapsedMs,
                   FsBenchmarkTelemetry* telemetry)
{
    LARGE_INTEGER freq, start, end;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&start);

    int result = run_focus_stack_internal(manifestPath, errorBuffer, errorBufferChars, telemetry);

    QueryPerformanceCounter(&end);

    if (elapsedMs)
        *elapsedMs = static_cast<double>(end.QuadPart - start.QuadPart) * 1000.0 / freq.QuadPart;

    return result;
}

int FsProbeAlignment(const wchar_t* referenceImagePath,
                    const wchar_t* inputImagePath,
                    int probeMode,
                    wchar_t* errorBuffer,
                    int errorBufferChars)
{
    (void)referenceImagePath;
    (void)inputImagePath;
    (void)probeMode;
    copy_message(L"Alignment probing is only implemented for the CUVI backend.", errorBuffer, errorBufferChars);
    return FsResultNotImplemented;
}
