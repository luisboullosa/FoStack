using System.Collections.ObjectModel;
using System.ComponentModel;
using System.IO;
using System.Runtime.CompilerServices;
using System.Windows;
using System.Windows.Media.Imaging;
using FocusStacker.App.Services;
using FocusStacker.Core;

namespace FocusStacker.App;

public sealed class MainWindowViewModel : INotifyPropertyChanged
{
    private readonly NativeEngineService _nativeEngineService = new();
    private readonly ObservableCollection<StackImageItem> _images = new();
    private CancellationTokenSource? _mergeCancellation;
    private bool _alignBeforeStack = true;
    private string _outputPath = string.Empty;
    private StackOutputFormat _selectedOutputFormat = StackOutputFormat.Tiff;
    private string _statusText = "Add a TIFF or DNG stack to begin. NEF is accepted only as a reminder that Lightroom pre-conversion is required.";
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

    public MainWindowViewModel()
    {
        _images.CollectionChanged += (_, _) => RefreshDerivedState();
        RefreshDerivedState();
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    public ObservableCollection<StackImageItem> Images => _images;

    public IEnumerable<StackOutputFormat> OutputFormats => Enum.GetValues<StackOutputFormat>();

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
            }
        }
    }

    public bool CanStartProcessing => !IsBusy && _images.Count >= 2 && !string.IsNullOrWhiteSpace(OutputPath);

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
        private set => SetProperty(ref _compareInputImage, value);
    }

    public BitmapSource? CompareOutputImage
    {
        get => _compareOutputImage;
        private set
        {
            if (SetProperty(ref _compareOutputImage, value))
            {
                OnPropertyChanged(nameof(ComparisonVisibility));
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

        try
        {
            var progress = new Progress<EngineProgressInfo>(info =>
            {
                ProgressPercent = info.PercentComplete;
                ProgressDetailText = info.Message;
                StatusText = $"{info.Stage}: {info.Message}";
            });

            var result = await _nativeEngineService.ProcessAsync(job, progress, _mergeCancellation.Token);
            StatusText = result.Message;
            ProgressPercent = result.FinalStage == ProcessingStage.Completed ? 100 : ProgressPercent;

            if (result.FinalStage == ProcessingStage.Completed)
            {
                _lastOutputPath = job.OutputPath;
                LoadCompareOutputImage();
                if (_images.Count > 0)
                {
                    SelectedCompareImage = _images[_images.Count / 2];
                }
            }
        }
        catch (OperationCanceledException)
        {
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

    private FocusStackJob BuildJob()
    {
        return new FocusStackJob
        {
            InputPaths = _images.Select(image => image.FilePath).ToArray(),
            OutputPath = OutputPath,
            OutputFormat = SelectedOutputFormat,
            AlignBeforeStack = AlignBeforeStack,
            TotalInputBytes = _images.Sum(image => image.FileSizeBytes),
        };
    }

    private void LoadCompareInputImage()
    {
        if (_selectedCompareImage is null || !File.Exists(_selectedCompareImage.FilePath))
        {
            CompareInputImage = null;
            return;
        }

        CompareInputImage = LoadImageThumbnail(_selectedCompareImage.FilePath);
    }

    private void LoadCompareOutputImage()
    {
        if (_lastOutputPath is null || !File.Exists(_lastOutputPath))
        {
            CompareOutputImage = null;
            return;
        }

        CompareOutputImage = LoadImageThumbnail(_lastOutputPath);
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

    private void RefreshDerivedState()
    {
        RefreshEstimate();
        RefreshDiagnostics();
        OnPropertyChanged(nameof(StackSummaryText));
        OnPropertyChanged(nameof(CanStartProcessing));

        if (_images.Count == 0)
        {
            StatusText = "Add a TIFF or DNG stack to begin. NEF is accepted only as a reminder that Lightroom pre-conversion is required.";
        }
    }

    private void RefreshEstimate()
    {
        if (_images.Count == 0)
        {
            EstimatedRuntimeText = "Estimate unavailable";
            EstimatedDurationShortText = "--";
            EstimateConfidenceText = "Confidence: --";
            return;
        }

        var estimate = _nativeEngineService.EstimateRuntime(BuildJob());
        EstimatedRuntimeText = estimate.Summary;
        EstimatedDurationShortText = estimate.Duration.TotalSeconds < 90
            ? $"{estimate.Duration.TotalSeconds:F0}s"
            : $"{estimate.Duration.TotalMinutes:F1}m";
        EstimateConfidenceText = $"Confidence: {estimate.ConfidencePercent}%";
    }

    private void RefreshDiagnostics()
    {
        var diagnostics = _nativeEngineService.GetDiagnostics();
        EngineAvailabilityText = diagnostics.NativeEnginePresent ? "Native backend detected" : "Managed estimate fallback";
        DiagnosticsText = diagnostics.NativeEngineVersion is null
            ? diagnostics.Message
            : $"{diagnostics.Message} Native version: {diagnostics.NativeEngineVersion}.";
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