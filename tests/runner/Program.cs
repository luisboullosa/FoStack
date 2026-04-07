using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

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
static extern int FsBenchmarkRun(string manifestPath, StringBuilder errorBuffer, int errorBufferChars, out double elapsedMs);

// -----------------------------------------------------------------------
//  Command dispatch
// -----------------------------------------------------------------------
if (args.Length < 1)
{
    Console.Error.WriteLine("Usage: TestRunner <command> [args...]");
    Console.Error.WriteLine("Commands: version | estimate | smoke <inputDir> <output> | benchmark <inputDir> <output> [--align]");
    return 1;
}

var command = args[0].ToLowerInvariant();

try
{
    return command switch
    {
        "version"   => RunVersion(),
        "estimate"  => RunEstimate(),
        "smoke"     => RunSmoke(args),
        "benchmark" => RunBenchmark(args),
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

static int RunSmoke(string[] args)
{
    if (args.Length < 3) return Error("Usage: smoke <inputDir> <outputPath>");
    var (manifest, cleanup) = WriteManifest(args[1], args[2], args.Contains("--align"));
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
    var (manifest, cleanup) = WriteManifest(args[1], args[2], args.Contains("--align"));
    var errBuf = new StringBuilder(1024);
    int rc = FsBenchmarkRun(manifest, errBuf, errBuf.Capacity, out double ms);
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
    return 0;
}

// -----------------------------------------------------------------------
//  Helpers
// -----------------------------------------------------------------------

static int Error(string msg) { Console.Error.WriteLine($"FAIL  {msg}"); return 1; }

static (string manifestPath, Action cleanup) WriteManifest(string inputDir, string outputPath, bool align)
{
    var images = Directory.GetFiles(inputDir)
        .Where(f => new[] { ".tif", ".tiff", ".dng", ".jpg", ".jpeg" }
            .Contains(Path.GetExtension(f).ToLowerInvariant()))
        .OrderBy(f => f)
        .ToList();

    if (images.Count < 2)
        throw new InvalidOperationException($"Need ≥2 images in {inputDir}, found {images.Count}");

    var ext = Path.GetExtension(outputPath).ToLowerInvariant();
    var manifest = new
    {
        inputs = images,
        output = outputPath,
        outputFormat = ext is ".jpg" or ".jpeg" ? "Jpg" : "Tiff",
        alignBeforeStack = align,
        totalInputBytes = images.Sum(f => new FileInfo(f).Length)
    };

    var path = Path.Combine(Path.GetTempPath(), $"fostack-test-{Guid.NewGuid():N}.json");
    File.WriteAllText(path, JsonSerializer.Serialize(manifest, new JsonSerializerOptions { WriteIndented = true }));
    return (path, () => { try { File.Delete(path); } catch { } });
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
