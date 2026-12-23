using System.Text.Json.Serialization;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>在单帧中定位七圣召唤我方三张角色卡。框不完整时不套用默认点位或上一局的位置。</summary>
internal sealed class TcgCardVision(string directory) : IDisposable
{
    /// <summary>从左到右编号 1～3，坐标为输入画面中实际卡框的左上角。状态为真表示有对应画面证据。</summary>
    public sealed record Card(int Index, int X, int Y, int Width, int Height,
        bool Defeated, bool Active, bool Frozen, bool Bubbled)
    {
        /// <summary>本帧确认全部充满的槽数。未满、遮挡或无法确认槽数时均为空。</summary>
        [JsonIgnore]
        public int? FullEnergy { get; init; }
    }

    /// <summary>只缓存原版状态和充能模板，缩放比例从本帧卡片间距取得。</summary>
    private readonly Dictionary<string, Mat> _templates = [];

    /// <summary>先要求三个卡框成组出现，再在每张卡附近独立判定出战、阵亡及限制行动的标记。</summary>
    public List<Card> Recognize(Mat frame)
    {
        if (frame.Empty() || frame.Type() != MatType.CV_8UC3 || frame.Height < 360 || frame.Width < frame.Height)
            return [];
        var singleRim = -1;
        var bounds = Locate(frame);
        if (bounds.Count != 3)
            bounds = LocateByEdges(frame, out singleRim);
        if (bounds.Count != 3)
            return [];

        // 原版三个横坐标为 667、877、1088。使用实测间距适应按宽或按高缩放的画面。
        var scale = (bounds[2].X - bounds[0].X) / 421d;
        // 两侧卡框的中心取整可能相差一像素，接近原尺寸时避免再次插值改变图标。
        if (Math.Abs(1 - scale) < 0.01)
            scale = 1;
        var active = ActiveIndex(bounds, scale);
        var cards = new List<Card>(3);
        for (var i = 0; i < bounds.Count; i++)
        {
            var box = bounds[i];
            // 沿用原版 AppendCharacterStatus 的扩展范围，同时避免越过相邻角色的左边界。
            var right = i < 2 ? bounds[i + 1].X : frame.Width;
            var area = new Rect(box.X, box.Y, Math.Min(right, box.Right + (int)(40 * scale)) - box.X,
                Math.Min(frame.Height, box.Bottom + (int)(10 * scale)) - box.Y);
            // 将每张卡单独恢复到原版分辨率，避免把小状态图标缩放到只剩几像素。
            using var crop = new Mat(frame, area);
            using var status = crop.Resize(default, 1 / scale, 1 / scale, InterpolationFlags.Linear);
            using var face = new Mat(status, new Rect(0, 0, (int)(box.Width / scale), (int)(box.Height / scale)));
            var defeated = HasMarker(face, "角色被打败", scale, 0.80);
            cards.Add(new Card(i + 1, box.X, box.Y, box.Width, box.Height, defeated, !defeated && i == active,
                !defeated && HasMarker(status, "角色状态_冻结", scale, 0.86),
                !defeated && HasMarker(status, "角色状态_水泡", scale, 0.86))
            {
                FullEnergy = defeated ? null : ReadFullEnergy(status, scale)
            });
        }
        // 仅一张保留亮边时，另外两张必须各自命中阵亡图标。选人时三张牌还齐平，不能提前标成已出战。
        if (singleRim >= 0)
        {
            var survivor = cards[singleRim];
            if (survivor.Defeated || cards.Count(card => card.Defeated) != 2)
                return [];
            if (!survivor.Active && bounds.Max(box => box.Y) - bounds.Min(box => box.Y) > 8 * scale)
                return [];
        }
        return cards;
    }

    /// <summary>按原版 GetCharacterRects 的颜色投影找六条竖边。逐张找上下边，允许出战卡上移。</summary>
    private static List<Rect> Locate(Mat frame)
    {
        var top = frame.Height / 2;
        using var bottom = new Mat(frame, new Rect(0, top, frame.Width, frame.Height - top));
        // 原版 OpenCvCommonHelper.Threshold 先转 RGB；此处直接使用对应的 BGR 阈值。
        using var mask = bottom.InRange(new Scalar(198, 245, 235), new Scalar(236, 255, 255));
        var columns = Edges(mask, ReduceDimension.Row, frame.Height * 0.08);
        if (columns.Count != 6 || Math.Abs(columns[2] + columns[3] - frame.Width) > frame.Height * 0.12)
            return [];

        // 参考卡宽 165、高 282、间距 210～211，排除其他菜单的方框和不等距的装饰线。
        var scale = (columns[4] - columns[0]) / 421d;
        if (scale < frame.Height / 1080d * 0.68 || scale > frame.Height / 1080d * 1.22 ||
            Math.Abs(columns[2] - columns[0] - 210 * scale) > 10 * scale)
            return [];
        var bounds = new List<Rect>(3);
        for (var i = 0; i < 6; i += 2)
        {
            var width = columns[i + 1] - columns[i] + 1;
            if (Math.Abs(width - 165 * scale) > 18 * scale)
                return [];
            using var card = new Mat(mask, new Rect(columns[i], 0, width, mask.Height));
            var rows = Edges(card, ReduceDimension.Column, width * 0.28);
            if (rows.Count != 2 || Math.Abs(rows[1] - rows[0] + 1 - 282 * scale) > 25 * scale)
                return [];
            bounds.Add(new Rect(columns[i], top + rows[0], width, rows[1] - rows[0] + 1));
        }
        return bounds.Max(box => box.Y) - bounds.Min(box => box.Y) <= 58 * scale ? bounds : [];
    }

    /// <summary>行动时金色描边变暗，手柄还会缩小牌面。用实际直边间距定位，缺任意一边就放弃。</summary>
    private static List<Rect> LocateByEdges(Mat frame, out int singleRim)
    {
        singleRim = -1;
        var top = frame.Height / 2;
        var left = Math.Max(0, frame.Width / 2 - (int)(frame.Height * 0.36));
        using var area = new Mat(frame, new Rect(left, top, frame.Width - left * 2, (int)(frame.Height * 0.43)));
        using var gray = area.CvtColor(ColorConversionCodes.BGR2GRAY);
        using var edges = gray.Canny(45, 100);
        using var projection = edges.Reduce(ReduceDimension.Row, ReduceTypes.Sum, MatType.CV_32S);
        projection.GetArray(out int[] counts);

        var best = FindCardColumns(counts, area.Width, frame.Height);
        if (best.Length != 6)
            return [];

        // 在每张牌上独立寻找间距与牌高相符的两条横边。动画旋转、遮挡或形变时不补位置。
        var bounds = new List<Rect>(3);
        var ratio = (best[4] - best[0]) / 421d;
        for (var i = 0; i < 6; i += 2)
        {
            var width = best[i + 1] - best[i] + 1;
            using var strip = new Mat(edges, new Rect(best[i], 0, width, edges.Height));
            using var rows = strip.Reduce(ReduceDimension.Column, ReduceTypes.Sum, MatType.CV_32S);
            rows.GetArray(out int[] pixels);
            var lines = Enumerable.Range(0, pixels.Length).Where(y => pixels[y] > 0.40 * width * 255).ToArray();
            if (lines.Length is < 2 or > 72)
                return [];
            var pair = (from a in lines
                        from b in lines
                        where Math.Abs(b - a - 282 * ratio) < 9 * ratio
                        orderby pixels[a] + pixels[b] descending
                        select (a, b)).FirstOrDefault();
            if (pair.b == 0)
                return [];
            bounds.Add(new Rect(left + best[i], top + pair.a, width, pair.b - pair.a + 1));
        }
        if (bounds.Max(b => b.Y) - bounds.Min(b => b.Y) > 58 * ratio)
            return [];

        // 记录米色或金色边框，拒绝纯灰菜单。仅剩一个亮框时交给上层复核阵亡状态。
        using var hsv = area.CvtColor(ColorConversionCodes.BGR2HSV);
        using var warm = hsv.InRange(new Scalar(4, 12, 155), new Scalar(46, 150, 255));
        var rims = new List<int>(3);
        for (var i = 0; i < bounds.Count; i++)
        {
            var box = bounds[i];
            var margin = (int)Math.Ceiling(5 * ratio);
            var band = new Rect(box.X - left - margin, box.Y - top + box.Height / 3,
                box.Width + 2 * margin, box.Height / 2);
            if (band.X < 0 || band.Right > warm.Width)
                return [];
            using var strip = new Mat(warm, band);
            using var columns = strip.Reduce(ReduceDimension.Row, ReduceTypes.Sum, MatType.CV_32S);
            columns.GetArray(out int[] sums);
            if (sums.Take(margin * 2).Max() > strip.Height * 0.42 * 255 ||
                sums.TakeLast(margin * 2).Max() > strip.Height * 0.42 * 255)
                rims.Add(i);
        }
        if (rims.Count == 1)
            singleRim = rims[0];
        return rims.Count > 0 ? bounds : [];
    }

    /// <summary>使用六条候选竖边的总长度评分，屏蔽侧边支援区域和底部手牌的局部直线。</summary>
    private static int[] FindCardColumns(int[] counts, int width, int height)
    {
        // 以最外两边估计显示比例。再独立匹配四条内侧竖边，排除相邻的支援牌和手牌。
        var peaks = Enumerable.Range(0, counts.Length).Where(x => counts[x] > height * 0.105 * 255).ToArray();
        if (peaks.Length is < 6 or > 96)
            return [];
        int[] best = [];
        var bestScore = 0;
        foreach (var start in peaks)
        foreach (var end in peaks)
        {
            var scale = (end - start) / 585d;
            if (scale < height / 1080d * 0.68 || scale > height / 1080d * 1.22 ||
                Math.Abs(start + end - width) > 0.08 * height)
                continue;
            var columns = new[] { start, 0, 0, 0, 0, end };
            var score = counts[start] + counts[end];
            for (var i = 1; i < 5; i++)
            {
                var target = start + (i / 2 * 210 + i % 2 * 164) * scale;
                var column = peaks.Where(x => Math.Abs(x - target) <= 9 * scale)
                    .OrderByDescending(x => counts[x]).FirstOrDefault();
                if (column == 0)
                {
                    score = 0;
                    break;
                }
                columns[i] = column;
                score += counts[column];
            }
            if (score <= bestScore)
                continue;
            best = columns;
            bestScore = score;
        }
        return best;
    }

    /// <summary>把连续达到像素数门槛的一组行或列合并为一条边，取中线避免描边粗细影响坐标。</summary>
    private static List<int> Edges(Mat mask, ReduceDimension dimension, double threshold)
    {
        using var projection = mask.Reduce(dimension, ReduceTypes.Sum, MatType.CV_32S);
        projection.GetArray(out int[] sums);
        var edges = new List<int>();
        for (var i = 0; i < sums.Length; i++)
        {
            if (sums[i] < threshold * 255)
                continue;
            var start = i;
            while (i + 1 < sums.Length && sums[i + 1] >= threshold * 255)
                i++;
            edges.Add((start + i) / 2);
        }
        return edges;
    }

    /// <summary>仅当另外两张齐平且同一张卡上下边都上移了原版约 41 像素时确认出战。</summary>
    private static int ActiveIndex(List<Rect> boxes, double scale)
    {
        var order = Enumerable.Range(0, 3).OrderBy(i => boxes[i].Y).ToArray();
        var raised = boxes[order[0]];
        var middle = boxes[order[1]];
        var last = boxes[order[2]];
        if (last.Y - middle.Y > 8 * scale || Math.Abs(last.Bottom - middle.Bottom) > 8 * scale)
            return -1;
        return Math.Abs(middle.Y - raised.Y - 41 * scale) <= 10 * scale &&
               Math.Abs(middle.Bottom - raised.Bottom - 41 * scale) <= 10 * scale ? order[0] : -1;
    }

    /// <summary>按名称复用原版彩色模板，统一由当前识别器释放。</summary>
    private Mat Template(string name)
    {
        if (!_templates.TryGetValue(name, out var original))
        {
            var path = Path.Combine(directory, "other", name + ".png");
            original = Cv2.ImRead(path, ImreadModes.Color);
            if (original.Empty())
            {
                original.Dispose();
                throw new FileNotFoundException("找不到七圣角色状态模板", path);
            }
            _templates.Add(name, original);
        }
        return original;
    }

    /// <summary>按卡框右边的固定间距逐格核对满能量图标。只接受连续且能确认末端的两格或三格。</summary>
    private int? ReadFullEnergy(Mat status, double scale)
    {
        var icon = Template("满能量");
        if (icon.Height * scale < 8)
            return null;

        // 沿用原版的灰度匹配，避免小图标在 JPEG 色度压缩后漏检。
        using var pattern = icon.CvtColor(ColorConversionCodes.BGR2GRAY);
        // 归一化后的中心约为 (163, 37)，每格相隔约 32 像素。第一格定位后缩小后续搜索范围。
        var last = default(Point);
        for (var slot = 1; slot <= 3; slot++)
        {
            var target = slot == 1 ? new Point(163, 37) : new Point(last.X, last.Y + 32);
            var radius = slot == 1 ? 8 : 3;
            var window = new Rect(target.X - icon.Width / 2 - radius, target.Y - icon.Height / 2 - radius,
                icon.Width + radius * 2, icon.Height + radius * 2);
            if (window.X < 0 || window.Y < 0 || window.Right > status.Width || window.Bottom > status.Height)
                return null;
            using var area = new Mat(status, window);
            using var gray = area.CvtColor(ColorConversionCodes.BGR2GRAY);
            using var scores = gray.MatchTemplate(pattern, TemplateMatchModes.CCoeffNormed);
            scores.MinMaxLoc(out _, out var score, out _, out var point);
            if (score < 0.82)
                return slot == 3 && HasEnergyEnd(status, last) ? 2 : null;

            // 相关性不反映亮度。要求亮白的菱形中心，排除灰暗图标及动画残影。
            last = new Point(window.X + point.X + icon.Width / 2, window.Y + point.Y + icon.Height / 2);
            using var center = new Mat(status, new Rect(last.X - 2, last.Y - 2, 5, 5));
            var color = Cv2.Mean(center);
            if (color.Val2 < 210 || color.Val1 < 210 || color.Val0 < 175)
                return null;
        }
        return HasEnergyEnd(status, last) ? 3 : null;
    }

    /// <summary>末格下方必须已恢复为连续的卡片竖边。第三格为空或被遮挡时，不能仅凭前两格亮起推断满充能。</summary>
    private static bool HasEnergyEnd(Mat status, Point last)
    {
        // 在下一格本应出现的高度核对米色或金色细边，亮度应沿竖向稳定且比外侧背景高。
        const int rows = 18;
        var top = last.Y + 32 - rows / 2;
        if (top + rows > status.Height || last.X + 6 >= status.Width)
            return false;
        for (var x = last.X - 3; x <= last.X + 3; x++)
        {
            var min = 255;
            var max = 0;
            var contrast = 0;
            for (var y = top; y < top + rows; y++)
            {
                int green = status.At<Vec3b>(y, x).Item1;
                min = Math.Min(min, green);
                max = Math.Max(max, green);
                contrast += green - status.At<Vec3b>(y, x + 3).Item1;
            }
            if (min >= 165 && max - min <= 25 && contrast >= rows * 15)
                return true;
        }
        return false;
    }

    /// <summary>复核原版图标的形状与红色底纹，过小的图标不据此判断状态。</summary>
    private bool HasMarker(Mat area, string name, double scale, double threshold)
    {
        var original = Template(name);
        if (original.Height * scale < 5.5 || original.Width > area.Width || original.Height > area.Height)
            return false;

        // 缩放和 JPEG 均可能使图标边缘混入背景。比对内部灰度笔画，避免色度压缩造成漏检。
        const int margin = 2;
        using var center = new Mat(original, new Rect(margin, margin,
            original.Width - margin * 2, original.Height - margin * 2));
        using var icon = center.GaussianBlur(new Size(3, 3), 0.8);
        using var gray = area.CvtColor(ColorConversionCodes.BGR2GRAY);
        using var pattern = icon.CvtColor(ColorConversionCodes.BGR2GRAY);
        using var scores = gray.MatchTemplate(pattern, TemplateMatchModes.CCoeffNormed);
        scores.MinMaxLoc(out _, out var confidence, out _, out var point);
        if (confidence < threshold)
            return false;
        // 小块渐变背景也可能得到高相关系数，要求实际色调与笔画对比度同时接近原图。
        var match = new Rect(point, icon.Size());
        using var candidate = new Mat(area, match);
        var color = Cv2.Mean(candidate);
        var expected = Cv2.Mean(icon);
        if (Math.Abs(color.Val2 - expected.Val2) > 24 || Math.Abs(color.Val1 - expected.Val1) > 24 ||
            Math.Abs(color.Val0 - expected.Val0) > 24)
            return false;
        using var patch = new Mat(gray, match);
        Cv2.MeanStdDev(patch, out _, out var deviation);
        Cv2.MeanStdDev(pattern, out _, out var reference);
        return deviation.Val0 >= reference.Val0 * 0.55 && deviation.Val0 <= reference.Val0 * 1.8;
    }

    /// <summary>离线检查缺少卡框、出战位移、状态归属和窗口缩放，无需游戏或屏幕权限。</summary>
    public static void SelfTest(string directory)
    {
        using var vision = new TcgCardVision(directory);
        using var frame = new Mat(1080, 1728, MatType.CV_8UC3, Scalar.All(40));
        var border = new Scalar(218, 250, 248);
        Cv2.Rectangle(frame, new Rect(571, 632, 165, 282), border, 3);
        Cv2.Rectangle(frame, new Rect(781, 632, 165, 282), border, 3);
        if (vision.Recognize(frame).Count != 0)
            throw new InvalidOperationException("七圣缺少一张角色卡时不应补齐默认位置。");
        Cv2.Rectangle(frame, new Rect(992, 632, 165, 282), border, 3);
        var initial = vision.Recognize(frame);
        if (initial.Count != 3 || initial.Any(card => card.Active || card.Defeated || card.Frozen || card.Bubbled))
            throw new InvalidOperationException("七圣初始三张角色卡判定失败。");

        // 替换中间一张卡，使其上移，并为三张卡分别添加不同的状态。
        Cv2.Rectangle(frame, new Rect(770, 580, 190, 350), Scalar.All(40), -1);
        Cv2.Rectangle(frame, new Rect(781, 591, 165, 282), border, 3);
        Place("角色被打败", 631, 710);
        Place("角色状态_冻结", 832, 820);
        Place("角色状态_水泡", 1050, 860);
        var cards = vision.Recognize(frame);
        if (cards.Count != 3 || !cards[0].Defeated || !cards[1].Active || !cards[1].Frozen || !cards[2].Bubbled ||
            cards.Count(card => card.Active) != 1 || cards.Count(card => card.Defeated) != 1)
            throw new InvalidOperationException("七圣出战、阵亡或异常标记归属错误。");
        using var scaled = frame.Resize(new Size(1152, 720), interpolation: InterpolationFlags.Area);
        if (vision.Recognize(scaled) is not [{ Defeated: true }, { Index: 2, Active: true, Frozen: true }, { Bubbled: true }])
            throw new InvalidOperationException("七圣缩放后出战角色或状态判定错误。");

        // 同样的画面经有损压缩后仍须正确归属状态；只保留明暗笔画则不能判为红色状态图标。
        Cv2.ImEncode(".jpg", frame, out var bytes, new ImageEncodingParam(ImwriteFlags.JpegQuality, 85));
        using var jpeg = Cv2.ImDecode(bytes, ImreadModes.Color);
        if (vision.Recognize(jpeg) is not [{ Defeated: true }, { Active: true, Frozen: true }, { Bubbled: true }])
            throw new InvalidOperationException("七圣压缩画面的状态图标识别失败。");
        using var patch = new Mat(frame, new Rect(1030, 850, 60, 30));
        using var gray = patch.CvtColor(ColorConversionCodes.BGR2GRAY);
        Cv2.CvtColor(gray, patch, ColorConversionCodes.GRAY2BGR);
        if (vision.Recognize(frame) is not [{ Defeated: true }, { Frozen: true }, { Bubbled: false }])
            throw new InvalidOperationException("七圣将缺少红色底纹的图案识别为状态图标。");

        // 手柄布局下的边框偏暗且靠近中心。验证只靠亮色阈值无法定位的出战帧。
        frame.SetTo(new Scalar(124, 142, 112));
        var gold = new Scalar(142, 189, 227);
        for (var i = 0; i < 3; i++)
        {
            var rect = new Rect(601 + i * 189, i == 2 ? 587 : 624, 148, 255);
            Cv2.Rectangle(frame, rect, Scalar.All(54), -1);
            Cv2.Rectangle(frame, rect, gold, 3);
        }
        if (vision.Recognize(frame) is not [{ Active: false }, { Active: false }, { Active: true }])
            throw new InvalidOperationException("七圣手柄布局应按实际边框间距识别右侧出战位。");
        using var muted = frame.CvtColor(ColorConversionCodes.BGR2GRAY);
        using var grayFrame = muted.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (vision.Recognize(grayFrame).Count != 0)
            throw new InvalidOperationException("七圣缺少金色描边时不能仅凭矩形推断角色。");

        // 双阵亡导致两侧卡框同时变灰。只检测到一枚阵亡图标时仍需拒绝。
        frame.SetTo(Scalar.All(35));
        for (var i = 0; i < 3; i++)
            Cv2.Rectangle(frame, new Rect(571 + i * 210, i == 1 ? 591 : 632, 165, 282),
                i == 1 ? gold : Scalar.All(125), 3);
        Place("角色被打败", 631, 710);
        if (vision.Recognize(frame).Count != 0)
            throw new InvalidOperationException("七圣单亮框缺少第二个阵亡图标时不能确认角色。");
        Place("角色被打败", 1050, 710);
        if (vision.Recognize(frame) is not [{ Defeated: true }, { Active: true }, { Defeated: true }])
            throw new InvalidOperationException("七圣双阵亡时应确认唯一出战位。");

        // 唯一幸存者尚未抬起时保留卡位，必须由选人提示和金勾决定能否操作。
        Cv2.Rectangle(frame, new Rect(770, 580, 190, 350), Scalar.All(35), -1);
        Cv2.Rectangle(frame, new Rect(781, 632, 165, 282), gold, 3);
        if (vision.Recognize(frame) is not [{ Defeated: true }, { Active: false, Defeated: false }, { Defeated: true }])
            throw new InvalidOperationException("七圣双阵亡选人时应保留尚未出战的唯一幸存角色。");

        // 直接使用仓库内的原版状态素材。
        void Place(string name, int x, int y)
        {
            using var icon = Cv2.ImRead(Path.Combine(directory, "other", name + ".png"), ImreadModes.Color);
            using var region = new Mat(frame, new Rect(x, y, icon.Width, icon.Height));
            icon.CopyTo(region);
        }
    }

    /// <summary>释放本次识别使用的原版模板。</summary>
    public void Dispose()
    {
        foreach (var icon in _templates.Values)
            icon.Dispose();
        _templates.Clear();
    }
}
