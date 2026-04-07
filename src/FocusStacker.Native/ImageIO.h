#pragma once

#include <cstdint>
#include <string>
#include <vector>

struct HostImage
{
    int width = 0;
    int height = 0;
    int channels = 3;           // Always 3 (RGB)
    int bitsPerChannel = 16;    // 8 or 16
    int stride = 0;             // Bytes per row
    std::vector<uint8_t> data;  // Raw pixel data, row-major, RGB order

    bool empty() const { return data.empty(); }
    size_t pixelCount() const { return static_cast<size_t>(width) * height; }
};

// Load image via WIC.  Always converts to 48bpp RGB (16-bit per channel).
bool LoadImageWic(const wchar_t* path, HostImage& image, std::wstring& error);

// Save 16-bit TIFF via WIC.
bool SaveTiffWic(const wchar_t* path, const HostImage& image, std::wstring& error);

// Save 8-bit JPEG via WIC (quality 0-100).
bool SaveJpegWic(const wchar_t* path, const HostImage& image, int quality, std::wstring& error);
