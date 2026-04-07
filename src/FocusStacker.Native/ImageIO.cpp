#include "ImageIO.h"

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <Windows.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <propvarutil.h>

#pragma comment(lib, "windowscodecs.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "propsys.lib")

using Microsoft::WRL::ComPtr;

namespace
{
    // RAII COM initializer (per-thread).
    struct ComInit
    {
        HRESULT hr;
        ComInit()  { hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED); }
        ~ComInit() { if (SUCCEEDED(hr)) CoUninitialize(); }
    };

    ComPtr<IWICImagingFactory> CreateFactory()
    {
        ComPtr<IWICImagingFactory> factory;
        CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                         IID_PPV_ARGS(&factory));
        return factory;
    }
}

bool LoadImageWic(const wchar_t* path, HostImage& image, std::wstring& error)
{
    ComInit com;

    auto factory = CreateFactory();
    if (!factory) { error = L"Failed to create WIC factory."; return false; }

    ComPtr<IWICBitmapDecoder> decoder;
    HRESULT hr = factory->CreateDecoderFromFilename(
        path, nullptr, GENERIC_READ, WICDecodeMetadataCacheOnDemand, &decoder);
    if (FAILED(hr))
    {
        error = L"WIC cannot open image file (HRESULT " + std::to_wstring(hr) + L").";
        return false;
    }

    ComPtr<IWICBitmapFrameDecode> frame;
    hr = decoder->GetFrame(0, &frame);
    if (FAILED(hr))
    {
        error = L"WIC cannot decode frame (HRESULT " + std::to_wstring(hr) + L").";
        return false;
    }

    // Convert to 48bpp RGB (16-bit per channel) for maximum quality.
    ComPtr<IWICFormatConverter> converter;
    factory->CreateFormatConverter(&converter);
    hr = converter->Initialize(
        frame.Get(),
        GUID_WICPixelFormat48bppRGB,
        WICBitmapDitherTypeNone,
        nullptr, 0.0,
        WICBitmapPaletteTypeCustom);
    if (FAILED(hr))
    {
        error = L"WIC pixel format conversion failed (HRESULT " + std::to_wstring(hr) + L").";
        return false;
    }

    UINT w = 0, h = 0;
    converter->GetSize(&w, &h);

    image.width          = static_cast<int>(w);
    image.height         = static_cast<int>(h);
    image.channels       = 3;
    image.bitsPerChannel = 16;
    image.stride         = static_cast<int>(w) * 3 * 2;  // 3 channels x 2 bytes
    image.data.resize(static_cast<size_t>(image.stride) * h);

    hr = converter->CopyPixels(nullptr, static_cast<UINT>(image.stride),
                                static_cast<UINT>(image.data.size()), image.data.data());
    if (FAILED(hr))
    {
        error = L"WIC CopyPixels failed (HRESULT " + std::to_wstring(hr) + L").";
        image.data.clear();
        return false;
    }

    return true;
}

bool SaveTiffWic(const wchar_t* path, const HostImage& image, std::wstring& error)
{
    ComInit com;

    auto factory = CreateFactory();
    if (!factory) { error = L"Failed to create WIC factory."; return false; }

    ComPtr<IWICStream> stream;
    factory->CreateStream(&stream);
    HRESULT hr = stream->InitializeFromFilename(path, GENERIC_WRITE);
    if (FAILED(hr))
    {
        error = L"Cannot create output file (HRESULT " + std::to_wstring(hr) + L").";
        return false;
    }

    ComPtr<IWICBitmapEncoder> encoder;
    factory->CreateEncoder(GUID_ContainerFormatTiff, nullptr, &encoder);
    encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache);

    ComPtr<IWICBitmapFrameEncode> frame;
    ComPtr<IPropertyBag2> props;
    encoder->CreateNewFrame(&frame, &props);

    // Set TIFF compression to None for lossless 16-bit output.
    PROPBAG2 propName = {};
    propName.dwType = PROPBAG2_TYPE_DATA;
    propName.vt     = VT_UI1;
    propName.pstrName = const_cast<LPOLESTR>(L"TiffCompressionMethod");
    VARIANT varVal;
    VariantInit(&varVal);
    varVal.vt   = VT_UI1;
    varVal.bVal = WICTiffCompressionNone;
    props->Write(1, &propName, &varVal);

    frame->Initialize(props.Get());
    frame->SetSize(static_cast<UINT>(image.width), static_cast<UINT>(image.height));

    WICPixelFormatGUID format = GUID_WICPixelFormat48bppRGB;
    frame->SetPixelFormat(&format);

    hr = frame->WritePixels(
        static_cast<UINT>(image.height),
        static_cast<UINT>(image.stride),
        static_cast<UINT>(image.data.size()),
        const_cast<BYTE*>(image.data.data()));
    if (FAILED(hr))
    {
        error = L"WIC WritePixels failed (HRESULT " + std::to_wstring(hr) + L").";
        return false;
    }

    frame->Commit();
    encoder->Commit();
    return true;
}

bool SaveJpegWic(const wchar_t* path, const HostImage& image, int quality, std::wstring& error)
{
    ComInit com;

    auto factory = CreateFactory();
    if (!factory) { error = L"Failed to create WIC factory."; return false; }

    ComPtr<IWICStream> stream;
    factory->CreateStream(&stream);
    HRESULT hr = stream->InitializeFromFilename(path, GENERIC_WRITE);
    if (FAILED(hr))
    {
        error = L"Cannot create JPEG output file (HRESULT " + std::to_wstring(hr) + L").";
        return false;
    }

    ComPtr<IWICBitmapEncoder> encoder;
    factory->CreateEncoder(GUID_ContainerFormatJpeg, nullptr, &encoder);
    encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache);

    ComPtr<IWICBitmapFrameEncode> frame;
    ComPtr<IPropertyBag2> props;
    encoder->CreateNewFrame(&frame, &props);

    // Set JPEG quality.
    PROPBAG2 propName = {};
    propName.dwType   = PROPBAG2_TYPE_DATA;
    propName.vt       = VT_R4;
    propName.pstrName = const_cast<LPOLESTR>(L"ImageQuality");
    VARIANT varVal;
    VariantInit(&varVal);
    varVal.vt  = VT_R4;
    varVal.fltVal = static_cast<float>(quality) / 100.0f;
    props->Write(1, &propName, &varVal);

    frame->Initialize(props.Get());
    frame->SetSize(static_cast<UINT>(image.width), static_cast<UINT>(image.height));

    // JPEG needs 24bpp BGR.  WIC will convert from our 48bpp RGB source.
    WICPixelFormatGUID format = GUID_WICPixelFormat24bppBGR;
    frame->SetPixelFormat(&format);

    // Create a WIC bitmap from our buffer and convert.
    ComPtr<IWICBitmap> srcBitmap;
    factory->CreateBitmapFromMemory(
        static_cast<UINT>(image.width),
        static_cast<UINT>(image.height),
        GUID_WICPixelFormat48bppRGB,
        static_cast<UINT>(image.stride),
        static_cast<UINT>(image.data.size()),
        const_cast<BYTE*>(image.data.data()),
        &srcBitmap);

    ComPtr<IWICFormatConverter> converter;
    factory->CreateFormatConverter(&converter);
    converter->Initialize(srcBitmap.Get(), GUID_WICPixelFormat24bppBGR,
                          WICBitmapDitherTypeNone, nullptr, 0.0, WICBitmapPaletteTypeCustom);

    ComPtr<IWICBitmapSource> converted;
    converter.As(&converted);

    hr = frame->WriteSource(converted.Get(), nullptr);
    if (FAILED(hr))
    {
        error = L"WIC JPEG encode failed (HRESULT " + std::to_wstring(hr) + L").";
        return false;
    }

    frame->Commit();
    encoder->Commit();
    return true;
}
