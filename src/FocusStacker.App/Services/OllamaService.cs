using System.IO;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace FocusStacker.App.Services;

public sealed class OllamaService
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
    };

    private static readonly HttpClient HttpClient = new()
    {
        BaseAddress = new Uri("http://localhost:11434"),
        Timeout = TimeSpan.FromSeconds(90),
    };

    public async Task<IntegrationStatus> GetStatusAsync(string model, bool enabled, CancellationToken cancellationToken)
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
            using var response = await HttpClient.GetAsync("/api/tags", cancellationToken);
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
        IProgress<OllamaCurationProgress>? progress,
        CancellationToken cancellationToken)
    {
        var effectiveModel = await ResolveModelNameAsync(model, cancellationToken) ?? model;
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

            var decision = await EvaluateImageAsync(imagePath, effectiveModel, cancellationToken);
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

    private static async Task<OllamaCurationDecision> EvaluateImageAsync(string imagePath, string model, CancellationToken cancellationToken)
    {
        try
        {
            var jpegBytes = ConvertToJpegBytes(imagePath, 1024);
            var payload = new
            {
                model,
                prompt = """
You are curating frames for a focus-stacking job.

Review this single frame and decide whether it belongs in the current focus-stack sequence.

Be conservative.
Keep the frame unless it is clearly an outlier that should not be part of the stack at all.
Only recommend removal when one of these is true:
- it shows a different subject or scene
- exposure or lighting is wildly inconsistent with the rest of a normal stack sequence
- motion or framing makes it effectively impossible to align with the rest of the stack
- the file appears corrupted or otherwise unusable

Do not remove a frame just because it is softer than neighboring frames or because it represents a different focus plane. That is expected in a focus stack.

Return JSON only in this exact shape:
{"keep":true,"score":100,"reason":"short reason"}

The score is your confidence in the keep/remove decision, from 0 to 100.
""",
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
            using var response = await HttpClient.PostAsync("/api/generate", content, cancellationToken);
            response.EnsureSuccessStatusCode();

            await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken);
            var result = await JsonSerializer.DeserializeAsync<OllamaGenerateResponse>(stream, JsonOptions, cancellationToken);
            var parsed = ParseDecision(result?.Response);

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

    private static byte[] ConvertToJpegBytes(string imagePath, int maxDimension)
    {
        using var stream = File.OpenRead(imagePath);
        var decoder = BitmapDecoder.Create(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
        var frame = decoder.Frames[0];

        BitmapSource source = frame;
        if (Math.Max(frame.PixelWidth, frame.PixelHeight) > maxDimension)
        {
            var scale = maxDimension / (double)Math.Max(frame.PixelWidth, frame.PixelHeight);
            var transformed = new TransformedBitmap(frame, new ScaleTransform(scale, scale));
            transformed.Freeze();
            source = transformed;
        }

        var encoder = new JpegBitmapEncoder
        {
            QualityLevel = 92,
        };
        encoder.Frames.Add(BitmapFrame.Create(source));

        using var output = new MemoryStream();
        encoder.Save(output);
        return output.ToArray();
    }

    private static ParsedDecision ParseDecision(string? responseText)
    {
        if (string.IsNullOrWhiteSpace(responseText))
        {
            return new ParsedDecision(true, 50, "No structured decision returned by Ollama.");
        }

        var start = responseText.IndexOf('{');
        var end = responseText.LastIndexOf('}');
        if (start >= 0 && end > start)
        {
            var json = responseText[start..(end + 1)];
            try
            {
                var decision = JsonSerializer.Deserialize<OllamaDecisionResponse>(json, JsonOptions);
                if (decision is not null)
                {
                    var score = Math.Clamp(decision.Score, 0, 100);
                    return new ParsedDecision(decision.Keep || score < 80, score, decision.Reason ?? "No reason provided.");
                }
            }
            catch (JsonException)
            {
            }
        }

        return new ParsedDecision(
            !(responseText.Contains("different subject", StringComparison.OrdinalIgnoreCase)
                || responseText.Contains("different scene", StringComparison.OrdinalIgnoreCase)
                || responseText.Contains("cannot align", StringComparison.OrdinalIgnoreCase)
                || responseText.Contains("impossible to align", StringComparison.OrdinalIgnoreCase)
                || responseText.Contains("corrupt", StringComparison.OrdinalIgnoreCase)),
            60,
            responseText.Trim());
    }

    public async Task<OllamaMergedOutputEvaluation> EvaluateMergedOutputAsync(string outputPath, string model, CancellationToken cancellationToken)
    {
        var effectiveModel = await ResolveModelNameAsync(model, cancellationToken) ?? model;

        try
        {
            var jpegBytes = ConvertToJpegBytes(outputPath, 1280);
            var payload = new
            {
                model = effectiveModel,
                prompt = """
You are evaluating a focus-stacked output image during an automated tuning loop.

Judge this merged image for these issues:
- far-background detail leaking over foreground detail
- halos at focus transitions
- visible seams or patchy mask boundaries
- ghosting from misalignment or motion
- obvious local over-sharpening or smearing

Return JSON only in this exact shape:
{"score":0,"summary":"short summary","issues":"short artifact summary"}

The score is from 0 to 100 where higher is better.
""",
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
            using var response = await HttpClient.PostAsync("/api/generate", content, cancellationToken);
            response.EnsureSuccessStatusCode();

            await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken);
            var result = await JsonSerializer.DeserializeAsync<OllamaGenerateResponse>(stream, JsonOptions, cancellationToken);
            return ParseMergedOutputEvaluation(result?.Response);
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

    private static OllamaMergedOutputEvaluation ParseMergedOutputEvaluation(string? responseText)
    {
        if (string.IsNullOrWhiteSpace(responseText))
        {
            return new OllamaMergedOutputEvaluation
            {
                Score = 0,
                Summary = "No evaluation returned.",
                Issues = "Ollama returned an empty response.",
            };
        }

        var start = responseText.IndexOf('{');
        var end = responseText.LastIndexOf('}');
        if (start >= 0 && end > start)
        {
            var json = responseText[start..(end + 1)];
            try
            {
                var evaluation = JsonSerializer.Deserialize<OllamaMergedOutputEvaluation>(json, JsonOptions);
                if (evaluation is not null)
                {
                    return evaluation with { Score = Math.Clamp(evaluation.Score, 0, 100) };
                }
            }
            catch (JsonException)
            {
            }
        }

        return new OllamaMergedOutputEvaluation
        {
            Score = 50,
            Summary = responseText.Trim(),
            Issues = responseText.Trim(),
        };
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

    private static async Task<string?> ResolveModelNameAsync(string requestedModel, CancellationToken cancellationToken)
    {
        try
        {
            using var response = await HttpClient.GetAsync("/api/tags", cancellationToken);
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

    private sealed record ParsedDecision(bool Keep, int Score, string Reason);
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