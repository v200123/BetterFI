using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>手柄的白色四角是当前焦点，骰子外围的金色描边才是已选重投。编号从左上角的 1 开始。</summary>
internal sealed record TcgRollMarkers(int? FocusedDie, int[] Selected, int[]? Toggle)
{
    /// <summary>只有完整两排骰子才检查标记。按实测列间距归一化，模糊或多处焦点都不输出操作差集。</summary>
    public static TcgRollMarkers? Read(Mat frame, List<TcgDiceVision.Die> dice, int[]? reroll)
    {
        var spacing = (dice[3].X - dice[0].X + dice[7].X - dice[4].X) / 6d;
        if (spacing < frame.Height * 0.14 || spacing > frame.Height * 0.29)
            return null;
        var radius = (int)Math.Round(spacing * 0.47);
        var selected = new List<int>();
        int? focused = null;
        var reliable = true;
        for (var i = 0; i < dice.Count; i++)
        {
            // 元素图标位于骰面中心偏上，焦点框的中心略低于图标。
            var die = dice[i];
            var bounds = new Rect(die.X - radius, die.Y + (int)Math.Round(spacing * 0.06) - radius,
                radius * 2, radius * 2);
            if (bounds.X < 0 || bounds.Y < 0 || bounds.Right > frame.Width || bounds.Bottom > frame.Height)
                return null;

            using var roi = new Mat(frame, bounds);
            using var hsv = roi.CvtColor(ColorConversionCodes.BGR2HSV);
            using var gold = hsv.InRange(new Scalar(11, 18, 224), new Scalar(39, 204, 255));
            using var white = hsv.InRange(new Scalar(0, 0, 220), new Scalar(179, 26, 255));
            var border = new int[4];
            var corners = new int[4];
            gold.GetArray(out byte[] outline);
            white.GetArray(out byte[] cursor);
            for (var y = 0; y < bounds.Height; y++)
            for (var x = 0; x < bounds.Width; x++)
            {
                var pixel = y * bounds.Width + x;
                if (outline[pixel] == 0 && cursor[pixel] == 0)
                    continue;
                var q = (x < radius ? 0 : 1) + (y < radius ? 0 : 2);
                var dx = (x - radius) / spacing;
                var dy = (y - radius) / spacing;
                var distance = dx * dx + dy * dy;
                if (distance > 0.28 * 0.28 && distance < 0.42 * 0.42)
                    border[q]++;
                if (cursor[pixel] > 0 && Math.Abs(dx) > 0.26 && Math.Abs(dy) > 0.26)
                    corners[q]++;
            }
            // 选四个象限都连续发亮的边框，防止把内部的火、岩元素和高光当作选中。
            var area = spacing * spacing;
            if (corners.All(n => n > area * 0.0018))
            {
                if (focused.HasValue)
                    return null;
                focused = i + 1;
            }
            if (border.Min() > area * 0.0015 && border.Sum() > area * 0.019)
                selected.Add(i + 1);
            else if (border.Sum() > area * 0.011)
                reliable = false;
        }

        // 只报告还需改变的序号。已经选对的骰子再次按确认会被反选。
        var toggle = reliable && reroll != null
            ? Enumerable.Range(1, 8).Where(i => selected.Contains(i) != reroll.Contains(i)).ToArray()
            : null;
        return new TcgRollMarkers(focused, selected.ToArray(), toggle);
    }
}
