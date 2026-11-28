#pragma once

#ifdef _WIN32
#define FS_EXPORT __declspec(dllexport)
#else
#define FS_EXPORT
#endif

extern "C"
{
    struct FsEstimateRequest
    {
        int imageCount;
        int alignImages;
        int averageMegapixelsTimes100;
    };

    struct FsEstimateResult
    {
        int estimatedSeconds;
        int confidencePercent;
    };

    struct FsBenchmarkTelemetry
    {
        int stageTelemetryAvailable;
        int imageCount;
        int pyramidLevels;
        int resizedImageCount;
        double loadImagesMs;
        double resizeImagesMs;
        double pyramidBuildMs;
        double focusMeasureMs;
        double fusionMs;
        double normalizeMs;
        double reconstructionMs;
        double downloadMs;
        double exportMs;
        unsigned long long trackedGpuPeakBytes;
        unsigned long long trackedGpuBytesAtExit;
    };

    enum FsResultCode
    {
        FsResultSuccess = 0,
        FsResultInvalidArgument = 1,
        FsResultNotImplemented = 2,
        FsResultGpuNotAvailable = 3,
        FsResultImageLoadFailed = 4,
        FsResultAlignmentFailed = 5,
        FsResultStackFailed = 6,
        FsResultExportFailed = 7,
        FsResultTrialLimitExceeded = 8,
    };

    FS_EXPORT int FsEstimateRuntime(const FsEstimateRequest* request, FsEstimateResult* result);
    FS_EXPORT int FsGetVersion(wchar_t* buffer, int bufferChars);
    FS_EXPORT int FsRunFocusStack(const wchar_t* manifestPath, wchar_t* errorBuffer, int errorBufferChars);
    FS_EXPORT int FsProbeAlignment(const wchar_t* referenceImagePath,
                                   const wchar_t* inputImagePath,
                                   int probeMode,
                                   wchar_t* errorBuffer,
                                   int errorBufferChars);

    // Benchmark wrapper: runs FsRunFocusStack and reports wall-clock milliseconds.
    FS_EXPORT int FsBenchmarkRun(const wchar_t* manifestPath,
                                 wchar_t* errorBuffer, int errorBufferChars,
                                 double* elapsedMs,
                                 FsBenchmarkTelemetry* telemetry);
}