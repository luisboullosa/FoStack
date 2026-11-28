#nullable enable
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Windows.Media.Imaging;

// -----------------------------------------------------------------------
//  P/Invoke declarations (same as NativeEngineService, standalone copy)
// -----------------------------------------------------------------------
const string Dll = "FocusStacker.Native.dll";

[DllImport(Dll, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode)]
static extern int FsGetVersion(StringBuilder buffer, int bufferChars);

[DllImport(Dll, CallingConvention = CallingConvention.Cdecl)]
static extern int FsEstimateRuntime(ref EstimateRequest request, out EstimateResult result);

[DllImport(Dll, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode)]
static extern int FsRunFocusStack(string manifestPath, StringBuilder errorBuffer, int errorBufferChars);

[DllImport(Dll, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode)]
static extern int FsBenchmarkRun(string manifestPath, StringBuilder errorBuffer, int errorBufferChars, out double elapsedMs, out BenchmarkTelemetry telemetry);

[DllImport(Dll, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode)]
static extern int FsProbeAlignment(string referenceImagePath, string inputImagePath, int probeMode, StringBuilder errorBuffer, int errorBufferChars);

// -----------------------------------------------------------------------
//  Command dispatch
// -----------------------------------------------------------------------
if (args.Length < 1)
{
    Console.Error.WriteLine("Usage: TestRunner <command> [args...]");
    Console.Error.WriteLine("Commands: version | estimate | estimate-set <inputDir> [--align] [--max-dimension <px>] | smoke <inputDir> <output> [--align] [--max-dimension <px>] [--energy-radius <1-15>] [--blend-exponent <0.5-20>] [--use-stack-order-depth-prior] [--stack-order-direction <NearToFar|FarToNear>] [--depth-prior-strength <0-8>] | benchmark <inputDir> <output> [--align] [--max-dimension <px>] [--energy-radius <1-15>] [--blend-exponent <0.5-20>] [--use-stack-order-depth-prior] [--stack-order-direction <NearToFar|FarToNear>] [--depth-prior-strength <0-8>] | probe-align <referenceImage> <inputImage> <mode> [--max-dimension <px>]");
    return 1;
}

var command = args[0].ToLowerInvariant();

try
{
    return command switch
    {
        "version"   => RunVersion(),
        "estimate"  => RunEstimate(),
        "estimate-set" => RunEstimateSet(args),
        "smoke"     => RunSmoke(args),
        "benchmark" => RunBenchmark(args),
        "probe-align" => RunProbeAlign(args),
        _           => Error($"Unknown command: {command}")
    };
}
catch (DllNotFoundException ex)
{
    Console.Error.WriteLine($"FAIL: {ex.Message}");
    Console.Error.WriteLine("Ensure FocusStacker.Native.dll is next to this executable.");
    return 99;
}

// -----------------------------------------------------------------------
//  Commands
// -----------------------------------------------------------------------

static int RunVersion()
{
    var buf = new StringBuilder(256);
    int rc = FsGetVersion(buf, buf.Capacity);
    if (rc != 0) return Error($"FsGetVersion returned {rc}");
    Console.WriteLine($"OK  version={buf}");
    return 0;
}

static int RunEstimate()
{
    var req = new EstimateRequest { ImageCount = 5, AlignImages = 0, AvgMpx100 = 2400 };
    int rc = FsEstimateRuntime(ref req, out var res);
    if (rc != 0) return Error($"FsEstimateRuntime returned {rc}");
    if (res.EstimatedSeconds <= 0) return Error("Estimate returned non-positive seconds");
    Console.WriteLine($"OK  estimate={res.EstimatedSeconds}s confidence={res.ConfidencePercent}%");
    return 0;
}

static int RunEstimateSet(string[] args)
{
    if (args.Length < 2) return Error("Usage: estimate-set <inputDir> [--align] [--max-dimension <px>]");

    var images = CollectInputImages(args[1]);
    if (images.Count < 2)
    {
        return Error($"Need >=2 images in {args[1]}, found {images.Count}");
    }

    string? resizedInputDirectory = null;
    if (GetMaxDimension(args) is int maxDimension)
    {
        (images, resizedInputDirectory) = PrepareInputs(images, maxDimension);
    }

    try
    {
        var averageMegapixels = images
            .Select(ReadDimensions)
            .Average(dimensions => (dimensions.width * dimensions.height) / 1_000_000.0);

        var request = new EstimateRequest
        {
            ImageCount = images.Count,
            AlignImages = args.Contains("--align") ? 1 : 0,
            AvgMpx100 = (int)Math.Round(averageMegapixels * 100, MidpointRounding.AwayFromZero)
        };

        int rc = FsEstimateRuntime(ref request, out var result);
        if (rc != 0) return Error($"FsEstimateRuntime returned {rc}");

        Console.WriteLine($"OK  estimate={result.EstimatedSeconds}s confidence={result.ConfidencePercent}% images={request.ImageCount} avgMpx={averageMegapixels:F2}");
        return 0;
    }
    finally
    {
        TryDeleteDirectory(resizedInputDirectory);
    }
}

static int RunSmoke(string[] args)
{
    if (args.Length < 3) return Error("Usage: smoke <inputDir> <outputPath>");
    var (manifest, cleanup) = WriteManifest(args[1], args[2], args.Contains("--align"), GetMaxDimension(args), ParseCustomSettings(args));
    var errBuf = new StringBuilder(1024);
    int rc = FsRunFocusStack(manifest, errBuf, errBuf.Capacity);
    cleanup();
    if (rc != 0)
    {
        Console.Error.WriteLine($"FAIL  code={rc} msg={errBuf}");
        return rc;
    }
    if (!File.Exists(args[2]))
    {
        Console.Error.WriteLine("FAIL  output file was not created");
        return 1;
    }
    var size = new FileInfo(args[2]).Length;
    Console.WriteLine($"OK  output={args[2]} size={size / 1024}KB");
    return 0;
}

static int RunBenchmark(string[] args)
{
    if (args.Length < 3) return Error("Usage: benchmark <inputDir> <outputPath> [--align]");
    var (manifest, cleanup) = WriteManifest(args[1], args[2], args.Contains("--align"), GetMaxDimension(args), ParseCustomSettings(args));
    var errBuf = new StringBuilder(1024);
    int rc = FsBenchmarkRun(manifest, errBuf, errBuf.Capacity, out double ms, out var telemetry);
    cleanup();
    if (rc != 0)
    {
        Console.Error.WriteLine($"FAIL  code={rc} msg={errBuf}");
        return rc;
    }
    if (!File.Exists(args[2]))
    {
        Console.Error.WriteLine("FAIL  output file was not created");
        return 1;
    }
    var size = new FileInfo(args[2]).Length;
    Console.WriteLine($"OK  elapsed={ms:F0}ms output={args[2]} size={size / 1024}KB");
    var telemetryPayload = new
    {
        available = telemetry.StageTelemetryAvailable != 0,
        imageCount = telemetry.ImageCount,
        pyramidLevels = telemetry.PyramidLevels,
        resizedImageCount = telemetry.ResizedImageCount,
        loadImagesMs = Math.Round(telemetry.LoadImagesMs, 3),
        resizeImagesMs = Math.Round(telemetry.ResizeImagesMs, 3),
        pyramidBuildMs = Math.Round(telemetry.PyramidBuildMs, 3),
        focusMeasureMs = Math.Round(telemetry.FocusMeasureMs, 3),
        fusionMs = Math.Round(telemetry.FusionMs, 3),
        normalizeMs = Math.Round(telemetry.NormalizeMs, 3),
        reconstructionMs = Math.Round(telemetry.ReconstructionMs, 3),
        downloadMs = Math.Round(telemetry.DownloadMs, 3),
        exportMs = Math.Round(telemetry.ExportMs, 3),
        trackedGpuPeakBytes = telemetry.TrackedGpuPeakBytes,
        trackedGpuPeakMiB = Math.Round(telemetry.TrackedGpuPeakBytes / 1048576d, 3),
        trackedGpuBytesAtExit = telemetry.TrackedGpuBytesAtExit,
        trackedGpuBytesAtExitMiB = Math.Round(telemetry.TrackedGpuBytesAtExit / 1048576d, 3)
    };
    Console.WriteLine($"TELEMETRY {JsonSerializer.Serialize(telemetryPayload)}");
    return 0;
}

static int RunProbeAlign(string[] args)
{
    if (args.Length < 4) return Error("Usage: probe-align <referenceImage> <inputImage> <mode> [--max-dimension <px>]");
    if (!int.TryParse(args[3], out var probeMode)) return Error("Probe mode must be an integer.");

    var referenceImagePath = args[1];
    var inputImagePath = args[2];
    string? tempDirectory = null;

    if (GetMaxDimension(args) is int maxDimension)
    {
        (referenceImagePath, inputImagePath, tempDirectory) = PrepareProbeInputs(referenceImagePath, inputImagePath, maxDimension);
    }

    var errBuf = new StringBuilder(2048);
    int rc = FsProbeAlignment(referenceImagePath, inputImagePath, probeMode, errBuf, errBuf.Capacity);
    TryDeleteDirectory(tempDirectory);
    if (rc != 0)
    {
        Console.Error.WriteLine($"FAIL  code={rc} msg={errBuf}");
        return rc;
    }

    Console.WriteLine($"OK  {errBuf}");
    return 0;
}

// -----------------------------------------------------------------------
//  Helpers
// -----------------------------------------------------------------------

static int Error(string msg) { Console.Error.WriteLine($"FAIL  {msg}"); return 1; }

static int? GetMaxDimension(string[] args)
{
    for (var index = 0; index < args.Length - 1; index++)
    {
        if (!args[index].Equals("--max-dimension", StringComparison.OrdinalIgnoreCase))
        {
            continue;
        }

        if (!int.TryParse(args[index + 1], out var value) || value <= 0)
        {
            throw new InvalidOperationException("--max-dimension must be followed by a positive integer.");
        }

        return value;
    }

    return null;
}

static int? GetIntOption(string[] args, string optionName)
{
    for (var index = 0; index < args.Length - 1; index++)
    {
        if (!args[index].Equals(optionName, StringComparison.OrdinalIgnoreCase))
        {
            continue;
        }

        if (!int.TryParse(args[index + 1], out var value))
        {
            throw new InvalidOperationException($"{optionName} must be followed by an integer value.");
        }

        return value;
    }

    return null;
}

static double? GetDoubleOption(string[] args, string optionName)
{
    for (var index = 0; index < args.Length - 1; index++)
    {
        if (!args[index].Equals(optionName, StringComparison.OrdinalIgnoreCase))
        {
            continue;
        }

        if (!double.TryParse(args[index + 1], out var value))
        {
            throw new InvalidOperationException($"{optionName} must be followed by a numeric value.");
        }

        return value;
    }

    return null;
}

static string? GetStringOption(string[] args, string optionName)
{
    for (var index = 0; index < args.Length - 1; index++)
    {
        if (args[index].Equals(optionName, StringComparison.OrdinalIgnoreCase))
        {
            return args[index + 1];
        }
    }

    return null;
}

static CustomSettingsManifest ParseCustomSettings(string[] args)
{
    var stackOrderDirection = GetStringOption(args, "--stack-order-direction") ?? "NearToFar";
    if (!stackOrderDirection.Equals("NearToFar", StringComparison.OrdinalIgnoreCase)
        && !stackOrderDirection.Equals("FarToNear", StringComparison.OrdinalIgnoreCase))
    {
        throw new InvalidOperationException("--stack-order-direction must be NearToFar or FarToNear.");
    }

    var energyRadius = Math.Clamp(GetIntOption(args, "--energy-radius") ?? 7, 1, 15);
    var blendExponent = Math.Clamp(GetDoubleOption(args, "--blend-exponent") ?? 6.0, 0.5, 20.0);
    var depthPriorStrength = Math.Clamp(GetDoubleOption(args, "--depth-prior-strength") ?? 1.5, 0.0, 8.0);

    return new CustomSettingsManifest(
        energyRadius,
        blendExponent,
        args.Contains("--use-stack-order-depth-prior", StringComparer.OrdinalIgnoreCase),
        stackOrderDirection,
        depthPriorStrength);
}

static List<string> CollectInputImages(string inputDir)
{
    return Directory.GetFiles(inputDir)
        .Where(f => new[] { ".tif", ".tiff", ".dng", ".jpg", ".jpeg" }
            .Contains(Path.GetExtension(f).ToLowerInvariant()))
        .OrderBy(f => f)
        .ToList();
}

static (string manifestPath, Action cleanup) WriteManifest(string inputDir, string outputPath, bool align, int? maxDimension, CustomSettingsManifest customSettings)
{
    var images = CollectInputImages(inputDir);

    if (images.Count < 2)
        throw new InvalidOperationException($"Need ≥2 images in {inputDir}, found {images.Count}");

    string? resizedInputDirectory = null;
    if (maxDimension is int maxDimensionValue)
    {
        (images, resizedInputDirectory) = PrepareInputs(images, maxDimensionValue);
    }

    var ext = Path.GetExtension(outputPath).ToLowerInvariant();
    var manifest = new
    {
        inputs = images,
        output = outputPath,
        outputFormat = ext is ".jpg" or ".jpeg" ? "Jpg" : "Tiff",
        alignBeforeStack = align,
        totalInputBytes = images.Sum(f => new FileInfo(f).Length),
        customSettings = new
        {
            energyRadius = customSettings.EnergyRadius,
            blendExponent = customSettings.BlendExponent,
            useStackOrderDepthPrior = customSettings.UseStackOrderDepthPrior,
            stackOrderDirection = customSettings.StackOrderDirection,
            depthPriorStrength = customSettings.DepthPriorStrength,
        }
    };

    var path = Path.Combine(Path.GetTempPath(), $"fostack-test-{Guid.NewGuid():N}.json");
    File.WriteAllText(path, JsonSerializer.Serialize(manifest, new JsonSerializerOptions { WriteIndented = true }));
    return (path, () =>
    {
        try { File.Delete(path); } catch { }
        try
        {
            if (!string.IsNullOrWhiteSpace(resizedInputDirectory) && Directory.Exists(resizedInputDirectory))
            {
                Directory.Delete(resizedInputDirectory, true);
            }
        }
        catch { }
    });
}

static (List<string> images, string? tempDirectory) PrepareInputs(List<string> images, int maxDimension)
{
    string? tempDirectory = null;
    var preparedImages = new List<string>(images.Count);

    foreach (var image in images)
    {
        var dimensions = ReadDimensions(image);
        if (Math.Max(dimensions.width, dimensions.height) <= maxDimension)
        {
            preparedImages.Add(image);
            continue;
        }

        tempDirectory ??= Path.Combine(Path.GetTempPath(), $"fostack-test-inputs-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDirectory);

        var targetName = Path.GetFileNameWithoutExtension(image) + ".tif";
        var targetPath = Path.Combine(tempDirectory, targetName);
        ResizeToTiff(image, targetPath, maxDimension);
        preparedImages.Add(targetPath);
    }

    return (preparedImages, tempDirectory);
}

static (string referenceImagePath, string inputImagePath, string? tempDirectory) PrepareProbeInputs(string referenceImagePath, string inputImagePath, int maxDimension)
{
    var images = new List<string> { referenceImagePath, inputImagePath };
    var (preparedImages, tempDirectory) = PrepareInputs(images, maxDimension);
    return (preparedImages[0], preparedImages[1], tempDirectory);
}

static (int width, int height) ReadDimensions(string path)
{
    using var stream = File.OpenRead(path);
    var decoder = BitmapDecoder.Create(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
    var frame = decoder.Frames[0];
    return (frame.PixelWidth, frame.PixelHeight);
}

static void ResizeToTiff(string sourcePath, string targetPath, int maxDimension)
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
        Compression = TiffCompressOption.None
    };
    encoder.Frames.Add(BitmapFrame.Create(output));

    using var outputStream = File.Create(targetPath);
    encoder.Save(outputStream);
}

static void TryDeleteDirectory(string? path)
{
    try
    {
        if (!string.IsNullOrWhiteSpace(path) && Directory.Exists(path))
        {
            Directory.Delete(path, true);
        }
    }
    catch
    {
    }
}

// -----------------------------------------------------------------------
//  Interop structs
// -----------------------------------------------------------------------

[StructLayout(LayoutKind.Sequential)]
struct EstimateRequest
{
    public int ImageCount;
    public int AlignImages;
    public int AvgMpx100;
}

[StructLayout(LayoutKind.Sequential)]
struct EstimateResult
{
    public int EstimatedSeconds;
    public int ConfidencePercent;
}

[StructLayout(LayoutKind.Sequential)]
struct BenchmarkTelemetry
{
    public int StageTelemetryAvailable;
    public int ImageCount;
    public int PyramidLevels;
    public int ResizedImageCount;
    public double LoadImagesMs;
    public double ResizeImagesMs;
    public double PyramidBuildMs;
    public double FocusMeasureMs;
    public double FusionMs;
    public double NormalizeMs;
    public double ReconstructionMs;
    public double DownloadMs;
    public double ExportMs;
    public ulong TrackedGpuPeakBytes;
    public ulong TrackedGpuBytesAtExit;
}

sealed record CustomSettingsManifest(
    int EnergyRadius,
    double BlendExponent,
    bool UseStackOrderDepthPrior,
    string StackOrderDirection,
    double DepthPriorStrength);
