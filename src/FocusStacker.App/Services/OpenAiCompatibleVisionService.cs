using System.IO;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;

namespace FocusStacker.App.Services;

public sealed class OpenAiCompatibleVisionService
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
    };

    public async Task<IReadOnlyList<string>> GetModelsAsync(string baseUrl, string? apiKey, CancellationToken cancellationToken)
    {
        using var client = CreateHttpClient(baseUrl, apiKey);
        using var response = await client.GetAsync("models", cancellationToken);
        response.EnsureSuccessStatusCode();

        await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken);
        var payload = await JsonSerializer.DeserializeAsync<OpenAiModelListResponse>(stream, JsonOptions, cancellationToken);
        return payload?.Data?
            .Select(model => model.Id)
            .Where(id => !string.IsNullOrWhiteSpace(id))
            .Cast<string>()
            .OrderBy(id => id, StringComparer.OrdinalIgnoreCase)
            .ToArray() ?? Array.Empty<string>();
    }

    public async Task<OllamaCurationResult> CurateImagesAsync(
        IReadOnlyList<string> imagePaths,
        string model,
        string baseUrl,
        string? apiKey,
        IProgress<OllamaCurationProgress>? progress,
        CancellationToken cancellationToken)
    {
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
                Message = $"Reviewing {Path.GetFileName(imagePath)} with the selected model provider.",
            });

            decisions.Add(await EvaluateImageAsync(imagePath, model, baseUrl, apiKey, cancellationToken));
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
            Message = "Model-assisted curation finished reviewing the current stack.",
        });

        return new OllamaCurationResult
        {
            Decisions = decisions,
        };
    }

    public async Task<OllamaMergedOutputEvaluation> EvaluateMergedOutputAsync(string outputPath, string model, string baseUrl, string? apiKey, CancellationToken cancellationToken)
        => await EvaluateMergedOutputAsync(outputPath, model, baseUrl, apiKey, null, cancellationToken);

    public async Task<OllamaMergedOutputEvaluation> EvaluateMergedOutputAsync(string outputPath, string model, string baseUrl, string? apiKey, TuningPreviewSettings? previewRegion, CancellationToken cancellationToken)
    {
        try
        {
            var jpegBytes = LlmVisionCommon.ConvertToJpegBytes(outputPath, 1280, previewRegion);
            var responseText = await RunVisionRequestAsync(model, baseUrl, apiKey, LlmVisionCommon.MergedOutputEvaluationPrompt, jpegBytes, 220, cancellationToken);
            return LlmVisionCommon.ParseMergedOutputEvaluation(responseText);
        }
        catch (Exception ex)
        {
            return new OllamaMergedOutputEvaluation
            {
                Score = 0,
                Summary = "OpenAI-compatible evaluation failed.",
                Issues = ex.Message,
            };
        }
    }

    private async Task<OllamaCurationDecision> EvaluateImageAsync(string imagePath, string model, string baseUrl, string? apiKey, CancellationToken cancellationToken)
    {
        try
        {
            var jpegBytes = LlmVisionCommon.ConvertToJpegBytes(imagePath, 1024);
            var responseText = await RunVisionRequestAsync(model, baseUrl, apiKey, LlmVisionCommon.CurationPrompt, jpegBytes, 180, cancellationToken);
            var parsed = LlmVisionCommon.ParseDecision(responseText);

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
                Reason = $"Kept because provider evaluation failed: {ex.Message}",
                Evaluated = false,
            };
        }
    }

    private async Task<string?> RunVisionRequestAsync(string model, string baseUrl, string? apiKey, string prompt, byte[] jpegBytes, int maxTokens, CancellationToken cancellationToken)
    {
        using var client = CreateHttpClient(baseUrl, apiKey);
        var imageDataUrl = $"data:image/jpeg;base64,{Convert.ToBase64String(jpegBytes)}";
        var payload = new
        {
            model,
            temperature = 0.1,
            max_tokens = maxTokens,
            response_format = new { type = "json_object" },
            messages = new object[]
            {
                new
                {
                    role = "user",
                    content = new object[]
                    {
                        new { type = "text", text = prompt },
                        new { type = "image_url", image_url = new { url = imageDataUrl } },
                    },
                },
            },
        };

        var json = JsonSerializer.Serialize(payload);
        using var content = new StringContent(json, Encoding.UTF8, "application/json");
        using var response = await client.PostAsync("chat/completions", content, cancellationToken);
        response.EnsureSuccessStatusCode();

        await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken);
        var completion = await JsonSerializer.DeserializeAsync<OpenAiChatCompletionResponse>(stream, JsonOptions, cancellationToken);
        return completion?.Choices?.FirstOrDefault()?.Message?.Content;
    }

    private static HttpClient CreateHttpClient(string baseUrl, string? apiKey)
    {
        var normalizedBaseUrl = baseUrl.TrimEnd('/') + "/";
        var client = new HttpClient
        {
            BaseAddress = new Uri(normalizedBaseUrl, UriKind.Absolute),
            Timeout = TimeSpan.FromSeconds(120),
        };

        if (!string.IsNullOrWhiteSpace(apiKey))
        {
            client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
        }

        return client;
    }

    private sealed class OpenAiModelListResponse
    {
        public List<OpenAiModelItem>? Data { get; set; }
    }

    private sealed class OpenAiModelItem
    {
        public string? Id { get; set; }
    }

    private sealed class OpenAiChatCompletionResponse
    {
        public List<OpenAiChatChoice>? Choices { get; set; }
    }

    private sealed class OpenAiChatChoice
    {
        public OpenAiChatMessage? Message { get; set; }
    }

    private sealed class OpenAiChatMessage
    {
        public string? Content { get; set; }
    }
}