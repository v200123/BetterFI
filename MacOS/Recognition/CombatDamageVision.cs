using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>查找元素伤害数字使用的颜色，兼容窗口缩放造成的少量像素色偏。</summary>
internal static class CombatDamageVision
{
    /// <summary>Windows 原版的七种元素色，以 OpenCV 的 BGR 顺序存储。</summary>
    private static readonly Scalar[] Colors =
    [
        new(255, 155, 225), new(255, 255, 153), new(255, 204, 51), new(204, 255, 102),
        new(0, 155, 255), new(82, 234, 0), new(102, 204, 255)
    ];

    /// <summary>返回离伤害区域加权中心最近的连通域。</summary>
    public static Rect? Find(Mat frame, double scale)
    {
        var search = new Rect((int)(450 * scale), (int)(240 * scale), (int)(1150 * scale), (int)(660 * scale))
            & new Rect(0, 0, frame.Width, frame.Height);
        if (search.Width <= 0 || search.Height <= 0)
            return null;
        using var area = new Mat(frame, search);
        using var combined = new Mat(area.Size(), MatType.CV_8UC1, Scalar.Black);
        using var mask = new Mat();
        foreach (var color in Colors)
        {
            const int tolerance = 3;
            var low = new Scalar(color.Val0 - tolerance, color.Val1 - tolerance, color.Val2 - tolerance);
            var high = new Scalar(color.Val0 + tolerance, color.Val1 + tolerance, color.Val2 + tolerance);
            Cv2.InRange(area, low, high, mask);
            Cv2.BitwiseOr(combined, mask, combined);
        }
        using var labels = new Mat();
        using var stats = new Mat();
        using var centroids = new Mat();
        var count = Cv2.ConnectedComponentsWithStats(combined, labels, stats, centroids,
            PixelConnectivity.Connectivity4, MatType.CV_32S);
        var boxes = new List<(Rect Rect, long Weight)>();
        for (var i = 1; i < count; i++)
        {
            var height = stats.At<int>(i, 3);
            var width = stats.At<int>(i, 2);
            if (height < Math.Max(5, 20 * scale) || height > 110 * scale || width < 3 * scale || width > 320 * scale)
                continue;
            boxes.Add((new Rect(search.X + stats.At<int>(i, 0), search.Y + stats.At<int>(i, 1),
                width, height), stats.At<int>(i, 4)));
        }
        if (boxes.Count == 0)
            return null;
        var total = boxes.Sum(box => box.Weight);
        var targetX = boxes.Sum(box => MidX(box.Rect) * box.Weight) / total;
        var targetY = boxes.Sum(box => MidY(box.Rect) * box.Weight) / total;
        return boxes.MinBy(box => Math.Abs(MidX(box.Rect) - targetX) + Math.Abs(MidY(box.Rect) - targetY)).Rect;
    }

    /// <summary>返回候选框的横向中心。</summary>
    private static double MidX(Rect box) => box.X + box.Width / 2d;

    /// <summary>返回候选框的纵向中心。</summary>
    private static double MidY(Rect box) => box.Y + box.Height / 2d;
}
