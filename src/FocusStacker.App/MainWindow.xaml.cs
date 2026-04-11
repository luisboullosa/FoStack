using System.Windows;
using Microsoft.Win32;

namespace FocusStacker.App;

public partial class MainWindow : Window
{
    private readonly MainWindowViewModel _viewModel;

    public MainWindow()
    {
        InitializeComponent();
        _viewModel = new MainWindowViewModel();
        DataContext = _viewModel;
        Loaded += async (_, _) => await _viewModel.InitializeAsync();
    }

    private void AddImages_Click(object sender, RoutedEventArgs e)
    {
        var dialog = new OpenFileDialog
        {
            Title = "Choose input images",
            Multiselect = true,
            Filter = "Supported images|*.dng;*.tif;*.tiff;*.nef|Preferred v1 inputs|*.dng;*.tif;*.tiff|All files|*.*"
        };

        if (dialog.ShowDialog(this) == true)
        {
            _viewModel.AddImages(dialog.FileNames);
        }
    }

    private void RemoveSelected_Click(object sender, RoutedEventArgs e)
    {
        _viewModel.RemoveImage(ImageListBox.SelectedItem as StackImageItem);
    }

    private void ClearImages_Click(object sender, RoutedEventArgs e)
    {
        _viewModel.ClearImages();
    }

    private void BrowseOutput_Click(object sender, RoutedEventArgs e)
    {
        var dialog = new SaveFileDialog
        {
            Title = "Choose output file",
            Filter = _viewModel.SelectedOutputFormat == FocusStacker.Core.StackOutputFormat.Tiff
                ? "TIFF image|*.tif"
                : "JPEG image|*.jpg",
            FileName = _viewModel.GetSuggestedOutputFileName()
        };

        if (dialog.ShowDialog(this) == true)
        {
            _viewModel.SetOutputPath(dialog.FileName);
        }
    }

    private async void StartMerge_Click(object sender, RoutedEventArgs e)
    {
        await _viewModel.StartProcessingAsync();
    }

    private async void CurateWithOllama_Click(object sender, RoutedEventArgs e)
    {
        var result = await _viewModel.CurateImagesWithOllamaAsync();
        if (result is null)
        {
            return;
        }

        if (result.RemoveCount == 0)
        {
            MessageBox.Show(
                this,
                "The selected model reviewed the stack and did not suggest removing any frames.",
                "FoStack",
                MessageBoxButton.OK,
                MessageBoxImage.Information);
            return;
        }

        var preview = string.Join(
            Environment.NewLine,
            result.Decisions
                .Where(decision => !decision.Keep)
                .Take(5)
                .Select(decision => $"- {decision.FileName}: {decision.Reason}"));

        var message = $"The selected model suggests removing {result.RemoveCount} image(s) from the current stack. Apply the curation?";
        if (!string.IsNullOrWhiteSpace(preview))
        {
            message += Environment.NewLine + Environment.NewLine + preview;
        }

        var choice = MessageBox.Show(this, message, "Apply model-assisted curation", MessageBoxButton.YesNo, MessageBoxImage.Question);
        if (choice == MessageBoxResult.Yes)
        {
            _viewModel.ApplyOllamaCuration(result);
        }
        else
        {
            _viewModel.DismissOllamaCuration(result);
        }
    }

    private async void RefreshIntegrations_Click(object sender, RoutedEventArgs e)
    {
        await _viewModel.RefreshIntegrationStatusAsync();
    }

    private async void LaunchLlamaCppServer_Click(object sender, RoutedEventArgs e)
    {
        var result = await _viewModel.LaunchSelectedLlamaCppServerAsync();
        MessageBox.Show(
            this,
            result.Message,
            result.Succeeded ? "FoStack llama.cpp launch" : "FoStack llama.cpp launch failed",
            MessageBoxButton.OK,
            result.Succeeded ? MessageBoxImage.Information : MessageBoxImage.Warning);
    }

    private async void RunOllamaTuning_Click(object sender, RoutedEventArgs e)
    {
        var result = await _viewModel.RunOllamaTuningAsync();
        if (result is null)
        {
            return;
        }

        MessageBox.Show(
            this,
            $"Best candidate: {result.BestCandidateName}{Environment.NewLine}Score: {result.BestScore}/100{Environment.NewLine}{Environment.NewLine}{result.Summary}{Environment.NewLine}{result.Issues}{Environment.NewLine}{Environment.NewLine}Run a normal full merge manually to apply the tuned settings to the whole stack.",
            "FoStack model-assisted tuning",
            MessageBoxButton.OK,
            MessageBoxImage.Information);
    }

    private void RotateInputLeft_Click(object sender, RoutedEventArgs e)
    {
        _viewModel.RotateInputPreview(-1);
    }

    private void RotateInputRight_Click(object sender, RoutedEventArgs e)
    {
        _viewModel.RotateInputPreview(1);
    }

    private void RotateOutputLeft_Click(object sender, RoutedEventArgs e)
    {
        _viewModel.RotateOutputPreview(-1);
    }

    private void RotateOutputRight_Click(object sender, RoutedEventArgs e)
    {
        _viewModel.RotateOutputPreview(1);
    }

    private void CancelMerge_Click(object sender, RoutedEventArgs e)
    {
        _viewModel.CancelProcessing();
    }
}