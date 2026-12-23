using BetterFI.Mac.Recognition.GameTask.I18n;
using OpenCvSharp;
using static BetterFI.Mac.Recognition.GameTask.I18n.GameTextKeys.Hand;

namespace BetterFI.Mac.Recognition;

/// 核对 LB 入口、手牌四角、左上牌名以及右下角的实际按键文案。图像与识别结果都不写入磁盘。
internal sealed class TcgHandVision : IDisposable
{
    /// 折叠时记录总数及支援区，展开时记录焦点与可用操作；支付页必须带已选中的牌名。
    internal sealed record View(int? Count = null, bool HasSpace = false, int? Focus = null,
        TcgSupportCard? Card = null, bool CanPlay = false, bool CanReturn = false, string? PaymentKey = null,
        string? ReturnButton = null)
    {
        /// 只有完整的手牌操作栏和我方行动文字同时出现时才设置实际返回面键。
        internal bool Expanded => ReturnButton is "A" or "B";

        /// <summary>只读观察额外核对的面板类别，不推断已选牌名或支付许可。</summary>
        internal string? Panel { get; init; }
        /// <summary>仅在右下两枚面键的位置及返回文字吻合时提供。</summary>
        internal string? CancelButton { get; init; }
    }

    /// 首次看到手牌或对应的支付页后才加载识别器。
    private PickItemOcr? _ocr;

    /// 缺失标题或按键提示时只报告已知几何信息，不能根据上一帧补全。
    public View Read(Mat frame, TcgSupportCard? selected, bool observe = false)
    {
        if (frame.Height < 450 || frame.Width < frame.Height)
            return new();
        var focus = TcgHandGeometry.Focus(frame);
        var scale = frame.Height / 1080d;
        var width = (int)Math.Round(880 * scale);
        var height = (int)Math.Round(125 * scale);
        using var area = new Mat(frame, new Rect(frame.Width - width, frame.Height - height, width, height));
        using var bar = area.Resize(new Size(880, 125), interpolation: InterpolationFlags.Linear);
        using var hsv = bar.CvtColor(ColorConversionCodes.BGR2HSV);
        var a = TcgPadVision.Button(hsv, 35, 80, 155);
        var b = TcgPadVision.Button(hsv, 0, 14, 155);
        var y = TcgPadVision.Button(hsv, 15, 32, 185);
        // 选择装备目标时，右侧两列支付骰会挡住常规骰栏，未选角色也会变暗。
        // 单独核对 Y 与相邻面键之间的「打出手牌」，最右侧返回键缺失时仅作中央横幅的旁证。
        var next = a == null ? b : b == null || a.Value.X < b.Value.X ? a : b;
        var playPrompt = observe && y is { } play && next is { } adjacent &&
            adjacent.X - play.X is >= 95 and <= 310 && Math.Abs(play.Y - adjacent.Y) <= 6 &&
            Label(play, adjacent.X - 20) == Text(Play);
        var partial = new View(Focus: focus) { Panel = playPrompt ? "cardPayment" : null };
        if (a == null || b == null || Math.Abs(a.Value.Y - b.Value.Y) > 6)
            return focus == null && !playPrompt ? Folded(frame) : partial;

        // 游戏可交换确认与取消。按操作栏的先后顺序和文字核对，不把键盘 B 当作手柄 B。
        var first = a.Value.X < b.Value.X ? a.Value : b.Value;
        var last = a.Value.X < b.Value.X ? b.Value : a.Value;
        if (last.X - first.X is < 95 or > 300)
            return partial;
        var back = Label(last, bar.Width);
        var canReturn = back == Text(Return) || back == Text(Cancel);
        if (!canReturn)
            return partial;
        var action = Label(first, last.X - 20);
        var yellow = playPrompt ? Text(Play) : y is { } key && first.X - key.X is >= 95 and <= 310 && Math.Abs(first.Y - key.Y) <= 6
            ? Label(key, first.X - 20) : "";
        // 详情会挡住左边的沙漏。三个不同的提示和左下角的金色文字共同确认手牌页，
        // 即使边框正在闪烁，也能辨别页面。单侧 A/B 或通用确认框不能作为依据。
        var expanded = action == Text(Play) && back == Text(Return) && yellow == Text(Tuning) && IsActing(frame, scale);
        var button = last == a.Value ? "A" : "B";
        var cx = (int)Math.Round(frame.Width / (2 * scale));
        // AI 观察不受辅助牌名单限制，也不向自动策略补充任何付款键。通用确认/取消必须另有七圣证据。
        if (observe)
        {
            if (expanded)
                return new(Focus: focus, CanReturn: true, ReturnButton: button);
            string? panel = null;
            if (yellow == Text(GameTextKeys.Tcg.UseSkill))
                panel = "skillPayment";
            else if (action == Text(Tuning) || yellow == Text(Tuning) && action != Text(Play) && back == Text(Cancel))
                panel = "elementalTuning";
            else if (yellow == Text(Play) || action == Text(Play) && back == Text(Cancel) ||
                     new[] { 100, 155 }.Any(top => ReadAt(frame, cx - 310, top, 620, 52)
                         .Replace(':', '：').StartsWith(Text(Playing), StringComparison.Ordinal)))
                panel = "cardPayment";
            return new(Focus: focus) { Panel = panel, CancelButton = button };
        }
        if (focus.HasValue || expanded)
        {
            // 展开的手牌页里 Y 是元素调和，只能用「打出手牌」对应的确认键。
            // 窗口标题栏和全屏布局的详情标题高度不同，仍保留早期窄卡片布局。
            TcgSupportCard? card = null;
            // 牌名与能否出牌分开记录，费用不足时仍能识别当前手牌。
            if (focus.HasValue)
            {
                var top = frame.Height - frame.Width * 9d / 16 is >= 18 and <= 64 ? 167 : 142;
                var title = ReadAt(frame, 385, top, 403, 66);
                if (title.Length == 0) title = ReadAt(frame, 252, 119, 308, 54);
                card = TcgSupportCard.Find(title);
            }
            return new(Focus: focus, Card: card, CanPlay: focus.HasValue && action == Text(Play),
                CanReturn: true, ReturnButton: expanded ? button : null);
        }

        // 二次支付只能承接刚才亲自选中的牌。调和、选目标及通用的确认弹窗均不确认。
        if (selected == null || yellow == Text(Tuning) || action == Text(Tuning))
            return new();
        var titleExpected = Text(Playing) + selected.Name;
        var sameCard = new[] { 100, 155, 514 }.Any(top =>
            ReadAt(frame, cx - 310, top, 620, 52).Replace(':', '：').Replace('!', '！') == titleExpected);
        if (!sameCard)
            return new();
        var payment = yellow == Text(Play) || yellow == Text(Ok) || yellow == Text(Confirm) ? "Y"
            : action == Text(Play) || action == Text(Ok) || action == Text(Confirm) ? "select" : null;
        return new(Card: selected, CanReturn: true, PaymentKey: payment);

        // 同一行右侧文字截至下一个按钮的左边缘。
        string Label(Point center, int end)
        {
            var start = center.X + 22;
            return end - start < 30 ? "" : ReadAt(bar, start, center.Y - 19, Math.Min(end - start, 162), 38, true);
        }
    }

    /// 支援区仅在手牌收起时检查，避免把牌面遮挡解释为空位。
    private static View Folded(Mat frame) => TcgHandGeometry.Count(frame) is int count
        ? new(Count: count, HasSpace: TcgHandGeometry.HasSpace(frame)) : new();

    /// 只识别牌名或提示所在的单行，裁去纯色边距，拒绝不完整或低置信度文字。
    private string ReadAt(Mat frame, int x, int y, int width, int height, bool normalized = false)
    {
        var scale = normalized ? 1 : frame.Height / 1080d;
        var bounds = new Rect((int)Math.Round(x * scale), (int)Math.Round(y * scale),
            (int)Math.Round(width * scale), (int)Math.Round(height * scale));
        if (bounds.X < 0 || bounds.Y < 0 || bounds.Right > frame.Width || bounds.Bottom > frame.Height)
            return "";
        using var area = new Mat(frame, bounds);
        using var bright = area.InRange(new Scalar(167, 170, 170), Scalar.All(255));
        var content = Cv2.BoundingRect(bright);
        if (content.Width < 12 * scale || content.Height < 10 * scale)
            return "";
        var left = Math.Max(0, content.X - 4);
        using var line = new Mat(area, new Rect(left, 0, Math.Min(area.Width, content.Right + 4) - left, area.Height));
        return ReadLine(line);
    }

    /// 金色状态文字不能沿用白字的亮度裁剪。取左下固定行，排除头像、玩家名称和对方行动。
    private bool IsActing(Mat frame, double scale)
    {
        using var status = new Mat(frame, new Rect((int)Math.Round(174 * scale), (int)Math.Round(1007 * scale),
            (int)Math.Round(109 * scale), (int)Math.Round(37 * scale)));
        return ReadLine(status) == Text(Acting);
    }

    /// 同一局的操作提示、手牌标题和我方状态共用一份本地识别模型。
    private string ReadLine(Mat line)
    {
        var directory = Path.Combine(AppContext.BaseDirectory, "PickOcr");
        if (!File.Exists(Path.Combine(directory, "slim.onnx")))
            return "";
        _ocr ??= new PickItemOcr(directory);
        var result = _ocr.RecognizeLine(line, TimeSpan.FromSeconds(2));
        return result is { Score: >= 0.90f } item ? item.Text.Trim().Replace(" ", "") : "";
    }

    /// 目前仅适配简体中文客户端。
    private static string Text(string key) => GameTextService.Instance.Get(key, "zh-Hans");

    /// 与本局一起释放本地文字模型。
    public void Dispose() => _ocr?.Dispose();
}
