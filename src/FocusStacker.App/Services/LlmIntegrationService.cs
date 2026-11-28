using System.Diagnostics;
using System.IO;
using System.Text;

namespace FocusStacker.App.Services;

public sealed class LlmIntegrationService
{
    private readonly OllamaService _ollamaService = new();
    private readonly OpenAiCompatibleVisionService _openAiCompatibleVisionService = new();
    private Process? _managedLlamaCppProcess;

    public async Task<LlmProviderStatus> GetStatusAsync(LlmIntegrationSettings settings, CancellationToken cancellationToken)
    {
        var localLaunchableModels = settings.Provider == LlmProviderKind.LlamaCppServer
            ? GetLocalLlamaCppModels(settings).Select(model => model.ModelId).ToArray()
            : Array.Empty<string>();
        var availableModels = settings.Provider switch
        {
            LlmProviderKind.Ollama => await GetOllamaModelsAsync(settings, cancellationToken),
            LlmProviderKind.LlamaCppServer => await GetOpenAiCompatibleModelsAsync(settings.LlamaCppBaseUrl, null, cancellationToken),
            LlmProviderKind.OpenAiCompatible => await GetOpenAiCompatibleModelsAsync(settings.OpenAiCompatibleBaseUrl, ResolveApiKey(settings.OpenAiCompatibleApiKeyEnvVar), cancellationToken),
            _ => Array.Empty<string>(),
        };
        var mergedAvailableModels = MergeDistinct(availableModels, localLaunchableModels);

        var resolvedModel = ResolveModel(availableModels, settings.SelectedModel);
        var llamaCppDiscovery = settings.Provider == LlmProviderKind.LlamaCppServer
            ? BuildLlamaCppDiscovery(settings, availableModels, resolvedModel)
            : null;
        var integrationStatus = settings.Provider switch
        {
            LlmProviderKind.Ollama => await _ollamaService.GetStatusAsync(settings.SelectedModel, settings.Enabled, settings.OllamaBaseUrl, cancellationToken),
            LlmProviderKind.LlamaCppServer => BuildOpenAiCompatibleStatus(
                "llama.cpp server",
                settings.Enabled,
                settings.SelectedModel,
                resolvedModel,
                availableModels,
                settings.LlamaCppBaseUrl,
                llamaCppDiscovery?.SetupDetail ?? BuildLlamaCppSetupDetail(settings, availableModels)),
            LlmProviderKind.OpenAiCompatible => BuildOpenAiCompatibleStatus(
                "OpenAI-compatible endpoint",
                settings.Enabled,
                settings.SelectedModel,
                resolvedModel,
                availableModels,
                settings.OpenAiCompatibleBaseUrl,
                BuildOpenAiCompatibleSetupDetail(settings)),
            _ => new IntegrationStatus
            {
                Available = false,
                Enabled = settings.Enabled,
                Summary = settings.Enabled ? "Unavailable" : "Disabled",
                Detail = "Unknown provider.",
            },
        };

        return new LlmProviderStatus
        {
            Integration = integrationStatus,
            AvailableModels = mergedAvailableModels,
            SuggestedModels = GetSuggestedModels(settings.Provider, availableModels, localLaunchableModels),
            LocalDiscoverySummary = llamaCppDiscovery?.Summary ?? string.Empty,
            LocalDiscoveryDetail = llamaCppDiscovery?.Detail ?? string.Empty,
        };
    }

    public async Task<LlamaCppLaunchResult> LaunchSelectedLlamaCppServerAsync(LlmIntegrationSettings settings, CancellationToken cancellationToken)
    {
        if (settings.Provider != LlmProviderKind.LlamaCppServer)
        {
            return new LlamaCppLaunchResult
            {
                Succeeded = false,
                Message = "Select the llama.cpp provider before launching a local server.",
            };
        }

        var executablePath = ResolveExecutablePath(settings.LlamaCppExecutablePath, "llama-server");
        if (executablePath is null)
        {
            return new LlamaCppLaunchResult
            {
                Succeeded = false,
                Message = "No usable llama-server executable was found. Point Settings at a local llama-server build.",
            };
        }

        var bundle = ResolveLocalLlamaCppModel(settings);
        if (bundle is null)
        {
            var knownModels = GetLocalLlamaCppModels(settings).Select(model => model.ModelId).Take(6).ToArray();
            var detail = knownModels.Length == 0
                ? "No local GGUF model was found in the configured model directory."
                : $"Known local models: {string.Join(", ", knownModels)}.";

            return new LlamaCppLaunchResult
            {
                Succeeded = false,
                Message = $"The selected model '{settings.SelectedModel}' could not be matched to a local GGUF file. {detail}",
            };
        }

        if (NeedsProjector(bundle.ModelId) && string.IsNullOrWhiteSpace(bundle.ProjectorPath))
        {
            return new LlamaCppLaunchResult
            {
                Succeeded = false,
                Message = $"The selected model '{bundle.ModelId}' needs an mmproj/projector GGUF in the same folder before llama.cpp can run image review prompts.",
            };
        }

        var endpointUri = NormalizeEndpointUri(settings.LlamaCppBaseUrl);
        var liveModels = await GetOpenAiCompatibleModelsAsync(endpointUri.ToString(), null, cancellationToken);
        var resolvedLiveModel = ResolveModel(liveModels, bundle.ModelId) ?? ResolveModel(liveModels, settings.SelectedModel);
        if (liveModels.Count > 0 && (_managedLlamaCppProcess is null || _managedLlamaCppProcess.HasExited))
        {
            return new LlamaCppLaunchResult
            {
                Succeeded = resolvedLiveModel is not null,
                SelectedModelId = resolvedLiveModel ?? bundle.ModelId,
                Message = resolvedLiveModel is not null
                    ? $"A llama.cpp server is already reachable at {endpointUri} and is serving '{resolvedLiveModel}'."
                    : $"A different local server is already reachable at {endpointUri}. Stop it before launching '{bundle.ModelId}' from FoStack.",
            };
        }

        StopManagedLlamaCppProcess();

        var launchLogs = new StringBuilder();
        var process = CreateLlamaCppProcess(executablePath, bundle, endpointUri, launchLogs);
        if (!process.Start())
        {
            return new LlamaCppLaunchResult
            {
                Succeeded = false,
                Message = $"FoStack could not start llama-server at {executablePath}.",
            };
        }

        process.BeginOutputReadLine();
        process.BeginErrorReadLine();
        _managedLlamaCppProcess = process;

        var startupDeadline = DateTime.UtcNow.AddSeconds(30);
        while (DateTime.UtcNow < startupDeadline)
        {
            cancellationToken.ThrowIfCancellationRequested();

            if (process.HasExited)
            {
                var failureMessage = TrimLaunchLogs(launchLogs);
                StopManagedLlamaCppProcess();
                return new LlamaCppLaunchResult
                {
                    Succeeded = false,
                    Message = string.IsNullOrWhiteSpace(failureMessage)
                        ? $"llama-server exited before {bundle.ModelId} became reachable."
                        : $"llama-server exited while starting {bundle.ModelId}: {failureMessage}",
                };
            }

            var models = await GetOpenAiCompatibleModelsAsync(endpointUri.ToString(), null, cancellationToken);
            var resolvedModel = ResolveModel(models, bundle.ModelId) ?? ResolveModel(models, settings.SelectedModel);
            if (resolvedModel is not null)
            {
                return new LlamaCppLaunchResult
                {
                    Succeeded = true,
                    SelectedModelId = resolvedModel,
                    Message = $"Started llama.cpp on {endpointUri} with '{resolvedModel}'.",
                };
            }

            await Task.Delay(1000, cancellationToken);
        }

        var timeoutLogs = TrimLaunchLogs(launchLogs);
        return new LlamaCppLaunchResult
        {
            Succeeded = false,
            Message = string.IsNullOrWhiteSpace(timeoutLogs)
                ? $"llama-server started but did not report a model at {endpointUri} within 30 seconds."
                : $"llama-server did not become ready within 30 seconds. Last output: {timeoutLogs}",
        };
    }

    public Task<OllamaCurationResult> CurateImagesAsync(
        IReadOnlyList<string> imagePaths,
        LlmIntegrationSettings settings,
        IProgress<OllamaCurationProgress>? progress,
        CancellationToken cancellationToken)
    {
        return settings.Provider switch
        {
            LlmProviderKind.Ollama => _ollamaService.CurateImagesAsync(imagePaths, settings.SelectedModel, settings.OllamaBaseUrl, progress, cancellationToken),
            LlmProviderKind.LlamaCppServer => _openAiCompatibleVisionService.CurateImagesAsync(imagePaths, settings.SelectedModel, settings.LlamaCppBaseUrl, null, progress, cancellationToken),
            LlmProviderKind.OpenAiCompatible => _openAiCompatibleVisionService.CurateImagesAsync(imagePaths, settings.SelectedModel, settings.OpenAiCompatibleBaseUrl, ResolveApiKey(settings.OpenAiCompatibleApiKeyEnvVar), progress, cancellationToken),
            _ => throw new InvalidOperationException("Unknown provider."),
        };
    }

    public Task<OllamaMergedOutputEvaluation> EvaluateMergedOutputAsync(string outputPath, LlmIntegrationSettings settings, CancellationToken cancellationToken)
        => EvaluateMergedOutputAsync(outputPath, settings, null, cancellationToken);

    public Task<OllamaMergedOutputEvaluation> EvaluateMergedOutputAsync(string outputPath, LlmIntegrationSettings settings, TuningPreviewSettings? previewRegion, CancellationToken cancellationToken)
    {
        return settings.Provider switch
        {
            LlmProviderKind.Ollama => _ollamaService.EvaluateMergedOutputAsync(outputPath, settings.SelectedModel, settings.OllamaBaseUrl, previewRegion, cancellationToken),
            LlmProviderKind.LlamaCppServer => _openAiCompatibleVisionService.EvaluateMergedOutputAsync(outputPath, settings.SelectedModel, settings.LlamaCppBaseUrl, null, previewRegion, cancellationToken),
            LlmProviderKind.OpenAiCompatible => _openAiCompatibleVisionService.EvaluateMergedOutputAsync(outputPath, settings.SelectedModel, settings.OpenAiCompatibleBaseUrl, ResolveApiKey(settings.OpenAiCompatibleApiKeyEnvVar), previewRegion, cancellationToken),
            _ => throw new InvalidOperationException("Unknown provider."),
        };
    }

    private async Task<IReadOnlyList<string>> GetOllamaModelsAsync(LlmIntegrationSettings settings, CancellationToken cancellationToken)
    {
        try
        {
            var status = await _ollamaService.GetStatusAsync(settings.SelectedModel, settings.Enabled, settings.OllamaBaseUrl, cancellationToken);
            return status is { ResolvedName: not null } resolved
                ? new[] { resolved.ResolvedName! }
                : ScanOllamaManifestModels();
        }
        catch
        {
            return ScanOllamaManifestModels();
        }
    }

    private async Task<IReadOnlyList<string>> GetOpenAiCompatibleModelsAsync(string baseUrl, string? apiKey, CancellationToken cancellationToken)
    {
        try
        {
            return await _openAiCompatibleVisionService.GetModelsAsync(baseUrl, apiKey, cancellationToken);
        }
        catch
        {
            return Array.Empty<string>();
        }
    }

    private static IntegrationStatus BuildOpenAiCompatibleStatus(string providerLabel, bool enabled, string requestedModel, string? resolvedModel, IReadOnlyList<string> availableModels, string endpoint, string setupDetail)
    {
        var hasModel = resolvedModel is not null;
        var detail = hasModel
            ? $"{providerLabel} is reachable at {endpoint} and model '{resolvedModel}' is available. {setupDetail}".Trim()
            : $"{providerLabel} is not reachable or model '{requestedModel}' is not available at {endpoint}. {setupDetail}".Trim();

        return new IntegrationStatus
        {
            Available = hasModel,
            Enabled = enabled,
            ResolvedName = resolvedModel,
            Summary = hasModel
                ? (enabled ? "Available and enabled" : "Available but disabled")
                : (enabled ? "Unavailable" : "Disabled"),
            Detail = detail,
        };
    }

    private static string? ResolveModel(IReadOnlyList<string> availableModels, string requestedModel)
    {
        if (string.IsNullOrWhiteSpace(requestedModel))
        {
            return availableModels.FirstOrDefault();
        }

        var exact = availableModels.FirstOrDefault(model => string.Equals(model, requestedModel, StringComparison.OrdinalIgnoreCase));
        if (exact is not null)
        {
            return exact;
        }

        return availableModels.FirstOrDefault(model => model.Contains(requestedModel, StringComparison.OrdinalIgnoreCase));
    }

    private static IReadOnlyList<string> GetSuggestedModels(LlmProviderKind provider, IReadOnlyList<string> availableModels, IReadOnlyList<string> localLaunchableModels)
    {
        var suggestions = (provider switch
        {
            LlmProviderKind.LlamaCppServer => new[]
            {
                "ggml-model-Q5_K_M.gguf",
                "gemma-4-E4B-it-Q5_K_M.gguf",
                "gemma-3-12b-it-Q4_K_M.gguf",
            },
            LlmProviderKind.Ollama => new[]
            {
                "minicpm-v:latest",
                "gemma3:4b",
                "gemma3:12b",
            },
            _ => new[]
            {
                "Choose a local vision-capable model exposed through your endpoint",
                "minicpm-v",
                "gemma3:4b",
            },
        }).ToList();

        foreach (var model in availableModels)
        {
            if (!suggestions.Any(existing => string.Equals(existing, model, StringComparison.OrdinalIgnoreCase)))
            {
                suggestions.Add(model);
            }
        }

        foreach (var model in localLaunchableModels)
        {
            if (!suggestions.Any(existing => string.Equals(existing, model, StringComparison.OrdinalIgnoreCase)))
            {
                suggestions.Add(model);
            }
        }

        return suggestions;
    }

    private static string BuildLlamaCppSetupDetail(LlmIntegrationSettings settings, IReadOnlyList<string> availableModels)
    {
        var executablePath = ResolveExecutablePath(settings.LlamaCppExecutablePath, "llama-server");
        var localModels = ScanOllamaManifestModels().Take(6).ToArray();
        var executableDetail = executablePath is null
            ? "llama-server was not found on PATH."
            : $"llama-server detected at {executablePath}.";
        var modelsDetail = availableModels.Count > 0
            ? $"Server models: {string.Join(", ", availableModels.Take(6))}."
            : localModels.Length > 0
                ? $"Importable local GGUF models from Ollama store: {string.Join(", ", localModels)}."
                : "No importable local GGUF models were detected in the Ollama store.";
        var directoryDetail = string.IsNullOrWhiteSpace(settings.LlamaCppModelDirectory)
            ? "Set a llama.cpp model directory or copy GGUF files from the Ollama store."
            : $"Configured llama.cpp model directory: {settings.LlamaCppModelDirectory}.";
        return $"{executableDetail} {modelsDetail} {directoryDetail}";
    }

    private static LlamaCppDiscoveryResult BuildLlamaCppDiscovery(LlmIntegrationSettings settings, IReadOnlyList<string> availableModels, string? resolvedModel)
    {
        var executablePath = ResolveExecutablePath(settings.LlamaCppExecutablePath, "llama-server");
        var modelDirectory = ResolveModelDirectory(settings.LlamaCppModelDirectory);
        var localModels = GetLocalLlamaCppModels(settings);
        var ggufFiles = localModels.Select(model => model.ModelPath).Take(12).ToArray();
        var projectorFiles = ggufFiles
            .Where(path =>
            {
                var fileName = Path.GetFileName(path);
                return fileName.Contains("mmproj", StringComparison.OrdinalIgnoreCase)
                    || fileName.Contains("projector", StringComparison.OrdinalIgnoreCase);
            })
            .ToArray();
        var ollamaModels = ScanOllamaManifestModels();
        var ollamaBlobCount = CountOllamaBlobs();
        var endpointReachable = availableModels.Count > 0;
        var summary = endpointReachable
            ? $"Server reachable with {availableModels.Count} listed model{PluralSuffix(availableModels.Count)}."
            : executablePath is not null && ggufFiles.Length > 0
                ? "Local launch looks possible, but the server is not responding yet."
                : ollamaModels.Count > 0 || ollamaBlobCount > 0
                    ? "Ollama model assets were found, but llama.cpp is not ready yet."
                    : "No usable local llama.cpp setup was detected yet.";

        var detailLines = new List<string>
        {
            endpointReachable
                ? $"Endpoint: reachable at {settings.LlamaCppBaseUrl}."
                : $"Endpoint: no models were returned from {settings.LlamaCppBaseUrl}.",
            executablePath is not null
                ? $"Executable: {executablePath}"
                : string.IsNullOrWhiteSpace(settings.LlamaCppExecutablePath)
                    ? "Executable: llama-server was not found on PATH."
                    : $"Executable: configured path was not found ({settings.LlamaCppExecutablePath}).",
            modelDirectory is not null
                ? $"Model directory: {modelDirectory} ({ggufFiles.Length} .gguf file{PluralSuffix(ggufFiles.Length)} detected)."
                : string.IsNullOrWhiteSpace(settings.LlamaCppModelDirectory)
                    ? "Model directory: not configured and no common GGUF directory was auto-discovered."
                    : $"Model directory: configured path was not found ({settings.LlamaCppModelDirectory}).",
            ollamaModels.Count > 0 || ollamaBlobCount > 0
                ? $"Ollama store: {ollamaModels.Count} manifest model{PluralSuffix(ollamaModels.Count)} and {ollamaBlobCount} blob file{PluralSuffix(ollamaBlobCount)} detected for potential reuse."
                : "Ollama store: no local model manifests or blobs detected.",
        };

        if (localModels.Count > 0)
        {
            detailLines.Add($"Launchable local models: {string.Join(", ", localModels.Select(model => model.ModelId).Take(6))}.");
        }

        if (endpointReachable && resolvedModel is not null)
        {
            detailLines.Add($"Selected model: '{resolvedModel}' is available from the running server.");
        }
        else if (endpointReachable && !string.IsNullOrWhiteSpace(settings.SelectedModel))
        {
            detailLines.Add($"Selected model: '{settings.SelectedModel}' was not listed by the running server.");
        }

        if (NeedsProjector(settings.SelectedModel) && ggufFiles.Length > 0 && projectorFiles.Length == 0)
        {
            detailLines.Add("Projector: no mmproj/projector GGUF was found in the model directory. MiniCPM-V style multimodal models usually need one.");
        }

        if (!endpointReachable && executablePath is not null && ggufFiles.Length > 0)
        {
            var exampleModel = Path.GetFileName(ggufFiles[0]);
            var exampleLaunch = BuildExampleLaunchCommand(executablePath, ggufFiles[0], projectorFiles.FirstOrDefault(), settings.LlamaCppBaseUrl);
            detailLines.Add($"Launch hint: example model file '{exampleModel}' is ready for llama-server.");
            detailLines.Add(exampleLaunch);
        }
        else if (!endpointReachable && (ollamaModels.Count > 0 || ollamaBlobCount > 0))
        {
            detailLines.Add("Next step: copy or rename the needed Ollama GGUF blob into a dedicated model folder, point FoStack at llama-server and that model directory, then refresh.");
        }

        return new LlamaCppDiscoveryResult
        {
            Summary = summary,
            Detail = string.Join(Environment.NewLine, detailLines),
            SetupDetail = BuildLlamaCppSetupDetail(settings, availableModels),
        };
    }

    private static string BuildOpenAiCompatibleSetupDetail(LlmIntegrationSettings settings)
    {
        var apiKeyHint = string.IsNullOrWhiteSpace(settings.OpenAiCompatibleApiKeyEnvVar)
            ? "No API key env var configured."
            : $"API key env var: {settings.OpenAiCompatibleApiKeyEnvVar}.";
        return apiKeyHint;
    }

    private static string? ResolveApiKey(string envVar)
    {
        return string.IsNullOrWhiteSpace(envVar) ? null : Environment.GetEnvironmentVariable(envVar);
    }

    private static string? ResolveExecutablePath(string explicitPath, string commandName)
    {
        var candidates = new List<string>();
        if (!string.IsNullOrWhiteSpace(explicitPath) && File.Exists(explicitPath))
        {
            candidates.Add(explicitPath);
        }

        candidates.AddRange(GetCommonExecutableCandidates(commandName).Where(File.Exists));

        try
        {
            var startInfo = new ProcessStartInfo
            {
                FileName = "where.exe",
                Arguments = commandName,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true,
            };

            using var process = Process.Start(startInfo);
            if (process is not null)
            {
                var output = process.StandardOutput.ReadToEnd();
                process.WaitForExit(2000);
                candidates.AddRange(output.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries));
            }
        }
        catch
        {
        }

        return candidates
            .Where(File.Exists)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .OrderByDescending(ScoreExecutableCandidate)
            .ThenBy(path => path, StringComparer.OrdinalIgnoreCase)
            .FirstOrDefault();
    }

    private static string? ResolveModelDirectory(string explicitPath)
    {
        if (!string.IsNullOrWhiteSpace(explicitPath) && Directory.Exists(explicitPath))
        {
            return explicitPath;
        }

        foreach (var candidate in GetCommonModelDirectories())
        {
            if (Directory.Exists(candidate) && ScanGgufFiles(candidate).Any())
            {
                return candidate;
            }
        }

        return null;
    }

    private static IEnumerable<string> GetCommonModelDirectories()
    {
        var userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        yield return Path.Combine(userProfile, "Models");
        yield return @"D:\Models";
        yield return @"C:\Models";
    }

    private static IEnumerable<string> ScanGgufFiles(string directory)
    {
        try
        {
            return Directory.EnumerateFiles(directory, "*.gguf", SearchOption.AllDirectories)
                .OrderBy(path => path, StringComparer.OrdinalIgnoreCase)
                .ToArray();
        }
        catch
        {
            return Array.Empty<string>();
        }
    }

    private static int CountOllamaBlobs()
    {
        try
        {
            var blobRoot = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".ollama", "models", "blobs");
            return Directory.Exists(blobRoot)
                ? Directory.EnumerateFiles(blobRoot, "*", SearchOption.TopDirectoryOnly).Count()
                : 0;
        }
        catch
        {
            return 0;
        }
    }

    private static bool NeedsProjector(string modelName)
    {
        return modelName.Contains("minicpm", StringComparison.OrdinalIgnoreCase)
            || modelName.Contains("vision", StringComparison.OrdinalIgnoreCase);
    }

    private static string BuildExampleLaunchCommand(string executablePath, string modelPath, string? projectorPath, string baseUrl)
    {
        var uri = Uri.TryCreate(baseUrl, UriKind.Absolute, out var parsedUri) ? parsedUri : null;
        var host = uri?.Host ?? "127.0.0.1";
        var port = uri?.Port > 0 ? uri.Port : 8080;
        var command = new StringBuilder();
        command.Append('"').Append(executablePath).Append('"');
        command.Append(" --model ").Append('"').Append(modelPath).Append('"');
        if (!string.IsNullOrWhiteSpace(projectorPath))
        {
            command.Append(" --mmproj ").Append('"').Append(projectorPath).Append('"');
        }

        command.Append(" --host ").Append(host);
        command.Append(" --port ").Append(port);
        return $"Launch hint: {command}";
    }

    private static string PluralSuffix(int count) => count == 1 ? string.Empty : "s";

    private static IReadOnlyList<string> MergeDistinct(IReadOnlyList<string> primary, IReadOnlyList<string> secondary)
    {
        var merged = new List<string>(primary.Count + secondary.Count);
        foreach (var item in primary.Concat(secondary))
        {
            if (!merged.Any(existing => string.Equals(existing, item, StringComparison.OrdinalIgnoreCase)))
            {
                merged.Add(item);
            }
        }

        return merged;
    }

    private static IEnumerable<string> GetCommonExecutableCandidates(string commandName)
    {
        var userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        yield return Path.Combine(userProfile, ".docker", "bin", "inference", commandName + ".exe");
    }

    private static int ScoreExecutableCandidate(string path)
    {
        var directory = Path.GetDirectoryName(path) ?? string.Empty;
        var score = 0;
        if (File.Exists(Path.Combine(directory, "ggml-cuda.dll")))
        {
            score += 1000;
        }

        if (File.Exists(Path.Combine(directory, "ggml-vulkan.dll")))
        {
            score += 200;
        }

        if (File.Exists(Path.Combine(directory, "ggml-cpu-alderlake.dll")))
        {
            score += 25;
        }

        if (path.Contains(".docker", StringComparison.OrdinalIgnoreCase))
        {
            score += 50;
        }

        return score;
    }

    private static IReadOnlyList<LlamaCppModelBundle> GetLocalLlamaCppModels(LlmIntegrationSettings settings)
    {
        var modelDirectory = ResolveModelDirectory(settings.LlamaCppModelDirectory);
        if (modelDirectory is null)
        {
            return Array.Empty<LlamaCppModelBundle>();
        }

        try
        {
            return Directory.EnumerateFiles(modelDirectory, "*.gguf", SearchOption.AllDirectories)
                .Where(path => !IsProjectorFile(path))
                .Select(path =>
                {
                    var directoryPath = Path.GetDirectoryName(path) ?? modelDirectory;
                    return new LlamaCppModelBundle
                    {
                        ModelId = Path.GetFileName(path),
                        ModelPath = path,
                        DirectoryPath = directoryPath,
                        ProjectorPath = Directory.EnumerateFiles(directoryPath, "*.gguf", SearchOption.TopDirectoryOnly)
                            .FirstOrDefault(IsProjectorFile),
                    };
                })
                .OrderBy(bundle => bundle.DirectoryPath, StringComparer.OrdinalIgnoreCase)
                .ThenBy(bundle => bundle.ModelId, StringComparer.OrdinalIgnoreCase)
                .ToArray();
        }
        catch
        {
            return Array.Empty<LlamaCppModelBundle>();
        }
    }

    private static LlamaCppModelBundle? ResolveLocalLlamaCppModel(LlmIntegrationSettings settings)
    {
        var localModels = GetLocalLlamaCppModels(settings);
        if (localModels.Count == 0)
        {
            return null;
        }

        if (string.IsNullOrWhiteSpace(settings.SelectedModel))
        {
            return localModels.FirstOrDefault();
        }

        var requestedModel = settings.SelectedModel.Trim();
        var requestedNormalized = NormalizeModelToken(requestedModel);

        return localModels
            .Select(bundle => new
            {
                Bundle = bundle,
                Score = ScoreLocalModelMatch(bundle, requestedModel, requestedNormalized),
            })
            .Where(item => item.Score > 0)
            .OrderByDescending(item => item.Score)
            .ThenBy(item => item.Bundle.ModelId, StringComparer.OrdinalIgnoreCase)
            .Select(item => item.Bundle)
            .FirstOrDefault();
    }

    private static int ScoreLocalModelMatch(LlamaCppModelBundle bundle, string requestedModel, string requestedNormalized)
    {
        var fileName = Path.GetFileName(bundle.ModelPath);
        var fileStem = Path.GetFileNameWithoutExtension(bundle.ModelPath);
        var directoryName = Path.GetFileName(bundle.DirectoryPath.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
        var fileNormalized = NormalizeModelToken(fileName);
        var fileStemNormalized = NormalizeModelToken(fileStem);
        var directoryNormalized = NormalizeModelToken(directoryName);

        if (string.Equals(fileName, requestedModel, StringComparison.OrdinalIgnoreCase))
        {
            return 1000;
        }

        if (string.Equals(fileStem, requestedModel, StringComparison.OrdinalIgnoreCase))
        {
            return 950;
        }

        if (string.Equals(directoryName, requestedModel, StringComparison.OrdinalIgnoreCase))
        {
            return 900;
        }

        if (fileName.Contains(requestedModel, StringComparison.OrdinalIgnoreCase))
        {
            return 850;
        }

        if (directoryName.Contains(requestedModel, StringComparison.OrdinalIgnoreCase))
        {
            return 800;
        }

        if (fileNormalized == requestedNormalized)
        {
            return 760;
        }

        if (fileStemNormalized == requestedNormalized)
        {
            return 740;
        }

        if (directoryNormalized == requestedNormalized)
        {
            return 720;
        }

        if (fileNormalized.Contains(requestedNormalized, StringComparison.OrdinalIgnoreCase))
        {
            return 680;
        }

        if (directoryNormalized.Contains(requestedNormalized, StringComparison.OrdinalIgnoreCase)
            || requestedNormalized.Contains(directoryNormalized, StringComparison.OrdinalIgnoreCase))
        {
            return 640;
        }

        return 0;
    }

    private static string NormalizeModelToken(string value)
    {
        return new string(value
            .Where(char.IsLetterOrDigit)
            .ToArray())
            .ToLowerInvariant();
    }

    private static bool IsProjectorFile(string path)
    {
        var fileName = Path.GetFileName(path);
        return fileName.Contains("mmproj", StringComparison.OrdinalIgnoreCase)
            || fileName.Contains("projector", StringComparison.OrdinalIgnoreCase);
    }

    private static Uri NormalizeEndpointUri(string baseUrl)
    {
        if (!Uri.TryCreate(baseUrl, UriKind.Absolute, out var parsedUri))
        {
            return new Uri("http://127.0.0.1:8082/v1", UriKind.Absolute);
        }

        var builder = new UriBuilder(parsedUri)
        {
            Path = string.IsNullOrWhiteSpace(parsedUri.AbsolutePath) || parsedUri.AbsolutePath == "/"
                ? "/v1"
                : parsedUri.AbsolutePath,
        };
        return builder.Uri;
    }

    private static Process CreateLlamaCppProcess(string executablePath, LlamaCppModelBundle bundle, Uri endpointUri, StringBuilder launchLogs)
    {
        var arguments = new StringBuilder();
        arguments.Append("--model \"").Append(bundle.ModelPath).Append("\"");
        if (!string.IsNullOrWhiteSpace(bundle.ProjectorPath))
        {
            arguments.Append(" --mmproj \"").Append(bundle.ProjectorPath).Append("\"");
        }

        arguments.Append(" --host ").Append(endpointUri.Host);
        arguments.Append(" --port ").Append(endpointUri.Port > 0 ? endpointUri.Port : 8080);
        arguments.Append(" -ngl 99");

        var process = new Process
        {
            StartInfo = new ProcessStartInfo
            {
                FileName = executablePath,
                Arguments = arguments.ToString(),
                WorkingDirectory = Path.GetDirectoryName(executablePath) ?? Environment.CurrentDirectory,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            },
        };

        process.OutputDataReceived += (_, eventArgs) => AppendLaunchLog(launchLogs, eventArgs.Data);
        process.ErrorDataReceived += (_, eventArgs) => AppendLaunchLog(launchLogs, eventArgs.Data);
        return process;
    }

    private static void AppendLaunchLog(StringBuilder launchLogs, string? line)
    {
        if (string.IsNullOrWhiteSpace(line))
        {
            return;
        }

        lock (launchLogs)
        {
            launchLogs.AppendLine(line);
            if (launchLogs.Length > 4000)
            {
                launchLogs.Remove(0, launchLogs.Length - 4000);
            }
        }
    }

    private static string TrimLaunchLogs(StringBuilder launchLogs)
    {
        lock (launchLogs)
        {
            return launchLogs.ToString().Trim();
        }
    }

    private void StopManagedLlamaCppProcess()
    {
        if (_managedLlamaCppProcess is null)
        {
            return;
        }

        try
        {
            if (!_managedLlamaCppProcess.HasExited)
            {
                _managedLlamaCppProcess.Kill(true);
                _managedLlamaCppProcess.WaitForExit(5000);
            }
        }
        catch
        {
        }
        finally
        {
            _managedLlamaCppProcess.Dispose();
            _managedLlamaCppProcess = null;
        }
    }

    private static IReadOnlyList<string> ScanOllamaManifestModels()
    {
        try
        {
            var manifestRoot = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".ollama", "models", "manifests");
            if (!Directory.Exists(manifestRoot))
            {
                return Array.Empty<string>();
            }

            return Directory.GetFiles(manifestRoot, "*", SearchOption.AllDirectories)
                .Select(file => Path.GetRelativePath(manifestRoot, file).Replace('\\', '/'))
                .Select(relativePath =>
                {
                    var parts = relativePath.Split('/', StringSplitOptions.RemoveEmptyEntries);
                    return parts.Length >= 4
                        ? $"{parts[^2]}:{parts[^1]}"
                        : null;
                })
                .Where(model => !string.IsNullOrWhiteSpace(model))
                .Cast<string>()
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .OrderBy(model => model, StringComparer.OrdinalIgnoreCase)
                .ToArray();
        }
        catch
        {
            return Array.Empty<string>();
        }
    }
}

public sealed class LlmProviderStatus
{
    public required IntegrationStatus Integration { get; init; }

    public required IReadOnlyList<string> AvailableModels { get; init; }

    public required IReadOnlyList<string> SuggestedModels { get; init; }

    public string LocalDiscoverySummary { get; init; } = string.Empty;

    public string LocalDiscoveryDetail { get; init; } = string.Empty;
}

public sealed class LlamaCppLaunchResult
{
    public required bool Succeeded { get; init; }

    public required string Message { get; init; }

    public string? SelectedModelId { get; init; }
}

internal sealed class LlamaCppDiscoveryResult
{
    public required string Summary { get; init; }

    public required string Detail { get; init; }

    public required string SetupDetail { get; init; }
}

internal sealed class LlamaCppModelBundle
{
    public required string ModelId { get; init; }

    public required string ModelPath { get; init; }

    public required string DirectoryPath { get; init; }

    public string? ProjectorPath { get; init; }
}