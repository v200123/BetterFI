using BetterFI.Mac.Recognition.GameTask.I18n;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>图标不足以判定时才核对横幅。只有明确的文字、位置和置信度同时满足才改变阶段。</summary>
internal sealed class TcgPhaseText : IDisposable
{
    /// <summary>复用本地 PP-OCRv6。正常出牌和投骰画面不加载模型。</summary>
    private PickItemOcr? _ocr;

    /// <summary>离线图没有指定客户端语言，按相同的语义键核对受支持的游戏语言。</summary>
    private static bool Matches(string text, string key) =>
        new[] { "zh-Hans", "ja", "en" }.Any(language =>
            string.Equals(text, GameTextService.Instance.Get(key, language), StringComparison.OrdinalIgnoreCase));

    /// <summary>横幅、目标选择和首发按钮分别检查，避免把切换角色当作选择首发。</summary>
    public TcgVision.Signal? Read(Mat frame, bool canPick, bool observe = false)
    {
        var folder = Path.Combine(AppContext.BaseDirectory, "PickOcr");
        if (!File.Exists(Path.Combine(folder, "slim.onnx")))
            return null;
        _ocr ??= new PickItemOcr(folder);
        // PlayCover 标题栏会将内容区的中线向下推约 1.6%。观察器还需覆盖较长的目标提示。
        foreach (var (row, width) in observe ? new[] { (0.50, 0.48), (0.516, 0.72) } : new[] { (0.50, 0.48) })
        {
            if (ReadLine(0.50, row, width, 0.046) is not { } prompt)
                continue;
            if (Matches(prompt.Name, GameTextKeys.Tcg.SwitchCharacter))
                return prompt with { Name = "characterSwitch" };
            if (Matches(prompt.Name, GameTextKeys.Tcg.EquipArtifact))
                return prompt with { Name = "artifactTarget" };
            if (Matches(prompt.Name, GameTextKeys.Tcg.RollStart))
                return prompt with { Name = "rollStart" };
            if (observe && Panel(prompt.Name) is { } panel)
                return prompt with { Name = panel };
        }

        // 动画中的窄标题与结算页最终停在 45% 高度、字距较宽的大标题都要完整读到。
        foreach (var (row, width, height) in new[] { (0.50, 0.32, 0.085), (0.46, 0.32, 0.085),
                     (0.45, 0.51, 0.102), (0.50, 0.51, 0.102) })
        {
            if (ReadLine(0.50, row, width, height) is not { } title)
                continue;
            if (Outcome(title.Name) is { } outcome)
                return title with { Name = outcome };
            if (Matches(title.Name, GameTextKeys.Tcg.OpponentFirst))
                return title with { Name = "opponentFirst" };
        }

        if (canPick && ReadLine(0.80, 0.755, 0.35, 0.052) is { } button &&
            Matches(button.Name, GameTextKeys.Tcg.SetActive))
            return button with { Name = "characterPick" };
        return null;

        // 按游戏高度归一化文字大小。输出只保留阶段信号和中心点，不导出原始 OCR 内容。
        TcgVision.Signal? ReadLine(double cx, double cy, double width, double height)
        {
            var h = frame.Height;
            var x = (int)(frame.Width * cx - width * h / 2);
            var y = (int)(h * cy - height * h / 2);
            using var line = new Mat(frame, new Rect(x, y, (int)(width * h), (int)(height * h)));
            var result = _ocr.RecognizeLine(line, TimeSpan.FromSeconds(2));
            return result is { Score: >= 0.90f } word ? new TcgVision.Signal(word.Text.Trim(),
                x + line.Width / 2, y + line.Height / 2, word.Score) : null;
        }
    }

    /// <summary>结算标题只按完整词判断，避免将含胜败条件的说明文字当作实际结果。</summary>
    internal static string? Outcome(string text)
    {
        var title = text.Replace(" ", "");
        if (Matches(title, GameTextKeys.Tcg.Victory)) return "victory";
        return Matches(title, GameTextKeys.Tcg.Defeat) ? "defeat" : null;
    }

    /// <summary>中央横幅须有完整调和、出牌前缀或目标文案。还需在观察层核实卡位与手柄提示。</summary>
    private static string? Panel(string prompt)
    {
        var label = prompt.Replace(" ", "").Replace(':', '：');
        var text = GameTextService.Instance;
        if (label.StartsWith(text.Get(GameTextKeys.Hand.Tuning, "zh-Hans") + "：", StringComparison.Ordinal))
            return "elementalTuning";
        if (label.StartsWith(text.Get(GameTextKeys.Hand.Playing, "zh-Hans"), StringComparison.Ordinal))
            return "cardPayment";
        if (label.StartsWith(text.Get(GameTextKeys.Tcg.SelectTarget, "zh-Hans"), StringComparison.Ordinal) &&
            new[] { GameTextKeys.Tcg.Character, GameTextKeys.Tcg.Summon, GameTextKeys.Tcg.Support }
                .Any(key => label.EndsWith(text.Get(key, "zh-Hans"), StringComparison.Ordinal)))
            return "target";
        return null;
    }

    /// <summary>只在技能详情候选上读两段文字，支付、选目标和通用退出弹窗不能复用。</summary>
    public bool IsSkillPreview(Mat bar, Point view, Point cancel)
    {
        var folder = Path.Combine(AppContext.BaseDirectory, "PickOcr");
        if (!File.Exists(Path.Combine(folder, "slim.onnx")))
            return false;
        _ocr ??= new PickItemOcr(folder);
        return Label(view, GameTextKeys.Tcg.ViewSkill) && Label(cancel, GameTextKeys.Hand.Cancel);

        // 两字标签位于面键的右侧。两行都要达到现有阶段文字的置信度。
        bool Label(Point button, string key)
        {
            var area = new Rect(button.X + 32, button.Y - 19, 78, 38);
            if (area.Right > bar.Width || area.Y < 0 || area.Bottom > bar.Height)
                return false;
            using var line = new Mat(bar, area);
            var result = _ocr.RecognizeLine(line, TimeSpan.FromSeconds(2));
            return result is { Score: >= 0.90f } word && Matches(word.Text.Trim().Replace(" ", ""), key);
        }
    }

    /// <summary>释放批次中按需加载的本地模型。</summary>
    public void Dispose() => _ocr?.Dispose();
}
