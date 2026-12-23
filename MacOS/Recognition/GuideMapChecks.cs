using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>构建时从同一张城市底图裁出双路画面，不需要游戏窗口、录屏权限或实际攻略视频。</summary>
internal static class GuideMapChecks
{
    /// <summary>利用已知裁剪中心验证左右顺序、纵轴、重合和框选比例误差，确认异常时不返回假坐标。</summary>
    public static void Run(Mat city, string mapAssetDirectory)
    {
        const int side = 212;
        var x = city.Width / 2 - side / 2;
        var y = city.Height / 2 - side / 2;
        using var pair = new Mat(side, side * 2, MatType.CV_8UC3);
        using var player = new Mat(pair, new Rect(0, 0, side, side));
        using var guide = new Mat(pair, new Rect(side, 0, side, side));
        using var terrain = new Mat(city, new Rect(x, y, side, side));
        Cv2.CvtColor(terrain, player, ColorConversionCodes.GRAY2BGR);
        var arrow = new Scalar(255, 215, 30);
        var center = new Point(side / 2, side / 2);
        Cv2.Circle(player, center, 9, arrow, -1);

        foreach (var (dx, dy, extra) in new[] { (0, 0, 0), (-35, 20, 9), (42, -25, -8), (110, 0, 0) })
        {
            var width = side + 2 * extra;
            using var crop = new Mat(city, new Rect(x + dx - extra, y + dy - extra, width, width));
            using var video = new Mat();
            Cv2.Resize(crop, video, new Size(100, 100), interpolation: InterpolationFlags.Area);
            Cv2.Resize(video, video, new Size(side, side));
            Cv2.CvtColor(video, guide, ColorConversionCodes.GRAY2BGR);
            Cv2.Circle(guide, center, 9, arrow, -1);
            var offset = GuideMapMatcher.Match(pair);
            if (offset is null || double.Hypot(offset.X * side - dx, offset.Y * side - dy) > 4)
                throw new InvalidOperationException($"主播小地图对齐错误，期望偏移 ({dx}, {dy})，实际 {offset}。");
        }

        // 切换视频、无地形与不同区域都不能继续报出上次位置。
        Cv2.CvtColor(terrain, guide, ColorConversionCodes.GRAY2BGR);
        if (GuideMapMatcher.Match(pair) != null)
            throw new InvalidOperationException("主播中心箭头消失后仍返回位置。");
        guide.SetTo(Scalar.All(96));
        Cv2.Circle(guide, center, 9, arrow, -1);
        if (GuideMapMatcher.Match(pair) != null)
            throw new InvalidOperationException("空白小地图被识别为有效位置。");
        // 这两座城市的部分道路相似，相关峰足够明显，但重叠区域的其余地形并不一致。
        player.CopyTo(guide);
        using var other = Cv2.ImRead(Path.Combine(mapAssetDirectory, "Teyvat", "City_2103_gray.webp"), ImreadModes.Grayscale);
        using var streets = new Mat(other, new Rect((other.Width - side) / 2, (other.Height - side) / 2, side, side));
        Cv2.CvtColor(streets, player, ColorConversionCodes.GRAY2BGR);
        Cv2.Circle(player, center, 9, arrow, -1);
        if (GuideMapMatcher.Match(pair) != null)
            throw new InvalidOperationException("无共同地形时仍返回主播位置。");
    }
}
