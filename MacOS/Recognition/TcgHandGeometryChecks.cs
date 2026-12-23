using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>在内存中模拟手柄手牌的白色角标和高亮动画，不需要游戏截图。</summary>
internal static class TcgHandGeometryChecks
{
    /// <summary>普通手牌不能充当焦点，两个抬起的亮框或多组白角必须拒绝。</summary>
    public static void Run()
    {
        using var frame = new Mat(1080, 1920, MatType.CV_8UC3, Scalar.Black);
        var raised = new Rect(634, 754, 172, 286);
        var gold = new Scalar(210, 250, 255);

        // 普通手牌贴近底边。展开时，左上角被费用数字挡住，其余三角与金色边框连在一起。
        Cv2.Rectangle(frame, new Rect(842, 774, 172, 286), gold, 3);
        Check(frame, null);
        Cv2.Rectangle(frame, raised, gold, 3);
        Cv2.Rectangle(frame, new Rect(630, 750, 26, 48), Scalar.Black, -1);
        Check(frame, 720);
        using var small = frame.Resize(new Size(1280, 720), interpolation: InterpolationFlags.Area);
        Check(small, 720);

        // 第二个亮框会引入歧义；去掉它的一整条边后只剩下第一个有效焦点。
        Cv2.Rectangle(frame, new Rect(1070, 754, 172, 286), gold, 3);
        Check(frame, null);
        Cv2.Rectangle(frame, new Rect(1237, 750, 12, 300), Scalar.Black, -1);
        Check(frame, 720);

        // 原有角标算法优先。多组白角出现时，即使仍有唯一的金色亮框也不能回退。
        Corners(frame, 1100);
        Check(frame, 1180);
        Corners(frame, 1460);
        Check(frame, null);
        Console.WriteLine("手牌白角、抬起亮边、费用遮挡、多焦点拒绝和缩放检查通过。");
    }

    /// <summary>用四个孤立的 L 形白角模拟旧版手牌焦点。</summary>
    private static void Corners(Mat frame, int left)
    {
        foreach (var x in new[] { left, left + 160 })
        foreach (var y in new[] { 760, 1030 })
        {
            Cv2.Rectangle(frame, new Rect(x - 7, y - 7, 15, 3), Scalar.All(255), -1);
            Cv2.Rectangle(frame, new Rect(x - 7, y - 7, 3, 15), Scalar.All(255), -1);
        }
    }

    /// <summary>缩放时允许两像素的取整偏差，不能把缺失焦点当作零。</summary>
    private static void Check(Mat frame, int? expected)
    {
        var actual = TcgHandGeometry.Focus(frame);
        if (actual.HasValue != expected.HasValue || Math.Abs(actual.GetValueOrDefault() - expected.GetValueOrDefault()) > 2)
            throw new InvalidOperationException($"手牌焦点异常，预期 {expected}，实际 {actual}。");
    }
}
