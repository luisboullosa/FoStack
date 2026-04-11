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

    public LlmIntegrationSettings Llm { get; set; } = new();

    public TuningPreviewSettings TuningPreview { get; set; } = new();

    public CustomFocusStackSettings CustomSettings { get; set; } = new();

    public PanelLayoutSettings PanelLayout { get; set; } = new();

    public MergeTelemetrySettings MergeTelemetry { get; set; } = new();
}

public enum LlmProviderKind
{
    LlamaCppServer,
    Ollama,
    OpenAiCompatible,
}

public sealed class LlmIntegrationSettings
{
    public bool Enabled { get; set; } = true;

    public LlmProviderKind Provider { get; set; } = LlmProviderKind.LlamaCppServer;

    public string SelectedModel { get; set; } = "minicpm-v";

    public string LlamaCppBaseUrl { get; set; } = "http://127.0.0.1:8080/v1";

    public string LlamaCppExecutablePath { get; set; } = string.Empty;

    public string LlamaCppModelDirectory { get; set; } = string.Empty;

    public string OllamaBaseUrl { get; set; } = "http://localhost:11434";

    public string OpenAiCompatibleBaseUrl { get; set; } = string.Empty;

    public string OpenAiCompatibleApiKeyEnvVar { get; set; } = "OPENAI_API_KEY";
}

public sealed class TuningPreviewSettings
{
    public bool UseRegionOfInterest { get; set; }

    public double XPercent { get; set; } = 25;

    public double YPercent { get; set; } = 25;

    public double WidthPercent { get; set; } = 50;

    public double HeightPercent { get; set; } = 50;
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