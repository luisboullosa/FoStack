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

    private void CancelMerge_Click(object sender, RoutedEventArgs e)
    {
        _viewModel.CancelProcessing();
    }
}