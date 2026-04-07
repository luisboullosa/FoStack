#include "FocusStackEngine.h"
#include <cuvi.h>

#include <algorithm>
#include <filesystem>
#include <cwchar>
#include <fstream>
#include <iterator>
#include <locale>
#include <regex>
#include <string>
#include <vector>

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <Windows.h>

namespace
{
    void copy_message(const std::wstring& message, wchar_t* buffer, const int buffer_chars)
    {
        if (buffer == nullptr || buffer_chars <= 0)
        {
            return;
        }

        const auto length = std::min(static_cast<int>(message.size()), buffer_chars - 1);
        std::wmemcpy(buffer, message.c_str(), length);
        buffer[length] = L'\0';
    }

    std::wstring read_file_text(const wchar_t* path)
    {
        std::wifstream stream{ std::filesystem::path(path) };
        stream.imbue(std::locale(".UTF-8"));
        return std::wstring(std::istreambuf_iterator<wchar_t>(stream), std::istreambuf_iterator<wchar_t>());
    }

    std::wstring extract_value(const std::wstring& source, const std::wregex& expression)
    {
        std::wsmatch match;
        if (std::regex_search(source, match, expression) && match.size() > 1)
        {
            return match[1].str();
        }

        return L"";
    }

    std::string to_narrow(const std::wstring& wide)
    {
        if (wide.empty()) return {};
        int size_needed = WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()), nullptr, 0, nullptr, nullptr);
        std::string result(size_needed, '\0');
        WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()), result.data(), size_needed, nullptr, nullptr);
        return result;
    }

    // Collect all quoted strings inside the "inputs" array.
    std::vector<std::string> collect_inputs(const std::wstring& source)
    {
        const std::wregex input_regex(LR"json("inputs"\s*:\s*\[([\s\S]*?)\])json", std::regex::icase);
        std::wsmatch match;
        if (!std::regex_search(source, match, input_regex) || match.size() <= 1)
        {
            return {};
        }

        const auto input_block = match[1].str();
        const std::wregex quoted_path_regex(LR"json("([^"]+)")json");

        std::vector<std::string> paths;
        for (auto it = std::wsregex_iterator(input_block.begin(), input_block.end(), quoted_path_regex);
             it != std::wsregex_iterator(); ++it)
        {
            auto wide = (*it)[1].str();
            paths.push_back(to_narrow(wide));
        }

        return paths;
    }

    // Map CuviStatus to a human-readable suffix.
    std::wstring cuvi_status_string(CuviStatus st)
    {
        auto s = cuvi::getStatusString(st);
        return std::wstring(s.begin(), s.end());
    }
}

int FsEstimateRuntime(const FsEstimateRequest* request, FsEstimateResult* result)
{
    if (request == nullptr || result == nullptr || request->imageCount <= 0)
    {
        return FsResultInvalidArgument;
    }

    const auto average_megapixels = std::max(request->averageMegapixelsTimes100, 1200) / 100.0;
    auto seconds = 5.0 + (request->imageCount * average_megapixels * 0.12);
    if (request->alignImages != 0)
    {
        seconds *= 1.7;
    }

    result->estimatedSeconds = static_cast<int>(seconds);
    result->confidencePercent = request->alignImages != 0 ? 64 : 68;
    return FsResultSuccess;
}

int FsGetVersion(wchar_t* buffer, const int bufferChars)
{
    copy_message(L"FocusStacker.Native 1.0.0 (CUVI 2.0.2)", buffer, bufferChars);
    return FsResultSuccess;
}

int FsRunFocusStack(const wchar_t* manifestPath, wchar_t* errorBuffer, const int errorBufferChars)
{
    if (manifestPath == nullptr)
    {
        copy_message(L"Manifest path was not provided.", errorBuffer, errorBufferChars);
        return FsResultInvalidArgument;
    }

    // --- Parse manifest ---------------------------------------------------
    const auto manifest = read_file_text(manifestPath);
    if (manifest.empty())
    {
        copy_message(L"Could not read the stack manifest written by the WPF host.", errorBuffer, errorBufferChars);
        return FsResultInvalidArgument;
    }

    const auto output_wide = extract_value(manifest, std::wregex(LR"json("output"\s*:\s*"([^"]+)")json", std::regex::icase));
    const auto output_format = extract_value(manifest, std::wregex(LR"json("outputFormat"\s*:\s*"([^"]+)")json", std::regex::icase));
    const auto align_flag = extract_value(manifest, std::wregex(LR"json("alignBeforeStack"\s*:\s*(true|false))json", std::regex::icase));
    const auto input_paths = collect_inputs(manifest);

    if (input_paths.size() < 2)
    {
        copy_message(L"The manifest must contain at least two input images.", errorBuffer, errorBufferChars);
        return FsResultInvalidArgument;
    }

    if (output_wide.empty())
    {
        copy_message(L"No output path found in the manifest.", errorBuffer, errorBufferChars);
        return FsResultInvalidArgument;
    }

    const auto output_path = to_narrow(output_wide);
    const auto wants_align = (align_flag == L"true");
    const auto wants_jpg = (output_format == L"Jpg");

    // --- GPU check --------------------------------------------------------
    if (cuvi::device::getCurentDevice() < 0)
    {
        copy_message(L"No supported CUDA GPU was detected. Focus stacking requires an NVIDIA GPU.", errorBuffer, errorBufferChars);
        return FsResultGpuNotAvailable;
    }

    // --- Load images into GPU ---------------------------------------------
    const auto n = static_cast<int>(input_paths.size());
    std::vector<CuviImage> images(n);

    for (int i = 0; i < n; ++i)
    {
        CuviStatus st = images[i].create(input_paths[i], CUVI_LOAD_IMAGE_COLOR);
        if (st != CUVI_SUCCESS)
        {
            std::wstring msg = L"Failed to load image " + std::to_wstring(i + 1) + L" (" +
                std::wstring(input_paths[i].begin(), input_paths[i].end()) + L"): " + cuvi_status_string(st);

            if (st == CUVI_TRIAL_VERSION_LIMIT_ERROR)
            {
                copy_message(msg, errorBuffer, errorBufferChars);
                return FsResultTrialLimitExceeded;
            }

            copy_message(msg, errorBuffer, errorBufferChars);
            return FsResultImageLoadFailed;
        }
    }

    // Resize mismatched images to match the reference (first) image.
    const auto ref_w = images[0].width();
    const auto ref_h = images[0].height();
    for (int i = 1; i < n; ++i)
    {
        if (images[i].width() != ref_w || images[i].height() != ref_h)
        {
            CuviImage resized;
            CuviStatus rst = resized.create(ref_w, ref_h, images[i].depth(), images[i].channels());
            if (rst != CUVI_SUCCESS)
            {
                copy_message(L"Failed to allocate resized buffer for image " + std::to_wstring(i + 1) + L": " + cuvi_status_string(rst), errorBuffer, errorBufferChars);
                return FsResultImageLoadFailed;
            }

            rst = cuvi::geometryTransforms::resize(images[i], resized);
            if (rst != CUVI_SUCCESS)
            {
                copy_message(L"Failed to resize image " + std::to_wstring(i + 1) + L" from " +
                    std::to_wstring(images[i].width()) + L"x" + std::to_wstring(images[i].height()) +
                    L" to " + std::to_wstring(ref_w) + L"x" + std::to_wstring(ref_h) + L": " + cuvi_status_string(rst), errorBuffer, errorBufferChars);
                return FsResultImageLoadFailed;
            }

            images[i] = resized;
        }
    }

    // --- Optional ECC alignment -------------------------------------------
    if (wants_align)
    {
        // Convert reference image to grayscale for ECC.
        CuviImage gray_ref;
        CuviStatus st = cuvi::colorOperations::rgb2gray(images[0], gray_ref);
        if (st != CUVI_SUCCESS)
        {
            copy_message(L"Failed to convert reference image to grayscale for alignment: " + cuvi_status_string(st), errorBuffer, errorBufferChars);
            return FsResultAlignmentFailed;
        }

        for (int i = 1; i < n; ++i)
        {
            CuviImage gray_cur;
            st = cuvi::colorOperations::rgb2gray(images[i], gray_cur);
            if (st != CUVI_SUCCESS)
            {
                copy_message(L"Failed to convert image " + std::to_wstring(i + 1) + L" to grayscale for alignment: " + cuvi_status_string(st), errorBuffer, errorBufferChars);
                return FsResultAlignmentFailed;
            }

            // Initialize transform as identity.
            Cuvi64f transform[2][3] = {
                { 1.0, 0.0, 0.0 },
                { 0.0, 1.0, 0.0 }
            };

            st = cuvi::computerVision::findTransformECC(gray_ref, gray_cur, transform, 50, 0.001);
            if (st != CUVI_SUCCESS)
            {
                // Alignment failure is non-fatal: skip alignment for this pair
                // and proceed with the original unaligned image.
                continue;
            }

            // Warp the color image using the computed affine transform.
            CuviImage warped;
            warped.create(ref_w, ref_h, images[i].depth(), images[i].channels());
            st = cuvi::geometryTransforms::warpAffine(images[i], warped, transform);
            if (st != CUVI_SUCCESS)
            {
                // Non-fatal: keep the unwarped image.
                continue;
            }

            images[i] = warped;
        }
    }

    // --- Focus stack -------------------------------------------------------
    CuviImage stacked;
    CuviImage depth_info;
    CuviStatus st = cuvi::computerVision::focusStack(images.data(), n, stacked, depth_info);

    if (st == CUVI_TRIAL_VERSION_LIMIT_ERROR)
    {
        copy_message(L"CUVI trial version image size or feature limit exceeded during focus stacking.", errorBuffer, errorBufferChars);
        return FsResultTrialLimitExceeded;
    }

    if (st != CUVI_SUCCESS)
    {
        copy_message(L"focusStack failed: " + cuvi_status_string(st), errorBuffer, errorBufferChars);
        return FsResultStackFailed;
    }

    // --- Export ------------------------------------------------------------
    if (wants_jpg)
    {
        // CUVI can encode JPEG directly.
        st = cuvi::codecs::encode(stacked, CUVI_JPEG, output_path, 95);
        if (st != CUVI_SUCCESS)
        {
            copy_message(L"JPEG encode failed: " + cuvi_status_string(st), errorBuffer, errorBufferChars);
            return FsResultExportFailed;
        }
    }
    else
    {
        // TIFF output via cuvi::io::saveImage (OpenCV-backed, writes 8-bit by default).
        st = cuvi::io::saveImage(stacked, output_path);
        if (st != CUVI_SUCCESS)
        {
            copy_message(L"TIFF save failed: " + cuvi_status_string(st), errorBuffer, errorBufferChars);
            return FsResultExportFailed;
        }
    }

    copy_message(L"Focus stack completed successfully.", errorBuffer, errorBufferChars);
    return FsResultSuccess;
}

int FsBenchmarkRun(const wchar_t* manifestPath,
                   wchar_t* errorBuffer, int errorBufferChars,
                   double* elapsedMs)
{
    LARGE_INTEGER freq, start, end;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&start);

    int result = FsRunFocusStack(manifestPath, errorBuffer, errorBufferChars);

    QueryPerformanceCounter(&end);

    if (elapsedMs)
        *elapsedMs = static_cast<double>(end.QuadPart - start.QuadPart) * 1000.0 / freq.QuadPart;

    return result;
}