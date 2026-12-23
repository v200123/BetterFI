using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>定位手柄牌局中的折叠手牌、展开焦点与支援区。回合和操作权限由对局层判断。</summary>
internal static class TcgHandGeometry
{
    /// <summary>折叠手牌左侧的白底 LB 随牌数向左移动。缺少唯一入口或位置落在两档之间时不猜测。</summary>
    public static int? Count(Mat frame)
    {
        if (!Usable(frame))
            return null;
        var scale = frame.Height / 1080d;
        var width = (int)Math.Round(510 * scale);
        var height = (int)Math.Round(155 * scale);
        using var strip = new Mat(frame, new Rect(frame.Width / 2 - width, frame.Height - height, width, height));
        using var hsv = strip.CvtColor(ColorConversionCodes.BGR2HSV);
        // 小画面中 LB 外框仅剩一个像素宽，缩放后边缘会与背景混色。
        using var white = hsv.InRange(new Scalar(0, 0, frame.Height < 500 ? 210 : 234), new Scalar(179, 43, 255));
        Cv2.FindContours(white, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);

        int? count = null;
        foreach (var contour in contours)
        {
            var box = Cv2.BoundingRect(contour);
            var bottom = (height - box.Y - box.Height / 2d) / scale;
            if (bottom is < 98 or > 125 || box.Width / scale is < 26 or > 47 || box.Height / scale is < 16 or > 32 ||
                box.Width / (double)box.Height is < 1.18 or > 2.1 || Cv2.ContourArea(contour) < box.Width * box.Height * 0.68)
                continue;
            using var badge = new Mat(white, box);
            var coverage = Cv2.CountNonZero(badge) / (double)badge.Total();
            if (coverage is < 0.39 or > 0.94)
                continue;

            // 牌列在屏幕中线左右展开，新增一张牌会使左肩键向左移动约半个牌间距。
            var distance = (width - box.X - box.Width / 2d) / scale;
            var candidate = (int)Math.Round((distance - 70) / 38.5);
            if (candidate is < 1 or > 10 || Math.Abs(distance - 70 - candidate * 38.5) > 12)
                continue;
            if (count.HasValue)
                return null;
            count = candidate;
        }
        return count;
    }

    /// <summary>展开后只有被抬起的手牌带四个白色角标。返回以画面左边为原点、按高 1080 归一化的焦点横坐标。</summary>
    public static int? Focus(Mat frame)
    {
        if (!Usable(frame))
            return null;
        var scale = frame.Height / 1080d;
        var height = (int)Math.Round(450 * scale);
        using var strip = new Mat(frame, new Rect(0, frame.Height - height, frame.Width, height));
        using var hsv = strip.CvtColor(ColorConversionCodes.BGR2HSV);
        using var white = hsv.InRange(new Scalar(0, 0, 244), new Scalar(179, 31, 255));
        Cv2.FindContours(white, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);

        // 距底高度不受窗口横纵比影响。先排除费用数字、按键文字和实心装饰。
        var upper = new List<Point>();
        var lower = new List<Point>();
        foreach (var contour in contours)
        {
            var box = Cv2.BoundingRect(contour);
            if (box.Width / scale is < 9 or > 27 || box.Height / scale is < 9 or > 27 ||
                box.Width / (double)box.Height is < 0.53 or > 1.55)
                continue;
            var fill = Cv2.ContourArea(contour) / (box.Width * box.Height);
            if (fill is < 0.05 or > 0.57)
                continue;
            var center = new Point((int)Math.Round((box.X + box.Width / 2d) / scale),
                (int)Math.Round((height - box.Y - box.Height / 2d) / scale));
            if (center.Y is >= 270 and <= 405)
                upper.Add(center);
            if (center.Y is >= 15 and <= 100)
                lower.Add(center);
        }

        // 以两个下角确定宽度，再核对两个上角同列、同高以及牌框比例。多处匹配时放弃本帧。
        int? focus = null;
        foreach (var left in lower)
        foreach (var right in lower)
        {
            var width = right.X - left.X;
            if (width is < 130 or > 210 || Math.Abs(left.Y - right.Y) > 12)
                continue;
            foreach (var top in upper)
            {
                if (Math.Abs(top.X - left.X) > 12 || (top.Y - left.Y) / (double)width is < 1.58 or > 1.97 ||
                    !upper.Any(p => Math.Abs(p.X - right.X) <= 12 && Math.Abs(p.Y - top.Y) <= 12))
                    continue;
                if (focus.HasValue)
                    return null;
                focus = (left.X + right.X) / 2;
            }
        }
        // 高亮动画会把白色角标与金色牌边连在一起，左上角还可能被费用图标遮住。
        // 仅在没有完整角标组时复核亮边，上面的多焦点拒绝不会走这里。
        return focus ?? RaisedOutline(hsv, scale);
    }

    /// <summary>定位唯一抬高的连续亮框。允许费用遮挡一角，但四边都要有足够长的亮线。</summary>
    private static int? RaisedOutline(Mat hsv, double scale)
    {
        using var bright = hsv.InRange(new Scalar(0, 0, 248), new Scalar(179, 60, 255));
        Cv2.FindContours(bright, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        int? focus = null;
        foreach (var contour in contours)
        {
            var box = Cv2.BoundingRect(contour);
            // 1080 高时，普通手牌下沿距底约 20，抬起的手牌约 40。剔除相邻普通手牌和技能框。
            var bottom = (hsv.Height - box.Bottom) / scale;
            if (bottom is < 30 or > 75 || box.Width / scale is < 150 or > 195 ||
                box.Height / scale is < 253 or > 330 || box.Height / (double)box.Width is < 1.55 or > 1.85)
                continue;

            // 不依赖轮廓面积，费用图标会打断外框，改为分别核对四条边的投影。
            using var card = new Mat(bright, box);
            var band = (int)Math.Round(13 * scale);
            if (Cv2.CountNonZero(card) > card.Total() * 0.55 ||
                !HasEdge(card, new Rect(0, 0, box.Width, band), ReduceDimension.Row) ||
                !HasEdge(card, new Rect(0, box.Height - band, box.Width, band), ReduceDimension.Row) ||
                !HasEdge(card, new Rect(0, 0, band, box.Height), ReduceDimension.Column) ||
                !HasEdge(card, new Rect(box.Width - band, 0, band, box.Height), ReduceDimension.Column))
                continue;
            if (focus.HasValue)
                return null;
            focus = (int)Math.Round((box.X + box.Width / 2d) / scale);
        }
        return focus;
    }

    /// <summary>同一位置的多层光晕只计一次，防止局部亮斑代替整条牌边。</summary>
    private static bool HasEdge(Mat mask, Rect area, ReduceDimension dimension)
    {
        using var edge = new Mat(mask, area);
        using var projection = edge.Reduce(dimension, ReduceTypes.Max, MatType.CV_8U);
        return Cv2.CountNonZero(projection) >= projection.Total() * 0.65;
    }

    /// <summary>在手牌展开前检查己方支援区右下格。只接受可见的牌桌底纹，卡图、遮挡和纯色过场均不当作空位。</summary>
    public static bool HasSpace(Mat frame)
    {
        if (!Usable(frame) || frame.Width < frame.Height * 1.45 || frame.Width > frame.Height * 2.3 ||
            !Count(frame).HasValue)
            return false;

        // 四个支援位置围绕中间的角色区排列，取末格内部避开卡框和右上角的剩余次数。
        var scale = frame.Height / 1080d;
        var rect = new Rect(frame.Width / 2 - (int)Math.Round(468 * scale), (int)Math.Round(778 * scale),
            (int)Math.Round(80 * scale), (int)Math.Round(94 * scale));
        using var slot = new Mat(frame, rect);
        Cv2.MeanStdDev(slot, out Scalar mean, out Scalar deviation);
        var brightness = (mean.Val0 + mean.Val1 + mean.Val2) / 3;
        var variation = Math.Max(deviation.Val0, Math.Max(deviation.Val1, deviation.Val2));
        return brightness is >= 65 and <= 205 && variation is >= 1.5 and <= 11;
    }

    /// <summary>与手柄操作栏保持相同的最小画幅和像素格式。</summary>
    private static bool Usable(Mat frame) =>
        !frame.Empty() && frame.Type() == MatType.CV_8UC3 && frame.Height >= 450 && frame.Width >= frame.Height;
}
