using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>以玩家的小地图直径为单位，右、下为正。零偏移表示两人重合。</summary>
internal sealed record GuideMapOffset(double X, double Y);

/// <summary>直接对齐两张锁北小地图的共同地形，无需场景底图，也不修改玩家的路线定位状态。</summary>
internal static class GuideMapMatcher
{
    /// <summary>在固定分辨率上搜索，避免耗时随 Retina 截图大小增长。</summary>
    private const int Side = 96;

    /// <summary>允许主播略超出圆边，更远的位置缺少足够的共同地形。</summary>
    private const int Range = 56;

    /// <summary>输入左半为玩家，右半为视频。无有效定位时返回 null，不复用历史坐标。</summary>
    public static GuideMapOffset? Match(Mat pair)
    {
        if (pair.Height < 64 || pair.Width != 2 * pair.Height)
            return null;
        using var player = new Mat(pair, new Rect(0, 0, pair.Height, pair.Height));
        using var guide = new Mat(pair, new Rect(pair.Height, 0, pair.Height, pair.Height));
        using var local = Terrain(player);
        using var reference = Terrain(guide);
        if (local is null || reference is null)
            return null;

        // 小地图可能被视频作者单独放大，手动框选也会有少量偏差。每个尺度的相关图原点都对准两圆心重合处。
        using var peaks = new Mat(2 * Range + 1, 2 * Range + 1, MatType.CV_32FC1, Scalar.Black);
        using var resized = new Mat();
        using var padded = new Mat();
        using var scores = new Mat();
        var best = 0d;
        var bestSide = Side;
        var location = new Point();
        for (var side = Side - 12; side <= Side + 12; side += 4)
        {
            Cv2.Resize(reference, resized, new Size(side, side));
            var border = Range + (side - Side) / 2;
            Cv2.CopyMakeBorder(local, padded, border, border, border, border, BorderTypes.Constant, Scalar.Black);
            Cv2.MatchTemplate(padded, resized, scores, TemplateMatchModes.CCorr);
            Cv2.Max(peaks, scores, peaks);
            Cv2.MinMaxLoc(scores, out _, out var score, out _, out var position);
            if (score <= best)
                continue;
            best = score;
            bestSide = side;
            location = position;
        }

        // 既要求足够多的同向边缘，又要明显优于其他位置，避免空白区域、重复纹理造成误导。
        if (best < 180)
            return null;
        Cv2.Rectangle(peaks, new Rect(location.X - 6, location.Y - 6, 13, 13), Scalar.Black, -1);
        Cv2.MinMaxLoc(peaks, out _, out double second);
        if (best < second * 1.4)
            return null;
        var dx = location.X - Range;
        var dy = location.Y - Range;
        Cv2.Resize(reference, resized, new Size(bestSide, bestSide));
        if (!AgreesInOverlap(local, resized, dx, dy))
            return null;
        return new GuideMapOffset(dx / (double)Side, dy / (double)Side);
    }

    /// <summary>仅在两图实际交叠的圆环内复核梯度相关性，避免不同城市局部相似的道路造成误报。</summary>
    private static bool AgreesInOverlap(Mat player, Mat guide, int dx, int dy)
    {
        var shift = (Side - guide.Width) / 2;
        var left = dx + shift;
        var top = dy + shift;
        var right = Math.Min(Side, left + guide.Width);
        var bottom = Math.Min(Side, top + guide.Height);
        var a = player.AsRows<Vec2f>();
        var b = guide.AsRows<Vec2f>();
        double dot = 0, energyA = 0, energyB = 0;
        for (var y = Math.Max(0, top); y < bottom; y++)
        {
            var rowA = a[y];
            var rowB = b[y - top];
            for (var x = Math.Max(0, left); x < right; x++)
            {
                var u = rowA[x];
                var v = rowB[x - left];
                if (u == default || v == default)
                    continue;
                dot += u.Item0 * v.Item0 + u.Item1 * v.Item1;
                energyA += u.Item0 * u.Item0 + u.Item1 * u.Item1;
                energyB += v.Item0 * v.Item0 + v.Item1 * v.Item1;
            }
        }
        return dot > 0.45 * Math.Sqrt(energyA * energyB);
    }

    /// <summary>检查中心青色玩家箭头，用局部梯度方向匹配地形，减小视频亮度和压缩差异的影响。</summary>
    private static Mat? Terrain(Mat map)
    {
        using var scaled = new Mat();
        Cv2.Resize(map, scaled, new Size(Side, Side), interpolation: InterpolationFlags.Area);
        using var center = new Mat(scaled, new Rect(Side / 2 - 6, Side / 2 - 6, 12, 12));
        using var hsv = center.CvtColor(ColorConversionCodes.BGR2HSV);
        using var arrow = new Mat();
        Cv2.InRange(hsv, new Scalar(80, 80, 165), new Scalar(104, 255, 255), arrow);
        if (Cv2.CountNonZero(arrow) < 15)
            return null;

        using var gray = scaled.CvtColor(ColorConversionCodes.BGR2GRAY);
        Cv2.GaussianBlur(gray, gray, new Size(5, 5), 0.9);
        using var dx = gray.Sobel(MatType.CV_32F, 1, 0);
        using var dy = gray.Sobel(MatType.CV_32F, 0, 1);
        var result = new Mat(Side, Side, MatType.CV_32FC2, Scalar.Black);
        var edges = result.AsRows<Vec2f>();
        var gx = dx.AsRows<float>();
        var gy = dy.AsRows<float>();
        const double centerPixel = (Side - 1) / 2d;
        for (var y = 0; y < Side; y++)
        {
            var row = edges[y];
            var rowX = gx[y];
            var rowY = gy[y];
            for (var x = 0; x < Side; x++)
            {
                // 排除圆边方向字、玩家箭头和外围任务标记，压低弱边缘噪声。
                var radiusSquared = (x - centerPixel) * (x - centerPixel) + (y - centerPixel) * (y - centerPixel);
                if (radiusSquared < 11 * 11 || radiusSquared > 41 * 41)
                    continue;
                var u = rowX[x];
                var v = rowY[x];
                var norm = MathF.Sqrt(u * u + v * v + 45 * 45);
                row[x] = new Vec2f(u / norm, v / norm);
            }
        }
        return result;
    }
}
