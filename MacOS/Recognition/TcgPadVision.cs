using System.Runtime.InteropServices;
using System.Text.Json.Serialization;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>核对手柄操作条、选人勾和技能焦点。仅返回当前帧能证明的控件，不推断回合。</summary>
internal static class TcgPadVision
{
    /// <summary>没有选骰入口的技能详情，记录选中的技能和画面上的实际取消键。</summary>
    internal sealed record SkillPreview(int Skill, string CancelButton);

    /// <summary>角色从左到右、技能从右到左编号。未找到唯一焦点时返回空。</summary>
    internal sealed record State(int? CharacterFocus, int? SkillFocus, bool ActionReady, bool CanPick,
        bool CanConfirmHand, bool CanConfirmRoll, bool CanEndRound = false, int? PaymentSkill = null,
        bool CanConfirmEnd = false, bool HasTurnButton = false, bool DiscountedNormal = false,
        SkillPreview? Preview = null, bool HasPickPrompt = false)
    {
        /// <summary>每个存活卡位中央的分区均色，仅在本局内复核金勾移动，不写入日志或协议。</summary>
        [JsonIgnore]
        internal byte[]? PickSamples { get; init; }
        /// <summary>观察阶段在沙漏旁读出的实际面键，供主应用核对确认习惯。</summary>
        [JsonIgnore]
        internal string? EndButton { get; init; }
    }

    /// <summary>按区域平均颜色而非单点采样，可容忍边缘抗锯齿与微小亮度波动。</summary>
    private const int SampleSide = 6;
    /// <summary>单个卡位的 BGR 特征长度。</summary>
    internal const int SampleLength = SampleSide * SampleSide * 3;

    /// <summary>配合阶段判定使用。换牌、掷骰和选人的 Y 键相同，需核对同排其余面键。</summary>
    public static State Read(Mat frame, List<TcgCardVision.Card> cards, TcgPhaseText? previewText = null, bool observe = false)
    {
        if (frame.Empty() || frame.Type() != MatType.CV_8UC3 || frame.Height < 450 || frame.Width < frame.Height)
            return new State(null, null, false, false, false, false);

        // 输入可以包含窗口标题栏，按画面高度取右下方操作栏并归一化到 1080p。
        var scale = frame.Height / 1080d;
        var width = (int)Math.Round(880 * scale);
        var height = (int)Math.Round(125 * scale);
        using var strip = new Mat(frame, new Rect(frame.Width - width, frame.Height - height, width, height));
        using var normalized = strip.Resize(new Size(880, 125), interpolation: InterpolationFlags.Linear);
        using var hsv = normalized.CvtColor(ColorConversionCodes.BGR2HSV);
        var y = Button(hsv, 15, 32, 185);
        var x = Button(hsv, 92, 125, 145);
        var a = Button(hsv, 35, 80, 155);
        var b = Button(hsv, 0, 14, 155);
        var select = a ?? b;
        var hasView = x.HasValue && y.HasValue && Adjacent(x.Value, y.Value);
        var hasSelect = y.HasValue && a.HasValue != b.HasValue && select.HasValue && Adjacent(y.Value, select.Value);

        // 付费面板有四枚面键，Y 为使用技能，A/B 为选择和取消；不能套用换牌或重投的确认逻辑。
        if (hasView && y is { } use && a is { } south && b is { } east)
        {
            var first = south.X < east.X ? south : east;
            var last = south.X < east.X ? east : south;
            var payment = Adjacent(use, first) && Adjacent(first, last) ? ReadSkillIndicator(frame, scale) : null;
            return new State(null, null, false, false, false, false, PaymentSkill: payment);
        }

        // 骰子不足时，红色警告会消失，X 查看与取消之间仍有 Y，缺少支付页的选骰键。
        // 三键预览只用于逐步观察。两种预览都要核对肩键、唯一菱形、查看和取消文字。
        if (previewText != null && x is { } view && a.HasValue != b.HasValue &&
            select is { } cancel && (y == null ? Adjacent(view, cancel) : observe && hasView && hasSelect) &&
            ReadSkillIndicator(frame, scale, preview: true) is int index &&
            previewText.IsSkillPreview(normalized, view, cancel))
        {
            return new State(null, null, false, false, false, false,
                Preview: new SkillPreview(index, a.HasValue ? "A" : "B"));
        }

        // 选人还要确认角色上有金色对勾，不因出现查看提示而自动出战。
        // 选人操作栏和金勾分开判断。金勾不完整时只保留位置变化的证据，不能据此直接按键。
        var samples = hasView && !select.HasValue && cards.Count == 3 ? new byte[3 * SampleLength] : null;
        var marked = cards.Where(card => hasView && !card.Defeated && HasCheck(frame, card, samples)).ToList();
        int? character = marked.Count == 1 ? marked[0].Index : null;
        var canPick = character.HasValue && hasView && !select.HasValue;
        var (skill, ready) = ReadSkillBar(frame, scale);
        // 伤害结算动画仍会残留技能白圈或 RB，此时左侧 B 已消失。选择技能时 B 不能直接当作结束键。
        var endButton = skill.HasValue || ready ? ReadEndButton(frame, scale, observe) : null;
        var turn = endButton != null;
        return new State(character, skill, ready, canPick, hasView && hasSelect, !x.HasValue && hasSelect,
            CanEndRound: ready && turn, HasTurnButton: turn, DiscountedNormal: turn && HasReducedNormal(frame, scale),
            HasPickPrompt: samples != null && marked.Count <= 1) { PickSamples = samples, EndButton = endButton };
    }

    /// <summary>新手阵容的三技能栏里，普攻可能降为零火加两枚任意骰。只接受亮起的普攻和一对明确的费用数字。</summary>
    private static bool HasReducedNormal(Mat frame, double scale)
    {
        var width = (int)Math.Round(451 * scale);
        var height = (int)Math.Round(195 * scale);
        using var area = new Mat(frame, new Rect(frame.Width - width, frame.Height - height, width, height));
        using var bar = area.Resize(new Size(451, 195), interpolation: InterpolationFlags.Linear);

        // 被禁止时图标整体变暗，即使费用仍显示绿色也不得尝试。
        using var sword = new Mat(bar, new Rect(46, 22, 50, 52));
        using var bright = sword.InRange(new Scalar(186, 207, 225), Scalar.All(255));
        if (Cv2.CountNonZero(bright) < 520)
            return false;
        using var hsv = bar.CvtColor(ColorConversionCodes.BGR2HSV);
        using var hex = new Mat(hsv, new Rect(27, 120, 10, 25));
        using var fire = hex.InRange(new Scalar(0, 105, 164), new Scalar(15, 255, 255));
        if (Cv2.CountNonZero(fire) < 135)
            return false;

        // 绿色 0 两侧连续、中心留空，白色 2 右上和左下有笔画，底部横线贯通。
        using var elemental = new Mat(hsv, new Rect(31, 113, 32, 35));
        using var zero = elemental.InRange(new Scalar(39, 50, 170), new Scalar(83, 255, 255));
        using var any = new Mat(bar, new Rect(84, 113, 32, 35));
        using var two = any.InRange(Scalar.All(170), Scalar.All(255));
        return MatchDigit(zero, true) && MatchDigit(two, false);
    }

    /// <summary>小字按实际包围框压成三列四行，以各格的笔画占比确认费用，尺寸异常直接放弃。</summary>
    private static bool MatchDigit(Mat mask, bool zero)
    {
        var box = Cv2.BoundingRect(mask);
        if (box.Width is < 12 or > 22 || box.Height is < 18 or > 27)
            return false;
        using var digit = new Mat(mask, box);
        using var grid = digit.Resize(new Size(3, 4), interpolation: InterpolationFlags.Area);
        grid.GetArray(out byte[] pixels);
        return zero
            ? pixels[1] > 65 && pixels[10] > 65 && pixels[3] > 120 && pixels[5] > 120 &&
              pixels[6] > 120 && pixels[8] > 120 && pixels[4] < 45 && pixels[7] < 45
            : pixels[1] > 55 && pixels[5] > 130 && pixels[4] < 85 && pixels[7] > 100 &&
              pixels[8] < 105 && pixels[9] > 130 && pixels[10] > 90 && pixels[11] > 85;
    }

    /// <summary>LB 与 RB 之间的实心菱形代表当前技能。按肩键间距和亮点位置核对序号。</summary>
    private static int? ReadSkillIndicator(Mat frame, double scale, bool preview = false)
    {
        var height = (int)Math.Round(125 * scale);
        using var area = new Mat(frame, new Rect(0, frame.Height - height, (int)Math.Round(395 * scale), height));
        using var bar = area.Resize(new Size(395, 125), interpolation: InterpolationFlags.Linear);
        // 选在首尾时 LB 或 RB 会变灰，仍保留肩键轮廓；只有选中的菱形中心保持亮白。
        using var white = bar.InRange(new Scalar(112, 137, 158), Scalar.All(255));
        Cv2.FindContours(white, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        var badges = new List<Point>();
        var diamonds = new List<Point>();
        foreach (var contour in contours)
        {
            var box = Cv2.BoundingRect(contour);
            var center = new Point(box.X + box.Width / 2, box.Y + box.Height / 2);
            if (center.Y is < 40 or > 95)
                continue;
            var fill = Cv2.ContourArea(contour) / (box.Width * box.Height);
            if (box.Width is >= 34 and <= 53 && box.Height is >= 22 and <= 36 && fill > 0.70)
                badges.Add(center);
            else if (IsDiamond(box, center, fill))
                diamonds.Add(center);
        }
        if (badges.Count != 2)
            return null;
        var left = badges.MinBy(point => point.X);
        var right = badges.MaxBy(point => point.X);
        if (left.X is < 56 or > 106 || Math.Abs(left.Y - right.Y) > 5)
            return null;
        var selected = diamonds.Where(p => p.X > left.X && p.X < right.X && Math.Abs(p.Y - left.Y) <= 5).ToList();
        // 技能详情的菱形叠在玩家栏的金色文字上，低阈值会与背景连成一片。
        // 只在没有候选时复核亮白内芯，保留原肩键、同排和唯一性约束，支付页沿用原判定。
        if (preview && selected.Count == 0)
        {
            using var bright = bar.InRange(Scalar.All(230), Scalar.All(255));
            Cv2.FindContours(bright, out Point[][] cores, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
            foreach (var core in cores)
            {
                var box = Cv2.BoundingRect(core);
                var center = new Point(box.X + box.Width / 2, box.Y + box.Height / 2);
                if (center.X <= left.X || center.X >= right.X || Math.Abs(center.Y - left.Y) > 5)
                    continue;
                var fill = Cv2.ContourArea(core) / (box.Width * box.Height);
                if (IsDiamond(box, center, fill))
                    selected.Add(center);
            }
        }
        if (selected.Count != 1)
            return null;
        // 实测肩键至首尾菱形约 65 像素，其余各间隔约 43 像素。
        var fromLeft = (selected[0].X - left.X - 65) / 43d;
        var fromRight = (right.X - selected[0].X - 65) / 43d;
        if (Math.Abs(fromLeft - Math.Round(fromLeft)) > 0.18 || Math.Abs(fromRight - Math.Round(fromRight)) > 0.18 ||
            fromLeft < -0.18 || fromRight < -0.18 || fromLeft + fromRight is < 0.7 or > 3.3)
            return null;
        return 1 + (int)Math.Round(fromRight);

        // 两次候选提取只改变亮度阈值，菱形尺寸与实心约束一致。
        bool IsDiamond(Rect box, Point center, double fill) =>
            box.Width is >= 16 and <= 30 && Math.Abs(box.Width - box.Height) <= 3 &&
            fill is > 0.34 and < 0.64 && bar.At<Vec3b>(center.Y, center.X).Item0 > 212;
    }

    /// <summary>我方普通行动时，金色沙漏右侧有独立的红色 B；手牌、技能或动画遮挡时不按结束。</summary>
    internal static string? ReadEndButton(Mat frame, double scale, bool observe)
    {
        var box = new Rect((int)(141 * scale), (int)(472 * scale), (int)(199 * scale), (int)(137 * scale));
        using var region = new Mat(frame, box);
        using var strip = region.Resize(new Size(199, 137), interpolation: InterpolationFlags.Linear);
        using var hsv = strip.CvtColor(ColorConversionCodes.BGR2HSV);
        var red = Button(hsv, 0, 14, 155).HasValue;
        // 自动策略仍只认红色 B。逐步操作可由主应用再次核对偏好，才读取互斥的绿色 A。
        if (!observe) return red ? "B" : null;
        var green = Button(hsv, 35, 80, 155).HasValue;
        return red == green ? null : red ? "B" : "A";
    }

    /// <summary>行动界面的 RB 与技能选择白圈互斥。对方行动仍可显示 RB，先核对我方金色沙漏。</summary>
    private static (int? Skill, bool Ready) ReadSkillBar(Mat frame, double scale)
    {
        var hourglass = new Rect((int)(24 * scale), (int)(490 * scale), (int)(104 * scale), (int)(114 * scale));
        using var turn = new Mat(frame, hourglass);
        using var turnHsv = turn.CvtColor(ColorConversionCodes.BGR2HSV);
        using var gold = turnHsv.InRange(new Scalar(14, 85, 185), new Scalar(38, 255, 255));
        if (Cv2.CountNonZero(gold) < turn.Total() * 0.085)
            return (null, false);

        // 保持原图清晰度，在右下角按 1080p 的宽高标准核对闭合白圈和实心白底肩键。
        var w = (int)Math.Round(520 * scale);
        var h = (int)Math.Round(295 * scale);
        using var area = new Mat(frame, new Rect(frame.Width - w, frame.Height - h, w, h));
        using var hsv = area.CvtColor(ColorConversionCodes.BGR2HSV);
        // 高亮的普通攻击图标紧贴 RB；提高白色阈值，避免缩小后两者粘连。
        using var white = hsv.InRange(new Scalar(0, 0, 238), new Scalar(179, 43, 255));
        Cv2.FindContours(white, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        int? skill = null;
        var shoulder = false;
        foreach (var contour in contours)
        {
            var box = Cv2.BoundingRect(contour);
            var width = box.Width / scale;
            var height = box.Height / scale;
            var right = (w - box.X - box.Width / 2d) / scale;
            var bottom = (h - box.Y - box.Height / 2d) / scale;
            if (width < 24 || height < 15 || bottom is < 75 or > 220)
                continue;
            using var patch = new Mat(white, box);
            var coverage = Cv2.CountNonZero(patch) / (double)patch.Total();
            var outline = Cv2.ContourArea(contour) / patch.Total();
            if (width is >= 26 and <= 47 && height is >= 16 and <= 32 && right is >= 150 and <= 365
                && bottom is >= 133 and <= 205 && width / height is >= 1.18 and <= 2.1
                && coverage is >= 0.45 and <= 0.95 && outline > 0.72)
                shoulder = true;

            if (width is < 72 or > 137 || Math.Abs(width - height) > 6
                || coverage is < 0.085 or > 0.31 || outline is < 0.68 or > 0.85)
                continue;
            // 1080p 手柄白圈直径约 88，技能中心间距 90；按直径补偿平板 UI 缩放。
            var column = (right * 88 / width - 80) / 90;
            var nearest = (int)Math.Round(column);
            if (nearest is < 0 or > 3 || Math.Abs(column - nearest) > 0.36 || skill.HasValue)
                return (null, false);
            skill = nearest + 1;
        }
        return (shoulder && skill.HasValue ? null : skill, shoulder && !skill.HasValue);
    }

    /// <summary>同一行的相邻提示，宽度允许随「取消选择」等文字变化。</summary>
    private static bool Adjacent(Point left, Point right) =>
        right.X - left.X is >= 100 and <= 310 && Math.Abs(left.Y - right.Y) <= 6;

    /// <summary>用字形尺寸、颜色和周围深灰色圆底筛掉文字、卡牌和头像背景。</summary>
    internal static Point? Button(Mat hsv, int lowHue, int highHue, int brightness)
    {
        using var mask = hsv.InRange(new Scalar(lowHue, 80, brightness), new Scalar(highHue, 255, 255));
        Cv2.FindContours(mask, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        Point? result = null;
        foreach (var contour in contours)
        {
            var box = Cv2.BoundingRect(contour);
            if (box.Width is < 8 or > 25 || box.Height is < 13 or > 27)
                continue;
            var center = new Point(box.X + box.Width / 2, box.Y + box.Height / 2);
            if (center.Y is < 46 or > 93 || center.X < 20 || center.X > hsv.Width - 20)
                continue;
            using var disk = new Mat(hsv, new Rect(center.X - 16, center.Y - 16, 32, 32));
            using var dark = disk.InRange(new Scalar(0, 0, 20), new Scalar(179, 65, 97));
            // B 的红色字形在压缩后可能偏到圆底右侧，仍需约四成面积为深灰色。
            if (Cv2.CountNonZero(dark) < 435)
                continue;
            if (result.HasValue)
                return null;
            result = center;
        }
        return result;
    }

    /// <summary>在实际卡框中心检查白色勾和周围金色圆盘，允许选中动画造成轻微偏移。</summary>
    private static bool HasCheck(Mat frame, TcgCardVision.Card card, byte[]? samples)
    {
        var side = (int)Math.Round(card.Width * 0.52);
        var box = new Rect(card.X + (card.Width - side) / 2, card.Y + (card.Height - side) / 2, side, side);
        if (side < 10 || box.X < 0 || box.Y < 0 || box.Right > frame.Width || box.Bottom > frame.Height)
            return false;
        using var face = new Mat(frame, box);
        if (samples != null && card.Index is >= 1 and <= 3)
        {
            using var small = face.Resize(new Size(SampleSide, SampleSide), interpolation: InterpolationFlags.Area);
            Marshal.Copy(small.Data, samples, (card.Index - 1) * SampleLength, SampleLength);
        }
        using var gold = face.InRange(new Scalar(45, 154, 195), new Scalar(171, 255, 255));
        using var white = face.InRange(new Scalar(180, 230, 235), Scalar.All(255));
        var fraction = Cv2.CountNonZero(white) / (double)white.Total();
        return Cv2.CountNonZero(gold) > gold.Total() * 0.37 && fraction is > 0.035 and < 0.24;
    }
}
