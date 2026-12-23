using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>按投掷和行动阶段分别读取原版元素骰模板，返回游戏内容区内的观测值。</summary>
internal sealed class TcgDiceVision(string directory) : IDisposable
{
    /// <summary>单颗骰子的元素与匹配结果。</summary>
    /// <param name="Element">小写英文元素名，万能骰为 omni。</param>
    /// <param name="X">相对游戏画面左边缘的中心位置。</param>
    /// <param name="Y">相对游戏画面上边缘的中心位置。</param>
    /// <param name="Score">彩色模板相关系数。</param>
    public sealed record Die(string Element, int X, int Y, double Score);

    /// <summary>与原版 AutoGeniusInvokationAssets 中的文件名一致。</summary>
    private static readonly string[] Elements = ["anemo", "electro", "dendro", "hydro", "pyro", "cryo", "geo", "omni"];

    /// <summary>只缓存 16 张原图，窗口尺寸变化时不累积缩放副本。</summary>
    private readonly Dictionary<string, Mat> _templates = new();

    /// <summary>投掷阶段搜索全屏，行动阶段仅搜索右侧五分之一。骰子数和行布局由调用方判定。</summary>
    public List<Die> Recognize(Mat frame, bool roll)
    {
        // 过小的画面无法分辨行动骰的内部轮廓，避免将边缘当作有效骰子。
        if (frame.Empty() || frame.Type() != MatType.CV_8UC3 || frame.Height < 360 || frame.Width < 360)
            return [];
        // 行动骰沿最右侧纵向排列。宽屏时限制与右边缘的距离，排除召唤物栏和角色卡图案。
        var left = roll ? 0 : frame.Width - Math.Min(frame.Width / 5, (int)Math.Ceiling(frame.Height * 0.15));
        using var area = new Mat(frame, new Rect(left, 0, frame.Width - left, frame.Height));

        // 大图先用半分辨率灰度图定位，再回到原图复核颜色和中心点。小骰子保持原分辨率。
        var step = roll && frame.Height >= 720 ? 2 : 1;
        using var gray = area.CvtColor(ColorConversionCodes.BGR2GRAY);
        if (step > 1)
            Cv2.Resize(gray, gray, default, 0.5, 0.5, InterpolationFlags.Area);

        var candidates = new List<Die>();
        var byHeight = frame.Height / 1080d;
        var byWidth = frame.Width / 1920d;
        var difference = Math.Abs(byHeight - byWidth) / byHeight;
        foreach (var element in Elements)
        {
            var source = Template((roll ? "roll_" : "action_") + element);
            Search(element, source, byHeight, byHeight);
            // 手柄和触屏布局的右侧骰子相对 1080p 键鼠模板会缩小或放大。
            if (!roll)
            {
                Search(element, source, byHeight * 0.82, byHeight * 0.82);
                Search(element, source, byHeight * 1.25, byHeight * 1.25);
                // 720p 手柄行动骰只有十余像素，取整会损失一列或一行。复核相邻大小，保持原彩色阈值。
                if (frame.Height <= 800)
                {
                    Search(element, source, byHeight * 0.79, byHeight * 0.79);
                    Search(element, source, byHeight * 0.86, byHeight * 0.86);
                }
            }
            // 原版 PC 按宽度缩放。非 16:9 的 PlayCover 画面同时尝试两种比例。
            if (difference > 0.05)
                Search(element, source, byWidth, byWidth);
            // 离线截图有时经过非等比缩放，此时宽高分别对齐。
            if (difference > 0.15)
                Search(element, source, byWidth, byHeight);
        }

        // 不同元素和缩放共用一次去重。按最高相关系数保留每颗骰子，防止相邻像素重复计数。
        var result = new List<Die>();
        var radius = (roll ? 32 : 20) * byHeight;
        foreach (var die in candidates.OrderByDescending(d => d.Score))
        {
            if (!result.Any(d => Math.Abs(d.X - die.X) < radius && Math.Abs(d.Y - die.Y) < radius))
                result.Add(die);
        }

        // 万能骰会改变底色，只有其余七颗给出唯一缺口时才单独验证三叶图案。
        if (roll && result.Count == 7 && FindRotatingOmni(frame, result) is { } omni)
            result.Add(omni);

        return roll
            ? result.OrderBy(d => d.Y >= frame.Height / 2).ThenBy(d => d.X).ToList()
            : result.OrderBy(d => d.Y).ThenBy(d => d.X).ToList();

        // 灰度只用于筛选位置，不以粗定位分数决定元素种类。
        void Search(string element, Mat source, double scaleX, double scaleY)
        {
            using var scaled = source.Resize(default, scaleX, scaleY,
                scaleY < 1 ? InterpolationFlags.Area : InterpolationFlags.Linear);
            if (scaled.Width < 7 || scaled.Height < 7 || scaled.Width > area.Width || scaled.Height > area.Height)
                return;

            // 缩小后的图标边缘会混合相邻背景，剔除最外侧像素，保留图案内部的色彩和中心。
            var inset = Math.Min(scaleX, scaleY) < 1 ? 1 : 0;
            using var icon = new Mat(scaled, new Rect(inset, inset, scaled.Width - 2 * inset, scaled.Height - 2 * inset));
            using var shape = icon.CvtColor(ColorConversionCodes.BGR2GRAY);
            if (step > 1)
                Cv2.Resize(shape, shape, default, 0.5, 0.5, InterpolationFlags.Area);

            using var scores = new Mat();
            using var colors = new Mat();
            Cv2.MatchTemplate(gray, shape, scores, TemplateMatchModes.CCoeffNormed);
            // 每种元素最多核对 32 处，限制非对局画面中大量重复纹理的开销。
            for (var i = 0; i < 32; i++)
            {
                Cv2.MinMaxLoc(scores, out _, out var rough, out _, out var point);
                if (!double.IsFinite(rough) || rough < 0.5)
                    break;
                Cv2.Rectangle(scores, new Rect(point.X - shape.Width / 2, point.Y - shape.Height / 2,
                    shape.Width, shape.Height), Scalar.All(0), -1);

                // 对齐降采样产生的偏移，最终沿用原版投掷 0.73、行动 0.70 的彩色阈值。
                var bounds = new Rect(point.X * step - step, point.Y * step - step,
                    icon.Width + step * 2, icon.Height + step * 2) & new Rect(0, 0, area.Width, area.Height);
                using var patch = new Mat(area, bounds);
                Cv2.MatchTemplate(patch, icon, colors, TemplateMatchModes.CCoeffNormed);
                Cv2.MinMaxLoc(colors, out _, out var score, out _, out var offset);
                if (!double.IsFinite(score) || score < (roll ? 0.73 : 0.70))
                    continue;

                // 归一化相关系数会忽略通道偏色，另行排除颜色明显不符的强边缘。
                using var hit = new Mat(patch, new Rect(offset, icon.Size()));
                if (Cv2.Norm(hit, icon, NormTypes.L1) / (icon.Total() * 3) > (roll ? 48 : 38))
                    continue;
                // 蓝色布景的装饰线容易误中风骰，真实风骰的绿色分量应高于蓝色分量。
                if (!roll && element == "anemo")
                {
                    var color = Cv2.Mean(hit);
                    if (color.Val1 <= color.Val0)
                        continue;
                }
                candidates.Add(new Die(element, left + bounds.X + offset.X + icon.Width / 2,
                    bounds.Y + offset.Y + icon.Height / 2, score));
            }
        }
    }

    /// <summary>用完整一排限定缺口位置，再核对灰度形状、彩色相关度与白色笔画，禁止按数量补骰。</summary>
    private Die? FindRotatingOmni(Mat frame, List<Die> dice)
    {
        var rows = dice.GroupBy(d => d.Y < frame.Height / 2)
            .Select(row => row.OrderBy(d => d.X).ToArray()).OrderBy(row => row.Length).ToArray();
        if (rows is not [{ Length: 3 }, { Length: 4 }])
            return null;
        var partial = rows[0];
        var full = rows[1];
        var spacing = (full[^1].X - full[0].X) / 3d;
        if (spacing < frame.Height * 0.14 || spacing > frame.Height * 0.29 ||
            Math.Abs(full[1].X - full[0].X - spacing) > spacing * 0.15 ||
            Math.Abs(full[3].X - full[2].X - spacing) > spacing * 0.15 ||
            rows.Any(row => row.Max(d => d.Y) - row.Min(d => d.Y) > spacing * 0.25))
            return null;
        var missing = full.Where(d => partial.All(other => Math.Abs(other.X - d.X) > spacing * 0.2)).ToArray();
        if (missing.Length != 1)
            return null;

        // 原版相邻列约相隔 227 像素。搜索区留出骰子转动引起的位置偏移。
        var scale = spacing / 227;
        var radius = (int)Math.Round(46 * scale);
        var region = new Rect(missing[0].X - radius, (int)partial.Average(d => d.Y) - radius, radius * 2, radius * 2);
        if (region.Left < 0 || region.Top < 0 || region.Right > frame.Width || region.Bottom > frame.Height)
            return null;
        using var patch = new Mat(frame, region);
        using var icon = Template("roll_omni").Resize(default, scale, scale, InterpolationFlags.Area);
        using var gray = patch.CvtColor(ColorConversionCodes.BGR2GRAY);
        using var shape = icon.CvtColor(ColorConversionCodes.BGR2GRAY);
        // 灰度分数对万能骰底色轮换更稳定，白色范围同时排除过曝和模糊的投掷动画。
        using var scores = gray.MatchTemplate(shape, TemplateMatchModes.CCoeffNormed);
        scores.MinMaxLoc(out _, out var likeness, out _, out var point);
        if (!double.IsFinite(likeness) || likeness < 0.67)
            return null;
        using var hit = new Mat(patch, new Rect(point, icon.Size()));
        using var colors = hit.MatchTemplate(icon, TemplateMatchModes.CCoeffNormed);
        var score = colors.At<float>(0, 0);
        using var white = hit.InRange(Scalar.All(206), Scalar.All(255));
        var fraction = Cv2.CountNonZero(white) / (double)white.Total();
        if (!float.IsFinite(score) || score < 0.58 || fraction is < 0.07 or > 0.65)
            return null;
        return new Die("omni", region.X + point.X + icon.Width / 2, region.Y + point.Y + icon.Height / 2, score);
    }

    /// <summary>按需解码当前阶段使用的彩色模板，资源缺失时报告具体文件。</summary>
    private Mat Template(string name)
    {
        if (_templates.TryGetValue(name, out var image))
            return image;
        var path = Path.Combine(directory, "dice", name + ".png");
        image = Cv2.ImRead(path, ImreadModes.Color);
        if (image.Empty())
        {
            image.Dispose();
            throw new FileNotFoundException("无法读取七圣召唤元素骰模板。", path);
        }
        return _templates[name] = image;
    }

    /// <summary>释放原生图像内存。</summary>
    public void Dispose()
    {
        foreach (var image in _templates.Values)
            image.Dispose();
        _templates.Clear();
    }
}
