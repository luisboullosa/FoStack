using System.IO;
using System.Text.RegularExpressions;
using System.Text.Json;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace FocusStacker.App.Services;

internal static class LlmVisionCommon
{
    public const string CurationPrompt = """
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
""";

    public const string MergedOutputEvaluationPrompt = """
You are evaluating a focus-stacked output image during an automated tuning loop.

Judge this merged image for these issues:
- far-background detail leaking over foreground detail
- halos at focus transitions
- visible seams or patchy mask boundaries
- ghosting from misalignment or motion
- obvious local over-sharpening or smearing

Return one minified JSON object only with these keys:
{"score": <integer 0-100>, "summary": "short summary", "issues": "short artifact summary"}

Rules:
- Use the actual image content.
- Do not copy placeholder text.
- The score must be an integer from 0 to 100 where higher is better.
- Use score 0 only when the image is effectively unusable.
- Keep summary and issues concise.
""";

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
    };

    public static byte[] ConvertToJpegBytes(string imagePath, int maxDimension, TuningPreviewSettings? previewRegion = null)
    {
        using var stream = File.OpenRead(imagePath);
        var decoder = BitmapDecoder.Create(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
        var frame = decoder.Frames[0];

        BitmapSource source = ApplyPreviewCrop(frame, previewRegion);
        if (Math.Max(frame.PixelWidth, frame.PixelHeight) > maxDimension)
        {
            var scale = maxDimension / (double)Math.Max(source.PixelWidth, source.PixelHeight);
            var transformed = new TransformedBitmap(source, new ScaleTransform(scale, scale));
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

    private static BitmapSource ApplyPreviewCrop(BitmapSource frame, TuningPreviewSettings? previewRegion)
    {
        if (previewRegion is null || !previewRegion.UseRegionOfInterest)
        {
            return frame;
        }

        var xPercent = Math.Clamp(previewRegion.XPercent, 0, 99);
        var yPercent = Math.Clamp(previewRegion.YPercent, 0, 99);
        var widthPercent = Math.Clamp(previewRegion.WidthPercent, 1, 100);
        var heightPercent = Math.Clamp(previewRegion.HeightPercent, 1, 100);

        if (xPercent + widthPercent > 100)
        {
            widthPercent = 100 - xPercent;
        }

        if (yPercent + heightPercent > 100)
        {
            heightPercent = 100 - yPercent;
        }

        var x = (int)Math.Round((xPercent / 100d) * frame.PixelWidth, MidpointRounding.AwayFromZero);
        var y = (int)Math.Round((yPercent / 100d) * frame.PixelHeight, MidpointRounding.AwayFromZero);
        var width = Math.Max(1, (int)Math.Round((widthPercent / 100d) * frame.PixelWidth, MidpointRounding.AwayFromZero));
        var height = Math.Max(1, (int)Math.Round((heightPercent / 100d) * frame.PixelHeight, MidpointRounding.AwayFromZero));

        if (x + width > frame.PixelWidth)
        {
            width = frame.PixelWidth - x;
        }

        if (y + height > frame.PixelHeight)
        {
            height = frame.PixelHeight - y;
        }

        if (width <= 0 || height <= 0)
        {
            return frame;
        }

        var cropped = new CroppedBitmap(frame, new Int32Rect(x, y, width, height));
        cropped.Freeze();
        return cropped;
    }

    public static ParsedDecision ParseDecision(string? responseText)
    {
        if (string.IsNullOrWhiteSpace(responseText))
        {
            return new ParsedDecision(true, 50, "No structured decision returned by the model provider.");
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

    public static OllamaMergedOutputEvaluation ParseMergedOutputEvaluation(string? responseText)
    {
        if (string.IsNullOrWhiteSpace(responseText))
        {
            return new OllamaMergedOutputEvaluation
            {
                Score = 0,
                Summary = "No evaluation returned.",
                Issues = "The model provider returned an empty response.",
            };
        }

        var start = responseText.IndexOf('{');
        var end = responseText.LastIndexOf('}');
        if (start >= 0 && end > start)
        {
            var json = responseText[start..(end + 1)];
            try
            {
                using var document = JsonDocument.Parse(json);
                var root = document.RootElement;
                if (root.ValueKind == JsonValueKind.Object)
                {
                    var score = root.TryGetProperty("score", out var scoreElement) && scoreElement.TryGetInt32(out var parsedScore)
                        ? Math.Clamp(parsedScore, 0, 100)
                        : 50;
                    var summary = root.TryGetProperty("summary", out var summaryElement)
                        ? summaryElement.ToString()
                        : "No summary provided.";
                    var issues = root.TryGetProperty("issues", out var issuesElement)
                        ? issuesElement.ValueKind == JsonValueKind.Array
                            ? string.Join("; ", issuesElement.EnumerateArray().Select(item => item.ToString()))
                            : issuesElement.ToString()
                        : "No issue summary provided.";

                    return new OllamaMergedOutputEvaluation
                    {
                        Score = score,
                        Summary = string.IsNullOrWhiteSpace(summary) ? "No summary provided." : summary,
                        Issues = string.IsNullOrWhiteSpace(issues) ? "No issue summary provided." : issues,
                    };
                }
            }
            catch (JsonException)
            {
            }
        }

        var scoreMatch = Regex.Match(responseText, @"""score""\s*:\s*(\d+)", RegexOptions.IgnoreCase);
        var summaryMatch = Regex.Match(responseText, @"""summary""\s*:\s*""(?<value>.*?)""", RegexOptions.IgnoreCase | RegexOptions.Singleline);
        var issuesMatch = Regex.Match(responseText, @"""issues""\s*:\s*(?<value>"".*?""|\[.*?\])", RegexOptions.IgnoreCase | RegexOptions.Singleline);
        if (scoreMatch.Success || summaryMatch.Success || issuesMatch.Success)
        {
            var issues = issuesMatch.Success
                ? issuesMatch.Groups["value"].Value.Trim()
                : responseText.Trim();
            issues = issues.Trim('"');

            return new OllamaMergedOutputEvaluation
            {
                Score = scoreMatch.Success ? Math.Clamp(int.Parse(scoreMatch.Groups[1].Value), 0, 100) : 50,
                Summary = summaryMatch.Success ? summaryMatch.Groups["value"].Value : responseText.Trim(),
                Issues = issues,
            };
        }

        return new OllamaMergedOutputEvaluation
        {
            Score = 50,
            Summary = responseText.Trim(),
            Issues = responseText.Trim(),
        };
    }
}

internal sealed record ParsedDecision(bool Keep, int Score, string Reason);

internal sealed class OllamaDecisionResponse
{
    public bool Keep { get; set; }

    public int Score { get; set; }

    public string? Reason { get; set; }
}