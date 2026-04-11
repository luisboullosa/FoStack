namespace FocusStacker.Core;

public enum StackOutputFormat
{
    Tiff,
    Jpg,
}

public enum StackOrderDirection
{
    NearToFar,
    FarToNear,
}

public enum ProcessingStage
{
    Idle,
    Validating,
    Loading,
    Aligning,
    Stacking,
    Exporting,
    Completed,
    Failed,
    Cancelled,
}

public sealed class FocusStackJob
{
    public required IReadOnlyList<string> InputPaths { get; init; }

    public required string OutputPath { get; init; }

    public required StackOutputFormat OutputFormat { get; init; }

    public bool AlignBeforeStack { get; init; }

    public long TotalInputBytes { get; init; }

    public CustomFocusStackSettings CustomSettings { get; init; } = new();

    public IReadOnlyList<string> Validate()
    {
        var errors = new List<string>();

        if (InputPaths.Count < 2)
        {
            errors.Add("Choose at least two images for a stack.");
        }

        if (string.IsNullOrWhiteSpace(OutputPath))
        {
            errors.Add("Choose an output file.");
        }

        if (InputPaths.Any(path => !File.Exists(path)))
        {
            errors.Add("One or more input files no longer exist on disk.");
        }

        if (!string.IsNullOrWhiteSpace(OutputPath))
        {
            var outputDirectory = Path.GetDirectoryName(OutputPath);
            if (string.IsNullOrWhiteSpace(outputDirectory) || !Directory.Exists(outputDirectory))
            {
                errors.Add("The selected output folder does not exist.");
            }

            var expectedExtension = OutputFormat == StackOutputFormat.Tiff ? ".tif" : ".jpg";
            var actualExtension = Path.GetExtension(OutputPath);
            if (!actualExtension.Equals(expectedExtension, StringComparison.OrdinalIgnoreCase))
            {
                errors.Add($"The output file extension must match the selected format ({expectedExtension}).");
            }
        }

        var unsupported = InputPaths
            .Where(path => !IsSupportedInput(path))
            .Select(Path.GetExtension)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToArray();

        if (unsupported.Length > 0)
        {
            errors.Add($"Unsupported input format(s): {string.Join(", ", unsupported)}.");
        }

        if (InputPaths.Any(path => string.Equals(Path.GetExtension(path), ".nef", StringComparison.OrdinalIgnoreCase)))
        {
            errors.Add("Direct NEF ingestion is not implemented in v1. Convert NEF files to DNG or TIFF first.");
        }

        if (InputPaths.Count > 1000)
        {
            errors.Add("Stacks above 1000 images are not supported in the current UI workflow.");
        }

        if (CustomSettings.EnergyRadius is < 1 or > 15)
        {
            errors.Add("Energy radius must be between 1 and 15.");
        }

        if (CustomSettings.BlendExponent is < 0.5 or > 20)
        {
            errors.Add("Blend exponent must be between 0.5 and 20.");
        }

        if (CustomSettings.DepthPriorStrength is < 0 or > 8)
        {
            errors.Add("Depth-prior strength must be between 0 and 8.");
        }

        return errors;
    }

    public static bool IsSupportedInput(string path)
    {
        var extension = Path.GetExtension(path);
        return extension.Equals(".dng", StringComparison.OrdinalIgnoreCase)
            || extension.Equals(".tif", StringComparison.OrdinalIgnoreCase)
            || extension.Equals(".tiff", StringComparison.OrdinalIgnoreCase)
            || extension.Equals(".nef", StringComparison.OrdinalIgnoreCase);
    }
}

public sealed record CustomFocusStackSettings
{
    public int EnergyRadius { get; init; } = 7;

    public double BlendExponent { get; init; } = 6.0;

    public bool UseStackOrderDepthPrior { get; init; }

    public StackOrderDirection StackOrderDirection { get; init; } = StackOrderDirection.NearToFar;

    public double DepthPriorStrength { get; init; } = 1.5;
}

public sealed class RuntimeEstimate
{
    public required TimeSpan Duration { get; init; }

    public required int ConfidencePercent { get; init; }

    public required string Summary { get; init; }
}

public sealed class EngineProgressInfo
{
    public required ProcessingStage Stage { get; init; }

    public required double PercentComplete { get; init; }

    public required string Message { get; init; }
}

public sealed class EngineDiagnostics
{
    public required bool NativeEnginePresent { get; init; }

    public required string NativeEnginePath { get; init; }

    public string? NativeEngineVersion { get; init; }

    public required string Message { get; init; }
}

public sealed class EngineInvocationResult
{
    public required bool Succeeded { get; init; }

    public required ProcessingStage FinalStage { get; init; }

    public required string Message { get; init; }
}