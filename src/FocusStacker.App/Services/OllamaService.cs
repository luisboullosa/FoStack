using System.IO;
using System.Net.Http;
using System.Text;
using System.Text.Json;

namespace FocusStacker.App.Services;

public sealed class OllamaService
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
    };

    public async Task<IntegrationStatus> GetStatusAsync(string model, bool enabled, string? baseUrl, CancellationToken cancellationToken)
    {
        if (string.IsNullOrWhiteSpace(model))
        {
            return new IntegrationStatus
            {
                Available = false,
                Enabled = enabled,
                Summary = enabled ? "Unavailable" : "Disabled",
                Detail = "Choose an Ollama model to enable image curation.",
            };
        }

        try
        {
            using var client = CreateHttpClient(baseUrl);
            using var response = await client.GetAsync("/api/tags", cancellationToken);
            response.EnsureSuccessStatusCode();

            await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken);
            var payload = await JsonSerializer.DeserializeAsync<OllamaTagsResponse>(stream, JsonOptions, cancellationToken);
            var resolvedModel = ResolveInstalledModelName(payload?.Models, model);
            var hasModel = resolvedModel is not null;

            return new IntegrationStatus
            {
                Available = hasModel,
                Enabled = enabled,
                ResolvedName = resolvedModel,
                Summary = hasModel
                    ? (enabled ? "Available and enabled" : "Available but disabled")
                    : (enabled ? "Ollama reachable, model missing" : "Disabled"),
                Detail = hasModel
                    ? CreateResolvedModelDetail(model, resolvedModel!)
                    : $"Ollama is reachable on localhost:11434, but model '{model}' was not found.",
            };
        }
        catch (Exception ex)
        {
            return new IntegrationStatus
            {
                Available = false,
                Enabled = enabled,
                Summary = enabled ? "Unavailable" : "Disabled",
                Detail = $"Ollama is not reachable on localhost:11434. {ex.Message}",
            };
        }
    }

    public async Task<OllamaCurationResult> CurateImagesAsync(
        IReadOnlyList<string> imagePaths,
        string model,
        string? baseUrl,
        IProgress<OllamaCurationProgress>? progress,
        CancellationToken cancellationToken)
    {
        var effectiveModel = await ResolveModelNameAsync(model, baseUrl, cancellationToken) ?? model;
        var decisions = new List<OllamaCurationDecision>(imagePaths.Count);

        for (var index = 0; index < imagePaths.Count; index++)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var imagePath = imagePaths[index];
            progress?.Report(new OllamaCurationProgress
            {
                CompletedCount = index,
                TotalCount = imagePaths.Count,
                CurrentImageName = Path.GetFileName(imagePath),
                Message = $"Reviewing {Path.GetFileName(imagePath)} with Ollama.",
            });

            var decision = await EvaluateImageAsync(imagePath, effectiveModel, baseUrl, cancellationToken);
            decisions.Add(decision);
        }

        var kept = decisions.Count(decision => decision.Keep);
        if (kept < 2)
        {
            foreach (var decision in decisions
                         .OrderByDescending(item => item.Score)
                         .ThenBy(item => item.FileName)
                         .Take(2))
            {
                decision.Keep = true;
            }
        }

        progress?.Report(new OllamaCurationProgress
        {
            CompletedCount = imagePaths.Count,
            TotalCount = imagePaths.Count,
            CurrentImageName = string.Empty,
            Message = "Ollama finished reviewing the current stack.",
        });

        return new OllamaCurationResult
        {
            Decisions = decisions,
        };
    }

    private static async Task<OllamaCurationDecision> EvaluateImageAsync(string imagePath, string model, string? baseUrl, CancellationToken cancellationToken)
    {
        try
        {
            var jpegBytes = LlmVisionCommon.ConvertToJpegBytes(imagePath, 1024);
            var payload = new
            {
                model,
                prompt = LlmVisionCommon.CurationPrompt,
                images = new[] { Convert.ToBase64String(jpegBytes) },
                stream = false,
                options = new
                {
                    temperature = 0.1,
                    num_predict = 120,
                },
            };

            var json = JsonSerializer.Serialize(payload);
            using var content = new StringContent(json, Encoding.UTF8, "application/json");
            using var client = CreateHttpClient(baseUrl);
            using var response = await client.PostAsync("/api/generate", content, cancellationToken);
            response.EnsureSuccessStatusCode();

            await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken);
            var result = await JsonSerializer.DeserializeAsync<OllamaGenerateResponse>(stream, JsonOptions, cancellationToken);
            var parsed = LlmVisionCommon.ParseDecision(result?.Response);

            return new OllamaCurationDecision
            {
                ImagePath = imagePath,
                FileName = Path.GetFileName(imagePath),
                Keep = parsed.Keep,
                Score = parsed.Score,
                Reason = parsed.Reason,
                Evaluated = true,
            };
        }
        catch (Exception ex)
        {
            return new OllamaCurationDecision
            {
                ImagePath = imagePath,
                FileName = Path.GetFileName(imagePath),
                Keep = true,
                Score = 50,
                Reason = $"Kept because Ollama evaluation failed: {ex.Message}",
                Evaluated = false,
            };
        }
    }

    public async Task<OllamaMergedOutputEvaluation> EvaluateMergedOutputAsync(string outputPath, string model, string? baseUrl, CancellationToken cancellationToken)
        => await EvaluateMergedOutputAsync(outputPath, model, baseUrl, null, cancellationToken);

    public async Task<OllamaMergedOutputEvaluation> EvaluateMergedOutputAsync(string outputPath, string model, string? baseUrl, TuningPreviewSettings? previewRegion, CancellationToken cancellationToken)
    {
        var effectiveModel = await ResolveModelNameAsync(model, baseUrl, cancellationToken) ?? model;

        try
        {
            var jpegBytes = LlmVisionCommon.ConvertToJpegBytes(outputPath, 1280, previewRegion);
            var payload = new
            {
                model = effectiveModel,
                prompt = LlmVisionCommon.MergedOutputEvaluationPrompt,
                images = new[] { Convert.ToBase64String(jpegBytes) },
                stream = false,
                options = new
                {
                    temperature = 0.1,
                    num_predict = 160,
                },
            };

            var json = JsonSerializer.Serialize(payload);
            using var content = new StringContent(json, Encoding.UTF8, "application/json");
            using var client = CreateHttpClient(baseUrl);
            using var response = await client.PostAsync("/api/generate", content, cancellationToken);
            response.EnsureSuccessStatusCode();

            await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken);
            var result = await JsonSerializer.DeserializeAsync<OllamaGenerateResponse>(stream, JsonOptions, cancellationToken);
            return LlmVisionCommon.ParseMergedOutputEvaluation(result?.Response);
        }
        catch (Exception ex)
        {
            return new OllamaMergedOutputEvaluation
            {
                Score = 0,
                Summary = "Ollama evaluation failed.",
                Issues = ex.Message,
            };
        }
    }

    private static string CreateResolvedModelDetail(string requestedModel, string resolvedModel)
    {
        if (string.Equals(requestedModel, resolvedModel, StringComparison.OrdinalIgnoreCase))
        {
            return $"Ollama is reachable on localhost:11434 and model '{resolvedModel}' is installed.";
        }

        return $"Ollama is reachable on localhost:11434 and mapped requested model '{requestedModel}' to installed alias '{resolvedModel}'.";
    }

    private static string? ResolveInstalledModelName(IEnumerable<OllamaTagEntry>? models, string requestedModel)
    {
        if (models is null)
        {
            return null;
        }

        var requested = requestedModel.Trim();
        if (requested.Length == 0)
        {
            return null;
        }

        var entries = models
            .Select(entry => entry.Name)
            .Where(name => !string.IsNullOrWhiteSpace(name))
            .Cast<string>()
            .ToArray();

        var exact = entries.FirstOrDefault(name => string.Equals(name, requested, StringComparison.OrdinalIgnoreCase));
        if (exact is not null)
        {
            return exact;
        }

        if (!requested.Contains(':'))
        {
            var latestAlias = entries.FirstOrDefault(name => string.Equals(name, requested + ":latest", StringComparison.OrdinalIgnoreCase));
            if (latestAlias is not null)
            {
                return latestAlias;
            }

            return entries
                .Where(name => name.StartsWith(requested + ":", StringComparison.OrdinalIgnoreCase))
                .OrderByDescending(name => name.EndsWith(":latest", StringComparison.OrdinalIgnoreCase))
                .ThenBy(name => name.Length)
                .FirstOrDefault();
        }

        return null;
    }

    private static async Task<string?> ResolveModelNameAsync(string requestedModel, string? baseUrl, CancellationToken cancellationToken)
    {
        try
        {
            using var client = CreateHttpClient(baseUrl);
            using var response = await client.GetAsync("/api/tags", cancellationToken);
            response.EnsureSuccessStatusCode();

            await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken);
            var payload = await JsonSerializer.DeserializeAsync<OllamaTagsResponse>(stream, JsonOptions, cancellationToken);
            return ResolveInstalledModelName(payload?.Models, requestedModel);
        }
        catch
        {
            return null;
        }
    }

    private static HttpClient CreateHttpClient(string? baseUrl)
    {
        return new HttpClient
        {
            BaseAddress = new Uri(string.IsNullOrWhiteSpace(baseUrl) ? "http://localhost:11434" : baseUrl.TrimEnd('/')),
            Timeout = TimeSpan.FromSeconds(90),
        };
    }

    private sealed class OllamaTagsResponse
    {
        public List<OllamaTagEntry>? Models { get; set; }
    }

    private sealed class OllamaTagEntry
    {
        public string? Name { get; set; }
    }

    private sealed class OllamaGenerateResponse
    {
        public string? Response { get; set; }
    }

    private sealed class OllamaDecisionResponse
    {
        public bool Keep { get; set; }

        public int Score { get; set; }

        public string? Reason { get; set; }
    }
}

public sealed class IntegrationStatus
{
    public required bool Available { get; init; }

    public required bool Enabled { get; init; }

    public string? ResolvedName { get; init; }

    public required string Summary { get; init; }

    public required string Detail { get; init; }
}

public sealed class OllamaCurationProgress
{
    public required int CompletedCount { get; init; }

    public required int TotalCount { get; init; }

    public required string CurrentImageName { get; init; }

    public required string Message { get; init; }
}

public sealed class OllamaCurationDecision
{
    public required string ImagePath { get; init; }

    public required string FileName { get; init; }

    public required string Reason { get; init; }

    public required bool Evaluated { get; init; }

    public required int Score { get; init; }

    public bool Keep { get; set; }
}

public sealed class OllamaCurationResult
{
    public required IReadOnlyList<OllamaCurationDecision> Decisions { get; init; }

    public int KeepCount => Decisions.Count(decision => decision.Keep);

    public int RemoveCount => Decisions.Count(decision => !decision.Keep);
}

public sealed record OllamaMergedOutputEvaluation
{
    public int Score { get; init; }

    public string Summary { get; init; } = string.Empty;

    public string Issues { get; init; } = string.Empty;
}