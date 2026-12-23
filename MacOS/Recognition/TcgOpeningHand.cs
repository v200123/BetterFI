using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>初始手牌有五张等距的竖卡。用边缘投影找排列，避免依赖语言、卡面和「确定」按钮。</summary>
internal static class TcgOpeningHand
{
    /// <summary>在标题下方检查五张卡的十条边。允许一条边因高亮、选中或装饰而缺失。</summary>
    public static bool Matches(Mat gray)
    {
        var h = gray.Height;
        var w = gray.Width;
        using var title = new Mat(gray, new Rect(w / 2 - h / 6, h / 50, h / 3, h / 4));
        using var white = title.Threshold(218, 255, ThresholdTypes.Binary);
        if (Cv2.CountNonZero(white) < title.Total() * 0.008)
            return false;

        // 穿过卡面中部。相邻像素须有明暗跳变且至少一边明亮，过滤深色棋盘纹理。
        var top = h * 39 / 100;
        var height = h / 5;
        using var left = new Mat(gray, new Rect(0, top, w - 1, height));
        using var right = new Mat(gray, new Rect(1, top, w - 1, height));
        using var delta = new Mat();
        using var bright = new Mat();
        Cv2.Absdiff(left, right, delta);
        Cv2.Max(left, right, bright);
        Cv2.Threshold(delta, delta, 26, 255, ThresholdTypes.Binary);
        Cv2.Threshold(bright, bright, 118, 255, ThresholdTypes.Binary);
        Cv2.BitwiseAnd(delta, bright, delta);
        using var kernel = Cv2.GetStructuringElement(MorphShapes.Rect, new Size(3, 1));
        Cv2.Dilate(delta, delta, kernel);
        using var sums = delta.Reduce(ReduceDimension.Row, ReduceTypes.Sum, MatType.CV_32S);
        sums.GetArray(out int[] pixels);
        var peaks = new List<int>();
        var threshold = height * 255 * 0.70;
        for (var x = 0; x < pixels.Length; x++)
        {
            if (pixels[x] < threshold)
                continue;
            var start = x;
            while (x + 1 < pixels.Length && pixels[x + 1] >= threshold)
                x++;
            peaks.Add((start + x) / 2);
        }
        if (peaks.Count is < 9 or > 48)
            return false;

        // 以中间卡实测的两条竖边拟合间距，允许窗口边框或裁边造成少许偏心。
        foreach (var anchor in peaks.Where(x => x < w / 2 && x > w / 2 - h * 0.17))
        foreach (var end in peaks.Where(x => x > w / 2 && Math.Abs(x + anchor - w) < h * 0.06))
        {
            var width = end - anchor;
            if (width < 0.14 * h || width > 0.27 * h)
                continue;
            foreach (var neighbor in peaks)
            {
                var step = anchor - neighbor;
                if (step < width * 1.22 || step > width * 1.60)
                    continue;
                var hits = 0;
                for (var i = -2; i <= 2; i++)
                {
                    if (peaks.Any(p => Math.Abs(p - anchor - i * step) < h * 0.015)) hits++;
                    if (peaks.Any(p => Math.Abs(p - end - i * step) < h * 0.015)) hits++;
                }
                if (hits >= 9)
                    return true;
            }
        }
        return false;
    }
}
