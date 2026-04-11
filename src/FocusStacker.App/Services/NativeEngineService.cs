using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Windows.Media.Imaging;
using FocusStacker.Core;

namespace FocusStacker.App.Services;

public sealed class NativeEngineService
{
    private const string NativeLibraryName = "FocusStacker.Native.dll";
    private const string CuviPathVariable = "CUVI_PATH";
    private const string CuviRootVariable = "CUVI_ROOT";
    private const int CuviMaxInputDimension = 1000;

    public bool CuviIntegrationEnabled { get; set; } = true;

    public RuntimeEstimate EstimateRuntime(FocusStackJob job)
    {
        EnsureCuviOnPath();

        if (job.InputPaths.Count == 0)
        {
            return new RuntimeEstimate
            {
                Duration = TimeSpan.Zero,
                ConfidencePercent = 0,
                Summary = "Estimate unavailable until input images are added.",
            };
        }

        var request = new NativeEstimateRequest
        {
            ImageCount = job.InputPaths.Count,
            AlignImages = job.AlignBeforeStack ? 1 : 0,
            AverageMegapixelsTimes100 = CalculateAverageMegapixelsTimes100(job),
        };

        try
        {
            if (File.Exists(GetNativeEnginePath()))
            {
                var resultCode = FsEstimateRuntime(ref request, out var nativeResult);
                if (resultCode == 0)
                {
                    return new RuntimeEstimate
                    {
                        Duration = TimeSpan.FromSeconds(nativeResult.EstimatedSeconds),
                        ConfidencePercent = nativeResult.ConfidencePercent,
                        Summary = $"Estimated merge time: {nativeResult.EstimatedSeconds} seconds on the current machine profile.",
                    };
                }
            }
        }
        catch (DllNotFoundException)
        {
        }
        catch (EntryPointNotFoundException)
        {
        }

        return CreateManagedFallbackEstimate(job, request.AverageMegapixelsTimes100 / 100d);
    }

    public EngineDiagnostics GetDiagnostics()
    {
        EnsureCuviOnPath();
        var nativePath = GetNativeEnginePath();
        var present = File.Exists(nativePath);
        var cuviPath = GetConfiguredCuviBinDirectory();
        var version = TryGetNativeVersion();
        var cuviState = !CuviIntegrationEnabled
            ? "CUVI runtime checks are disabled in app settings."
            : string.IsNullOrWhiteSpace(cuviPath)
                ? "CUVI runtime path is not configured. Set CUVI_PATH to the CUVI bin directory or CUVI_ROOT to the SDK root when using the CUVI backend."
                : $"CUVI runtime path: {cuviPath}";

        return new EngineDiagnostics
        {
            NativeEnginePresent = present,
            NativeEnginePath = nativePath,
            NativeEngineVersion = version,
            Message = present
                ? $"Native engine located at {nativePath}. {cuviState} Engine version: {version ?? "unavailable"}."
                : $"Native engine DLL not found at {nativePath}. The UI is using a managed runtime estimate fallback and merge requests will stop at the native boundary. {cuviState}",
        };
    }

    public async Task<EngineInvocationResult> ProcessAsync(FocusStackJob job, IProgress<EngineProgressInfo> progress, CancellationToken cancellationToken)
    {
        EnsureCuviOnPath();

        if (!File.Exists(GetNativeEnginePath()))
        {
            await Task.Delay(350, cancellationToken);
            return new EngineInvocationResult
            {
                Succeeded = false,
                FinalStage = ProcessingStage.Failed,
                Message = "Native engine DLL not found. Build src/FocusStacker.Native and place the resulting FocusStacker.Native.dll next to the app before running a merge.",
            };
        }

        progress.Report(new EngineProgressInfo
        {
            Stage = ProcessingStage.Validating,
            PercentComplete = 5,
            Message = "Validated stack request and calculated baseline estimate.",
        });

        await Task.Delay(250, cancellationToken);

        var preparedJob = await PrepareJobForNativeProcessingAsync(job, cancellationToken);
        var preparationMessage = preparedJob.ResizedImageCount > 0
            ? $"Prepared manifest for native processing and resized {preparedJob.ResizedImageCount} oversized input(s) for CUVI compatibility."
            : "Prepared manifest for native processing.";

        progress.Report(new EngineProgressInfo
        {
            Stage = ProcessingStage.Loading,
            PercentComplete = 20,
            Message = preparationMessage,
        });

        var manifestPath = await WriteManifestAsync(preparedJob.Job, cancellationToken);

        try
        {
            if (job.AlignBeforeStack)
            {
                progress.Report(new EngineProgressInfo
                {
                    Stage = ProcessingStage.Aligning,
                    PercentComplete = 42,
                    Message = "Handing alignment-enabled job to the native engine.",
                });
            }
            else
            {
                progress.Report(new EngineProgressInfo
                {
                    Stage = ProcessingStage.Stacking,
                    PercentComplete = 58,
                    Message = "Handing stack job to the native engine.",
                });
            }

            await Task.Delay(150, cancellationToken);

            progress.Report(new EngineProgressInfo
            {
                Stage = ProcessingStage.Exporting,
                PercentComplete = 85,
                Message = "Waiting for native engine result and export status.",
            });

            var buffer = new StringBuilder(1024);
            var resultCode = FsRunFocusStack(manifestPath, buffer, buffer.Capacity);

            if (resultCode == 0)
            {
                progress.Report(new EngineProgressInfo
                {
                    Stage = ProcessingStage.Completed,
                    PercentComplete = 100,
                    Message = "Native engine reported success.",
                });

                return new EngineInvocationResult
                {
                    Succeeded = true,
                    FinalStage = ProcessingStage.Completed,
                    Message = $"Merge finished. Output written to {job.OutputPath}.",
                };
            }

            return new EngineInvocationResult
            {
                Succeeded = false,
                FinalStage = ProcessingStage.Failed,
                Message = string.IsNullOrWhiteSpace(buffer.ToString())
                    ? "The native engine returned a failure code."
                    : buffer.ToString(),
            };
        }
        catch (Win32Exception ex)
        {
            return new EngineInvocationResult
            {
                Succeeded = false,
                FinalStage = ProcessingStage.Failed,
                Message = $"Failed to invoke the native engine: {ex.Message}",
            };
        }
        catch (DllNotFoundException)
        {
            return new EngineInvocationResult
            {
                Succeeded = false,
                FinalStage = ProcessingStage.Failed,
                Message = "Native engine DLL could not be loaded. Build src/FocusStacker.Native and copy the DLL next to the WPF app output.",
            };
        }
        finally
        {
            TryDelete(manifestPath);
            TryDeleteDirectory(preparedJob.TempInputDirectory);
        }
    }

    public IntegrationStatus GetCuviStatus()
    {
        var cuviBin = GetConfiguredCuviBinDirectory();
        var cuviDll = string.IsNullOrWhiteSpace(cuviBin) ? null : Path.Combine(cuviBin, "cuvi64_202.dll");
        var available = !string.IsNullOrWhiteSpace(cuviDll) && File.Exists(cuviDll);

        var detail = available
            ? $"CUVI runtime DLL found at {cuviDll}. Backend selection still depends on the native DLL staged next to the app."
            : "CUVI runtime DLL was not found. Set CUVI_PATH to the CUVI bin directory or CUVI_ROOT to the SDK root.";

        if (!CuviIntegrationEnabled)
        {
            detail = "CUVI integration is disabled in app settings. " + detail;
        }

        return new IntegrationStatus
        {
            Available = available,
            Enabled = CuviIntegrationEnabled,
            Summary = available
                ? (CuviIntegrationEnabled ? "Available and enabled" : "Available but disabled")
                : (CuviIntegrationEnabled ? "Unavailable" : "Unavailable and disabled"),
            Detail = detail,
        };
    }

    private static async Task<PreparedJob> PrepareJobForNativeProcessingAsync(FocusStackJob job, CancellationToken cancellationToken)
    {
        if (!IsCuviBackend())
        {
            return new PreparedJob(job, null, 0);
        }

        return await Task.Run(() => PrepareCuviJob(job, cancellationToken), cancellationToken);
    }

    private static PreparedJob PrepareCuviJob(FocusStackJob job, CancellationToken cancellationToken)
    {
        string? tempInputDirectory = null;
        var preparedInputs = new List<string>(job.InputPaths.Count);
        var resizedImageCount = 0;

        for (var index = 0; index < job.InputPaths.Count; index++)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var inputPath = job.InputPaths[index];
            var (width, height) = ReadImageDimensions(inputPath);
            if (Math.Max(width, height) <= CuviMaxInputDimension)
            {
                preparedInputs.Add(inputPath);
                continue;
            }

            tempInputDirectory ??= Path.Combine(Path.GetTempPath(), $"fostack-cuvi-inputs-{Guid.NewGuid():N}");
            Directory.CreateDirectory(tempInputDirectory);

            var targetPath = Path.Combine(tempInputDirectory, $"{index:D4}_{Path.GetFileNameWithoutExtension(inputPath)}.tif");
            ResizeImageToTiff(inputPath, targetPath, CuviMaxInputDimension);
            preparedInputs.Add(targetPath);
            resizedImageCount++;
        }

        if (resizedImageCount == 0)
        {
            return new PreparedJob(job, tempInputDirectory, 0);
        }

        var preparedJob = new FocusStackJob
        {
            InputPaths = preparedInputs,
            OutputPath = job.OutputPath,
            OutputFormat = job.OutputFormat,
            AlignBeforeStack = job.AlignBeforeStack,
            TotalInputBytes = preparedInputs.Sum(path => new FileInfo(path).Length),
            CustomSettings = job.CustomSettings,
        };

        return new PreparedJob(preparedJob, tempInputDirectory, resizedImageCount);
    }

    private static RuntimeEstimate CreateManagedFallbackEstimate(FocusStackJob job, double averageMegapixels)
    {
        var normalizedMegapixels = averageMegapixels <= 0 ? 24 : averageMegapixels;
        var seconds = 6 + (job.InputPaths.Count * normalizedMegapixels * 0.14);
        if (job.AlignBeforeStack)
        {
            seconds *= 1.65;
        }

        seconds += Math.Clamp(job.TotalInputBytes / 1024d / 1024d / 180d, 0, 40);

        return new RuntimeEstimate
        {
            Duration = TimeSpan.FromSeconds(Math.Ceiling(seconds)),
            ConfidencePercent = 58,
            Summary = job.AlignBeforeStack
                ? "Estimate includes alignment overhead and is based on a managed heuristic until the CUVI-native DLL is built."
                : "Estimate is based on stack size, file size, and output settings until the CUVI-native DLL is built.",
        };
    }

    private static int CalculateAverageMegapixelsTimes100(FocusStackJob job)
    {
        if (job.InputPaths.Count == 0)
        {
            return 0;
        }

        var averageBytes = job.TotalInputBytes / Math.Max(job.InputPaths.Count, 1);
        var estimatedMegapixels = Math.Clamp(averageBytes / 220000d, 12, 61);
        return (int)Math.Round(estimatedMegapixels * 100, MidpointRounding.AwayFromZero);
    }

    private static string GetNativeEnginePath()
    {
        return Path.Combine(AppContext.BaseDirectory, NativeLibraryName);
    }

    /// <summary>
    /// Ensures the CUVI bin directory is on the process PATH so that
    /// cuvi64_202.dll and its CUDA/OpenCV dependencies can be located at
    /// runtime when FocusStacker.Native.dll is loaded.
    /// </summary>
    private void EnsureCuviOnPath()
    {
        if (!CuviIntegrationEnabled)
        {
            return;
        }

        var cuviBinSubdirectory = GetConfiguredCuviBinDirectory();
        if (string.IsNullOrWhiteSpace(cuviBinSubdirectory))
        {
            return;
        }

        var currentPath = Environment.GetEnvironmentVariable("PATH") ?? string.Empty;
        if (currentPath.Contains(cuviBinSubdirectory, StringComparison.OrdinalIgnoreCase))
        {
            return;
        }

        Environment.SetEnvironmentVariable("PATH", cuviBinSubdirectory + ";" + currentPath);
    }

    private static string? GetConfiguredCuviBinDirectory()
    {
        var configuredBin = Environment.GetEnvironmentVariable(CuviPathVariable);
        if (!string.IsNullOrWhiteSpace(configuredBin))
        {
            return configuredBin;
        }

        var configuredRoot = Environment.GetEnvironmentVariable(CuviRootVariable);
        if (!string.IsNullOrWhiteSpace(configuredRoot))
        {
            return Path.Combine(configuredRoot, "bin");
        }

        return null;
    }

    private static async Task<string> WriteManifestAsync(FocusStackJob job, CancellationToken cancellationToken)
    {
        var manifest = new
        {
            inputs = job.InputPaths,
            output = job.OutputPath,
            outputFormat = job.OutputFormat.ToString(),
            alignBeforeStack = job.AlignBeforeStack,
            totalInputBytes = job.TotalInputBytes,
            customSettings = new
            {
                energyRadius = job.CustomSettings.EnergyRadius,
                blendExponent = job.CustomSettings.BlendExponent,
                useStackOrderDepthPrior = job.CustomSettings.UseStackOrderDepthPrior,
                stackOrderDirection = job.CustomSettings.StackOrderDirection.ToString(),
                depthPriorStrength = job.CustomSettings.DepthPriorStrength,
            },
        };

        var manifestPath = Path.Combine(Path.GetTempPath(), $"fostack-job-{Guid.NewGuid():N}.json");
        var json = JsonSerializer.Serialize(manifest, new JsonSerializerOptions { WriteIndented = true });
        await File.WriteAllTextAsync(manifestPath, json, cancellationToken);
        return manifestPath;
    }

    private static string? TryGetNativeVersion()
    {
        try
        {
            if (!File.Exists(GetNativeEnginePath()))
            {
                return null;
            }

            var buffer = new StringBuilder(256);
            var result = FsGetVersion(buffer, buffer.Capacity);
            return result == 0 ? buffer.ToString() : null;
        }
        catch (DllNotFoundException)
        {
            return null;
        }
        catch (EntryPointNotFoundException)
        {
            return null;
        }
    }

    private static bool IsCuviBackend()
    {
        var version = TryGetNativeVersion();
        return version is not null && version.Contains("CUVI", StringComparison.OrdinalIgnoreCase);
    }

    private static (int Width, int Height) ReadImageDimensions(string path)
    {
        using var stream = File.OpenRead(path);
        var decoder = BitmapDecoder.Create(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
        var frame = decoder.Frames[0];
        return (frame.PixelWidth, frame.PixelHeight);
    }

    private static void ResizeImageToTiff(string sourcePath, string targetPath, int maxDimension)
    {
        using var input = File.OpenRead(sourcePath);
        var decoder = BitmapDecoder.Create(input, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
        var frame = decoder.Frames[0];

        var scale = Math.Min(1.0, maxDimension / (double)Math.Max(frame.PixelWidth, frame.PixelHeight));
        BitmapSource output = frame;
        if (scale < 1.0)
        {
            var transformed = new TransformedBitmap(frame, new System.Windows.Media.ScaleTransform(scale, scale));
            transformed.Freeze();
            output = transformed;
        }

        var encoder = new TiffBitmapEncoder
        {
            Compression = TiffCompressOption.None,
        };
        encoder.Frames.Add(BitmapFrame.Create(output));

        using var outputStream = File.Create(targetPath);
        encoder.Save(outputStream);
    }

    private static void TryDelete(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
        catch (IOException)
        {
        }
    }

    private static void TryDeleteDirectory(string? path)
    {
        if (string.IsNullOrWhiteSpace(path))
        {
            return;
        }

        try
        {
            if (Directory.Exists(path))
            {
                Directory.Delete(path, true);
            }
        }
        catch (IOException)
        {
        }
    }

    [DllImport(NativeLibraryName, CallingConvention = CallingConvention.Cdecl, EntryPoint = "FsEstimateRuntime")]
    private static extern int FsEstimateRuntime(ref NativeEstimateRequest request, out NativeEstimateResult result);

    [DllImport(NativeLibraryName, CallingConvention = CallingConvention.Cdecl, EntryPoint = "FsRunFocusStack", CharSet = CharSet.Unicode)]
    private static extern int FsRunFocusStack(string manifestPath, StringBuilder errorBuffer, int errorBufferChars);

    [DllImport(NativeLibraryName, CallingConvention = CallingConvention.Cdecl, EntryPoint = "FsGetVersion", CharSet = CharSet.Unicode)]
    private static extern int FsGetVersion(StringBuilder buffer, int bufferChars);

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeEstimateRequest
    {
        public int ImageCount;
        public int AlignImages;
        public int AverageMegapixelsTimes100;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeEstimateResult
    {
        public int EstimatedSeconds;
        public int ConfidencePercent;
    }

    private sealed record PreparedJob(FocusStackJob Job, string? TempInputDirectory, int ResizedImageCount);
}