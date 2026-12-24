using OpenCvSharp;
using OpenCvSharp.Dnn;

namespace BetterFI.Mac.Recognition;

/// <summary>用原版世界模型检测画面中的目标。</summary>
internal sealed class CombatWorldVision : IDisposable
{
    /// <summary>与原版世界模型的 names 元数据顺序一致。</summary>
    private static readonly string[] WorldNames =
        ["health_bar", "enemy_identify", "drops", "ore", "unmined_ore", "chest", "locked_chest"];
    /// <summary>原版世界模型的输入边长。</summary>
    private const int InputSize = 1280;
    /// <summary>延迟初始化的 ONNX 检测模型。</summary>
    private readonly Net _model;

    /// <summary>按原版模型的输入尺寸和置信度读取模型。</summary>
    public CombatWorldVision(string path)
    {
        _model = CvDnn.ReadNetFromOnnx(path) ?? throw new IOException($"无法加载识别模型：{Path.GetFileName(path)}");
    }

    /// <summary>返回供 macOS 绘制或导航的归一化检测矩形。</summary>
    public Detection[] Detect(Mat frame)
    {
        var scale = InputSize / (double)Math.Max(frame.Width, frame.Height);
        var width = Math.Max(1, (int)Math.Round(frame.Width * scale));
        var height = Math.Max(1, (int)Math.Round(frame.Height * scale));
        var x = (InputSize - width) / 2;
        var y = (InputSize - height) / 2;
        using var input = new Mat(InputSize, InputSize, MatType.CV_8UC3, Scalar.All(114));
        using (var area = new Mat(input, new Rect(x, y, width, height)))
            Cv2.Resize(frame, area, new Size(width, height), interpolation: InterpolationFlags.Linear);
        using var blob = CvDnn.BlobFromImage(input, 1d / 255, new Size(InputSize, InputSize), Scalar.All(0), swapRB: true);
        _model.SetInput(blob);
        using var result = _model.Forward();
        if (result.Dims != 3 || result.Size(1) != WorldNames.Length + 4)
            throw new InvalidOperationException("识别模型输出尺寸与原版类别不匹配。");
        using var rows = result.Reshape(1, WorldNames.Length + 4);
        rows.GetArray(out float[] values);
        var count = result.Size(2);
        var hits = new List<Detection>();
        for (var i = 0; i < count; i++)
        {
            var score = 0.30f;
            var name = -1;
            for (var kind = 0; kind < WorldNames.Length; kind++)
            {
                var confidence = values[(kind + 4) * count + i];
                if (confidence > score)
                {
                    score = confidence;
                    name = kind;
                }
            }
            if (name < 0)
                continue;
            var halfWidth = values[count * 2 + i] / 2;
            var halfHeight = values[count * 3 + i] / 2;
            var left = Math.Clamp((values[i] - halfWidth - x) / width, 0, 1);
            var right = Math.Clamp((values[i] + halfWidth - x) / width, 0, 1);
            var top = Math.Clamp((values[count + i] - halfHeight - y) / height, 0, 1);
            var bottom = Math.Clamp((values[count + i] + halfHeight - y) / height, 0, 1);
            if (right - left >= 0.002 && bottom - top >= 0.002)
                hits.Add(new Detection(WorldNames[name], score, left, top, right - left, bottom - top));
        }

        var kept = new List<Detection>();
        foreach (var hit in hits.OrderByDescending(hit => hit.Confidence))
        {
            if (!kept.Any(existing => existing.Label == hit.Label && Overlaps(existing, hit)))
                kept.Add(hit);
            if (kept.Count >= 20)
                break;
        }
        return kept.ToArray();
    }

    /// <summary>按交并比抑制同类别的重复候选。</summary>
    private static bool Overlaps(Detection a, Detection b)
    {
        var intersection = Math.Max(0, Math.Min(a.X + a.Width, b.X + b.Width) - Math.Max(a.X, b.X)) *
                           Math.Max(0, Math.Min(a.Y + a.Height, b.Y + b.Height) - Math.Max(a.Y, b.Y));
        return intersection > 0.45 * (a.Width * a.Height + b.Width * b.Height - intersection);
    }

    /// <summary>释放模型和原生推理资源。</summary>
    public void Dispose() => _model.Dispose();

    /// <summary>世界检测模型的类别、置信度和归一化截图矩形。</summary>
    public sealed record Detection(string Label, float Confidence, float X, float Y, float Width, float Height);
}
