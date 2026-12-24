using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>用原版分类模型区分场上角色的爆发能量和冷却状态。</summary>
internal sealed class CombatBurstVision(string modelPath) : IDisposable
{
    /// <summary>第一次读取场上角色的爆发状态时载入模型。</summary>
    private CombatIconClassifier? _classifier;

    /// <summary>从原版爆发图标区域识别完整能量且无冷却的状态。</summary>
    public bool IsReady(Mat frame)
    {
        var rect = IconRect(frame.Size());
        if (rect.Width < 16 || rect.Height < 16)
            return false;
        using var icon = new Mat(frame, rect);
        _classifier ??= new CombatIconClassifier(modelPath);
        var (label, score) = _classifier.Classify(icon);
        return IsReadyLabel(label, score);
    }

    /// <summary>将原版 1080p 的右下角偏移按画面宽度缩放。</summary>
    private static Rect IconRect(Size frame)
    {
        var scale = Math.Min(frame.Width / 1920d, 1d);
        var side = (int)Math.Round(137 * scale);
        return new Rect(frame.Width - (int)Math.Round(172 * scale), frame.Height - (int)Math.Round(166 * scale), side, side)
            & new Rect(0, 0, frame.Width, frame.Height);
    }

    /// <summary>识别原版模型包的实际类别名，兼容分类工具显示的空格分隔格式。</summary>
    private static bool IsReadyLabel(string label, float score) =>
        float.IsFinite(score) && score > 0.7f &&
        label.Replace('_', ' ').Equals("energy 1 cd 0", StringComparison.OrdinalIgnoreCase);

    /// <summary>验证分类语义、16:10 裁切及包内模型前向推理。</summary>
    public static void SelfTest(string modelPath)
    {
        if (!IsReadyLabel("energy_1_cd_0", 0.95f) || !IsReadyLabel("energy 1 cd 0", 0.95f) ||
            IsReadyLabel("energy_1_cd_1", 0.99f) || IsReadyLabel("energy_h_cd_0", 0.99f) ||
            IsReadyLabel("energy_0_cd_0", 0.99f) || IsReadyLabel("energy_1_cd_0", 0.7f) ||
            IsReadyLabel("energy_1_cd_0", float.NaN))
            throw new InvalidOperationException("爆发图标的能量、冷却或置信度门控错误。");
        if (IconRect(new Size(1920, 1200)) != new Rect(1748, 1034, 137, 137) ||
            IconRect(new Size(1440, 900)) != new Rect(1311, 776, 103, 103))
            throw new InvalidOperationException("爆发图标的裁切位置错误。");
        using var vision = new CombatBurstVision(modelPath);
        using var blank = new Mat(1200, 1920, MatType.CV_8UC3, Scalar.All(27));
        _ = vision.IsReady(blank);
        Console.WriteLine("原版爆发图标 ONNX 前向推理、裁切及就绪状态检查通过。");
    }

    /// <summary>释放分类模型会话。</summary>
    public void Dispose() => _classifier?.Dispose();
}
