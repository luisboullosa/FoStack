using System.IO;
using System.Text.Json;
using FocusStacker.Core;

namespace FocusStacker.App.Services;

public sealed class AppSettingsService
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
    };

    private readonly string _settingsPath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "FoStack",
        "settings.json");

    public AppSettings Load()
    {
        try
        {
            if (!File.Exists(_settingsPath))
            {
                return new AppSettings();
            }

            var json = File.ReadAllText(_settingsPath);
            return JsonSerializer.Deserialize<AppSettings>(json, JsonOptions) ?? new AppSettings();
        }
        catch
        {
            return new AppSettings();
        }
    }

    public void Save(AppSettings settings)
    {
        try
        {
            var directory = Path.GetDirectoryName(_settingsPath);
            if (!string.IsNullOrWhiteSpace(directory))
            {
                Directory.CreateDirectory(directory);
            }

            var json = JsonSerializer.Serialize(settings, JsonOptions);
            File.WriteAllText(_settingsPath, json);
        }
        catch
        {
        }
    }
}

public sealed class AppSettings
{
    public bool OllamaEnabled { get; set; } = true;

    public bool CuviEnabled { get; set; } = true;

    public string OllamaModel { get; set; } = "minicpm-v";

    public CustomFocusStackSettings CustomSettings { get; set; } = new();

    public PanelLayoutSettings PanelLayout { get; set; } = new();

    public MergeTelemetrySettings MergeTelemetry { get; set; } = new();
}

public sealed class PanelLayoutSettings
{
    public bool InputExpanded { get; set; } = true;

    public bool ControlsExpanded { get; set; } = true;

    public bool ComparisonExpanded { get; set; }

    public bool ProgressExpanded { get; set; } = true;
}

public sealed class MergeTelemetrySettings
{
    public List<MergeTimingSample> History { get; set; } = [];
}

public sealed class MergeTimingSample
{
    public DateTimeOffset CompletedAt { get; set; } = DateTimeOffset.UtcNow;

    public int ImageCount { get; set; }

    public long TotalInputBytes { get; set; }

    public bool AlignBeforeStack { get; set; }

    public double EstimatedSeconds { get; set; }

    public double ActualSeconds { get; set; }

    public string OutputFormat { get; set; } = "Tiff";
}