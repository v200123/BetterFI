using System.Globalization;
using System.Text.RegularExpressions;
using BetterGenshinImpact.Core.Recognition.OpenCv.TemplateMatch;
using BetterGenshinImpact.GameTask.AutoFight.Model;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>用原版队伍编号、出战标识、头像模型和战技冷却区域识别可操控队伍。</summary>
internal sealed class SkillCooldownVision(string assets, string recognition) : IDisposable
{
    /// <summary>槽位编号从零开始，偏移与实测槽位间距以 1920 宽画面中的像素表示。</summary>
    public sealed record Hud(bool CoOp, int? ActiveSlot = null, double OffsetY = 0, string?[]? Team = null,
        int SlotCount = 0, double SlotGap = 96, NameRegion[]? NameRegions = null);

    /// <summary>角色名的原版文字区域，使用从左上角起算的归一化画面坐标。</summary>
    public sealed record NameRegion(double X, double Y, double Width, double Height);

    /// <summary>1920 像素宽时第一个序号模板的参考纵坐标。</summary>
    private const int ReferenceIndexY = 259;
    /// <summary>同一会话中仅从资源包载入一次各识别模板。</summary>
    private readonly Dictionary<string, Mat> _templates = [];
    /// <summary>同一画面尺寸复用缩放后的模板。</summary>
    private readonly Dictionary<string, Mat> _scaledTemplates = [];
    /// <summary>缩放模板当前使用的宽度比例。</summary>
    private double _templateScale = 1d;
    /// <summary>只有读取冷却数字的进程才加载 Paddle 模型。</summary>
    private PickItemOcr? _ocr;
    /// <summary>首次同步队伍时才载入头像模型。</summary>
    private CombatIconClassifier? _classifier;

    /// <summary>先确认战斗 HUD 和联机状态，再从连续的队伍编号定位出战角色。</summary>
    public Hud? Inspect(Mat frame, bool identifyTeam, bool allowPartialParty = false)
    {
        using var gray = frame.CvtColor(ColorConversionCodes.BGR2GRAY);
        var s = Math.Min(frame.Width / 1920d, 1d);
        var leftTop = Region(0, 0, frame.Width / 4d, frame.Height / 4d);
        if (Find(gray, "paimon_menu", leftTop, s) is null && Find(gray, "in_domain", leftTop, s) is null)
            return null;

        var host = Find(gray, "1p", Region(0, 0, frame.Width / 4d, frame.Height / 7d), s) is not null;
        var peerArea = Region(frame.Width * 0.92, frame.Height / 5d, frame.Width * 0.08,
            frame.Height / 2d - frame.Width / 7d);
        if (!allowPartialParty && (host || Find(gray, "p", peerArea, s, 0.785) is not null))
            return new Hud(true);

        var peers = allowPartialParty ? CountPeerMarkers(gray, peerArea, s) : 0;
        var multiplayer = new MultiGameStatus { IsInMultiGame = host || peers > 0, IsHost = host, PlayerCount = peers + 1 };
        if (peers > 3)
            return null;
        // 单人四人队至少有三个编号。活动角色的编号可能因高亮而匹配不到。
        var party = Region(frame.Width - 65 * s, 155 * s, 35 * s, 600 * s);
        var indexThreshold = s < 1 ? 0.75 : 0.8;
        var matches = Enumerable.Range(1, multiplayer.MaxControlAvatarCount)
            .Select(i => Find(gray, $"index_{i}", party, s, indexThreshold)).ToArray();
        if (matches.Length < 4)
            return InspectPartialParty(frame, gray, matches, s, identifyTeam, coOp: true);
        if (FitPartySlots(matches, s) is not { } layout)
            return allowPartialParty ? InspectPartialParty(frame, gray, matches, s, identifyTeam, multiplayer.IsInMultiGame) : null;
        var (slots, matched) = layout;

        // 出战箭头在队伍编号左侧约 126 像素。用灰度模板保留缩小后变软的边缘。
        var arrowRegion = Region(slots[0].X - 136 * s, slots[0].Y - 8 * s,
            36 * s, slots[^1].Bottom - slots[0].Y + 16 * s);
        var arrow = Find(gray, "current_avatar_threshold", arrowRegion, s);
        var active = Array.FindIndex(slots, slot => arrow is { } marker && marker.Bottom > slot.Y && marker.Y < slot.Bottom);
        // 非满队也可能有三个编号，只在出战标识确实对应缺失编号时补齐第四位。
        if (matched.Count(found => found) == 3 && (active < 0 || matched[active]))
            return allowPartialParty ? InspectPartialParty(frame, gray, matches, s, identifyTeam, multiplayer.IsInMultiGame) : null;
        if (active < 0)
            active = FindActiveByColor(gray, slots);

        var names = identifyTeam ? slots.Select(slot => Identify(frame, slot, s)).ToArray() : null;
        var slotGap = (slots[^1].Y - slots[0].Y) / ((slots.Length - 1) * s);
        return new Hud(multiplayer.IsInMultiGame, active >= 0 ? active : null,
            slots[0].Y / s - ReferenceIndexY, names, slots.Length, slotGap,
            allowPartialParty && identifyTeam ? GetNameRegions(frame, slots, s) : null);
    }

    /// <summary>从连续编号和出战箭头定位未满的队伍，兼容联机时的可操控槽位。</summary>
    private Hud? InspectPartialParty(Mat frame, Mat gray, Rect?[] matches, double scale, bool identifyTeam, bool coOp)
    {
        var arrowArea = Region(frame.Width - 210 * scale, 155 * scale, 76 * scale, 600 * scale);
        var arrow = Find(gray, "current_avatar_threshold", arrowArea, scale);
        var first = Array.FindIndex(matches, rect => rect.HasValue);
        if (first < 0)
        {
            if (arrow is not { } marker)
                return null;
            // 原版单角色布局：无编号时从箭头偏移反推出头像位置。
            var single = Region(marker.X + 126 * scale, marker.Y - 194 * scale, 16 * scale, 17 * scale);
            if (single.X < frame.Width - 65 * scale || single.X > frame.Width - 30 * scale || single.Y < 155 * scale)
                return null;
            var name = identifyTeam ? Identify(frame, single, scale) : null;
            return new Hud(coOp, 0, single.Y / scale - ReferenceIndexY, identifyTeam ? [name] : null, 1,
                NameRegions: identifyTeam ? GetNameRegions(frame, [single], scale) : null);
        }

        var firstRect = matches[first]!.Value;
        var last = Array.FindLastIndex(matches, rect => rect.HasValue);
        var gap = last == first ? 96 * scale : (matches[last]!.Value.Y - firstRect.Y) / (double)(last - first);
        if (gap < 88 * scale || gap > 104 * scale)
            return null;
        var top = firstRect.Y - first * gap;
        var slots = Enumerable.Range(0, matches.Length)
            .Select(i => Region(firstRect.X, top + i * gap, 16 * scale, 17 * scale)).ToArray();
        var active = Array.FindIndex(slots, slot => arrow is { } marker &&
            Math.Abs(marker.X - slot.X + 126 * scale) <= 18 * scale &&
            marker.Bottom > slot.Y - 5 * scale && marker.Y < slot.Bottom + 5 * scale);
        var count = Math.Max(last, active) + 1;
        for (var i = 0; i < count; i++)
        {
            if (matches[i] is { } hit)
            {
                if (Math.Abs(hit.Y - slots[i].Y) <= 6 * scale && Math.Abs(hit.X - slots[i].X) <= 6 * scale)
                    continue;
                return null;
            }
            if (i != active)
                return null;
        }
        slots = slots[..count];
        if (count == 1)
            active = 0;
        else if (active < 0)
            active = FindActiveByColor(gray, slots);
        var names = identifyTeam ? slots.Select(slot => Identify(frame, slot, scale)).ToArray() : null;
        return new Hud(coOp, active >= 0 ? active : null, top / scale - ReferenceIndexY, names, count, gap / scale,
            identifyTeam ? GetNameRegions(frame, slots, scale) : null);
    }

    /// <summary>从序号框向左取原版的名称区域，按具体槽位位置跟随画面缩放。</summary>
    private static NameRegion[] GetNameRegions(Mat frame, Rect[] slots, double scale) => slots.Select(slot =>
        new NameRegion((slot.X - 240 * scale) / frame.Width, (slot.Y - slot.Height) / (double)frame.Height,
            240 * scale / frame.Width, 3d * slot.Height / frame.Height)).ToArray();

    /// <summary>从实测编号拟合共线的队伍槽位，兼容不同界面间距并容忍一个编号未匹配。</summary>
    private static (Rect[] Slots, bool[] Matched)? FitPartySlots(Rect?[] matches, double scale)
    {
        (Rect[] Slots, bool[] Matched)? best = null;
        var bestCount = 2;
        // 优先使用跨越更多槽位的编号，减少单个像素取整对间距的影响。
        for (var distance = matches.Length - 1; distance > 0; distance--)
        {
            for (var first = 0; first + distance < matches.Length; first++)
            {
                if (matches[first] is not { } upper || matches[first + distance] is not { } lower)
                    continue;
                var gap = (lower.Y - upper.Y) / (double)distance;
                if (gap < 88 * scale || gap > 100 * scale || Math.Abs(lower.X - upper.X) > 6 * scale)
                    continue;

                var left = (upper.X + lower.X) / 2d;
                var top = upper.Y - first * gap;
                var slots = Enumerable.Range(0, matches.Length)
                    .Select(i => Region(left, top + i * gap, 16 * scale, 17 * scale)).ToArray();
                var matched = slots.Select((slot, i) => matches[i] is { } hit &&
                    Math.Abs(hit.Y - slot.Y) <= 5 * scale && Math.Abs(hit.X - slot.X) <= 6 * scale).ToArray();
                var count = matched.Count(found => found);
                if (count > bestCount)
                {
                    best = (slots, matched);
                    bestCount = count;
                }
                if (count == matches.Length)
                    return best;
            }
        }
        return best;
    }

    /// <summary>仅识别客户端按原版位置截取的战技冷却文字区域。</summary>
    public double? ReadNumber(Mat image)
    {
        _ocr ??= new PickItemOcr(Path.Combine(recognition, "PickOcr"));
        // 小窗口中的数字边缘经过缩放后不再是纯白，先恢复字形轮廓再取亮像素。
        using var enlarged = new Mat();
        var small = image.Width < 32;
        if (small)
            Cv2.Resize(image, enlarged, default, 2, 2, InterpolationFlags.Cubic);
        using var mask = new Mat();
        Cv2.InRange(small ? enlarged : image, Scalar.All(small ? 185 : 230), Scalar.All(255), mask);
        var ink = Cv2.CountNonZero(mask) / (double)(mask.Width * mask.Height);
        if (ink is < 0.025 or > 0.65)
            return null;

        // 切人前的画面无法重取，给首次识别留出有限的模型预热时间。
        var result = _ocr.RecognizeLine(mask, TimeSpan.FromMilliseconds(200));
        if (result is not { Score: >= 0.80f } recognized)
            return null;

        var text = recognized.Text.Trim().Replace('．', '.');
        return Regex.IsMatch(text, @"^[0-9]{1,2}(\.[0-9])?$") &&
            double.TryParse(text, NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out var value) &&
            value is > 0 and < 60 ? value : null;
    }

    /// <summary>按画面缩放模板，在限定区域内匹配 HUD 图标。</summary>
    private Rect? Find(Mat gray, string name, Rect region, double scale, double threshold = 0.8)
    {
        region &= new Rect(0, 0, gray.Width, gray.Height);
        if (region.Width <= 0 || region.Height <= 0)
            return null;
        var resized = GetTemplate(name, scale);
        if (region.Width < resized.Width || region.Height < resized.Height)
            return null;

        using var search = new Mat(gray, region);
        var (point, score) = TemplateMatchHelper.MatchTemplate(search, resized, TemplateMatchModes.CCoeffNormed);
        return double.IsFinite(score) && score >= threshold
            ? new Rect(region.X + point.X, region.Y + point.Y, resized.Width, resized.Height) : null;
    }

    /// <summary>联机玩家标签位于不同的队伍行，同一行上的模板峰值只计一次。</summary>
    private int CountPeerMarkers(Mat gray, Rect region, double scale)
    {
        region &= new Rect(0, 0, gray.Width, gray.Height);
        var template = GetTemplate("p", scale);
        if (region.Width < template.Width || region.Height < template.Height)
            return 0;
        using var search = new Mat(gray, region);
        using var scores = new Mat();
        Cv2.MatchTemplate(search, template, scores, TemplateMatchModes.CCoeffNormed);
        var count = 0;
        while (count < 4)
        {
            Cv2.MinMaxLoc(scores, out _, out var score, out _, out var point);
            if (!double.IsFinite(score) || score < 0.785)
                break;
            count++;
            using var row = scores.RowRange(Math.Max(0, point.Y - template.Height),
                Math.Min(scores.Height, point.Y + template.Height + 1));
            row.SetTo(Scalar.All(-1));
        }
        return count;
    }

    /// <summary>首次需要某个图标时读取素材，后续共享当前尺寸的缓存。</summary>
    private Mat GetTemplate(string name, double scale)
    {
        if (!_templates.TryGetValue(name, out var template))
        {
            template = Cv2.ImRead(Path.Combine(assets, name + ".png"), ImreadModes.Grayscale);
            if (template.Empty())
            {
                template.Dispose();
                throw new FileNotFoundException($"缺少冷却提示模板：{name}");
            }
            _templates.Add(name, template);
        }

        return ScaledTemplate(name, template, scale);
    }

    /// <summary>保留当前尺度的模板，窗口缩放时释放旧尺寸。</summary>
    private Mat ScaledTemplate(string name, Mat template, double scale)
    {
        if (_templateScale != scale)
        {
            foreach (var cached in _scaledTemplates.Values)
                cached.Dispose();
            _scaledTemplates.Clear();
            _templateScale = scale;
        }
        if (scale == 1d)
            return template;
        if (!_scaledTemplates.TryGetValue(name, out var resized))
        {
            resized = new Mat();
            Cv2.Resize(template, resized, default, scale, scale, InterpolationFlags.Area);
            _scaledTemplates.Add(name, resized);
        }
        return resized;
    }

    /// <summary>复用原版对非出战编号白底黑字的检查。仅在有唯一候选时回退到颜色判断。</summary>
    private static int FindActiveByColor(Mat gray, Rect[] slots)
    {
        var candidate = -1;
        for (var i = 0; i < slots.Length; i++)
        {
            if ((slots[i] & new Rect(0, 0, gray.Width, gray.Height)) != slots[i])
                return -1;
            using var block = new Mat(gray, slots[i]);
            using var white = new Mat();
            using var darkText = new Mat();
            Cv2.InRange(block, Scalar.All(245), Scalar.All(255), white);
            Cv2.InRange(block, Scalar.All(45), Scalar.All(60), darkText);
            if ((Cv2.CountNonZero(white) + Cv2.CountNonZero(darkText)) / (double)(slots[i].Width * slots[i].Height) > 0.35)
                continue;
            if (candidate >= 0)
                return -1;
            candidate = i;
        }
        return candidate;
    }

    /// <summary>按原版的置信度门槛过滤并归并衣装类别。头像区域取原版编号左侧 91 像素、上方 47 像素的方形范围。</summary>
    private string? Identify(Mat frame, Rect slot, double scale)
    {
        var region = Region(slot.X - 91 * scale, slot.Y - 47 * scale, 82 * scale, 82 * scale);
        if ((region & new Rect(0, 0, frame.Width, frame.Height)) != region)
            return null;
        using var portrait = new Mat(frame, region);
        _classifier ??= new CombatIconClassifier(Path.Combine(recognition, "SkillCooldown", "avatar_side_classify_sim.onnx"));
        var (label, confidence) = _classifier.Classify(portrait);
        var costume = label.IndexOf("Costume", StringComparison.Ordinal);
        var threshold = costume >= 0 || label.StartsWith("Qin", StringComparison.Ordinal) ? 0.51f : 0.7f;
        return confidence >= threshold ? (costume < 0 ? label : label[..costume]) : null;
    }

    /// <summary>将随窗口缩放的识别坐标转换成像素。</summary>
    private static Rect Region(double x, double y, double width, double height) =>
        new((int)Math.Round(x), (int)Math.Round(y), (int)Math.Round(width), (int)Math.Round(height));

    /// <summary>以原版素材构造四人 HUD、队伍空白画面及联机标记，并实际载入头像和文字模型。</summary>
    public static void SelfTest(string assets, string recognition)
    {
        using var vision = new SkillCooldownVision(assets, recognition);
        using var frame = new Mat(1200, 1920, MatType.CV_8UC3, Scalar.All(20));
        if (vision.Inspect(frame, false) is not null)
            throw new InvalidOperationException("空白画面误识别为四人队伍。");
        Paste("paimon_menu", 18, 16);
        Paste("index_1", 1865, 259);
        Paste("index_3", 1865, 451);
        Paste("index_4", 1865, 547);
        Paste("current_avatar_threshold", 1739, 356);
        if (vision.Inspect(frame, true) is not { ActiveSlot: 1, CoOp: false, Team.Length: 4, SlotGap: 96 })
            throw new InvalidOperationException("未识别到四人队伍及第二位出战角色。");
        using var scaled = new Mat();
        Cv2.Resize(frame, scaled, new Size(1280, 800), interpolation: InterpolationFlags.Area);
        Cv2.ImEncode(".jpg", scaled, out var compressed, new ImageEncodingParam(ImwriteFlags.JpegQuality, 96));
        using var reduced = Cv2.ImDecode(compressed, ImreadModes.Color);
        if (vision.Inspect(reduced, false) is not { ActiveSlot: 1, CoOp: false })
            throw new InvalidOperationException("缩放后的战技冷却 HUD 识别失败。");
        Paste("1p", 120, 84);
        if (vision.Inspect(frame, false) is not { CoOp: true })
            throw new InvalidOperationException("未识别到联机标记。");

        // 四人联机时只有右侧的 P 可见，不能依赖左上角的 1P 标记。
        frame.SetTo(Scalar.All(20));
        Paste("paimon_menu", 18, 16);
        Paste("p", 1860, 420);
        if (vision.Inspect(frame, false) is not { CoOp: true })
            throw new InvalidOperationException("未识别到队伍右侧的联机标记。");

        // 16:10 实机画面中的编号间距约 92 像素。第四位出战时仍应正确拟合队伍。
        const int top = 386;
        const int gap = 92;
        frame.SetTo(Scalar.All(20));
        Paste("paimon_menu", 39, 35);
        Paste("index_1", 1865, top);
        Paste("index_2", 1865, top + gap);
        Paste("index_3", 1865, top + 2 * gap);
        Paste("current_avatar_threshold", 1739, top + 3 * gap + 2);
        Cv2.Resize(frame, scaled, new Size(1440, 900), interpolation: InterpolationFlags.Area);
        var switched = vision.Inspect(scaled, false);
        if (switched is not { ActiveSlot: 3, CoOp: false, OffsetY: > 124 and < 130, SlotGap: > 91 and < 93 })
            throw new InvalidOperationException($"缩小后的 16:10 队伍槽位或第四位出战标识识别错误：{switched}。");
        using var lastSlot = new Mat(frame, new Rect(1720, top + 3 * gap, 165, 24));
        lastSlot.SetTo(Scalar.All(20));
        Paste("current_avatar_threshold", 1739, top + 2 * gap + 2);
        if (vision.Inspect(frame, false) is not null)
            throw new InvalidOperationException("三人队伍误识别为四人队伍。");

        if (vision.Inspect(frame, true, allowPartialParty: true)
            is not { ActiveSlot: 2, CoOp: false, Team.Length: 3, NameRegions.Length: 3 } partial ||
            Math.Abs(partial.NameRegions[2].Y * frame.Height - (top + 2 * gap - 17)) > 1 ||
            Math.Abs(partial.NameRegions[0].X * frame.Width - (1865 - 240)) > 1)
            throw new InvalidOperationException("战斗队伍识别未保留三人队的出战槽位。");

        // 三人联机房主可切两位角色。第二位出战序号省略，右侧较高的编号属于其他画面元素。
        frame.SetTo(Scalar.All(20));
        Paste("paimon_menu", 18, 16);
        Paste("1p", 120, 84);
        Paste("p", 1893, 290);
        Paste("p", 1893, 389);
        Paste("index_1", 1865, 459);
        Paste("index_3", 1865, 651);
        Paste("current_avatar_threshold", 1739, 557);
        if (vision.Inspect(frame, true, allowPartialParty: true) is not { CoOp: true, ActiveSlot: 1, SlotCount: 2, Team.Length: 2 })
            throw new InvalidOperationException("三人联机房主的两个可操控角色槽位识别失败。");

        // 同样两枚其他玩家标签，访客只能操控一个角色。无编号时按原版箭头偏移定位。
        using (var host = new Mat(frame, new Rect(120, 84, 32, 31)))
            host.SetTo(Scalar.All(20));
        using (var slots = new Mat(frame, new Rect(1720, 450, 167, 220)))
            slots.SetTo(Scalar.All(20));
        Paste("current_avatar_threshold", 1739, 606);
        Cv2.Resize(frame, scaled, new Size(1440, 900), interpolation: InterpolationFlags.Area);
        if (vision.Inspect(scaled, true, allowPartialParty: true)
            is not { CoOp: true, ActiveSlot: 0, SlotCount: 1, Team.Length: 1, OffsetY: > 150 and < 156 })
            throw new InvalidOperationException("三人联机访客的单角色箭头或缩放坐标识别失败。");

        using var digits = new Mat(28, 64, MatType.CV_8UC3, Scalar.Black);
        Cv2.PutText(digits, "9.6", new Point(9, 22), HersheyFonts.HersheySimplex, 0.75, Scalar.White, 2);
        if (!SpinWait.SpinUntil(() => vision.ReadNumber(digits) is 9.6, TimeSpan.FromSeconds(5)))
            throw new InvalidOperationException($"战技冷却数字识别错误：{vision.ReadNumber(digits)}。");
        using var smallDigits = new Mat();
        Cv2.Resize(digits, smallDigits, new Size(29, 13), interpolation: InterpolationFlags.Area);
        if (vision.ReadNumber(smallDigits) is not 9.6)
            throw new InvalidOperationException($"小窗口战技冷却数字识别错误：{vision.ReadNumber(smallDigits)}。");
        Console.WriteLine("战技冷却 HUD、联机判断、头像模型、数字 OCR 检查通过。");

        void Paste(string name, int x, int y)
        {
            using var png = Cv2.ImRead(Path.Combine(assets, name + ".png"), ImreadModes.Color);
            using var crop = new Mat(frame, new Rect(x, y, png.Width, png.Height));
            png.CopyTo(crop);
        }
    }

    /// <summary>释放模板和推理会话。</summary>
    public void Dispose()
    {
        foreach (var template in _templates.Values)
            template.Dispose();
        foreach (var template in _scaledTemplates.Values)
            template.Dispose();
        _classifier?.Dispose();
        _ocr?.Dispose();
    }
}
