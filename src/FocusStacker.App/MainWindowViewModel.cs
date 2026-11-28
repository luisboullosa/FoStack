using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.CompilerServices;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using FocusStacker.App.Services;
using FocusStacker.Core;

namespace FocusStacker.App;

public sealed class MainWindowViewModel : INotifyPropertyChanged
{
    private readonly NativeEngineService _nativeEngineService = new();
    private readonly AppSettingsService _settingsService = new();
    private readonly LlmIntegrationService _llmIntegrationService = new();
    private readonly ObservableCollection<StackImageItem> _images = new();
    private readonly ObservableCollection<string> _availableLlmModels = new();
    private readonly ObservableCollection<string> _suggestedLlmModels = new();
    private readonly List<MergeTimingSample> _mergeTimingHistory;
    private CancellationTokenSource? _mergeCancellation;
    private bool _alignBeforeStack = true;
    private string _outputPath = string.Empty;
    private StackOutputFormat _selectedOutputFormat = StackOutputFormat.Tiff;
    private string _statusText = "Add a TIFF or DNG stack to begin.";
    private string _estimatedRuntimeText = "Estimate unavailable";
    private string _estimatedDurationShortText = "--";
    private string _estimateConfidenceText = "Confidence: --";
    private string _diagnosticsText = string.Empty;
    private string _engineAvailabilityText = "Checking native engine";
    private string _progressDetailText = "No active merge.";
    private double _progressPercent;
    private bool _isBusy;
    private StackImageItem? _selectedCompareImage;
    private BitmapSource? _compareInputImage;
    private BitmapSource? _compareOutputImage;
    private string? _lastOutputPath;
    private bool _isLlmEnabled;
    private bool _isCuviEnabled;
    private bool _isLlmAvailable;
    private bool _isCustomBackendAvailable;
    private LlmProviderKind _selectedLlmProvider = LlmProviderKind.LlamaCppServer;
    private string _selectedLlmModel = "minicpm-v";
    private string _llmAvailabilityText = "Checking model provider";
    private string _llmDetailText = string.Empty;
    private string _llamaCppDiscoverySummary = string.Empty;
    private string _llamaCppDiscoveryDetail = string.Empty;
    private string _llamaCppLaunchStatusText = "Select a local GGUF model and launch llama.cpp from Settings.";
    private string _llamaCppBaseUrl = "http://127.0.0.1:8082/v1";
    private string _llamaCppExecutablePath = string.Empty;
    private string _llamaCppModelDirectory = string.Empty;
    private string _ollamaBaseUrl = "http://localhost:11434";
    private string _openAiCompatibleBaseUrl = string.Empty;
    private string _openAiCompatibleApiKeyEnvVar = "OPENAI_API_KEY";
    private string _cuviAvailabilityText = "Checking CUVI integration";
    private string _cuviDetailText = "";
    private int _compareInputRotationQuarterTurns;
    private int _compareOutputRotationQuarterTurns;
    private int _customEnergyRadius = 7;
    private double _customBlendExponent = 6.0;
    private bool _useStackOrderDepthPrior;
    private StackOrderDirection _stackOrderDirection = StackOrderDirection.NearToFar;
    private double _depthPriorStrength = 1.5;
    private bool _useTuningPreviewRegion;
    private double _tuningRegionXPercent = 25;
    private double _tuningRegionYPercent = 25;
    private double _tuningRegionWidthPercent = 50;
    private double _tuningRegionHeightPercent = 50;
    private bool _isInputSectionExpanded;
    private bool _isControlsSectionExpanded;
    private bool _isComparisonSectionExpanded;
    private bool _isProgressSectionExpanded;
    private string _observedRuntimeText = "No completed merges recorded yet.";
    private string _observedRuntimeDetailText = "FoStack will compare estimated and actual wall-clock merge times after you finish a stack.";

    public MainWindowViewModel()
    {
        var settings = _settingsService.Load();
        var llmSettings = settings.Llm ?? new LlmIntegrationSettings();
        _mergeTimingHistory = settings.MergeTelemetry.History
            .OrderBy(sample => sample.CompletedAt)
            .ToList();
        _isLlmEnabled = llmSettings.Enabled;
        _isCuviEnabled = settings.CuviEnabled;
        _selectedLlmProvider = llmSettings.Provider;
        _selectedLlmModel = string.IsNullOrWhiteSpace(llmSettings.SelectedModel)
            ? (string.IsNullOrWhiteSpace(settings.OllamaModel) ? "minicpm-v" : settings.OllamaModel)
            : llmSettings.SelectedModel;
        _llamaCppBaseUrl = string.IsNullOrWhiteSpace(llmSettings.LlamaCppBaseUrl) ? "http://127.0.0.1:8082/v1" : llmSettings.LlamaCppBaseUrl;
        _llamaCppExecutablePath = llmSettings.LlamaCppExecutablePath ?? string.Empty;
        _llamaCppModelDirectory = llmSettings.LlamaCppModelDirectory ?? string.Empty;
        _ollamaBaseUrl = string.IsNullOrWhiteSpace(llmSettings.OllamaBaseUrl) ? "http://localhost:11434" : llmSettings.OllamaBaseUrl;
        _openAiCompatibleBaseUrl = llmSettings.OpenAiCompatibleBaseUrl ?? string.Empty;
        _openAiCompatibleApiKeyEnvVar = string.IsNullOrWhiteSpace(llmSettings.OpenAiCompatibleApiKeyEnvVar) ? "OPENAI_API_KEY" : llmSettings.OpenAiCompatibleApiKeyEnvVar;
        _customEnergyRadius = settings.CustomSettings.EnergyRadius;
        _customBlendExponent = settings.CustomSettings.BlendExponent;
        _useStackOrderDepthPrior = settings.CustomSettings.UseStackOrderDepthPrior;
        _stackOrderDirection = settings.CustomSettings.StackOrderDirection;
        _depthPriorStrength = settings.CustomSettings.DepthPriorStrength;
        _useTuningPreviewRegion = settings.TuningPreview.UseRegionOfInterest;
        _tuningRegionXPercent = settings.TuningPreview.XPercent;
        _tuningRegionYPercent = settings.TuningPreview.YPercent;
        _tuningRegionWidthPercent = settings.TuningPreview.WidthPercent;
        _tuningRegionHeightPercent = settings.TuningPreview.HeightPercent;
        _isInputSectionExpanded = settings.PanelLayout.InputExpanded;
        _isControlsSectionExpanded = settings.PanelLayout.ControlsExpanded;
        _isComparisonSectionExpanded = settings.PanelLayout.ComparisonExpanded;
        _isProgressSectionExpanded = settings.PanelLayout.ProgressExpanded;
        _nativeEngineService.CuviIntegrationEnabled = _isCuviEnabled;
        _images.CollectionChanged += (_, _) => RefreshDerivedState();
        RefreshObservedTiming();
        RefreshDerivedState();
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    public ObservableCollection<StackImageItem> Images => _images;

    public ObservableCollection<string> AvailableLlmModels => _availableLlmModels;

    public ObservableCollection<string> SuggestedLlmModels => _suggestedLlmModels;

    public IEnumerable<StackOutputFormat> OutputFormats => Enum.GetValues<StackOutputFormat>();

    public IEnumerable<StackOrderDirection> StackOrderDirections => Enum.GetValues<StackOrderDirection>();

    public IEnumerable<LlmProviderKind> LlmProviders => Enum.GetValues<LlmProviderKind>();

    public bool AlignBeforeStack
    {
        get => _alignBeforeStack;
        set
        {
            if (SetProperty(ref _alignBeforeStack, value))
            {
                RefreshEstimate();
            }
        }
    }

    public string OutputPath
    {
        get => _outputPath;
        set
        {
            if (SetProperty(ref _outputPath, value))
            {
                OnPropertyChanged(nameof(CanStartProcessing));
                OnPropertyChanged(nameof(CanTuneCustomStack));
            }
        }
    }

    public StackOutputFormat SelectedOutputFormat
    {
        get => _selectedOutputFormat;
        set
        {
            if (SetProperty(ref _selectedOutputFormat, value))
            {
                if (!string.IsNullOrWhiteSpace(OutputPath))
                {
                    OutputPath = Path.ChangeExtension(OutputPath, value == StackOutputFormat.Tiff ? ".tif" : ".jpg");
                }

                RefreshEstimate();
            }
        }
    }

    public string StatusText
    {
        get => _statusText;
        private set => SetProperty(ref _statusText, value);
    }

    public string EstimatedRuntimeText
    {
        get => _estimatedRuntimeText;
        private set => SetProperty(ref _estimatedRuntimeText, value);
    }

    public string EstimatedDurationShortText
    {
        get => _estimatedDurationShortText;
        private set => SetProperty(ref _estimatedDurationShortText, value);
    }

    public string EstimateConfidenceText
    {
        get => _estimateConfidenceText;
        private set => SetProperty(ref _estimateConfidenceText, value);
    }

    public string ObservedRuntimeText
    {
        get => _observedRuntimeText;
        private set => SetProperty(ref _observedRuntimeText, value);
    }

    public string ObservedRuntimeDetailText
    {
        get => _observedRuntimeDetailText;
        private set => SetProperty(ref _observedRuntimeDetailText, value);
    }

    public string DiagnosticsText
    {
        get => _diagnosticsText;
        private set => SetProperty(ref _diagnosticsText, value);
    }

    public string EngineAvailabilityText
    {
        get => _engineAvailabilityText;
        private set => SetProperty(ref _engineAvailabilityText, value);
    }

    public string ProgressDetailText
    {
        get => _progressDetailText;
        private set => SetProperty(ref _progressDetailText, value);
    }

    public double ProgressPercent
    {
        get => _progressPercent;
        private set => SetProperty(ref _progressPercent, value);
    }

    public bool IsBusy
    {
        get => _isBusy;
        private set
        {
            if (SetProperty(ref _isBusy, value))
            {
                OnPropertyChanged(nameof(CanStartProcessing));
                OnPropertyChanged(nameof(CanCurateImages));
                OnPropertyChanged(nameof(CanTuneCustomStack));
                OnPropertyChanged(nameof(CanLaunchSelectedLlamaCppServer));
            }
        }
    }

    public bool CanStartProcessing => !IsBusy && _images.Count >= 2 && !string.IsNullOrWhiteSpace(OutputPath);

    public bool CanCurateImages => !IsBusy && _images.Count >= 2 && IsLlmEnabled && _isLlmAvailable;

    public bool CanTuneCustomStack => !IsBusy && _images.Count >= 2 && !string.IsNullOrWhiteSpace(OutputPath) && IsLlmEnabled && _isLlmAvailable && _isCustomBackendAvailable;

    public bool CanLaunchSelectedLlamaCppServer => !IsBusy && IsLlamaCppProviderSelected && !string.IsNullOrWhiteSpace(SelectedLlmModel);

    public bool CanRotateInputPreview => _compareInputImage is not null;

    public bool CanRotateOutputPreview => _compareOutputImage is not null;

    public Visibility ComparisonVisibility =>
        _compareOutputImage is not null ? Visibility.Visible : Visibility.Collapsed;

    public StackImageItem? SelectedCompareImage
    {
        get => _selectedCompareImage;
        set
        {
            if (SetProperty(ref _selectedCompareImage, value))
            {
                LoadCompareInputImage();
            }
        }
    }

    public BitmapSource? CompareInputImage
    {
        get => _compareInputImage;
        private set
        {
            if (SetProperty(ref _compareInputImage, value))
            {
                OnPropertyChanged(nameof(CanRotateInputPreview));
            }
        }
    }

    public BitmapSource? CompareOutputImage
    {
        get => _compareOutputImage;
        private set
        {
            if (SetProperty(ref _compareOutputImage, value))
            {
                OnPropertyChanged(nameof(ComparisonVisibility));
                OnPropertyChanged(nameof(CanRotateOutputPreview));
            }
        }
    }

    public bool IsLlmEnabled
    {
        get => _isLlmEnabled;
        set
        {
            if (SetProperty(ref _isLlmEnabled, value))
            {
                PersistSettings();
                OnPropertyChanged(nameof(CanCurateImages));
                OnPropertyChanged(nameof(CanTuneCustomStack));
                _ = RefreshIntegrationStatusAsync();
            }
        }
    }

    public bool IsCuviEnabled
    {
        get => _isCuviEnabled;
        set
        {
            if (SetProperty(ref _isCuviEnabled, value))
            {
                _nativeEngineService.CuviIntegrationEnabled = value;
                PersistSettings();
                _ = RefreshIntegrationStatusAsync();
            }
        }
    }

    public LlmProviderKind SelectedLlmProvider
    {
        get => _selectedLlmProvider;
        set
        {
            if (SetProperty(ref _selectedLlmProvider, value))
            {
                PersistSettings();
                OnPropertyChanged(nameof(CanCurateImages));
                OnPropertyChanged(nameof(CanTuneCustomStack));
                OnPropertyChanged(nameof(IsLlamaCppProviderSelected));
                OnPropertyChanged(nameof(IsOllamaProviderSelected));
                OnPropertyChanged(nameof(IsOpenAiCompatibleProviderSelected));
                OnPropertyChanged(nameof(LlamaCppSettingsVisibility));
                OnPropertyChanged(nameof(OllamaSettingsVisibility));
                OnPropertyChanged(nameof(OpenAiCompatibleSettingsVisibility));
                OnPropertyChanged(nameof(CanLaunchSelectedLlamaCppServer));
                _ = RefreshIntegrationStatusAsync();
            }
        }
    }

    public string SelectedLlmModel
    {
        get => _selectedLlmModel;
        set
        {
            if (SetProperty(ref _selectedLlmModel, value))
            {
                PersistSettings();
                OnPropertyChanged(nameof(CanCurateImages));
                OnPropertyChanged(nameof(CanTuneCustomStack));
                OnPropertyChanged(nameof(CanLaunchSelectedLlamaCppServer));
                _ = RefreshIntegrationStatusAsync();
            }
        }
    }

    public string LlmAvailabilityText
    {
        get => _llmAvailabilityText;
        private set => SetProperty(ref _llmAvailabilityText, value);
    }

    public string LlmDetailText
    {
        get => _llmDetailText;
        private set => SetProperty(ref _llmDetailText, value);
    }

    public string LlamaCppDiscoverySummary
    {
        get => _llamaCppDiscoverySummary;
        private set => SetProperty(ref _llamaCppDiscoverySummary, value);
    }

    public string LlamaCppDiscoveryDetail
    {
        get => _llamaCppDiscoveryDetail;
        private set => SetProperty(ref _llamaCppDiscoveryDetail, value);
    }

    public string LlamaCppLaunchStatusText
    {
        get => _llamaCppLaunchStatusText;
        private set => SetProperty(ref _llamaCppLaunchStatusText, value);
    }

    public string LlamaCppBaseUrl
    {
        get => _llamaCppBaseUrl;
        set
        {
            if (SetProperty(ref _llamaCppBaseUrl, value))
            {
                PersistSettings();
            }
        }
    }

    public string LlamaCppExecutablePath
    {
        get => _llamaCppExecutablePath;
        set
        {
            if (SetProperty(ref _llamaCppExecutablePath, value))
            {
                PersistSettings();
            }
        }
    }

    public string LlamaCppModelDirectory
    {
        get => _llamaCppModelDirectory;
        set
        {
            if (SetProperty(ref _llamaCppModelDirectory, value))
            {
                PersistSettings();
            }
        }
    }

    public string OllamaBaseUrl
    {
        get => _ollamaBaseUrl;
        set
        {
            if (SetProperty(ref _ollamaBaseUrl, value))
            {
                PersistSettings();
            }
        }
    }

    public string OpenAiCompatibleBaseUrl
    {
        get => _openAiCompatibleBaseUrl;
        set
        {
            if (SetProperty(ref _openAiCompatibleBaseUrl, value))
            {
                PersistSettings();
            }
        }
    }

    public string OpenAiCompatibleApiKeyEnvVar
    {
        get => _openAiCompatibleApiKeyEnvVar;
        set
        {
            if (SetProperty(ref _openAiCompatibleApiKeyEnvVar, value))
            {
                PersistSettings();
            }
        }
    }

    public bool IsLlamaCppProviderSelected => SelectedLlmProvider == LlmProviderKind.LlamaCppServer;

    public bool IsOllamaProviderSelected => SelectedLlmProvider == LlmProviderKind.Ollama;

    public bool IsOpenAiCompatibleProviderSelected => SelectedLlmProvider == LlmProviderKind.OpenAiCompatible;

    public Visibility LlamaCppSettingsVisibility => IsLlamaCppProviderSelected ? Visibility.Visible : Visibility.Collapsed;

    public Visibility OllamaSettingsVisibility => IsOllamaProviderSelected ? Visibility.Visible : Visibility.Collapsed;

    public Visibility OpenAiCompatibleSettingsVisibility => IsOpenAiCompatibleProviderSelected ? Visibility.Visible : Visibility.Collapsed;

    public string SelectedLlmProviderLabel => SelectedLlmProvider switch
    {
        LlmProviderKind.LlamaCppServer => "llama.cpp server",
        LlmProviderKind.Ollama => "Ollama",
        LlmProviderKind.OpenAiCompatible => "OpenAI-compatible endpoint",
        _ => "model provider",
    };

    public string CuviAvailabilityText
    {
        get => _cuviAvailabilityText;
        private set => SetProperty(ref _cuviAvailabilityText, value);
    }

    public string CuviDetailText
    {
        get => _cuviDetailText;
        private set => SetProperty(ref _cuviDetailText, value);
    }

    public int CustomEnergyRadius
    {
        get => _customEnergyRadius;
        set
        {
            var clamped = Math.Clamp(value, 1, 15);
            if (SetProperty(ref _customEnergyRadius, clamped))
            {
                PersistSettings();
            }
        }
    }

    public double CustomBlendExponent
    {
        get => _customBlendExponent;
        set
        {
            var clamped = Math.Clamp(value, 0.5, 20.0);
            if (SetProperty(ref _customBlendExponent, clamped))
            {
                PersistSettings();
            }
        }
    }

    public bool UseStackOrderDepthPrior
    {
        get => _useStackOrderDepthPrior;
        set
        {
            if (SetProperty(ref _useStackOrderDepthPrior, value))
            {
                PersistSettings();
            }
        }
    }

    public StackOrderDirection StackOrderDirection
    {
        get => _stackOrderDirection;
        set
        {
            if (SetProperty(ref _stackOrderDirection, value))
            {
                PersistSettings();
            }
        }
    }

    public double DepthPriorStrength
    {
        get => _depthPriorStrength;
        set
        {
            var clamped = Math.Clamp(value, 0.0, 8.0);
            if (SetProperty(ref _depthPriorStrength, clamped))
            {
                PersistSettings();
            }
        }
    }

    public bool UseTuningPreviewRegion
    {
        get => _useTuningPreviewRegion;
        set
        {
            if (SetProperty(ref _useTuningPreviewRegion, value))
            {
                PersistSettings();
                OnPropertyChanged(nameof(TuningPreviewRegionSummary));
            }
        }
    }

    public double TuningRegionXPercent
    {
        get => _tuningRegionXPercent;
        set
        {
            var clamped = Math.Clamp(value, 0.0, 99.0);
            if (SetProperty(ref _tuningRegionXPercent, clamped))
            {
                CoerceTuningRegionBounds();
                PersistSettings();
                OnPropertyChanged(nameof(TuningPreviewRegionSummary));
            }
        }
    }

    public double TuningRegionYPercent
    {
        get => _tuningRegionYPercent;
        set
        {
            var clamped = Math.Clamp(value, 0.0, 99.0);
            if (SetProperty(ref _tuningRegionYPercent, clamped))
            {
                CoerceTuningRegionBounds();
                PersistSettings();
                OnPropertyChanged(nameof(TuningPreviewRegionSummary));
            }
        }
    }

    public double TuningRegionWidthPercent
    {
        get => _tuningRegionWidthPercent;
        set
        {
            var clamped = Math.Clamp(value, 1.0, 100.0);
            if (SetProperty(ref _tuningRegionWidthPercent, clamped))
            {
                CoerceTuningRegionBounds();
                PersistSettings();
                OnPropertyChanged(nameof(TuningPreviewRegionSummary));
            }
        }
    }

    public double TuningRegionHeightPercent
    {
        get => _tuningRegionHeightPercent;
        set
        {
            var clamped = Math.Clamp(value, 1.0, 100.0);
            if (SetProperty(ref _tuningRegionHeightPercent, clamped))
            {
                CoerceTuningRegionBounds();
                PersistSettings();
                OnPropertyChanged(nameof(TuningPreviewRegionSummary));
            }
        }
    }

    public string TuningPreviewRegionSummary => UseTuningPreviewRegion
        ? $"ROI preview: X {TuningRegionXPercent:F0}%, Y {TuningRegionYPercent:F0}%, W {TuningRegionWidthPercent:F0}%, H {TuningRegionHeightPercent:F0}%"
        : "ROI preview disabled. Tuning reviews the whole preview output.";

    public bool IsInputSectionExpanded
    {
        get => _isInputSectionExpanded;
        set
        {
            if (SetProperty(ref _isInputSectionExpanded, value))
            {
                PersistSettings();
            }
        }
    }

    public bool IsControlsSectionExpanded
    {
        get => _isControlsSectionExpanded;
        set
        {
            if (SetProperty(ref _isControlsSectionExpanded, value))
            {
                PersistSettings();
            }
        }
    }

    public bool IsComparisonSectionExpanded
    {
        get => _isComparisonSectionExpanded;
        set
        {
            if (SetProperty(ref _isComparisonSectionExpanded, value))
            {
                PersistSettings();
            }
        }
    }

    public bool IsProgressSectionExpanded
    {
        get => _isProgressSectionExpanded;
        set
        {
            if (SetProperty(ref _isProgressSectionExpanded, value))
            {
                PersistSettings();
            }
        }
    }

    public string StackSummaryText
    {
        get
        {
            if (_images.Count == 0)
            {
                return "No images queued.";
            }

            var totalBytes = _images.Sum(image => image.FileSizeBytes);
            var sizeInGb = totalBytes / 1024d / 1024d / 1024d;
            return $"{_images.Count} images queued, {sizeInGb:F2} GB on disk, output: {SelectedOutputFormat}.";
        }
    }

    public void AddImages(IEnumerable<string> filePaths)
    {
        foreach (var filePath in filePaths)
        {
            if (_images.Any(image => string.Equals(image.FilePath, filePath, StringComparison.OrdinalIgnoreCase)))
            {
                continue;
            }

            var info = new FileInfo(filePath);
            _images.Add(new StackImageItem(info.FullName, info.Length));
        }

        if (_images.Count > 0 && string.IsNullOrWhiteSpace(OutputPath))
        {
            OutputPath = Path.Combine(Path.GetDirectoryName(_images[0].FilePath) ?? Environment.CurrentDirectory, GetSuggestedOutputFileName());
        }

        RefreshDerivedState();
    }

    public void RemoveImage(StackImageItem? image)
    {
        if (image is null)
        {
            return;
        }

        _images.Remove(image);
        RefreshDerivedState();
    }

    public void ClearImages()
    {
        _images.Clear();
        RefreshDerivedState();
    }

    public void SetOutputPath(string outputPath)
    {
        OutputPath = outputPath;
    }

    public async Task InitializeAsync()
    {
        await RefreshIntegrationStatusAsync();
    }

    public async Task<LlamaCppLaunchResult> LaunchSelectedLlamaCppServerAsync()
    {
        if (!IsLlamaCppProviderSelected)
        {
            var wrongProviderResult = new LlamaCppLaunchResult
            {
                Succeeded = false,
                Message = "Switch the model provider to llama.cpp server before launching a local model.",
            };
            LlamaCppLaunchStatusText = wrongProviderResult.Message;
            return wrongProviderResult;
        }

        IsBusy = true;
        ProgressPercent = 0;
        StatusText = "Launching llama.cpp server.";
        ProgressDetailText = $"Resolving local GGUF assets for '{SelectedLlmModel}'.";

        try
        {
            var result = await _llmIntegrationService.LaunchSelectedLlamaCppServerAsync(CaptureLlmSettings(), CancellationToken.None);
            LlamaCppLaunchStatusText = result.Message;
            if (result.Succeeded)
            {
                if (!string.IsNullOrWhiteSpace(result.SelectedModelId)
                    && !string.Equals(SelectedLlmModel, result.SelectedModelId, StringComparison.OrdinalIgnoreCase))
                {
                    _selectedLlmModel = result.SelectedModelId!;
                    OnPropertyChanged(nameof(SelectedLlmModel));
                }

                ProgressPercent = 100;
                StatusText = "llama.cpp server started.";
                ProgressDetailText = result.Message;
                PersistSettings();
                await RefreshIntegrationStatusAsync();
            }
            else
            {
                StatusText = "llama.cpp launch failed.";
                ProgressDetailText = result.Message;
            }

            return result;
        }
        finally
        {
            IsBusy = false;
        }
    }

    public string GetSuggestedOutputFileName()
    {
        var extension = SelectedOutputFormat == StackOutputFormat.Tiff ? ".tif" : ".jpg";
        return $"focus-stack-output{extension}";
    }

    public async Task StartProcessingAsync()
    {
        var job = BuildJob();
        var errors = job.Validate();

        if (errors.Count > 0)
        {
            StatusText = string.Join(" ", errors);
            return;
        }

        IsBusy = true;
        StatusText = "Preparing merge.";
        ProgressDetailText = "Validating stack and probing native engine.";
        ProgressPercent = 0;
        _mergeCancellation = new CancellationTokenSource();
        var estimate = _nativeEngineService.EstimateRuntime(job);
        var stopwatch = Stopwatch.StartNew();

        try
        {
            var progress = new Progress<EngineProgressInfo>(info =>
            {
                ProgressPercent = info.PercentComplete;
                ProgressDetailText = info.Message;
                StatusText = $"{info.Stage}: {info.Message}";
            });

            var result = await _nativeEngineService.ProcessAsync(job, progress, _mergeCancellation.Token);
            stopwatch.Stop();
            StatusText = result.Message;
            ProgressPercent = result.FinalStage == ProcessingStage.Completed ? 100 : ProgressPercent;

            if (result.FinalStage == ProcessingStage.Completed)
            {
                RecordMergeTiming(job, estimate, stopwatch.Elapsed);
                _lastOutputPath = job.OutputPath;
                ProgressDetailText = $"Completed in {FormatDuration(stopwatch.Elapsed)}. Estimate was {FormatDuration(estimate.Duration)}.";
                LoadCompareOutputImage();
                if (_images.Count > 0)
                {
                    SelectedCompareImage = _images[_images.Count / 2];
                }
            }
        }
        catch (OperationCanceledException)
        {
            stopwatch.Stop();
            StatusText = "Merge cancelled.";
            ProgressDetailText = "The current stack was cancelled before export.";
        }
        finally
        {
            IsBusy = false;
            _mergeCancellation?.Dispose();
            _mergeCancellation = null;
            RefreshDiagnostics();
        }
    }

    public void CancelProcessing()
    {
        _mergeCancellation?.Cancel();
    }

    public async Task<OllamaCurationResult?> CurateImagesWithOllamaAsync()
    {
        if (!CanCurateImages)
        {
            StatusText = IsLlmEnabled
                ? $"Model-assisted curation is unavailable. Check the Settings tab for {SelectedLlmProviderLabel} status."
                : "Enable model-assisted curation in Settings before running curation.";
            return null;
        }

        IsBusy = true;
        ProgressPercent = 0;
        StatusText = $"{SelectedLlmProviderLabel} is reviewing the current stack.";
        ProgressDetailText = $"Using model '{SelectedLlmModel}' via {SelectedLlmProviderLabel}.";

        try
        {
            var progress = new Progress<OllamaCurationProgress>(info =>
            {
                var total = Math.Max(info.TotalCount, 1);
                ProgressPercent = Math.Round(info.CompletedCount * 100d / total, 0);
                ProgressDetailText = info.Message;
                StatusText = string.IsNullOrWhiteSpace(info.CurrentImageName)
                    ? info.Message
                    : $"{info.Message} ({info.CompletedCount + 1}/{info.TotalCount})";
            });

            var result = await _llmIntegrationService.CurateImagesAsync(
                _images.Select(image => image.FilePath).ToArray(),
                CaptureLlmSettings(),
                progress,
                CancellationToken.None);

            ProgressPercent = 100;
            ProgressDetailText = $"The selected model suggests keeping {result.KeepCount} image(s) and removing {result.RemoveCount}.";
            StatusText = "Model-assisted curation finished. Review the suggested removals.";
            return result;
        }
        finally
        {
            IsBusy = false;
            OnPropertyChanged(nameof(CanCurateImages));
        }
    }

    public void ApplyOllamaCuration(OllamaCurationResult result)
    {
        var removalPaths = result.Decisions
            .Where(decision => !decision.Keep)
            .Select(decision => decision.ImagePath)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

        if (removalPaths.Count == 0)
        {
            StatusText = "The selected model reviewed the stack and did not flag any frames for removal.";
            ProgressDetailText = "All queued images were kept.";
            return;
        }

        var removed = _images
            .Where(image => removalPaths.Contains(image.FilePath))
            .ToList();

        foreach (var image in removed)
        {
            _images.Remove(image);
        }

        StatusText = $"Applied model-assisted curation. Removed {removed.Count} image(s) from the stack.";
        ProgressDetailText = removed.Count == 0
            ? "No image was removed from the current stack."
            : string.Join(" | ", result.Decisions.Where(decision => !decision.Keep).Take(3).Select(decision => $"{decision.FileName}: {decision.Reason}"));
        ProgressPercent = 0;
        RefreshDerivedState();
    }

    public void DismissOllamaCuration(OllamaCurationResult result)
    {
        StatusText = $"The selected model suggested removing {result.RemoveCount} image(s), but the current stack was left unchanged.";
        ProgressPercent = 0;
    }

    public async Task<OllamaTuningRunResult?> RunOllamaTuningAsync()
    {
        if (!CanTuneCustomStack)
        {
            StatusText = !_isCustomBackendAvailable
                ? "Model-assisted tuning is only available when the custom native backend is active."
                : $"Model-assisted tuning requires a valid stack, output path, and working {SelectedLlmProviderLabel} integration.";
            return null;
        }

        var baseSettings = CaptureCustomSettings();
        var candidates = BuildTuningCandidates(baseSettings);
        var tempDirectory = Path.Combine(Path.GetTempPath(), $"fostack-tuning-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDirectory);
        var llmSettings = CaptureLlmSettings();
        var previewRegion = CaptureTuningPreviewSettings();

        IsBusy = true;
        ProgressPercent = 0;
        StatusText = $"Starting {SelectedLlmProviderLabel}-assisted tuning for the custom backend.";
        ProgressDetailText = UseTuningPreviewRegion
            ? $"Testing {candidates.Count} candidate setting sets against the selected preview region."
            : $"Testing {candidates.Count} candidate setting sets against the full preview output.";

        try
        {
            var evaluations = new List<(TuningCandidate Candidate, OllamaMergedOutputEvaluation Evaluation)>();
            var totalPhases = candidates.Count + 1d;

            for (var index = 0; index < candidates.Count; index++)
            {
                var candidate = candidates[index];
                var candidateOutput = Path.Combine(tempDirectory, $"candidate_{index:D2}.jpg");
                var candidateJob = BuildJob(candidateOutput, StackOutputFormat.Jpg, candidate.Settings);

                var mergeProgress = new Progress<EngineProgressInfo>(info =>
                {
                    ProgressPercent = Math.Round(((index + (info.PercentComplete / 100d)) / totalPhases) * 100d, 0);
                    StatusText = $"Tuning candidate {index + 1}/{candidates.Count}: {candidate.Name}";
                    ProgressDetailText = info.Message;
                });

                var mergeResult = await _nativeEngineService.ProcessAsync(candidateJob, mergeProgress, CancellationToken.None);
                if (!mergeResult.Succeeded)
                {
                    evaluations.Add((candidate, new OllamaMergedOutputEvaluation
                    {
                        Score = 0,
                        Summary = "Merge failed during tuning.",
                        Issues = mergeResult.Message,
                    }));
                    continue;
                }

                StatusText = $"Evaluating candidate {index + 1}/{candidates.Count} with {SelectedLlmProviderLabel}.";
                ProgressDetailText = UseTuningPreviewRegion
                    ? $"{candidate.Describe()} | scoring selected ROI preview"
                    : $"{candidate.Describe()} | scoring full preview export";
                var evaluation = await _llmIntegrationService.EvaluateMergedOutputAsync(candidateOutput, llmSettings, previewRegion, CancellationToken.None);
                evaluations.Add((candidate, evaluation));
            }

            var best = evaluations
                .OrderByDescending(item => item.Evaluation.Score)
                .ThenBy(item => item.Candidate.SortOrder)
                .FirstOrDefault();

            if (best.Candidate is null)
            {
                StatusText = "Model-assisted tuning did not produce a usable candidate.";
                return null;
            }

            ApplyCustomSettings(best.Candidate.Settings);

            ProgressPercent = 100;
            StatusText = $"Best candidate selected: {best.Candidate.Name} ({best.Evaluation.Score}/100). Run a full merge manually to apply the tuned settings.";
            ProgressDetailText = UseTuningPreviewRegion
                ? $"{best.Evaluation.Summary} Preview ROI was used for scoring; no full final merge was started."
                : $"{best.Evaluation.Summary} Preview scoring finished; no full final merge was started.";
            return new OllamaTuningRunResult
            {
                BestCandidateName = best.Candidate.Name,
                BestScore = best.Evaluation.Score,
                Summary = best.Evaluation.Summary,
                Issues = best.Evaluation.Issues,
            };
        }
        finally
        {
            IsBusy = false;
            TryDeleteDirectory(tempDirectory);
        }
    }

    public void RotateInputPreview(int quarterTurnDelta)
    {
        _compareInputRotationQuarterTurns = NormalizeQuarterTurns(_compareInputRotationQuarterTurns + quarterTurnDelta);
        LoadCompareInputImage();
    }

    public void RotateOutputPreview(int quarterTurnDelta)
    {
        _compareOutputRotationQuarterTurns = NormalizeQuarterTurns(_compareOutputRotationQuarterTurns + quarterTurnDelta);
        LoadCompareOutputImage();
    }

    private FocusStackJob BuildJob(string? outputPath = null, StackOutputFormat? outputFormat = null, CustomFocusStackSettings? customSettings = null)
    {
        return new FocusStackJob
        {
            InputPaths = _images.Select(image => image.FilePath).ToArray(),
            OutputPath = outputPath ?? OutputPath,
            OutputFormat = outputFormat ?? SelectedOutputFormat,
            AlignBeforeStack = AlignBeforeStack,
            TotalInputBytes = _images.Sum(image => image.FileSizeBytes),
            CustomSettings = customSettings ?? CaptureCustomSettings(),
        };
    }

    private LlmIntegrationSettings CaptureLlmSettings()
    {
        return new LlmIntegrationSettings
        {
            Enabled = IsLlmEnabled,
            Provider = SelectedLlmProvider,
            SelectedModel = SelectedLlmModel,
            LlamaCppBaseUrl = LlamaCppBaseUrl,
            LlamaCppExecutablePath = LlamaCppExecutablePath,
            LlamaCppModelDirectory = LlamaCppModelDirectory,
            OllamaBaseUrl = OllamaBaseUrl,
            OpenAiCompatibleBaseUrl = OpenAiCompatibleBaseUrl,
            OpenAiCompatibleApiKeyEnvVar = OpenAiCompatibleApiKeyEnvVar,
        };
    }

    private TuningPreviewSettings CaptureTuningPreviewSettings()
    {
        CoerceTuningRegionBounds();
        return new TuningPreviewSettings
        {
            UseRegionOfInterest = UseTuningPreviewRegion,
            XPercent = TuningRegionXPercent,
            YPercent = TuningRegionYPercent,
            WidthPercent = TuningRegionWidthPercent,
            HeightPercent = TuningRegionHeightPercent,
        };
    }

    private CustomFocusStackSettings CaptureCustomSettings()
    {
        return new CustomFocusStackSettings
        {
            EnergyRadius = CustomEnergyRadius,
            BlendExponent = CustomBlendExponent,
            UseStackOrderDepthPrior = UseStackOrderDepthPrior,
            StackOrderDirection = StackOrderDirection,
            DepthPriorStrength = DepthPriorStrength,
        };
    }

    private void ApplyCustomSettings(CustomFocusStackSettings settings)
    {
        _customEnergyRadius = settings.EnergyRadius;
        _customBlendExponent = settings.BlendExponent;
        _useStackOrderDepthPrior = settings.UseStackOrderDepthPrior;
        _stackOrderDirection = settings.StackOrderDirection;
        _depthPriorStrength = settings.DepthPriorStrength;

        OnPropertyChanged(nameof(CustomEnergyRadius));
        OnPropertyChanged(nameof(CustomBlendExponent));
        OnPropertyChanged(nameof(UseStackOrderDepthPrior));
        OnPropertyChanged(nameof(StackOrderDirection));
        OnPropertyChanged(nameof(DepthPriorStrength));
        PersistSettings();
    }

    private List<TuningCandidate> BuildTuningCandidates(CustomFocusStackSettings baseSettings)
    {
        var candidates = new List<TuningCandidate>
        {
            new("Current settings", baseSettings, 0),
            new("Larger energy window", baseSettings with { EnergyRadius = Math.Clamp(baseSettings.EnergyRadius + 2, 1, 15) }, 1),
            new("Sharper selection", baseSettings with { BlendExponent = Math.Clamp(baseSettings.BlendExponent + 1.5, 0.5, 20.0) }, 2),
            new("Depth prior near-to-far", baseSettings with { UseStackOrderDepthPrior = true, StackOrderDirection = StackOrderDirection.NearToFar, DepthPriorStrength = Math.Max(baseSettings.DepthPriorStrength, 1.5) }, 3),
            new("Depth prior far-to-near", baseSettings with { UseStackOrderDepthPrior = true, StackOrderDirection = StackOrderDirection.FarToNear, DepthPriorStrength = Math.Max(baseSettings.DepthPriorStrength, 1.5) }, 4),
        };

        return candidates
            .GroupBy(candidate => candidate.Settings)
            .Select(group => group.First())
            .OrderBy(candidate => candidate.SortOrder)
            .ToList();
    }

    private void LoadCompareInputImage()
    {
        if (_selectedCompareImage is null || !File.Exists(_selectedCompareImage.FilePath))
        {
            CompareInputImage = null;
            return;
        }

        CompareInputImage = ApplyRotation(LoadImageThumbnail(_selectedCompareImage.FilePath), _compareInputRotationQuarterTurns);
    }

    private void LoadCompareOutputImage()
    {
        if (_lastOutputPath is null || !File.Exists(_lastOutputPath))
        {
            CompareOutputImage = null;
            return;
        }

        CompareOutputImage = ApplyRotation(LoadImageThumbnail(_lastOutputPath), _compareOutputRotationQuarterTurns);
    }

    private static BitmapSource? LoadImageThumbnail(string path)
    {
        try
        {
            var uri = new Uri(path, UriKind.Absolute);
            var bitmap = new BitmapImage();
            bitmap.BeginInit();
            bitmap.UriSource = uri;
            bitmap.CacheOption = BitmapCacheOption.OnLoad;
            bitmap.DecodePixelWidth = 800;
            bitmap.EndInit();
            bitmap.Freeze();
            return bitmap;
        }
        catch
        {
            return null;
        }
    }

    private static BitmapSource? ApplyRotation(BitmapSource? source, int quarterTurns)
    {
        if (source is null)
        {
            return null;
        }

        var normalizedQuarterTurns = NormalizeQuarterTurns(quarterTurns);
        if (normalizedQuarterTurns == 0)
        {
            return source;
        }

        var rotated = new TransformedBitmap(source, new RotateTransform(normalizedQuarterTurns * 90));
        rotated.Freeze();
        return rotated;
    }

    private static int NormalizeQuarterTurns(int quarterTurns)
    {
        var normalized = quarterTurns % 4;
        return normalized < 0 ? normalized + 4 : normalized;
    }

    private void RefreshDerivedState()
    {
        RefreshEstimate();
        RefreshDiagnostics();
        OnPropertyChanged(nameof(StackSummaryText));
        OnPropertyChanged(nameof(CanStartProcessing));
        OnPropertyChanged(nameof(CanCurateImages));
        OnPropertyChanged(nameof(CanTuneCustomStack));

        if (_selectedCompareImage is not null && !_images.Contains(_selectedCompareImage))
        {
            SelectedCompareImage = _images.FirstOrDefault();
        }

        if (_images.Count == 0)
        {
            CompareInputImage = null;
        }

        if (_images.Count == 0)
        {
            StatusText = "Add a TIFF or DNG stack to begin.";
        }
    }

    private void RefreshEstimate()
    {
        if (_images.Count == 0)
        {
            EstimatedRuntimeText = "Estimate unavailable.";
            EstimatedDurationShortText = "--";
            EstimateConfidenceText = "Confidence: --";
            return;
        }

        var estimate = _nativeEngineService.EstimateRuntime(BuildJob());
        EstimatedRuntimeText = estimate.Summary;
        EstimatedDurationShortText = estimate.Duration.TotalSeconds < 90
            ? $"{estimate.Duration.TotalSeconds:F0}s"
            : $"{estimate.Duration.TotalMinutes:F1}m";
        var observedRatio = GetObservedActualToEstimateRatio();
        EstimateConfidenceText = observedRatio is null
            ? $"Confidence: {estimate.ConfidencePercent}%"
            : $"Confidence: {estimate.ConfidencePercent}% | observed actual: {observedRatio.Value:P0} of estimate";
    }

    private void RefreshDiagnostics()
    {
        var diagnostics = _nativeEngineService.GetDiagnostics();
        EngineAvailabilityText = diagnostics.NativeEnginePresent ? "Native backend detected" : "Managed estimate fallback";
        _isCustomBackendAvailable = diagnostics.NativeEngineVersion?.Contains("Custom", StringComparison.OrdinalIgnoreCase) == true;
        DiagnosticsText = diagnostics.NativeEngineVersion is null
            ? diagnostics.Message
            : $"{diagnostics.Message} Native version: {diagnostics.NativeEngineVersion}.";
        OnPropertyChanged(nameof(CanTuneCustomStack));
    }

    public async Task RefreshIntegrationStatusAsync()
    {
        var llmStatus = await _llmIntegrationService.GetStatusAsync(CaptureLlmSettings(), CancellationToken.None);
        _isLlmAvailable = llmStatus.Integration.Available;
        LlmAvailabilityText = llmStatus.Integration.Summary;
        LlmDetailText = llmStatus.Integration.Detail;
        LlamaCppDiscoverySummary = llmStatus.LocalDiscoverySummary;
        LlamaCppDiscoveryDetail = llmStatus.LocalDiscoveryDetail;

        _availableLlmModels.Clear();
        foreach (var model in llmStatus.AvailableModels)
        {
            _availableLlmModels.Add(model);
        }

        _suggestedLlmModels.Clear();
        foreach (var model in llmStatus.SuggestedModels)
        {
            _suggestedLlmModels.Add(model);
        }

        if (!string.IsNullOrWhiteSpace(llmStatus.Integration.ResolvedName)
            && !_availableLlmModels.Contains(llmStatus.Integration.ResolvedName))
        {
            _availableLlmModels.Insert(0, llmStatus.Integration.ResolvedName);
        }

        var cuviStatus = _nativeEngineService.GetCuviStatus();
        CuviAvailabilityText = cuviStatus.Summary;
        CuviDetailText = cuviStatus.Detail;

        OnPropertyChanged(nameof(CanCurateImages));
        OnPropertyChanged(nameof(CanTuneCustomStack));
        OnPropertyChanged(nameof(CanLaunchSelectedLlamaCppServer));
        RefreshDiagnostics();
    }

    private void PersistSettings()
    {
        _settingsService.Save(new AppSettings
        {
            OllamaEnabled = IsLlmEnabled,
            CuviEnabled = IsCuviEnabled,
            OllamaModel = SelectedLlmModel,
            Llm = CaptureLlmSettings(),
            TuningPreview = CaptureTuningPreviewSettings(),
            CustomSettings = CaptureCustomSettings(),
            PanelLayout = new PanelLayoutSettings
            {
                InputExpanded = IsInputSectionExpanded,
                ControlsExpanded = IsControlsSectionExpanded,
                ComparisonExpanded = IsComparisonSectionExpanded,
                ProgressExpanded = IsProgressSectionExpanded,
            },
            MergeTelemetry = new MergeTelemetrySettings
            {
                History = _mergeTimingHistory
                    .OrderByDescending(sample => sample.CompletedAt)
                    .Take(20)
                    .OrderBy(sample => sample.CompletedAt)
                    .ToList(),
            },
        });
    }

    private void RecordMergeTiming(FocusStackJob job, RuntimeEstimate estimate, TimeSpan actualDuration)
    {
        _mergeTimingHistory.Add(new MergeTimingSample
        {
            CompletedAt = DateTimeOffset.UtcNow,
            ImageCount = job.InputPaths.Count,
            TotalInputBytes = job.TotalInputBytes,
            AlignBeforeStack = job.AlignBeforeStack,
            EstimatedSeconds = Math.Max(estimate.Duration.TotalSeconds, 0),
            ActualSeconds = Math.Max(actualDuration.TotalSeconds, 0),
            OutputFormat = job.OutputFormat.ToString(),
        });

        if (_mergeTimingHistory.Count > 20)
        {
            _mergeTimingHistory.RemoveRange(0, _mergeTimingHistory.Count - 20);
        }

        RefreshObservedTiming();
        RefreshEstimate();
        PersistSettings();
    }

    private void RefreshObservedTiming()
    {
        if (_mergeTimingHistory.Count == 0)
        {
            ObservedRuntimeText = "No completed merges recorded yet.";
            ObservedRuntimeDetailText = "FoStack will compare estimated and actual wall-clock merge times after you finish a stack.";
            return;
        }

        var lastSample = _mergeTimingHistory[^1];
        var averageRatio = GetObservedActualToEstimateRatio() ?? 1.0;
        var trendText = averageRatio < 0.95
            ? "Current estimates are trending conservative."
            : averageRatio > 1.05
                ? "Current estimates are trending optimistic."
                : "Current estimates are tracking close to observed runtime.";

        ObservedRuntimeText = $"Last actual merge: {FormatDuration(TimeSpan.FromSeconds(lastSample.ActualSeconds))} vs estimate {FormatDuration(TimeSpan.FromSeconds(lastSample.EstimatedSeconds))}";
        ObservedRuntimeDetailText = $"Observed actual time averages {averageRatio:P0} of the estimate across {_mergeTimingHistory.Count} completed merge(s). {trendText}";
    }

    private double? GetObservedActualToEstimateRatio()
    {
        var ratios = _mergeTimingHistory
            .Where(sample => sample.EstimatedSeconds > 0 && sample.ActualSeconds > 0)
            .Select(sample => sample.ActualSeconds / sample.EstimatedSeconds)
            .ToArray();

        return ratios.Length == 0 ? null : ratios.Average();
    }

    private static string FormatDuration(TimeSpan duration)
    {
        if (duration.TotalSeconds < 90)
        {
            return $"{duration.TotalSeconds:F0}s";
        }

        if (duration.TotalMinutes < 90)
        {
            return $"{duration.TotalMinutes:F1}m";
        }

        return $"{duration.TotalHours:F1}h";
    }

    private static void TryDeleteDirectory(string path)
    {
        try
        {
            if (Directory.Exists(path))
            {
                Directory.Delete(path, true);
            }
        }
        catch
        {
        }
    }

    private void CoerceTuningRegionBounds()
    {
        if (_tuningRegionXPercent + _tuningRegionWidthPercent > 100)
        {
            _tuningRegionWidthPercent = Math.Max(1, 100 - _tuningRegionXPercent);
            OnPropertyChanged(nameof(TuningRegionWidthPercent));
        }

        if (_tuningRegionYPercent + _tuningRegionHeightPercent > 100)
        {
            _tuningRegionHeightPercent = Math.Max(1, 100 - _tuningRegionYPercent);
            OnPropertyChanged(nameof(TuningRegionHeightPercent));
        }
    }

    private bool SetProperty<T>(ref T field, T value, [CallerMemberName] string? propertyName = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value))
        {
            return false;
        }

        field = value;
        OnPropertyChanged(propertyName);
        return true;
    }

    private void OnPropertyChanged([CallerMemberName] string? propertyName = null)
    {
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));
    }
}

public sealed record OllamaTuningRunResult
{
    public required string BestCandidateName { get; init; }

    public required int BestScore { get; init; }

    public required string Summary { get; init; }

    public required string Issues { get; init; }
}

sealed record TuningCandidate(string Name, CustomFocusStackSettings Settings, int SortOrder)
{
    public string Describe()
    {
        var depthDescription = Settings.UseStackOrderDepthPrior
            ? $", prior {Settings.StackOrderDirection} x{Settings.DepthPriorStrength:F1}"
            : ", no depth prior";
        return $"radius {Settings.EnergyRadius}, exponent {Settings.BlendExponent:F1}{depthDescription}";
    }
}

public sealed class StackImageItem
{
    public StackImageItem(string filePath, long fileSizeBytes)
    {
        FilePath = filePath;
        FileSizeBytes = fileSizeBytes;
    }

    public string FilePath { get; }

    public long FileSizeBytes { get; }

    public string FileName => Path.GetFileName(FilePath);

    public string ExtensionLabel => Path.GetExtension(FilePath).Trim('.').ToUpperInvariant();
}
