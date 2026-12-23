using System.Text.Encodings.Web;
using System.Text.Json;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>七圣召唤离线判定。仅描述这一帧的画面证据，不推断回合数或发出操作。</summary>
internal sealed class TcgVision : IDisposable
{
    /// <summary>在缩放后的游戏内容区定位原版图标，坐标为矩形中心。</summary>
    internal sealed record Signal(string Name, int X, int Y, double Score);

    /// <summary>单帧结果。重投序号按上排再下排从左到右编号 1～8，未确认完整布局时为空值。</summary>
    internal sealed record Result(int Width, int Height, string Phase, List<Signal> Signals,
        List<TcgDiceVision.Die> Dice, List<TcgCardVision.Card> Cards, TcgStrategy? Opening, int[]? Reroll, TcgRollMarkers? RollMarkers);

    /// <summary>识别表中的原图与匹配阈值，避免在每帧重新读取文件。</summary>
    private readonly Dictionary<string, (Mat Image, double Threshold)> _icons = [];

    /// <summary>投掷阶段和行动阶段使用两套不同的彩色骰子图标。</summary>
    private readonly TcgDiceVision _dice;

    /// <summary>在独立的角色区域内判断选中状态、异常状态和阵亡。</summary>
    private readonly TcgCardVision _cards;

    /// <summary>图标无法判断时，在固定区域读取阶段文字。</summary>
    private readonly TcgPhaseText _phaseText = new();

    /// <summary>读取 Windows 版识别配置中的模板和阈值。两种沙漏形状相似，保留彩色信息。</summary>
    internal TcgVision(string assets)
    {
        var directory = Path.Combine(assets, "1920x1080");
        _dice = new TcgDiceVision(directory);
        _cards = new TcgCardVision(directory);
        try
        {
            using var config = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(assets, "Recognition.json")));
            var objects = config.RootElement.GetProperty("objects");
            foreach (var key in new[] { "RoundEndButton", "InOpponentAction", "EndPhase", "InCharacterPick",
                "CharacterTakenOut", "ConfirmButton", "ElementalTuningConfirmButton", "ElementalDiceLackWarning", "ExitDuelButton" })
            {
                var spec = objects.GetProperty(key);
                var name = spec.GetProperty("template").GetString()!.Replace('\\', '/');
                var threshold = spec.TryGetProperty("threshold", out var value) ? value.GetDouble() : 0.8;
                var color = key is "RoundEndButton" or "InOpponentAction";
                var image = Cv2.ImRead(Path.Combine(directory, name), color ? ImreadModes.Color : ImreadModes.Grayscale);
                _icons.Add(key, (image, threshold));
                if (image.Empty())
                    throw new InvalidDataException($"无法加载七圣召唤模板 {name}。");
            }
        }
        catch
        {
            Dispose();
            throw;
        }
    }

    /// <summary>本地截图批处理，一行 JSON 对应一个输入文件。未指定策略时只报告画面，不默认套用卡组。</summary>
    public static int Inspect(string assets, string script, string[] files, bool limitTo720p = false)
    {
        if (files.Length == 0)
            throw new ArgumentException("用法：--tcg-offline <资源目录> <首回合策略文件或 -> <截图> [更多截图]");
        var opening = script == "-" ? null : TcgStrategy.Load(Path.Combine(assets, "tcg_character_card.json"), script);
        var options = new JsonSerializerOptions(JsonSerializerDefaults.Web) { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };
        Cv2.SetNumThreads(2);
        using var vision = new TcgVision(assets);
        foreach (var file in files)
        {
            using var source = LoadScreenshot(file);
            // 回归模式只在内存中等比缩小大图，不改变样本文件，小图不放大。
            using var small = limitTo720p && source.Height > 720
                ? source.Resize(new Size((int)Math.Round(720d * source.Width / source.Height), 720),
                    interpolation: InterpolationFlags.Area)
                : null;
            Console.WriteLine(JsonSerializer.Serialize(vision.Recognize(small ?? source, opening), options));
        }
        return 0;
    }

    /// <summary>去除 macOS 窗口 PNG 的透明阴影。只有内容接近完整矩形才裁边，不按黑色像素猜测画幅。</summary>
    internal static Mat LoadScreenshot(string path)
    {
        using var image = Cv2.ImRead(path, ImreadModes.Unchanged);
        if (image.Empty())
            throw new InvalidDataException("无法读取截图，请使用有效的 PNG 或 JPEG 文件。");
        if (image.Type() == MatType.CV_8UC3)
            return new Mat(image, new Rect(0, 0, image.Width, image.Height));
        if (image.Type() != MatType.CV_8UC4)
            return Cv2.ImRead(path, ImreadModes.Color);

        using var alpha = image.ExtractChannel(3);
        using var opaque = alpha.Threshold(199, 255, ThresholdTypes.Binary);
        var bounds = Cv2.BoundingRect(opaque);
        if (bounds.Width < image.Width / 2 || bounds.Height < image.Height / 2 ||
            Cv2.CountNonZero(opaque) < bounds.Width * (double)bounds.Height * 0.95)
            throw new InvalidDataException("找不到完整的游戏窗口，请导入未遮挡的窗口截图。");
        using var contents = new Mat(image, bounds);
        return contents.CvtColor(ColorConversionCodes.BGRA2BGR);
    }

    /// <summary>仅我方行动检查两键详情。逐步观察在棋盘被遮挡时还可核对三键技能预览。</summary>
    internal TcgPadVision.State ReadPad(Mat frame, Result state, bool observe = false) =>
        TcgPadVision.Read(frame, state.Cards, state.Phase == "myAction" ||
            observe && state.Phase == "unknown" ? _phaseText : null, observe);

    /// <summary>仅在调用方已核实手牌操作栏和我方正在行动时使用。展开的牌面会遮挡沙漏和角色，只复核右侧行动骰。</summary>
    internal Result RecognizeExpandedHand(Mat frame) =>
        new(frame.Width, frame.Height, "expandedHand", [], _dice.Recognize(frame, roll: false), [], null, null, null);

    /// <summary>等比压缩高分屏画面。保留画幅，分类、卡框和骰子坐标使用同一个像素空间。</summary>
    internal Result Recognize(Mat source, TcgStrategy? opening = null, bool observe = false)
    {
        var ratio = source.Width / (double)source.Height;
        if (source.Width < 800 || source.Height < 450 || ratio is < 1.249 or > 3.601)
            throw new ArgumentException("请提供完整横屏游戏画面，至少 800 × 450 像素。");
        using var frame = source.Height > 1080
            ? source.Resize(new Size((int)Math.Round(1080 * ratio), 1080), interpolation: InterpolationFlags.Area)
            : new Mat(source, new Rect(0, 0, source.Width, source.Height));

        // 两组匹配只读本帧，各自独占模板和结果。投骰识别完成后才能复用骰子识别器检查行动骰。
        List<Signal> signals = [];
        List<TcgDiceVision.Die> dice = [];
        Parallel.Invoke(
            () => dice = _dice.Recognize(frame, roll: true),
            () => signals = FindSignals(frame));
        var cards = _cards.Recognize(frame);
        var phase = Classify(signals, dice, frame.Height);
        if (phase is "unknown" or "initialHand" or "confirmOnly" or "characterPick" or "exitPrompt" or "endPhase" or "characterTakenOut")
            dice.Clear();
        // 仅补充模板未覆盖的界面，不能用 OCR 覆盖冲突或不完整的投骰画面。
        var canPick = cards.Count == 3 && cards.All(card => !card.Active && !card.Defeated);
        if ((phase == "unknown" || observe && phase is "confirmOnly" or "exitPrompt") &&
            _phaseText.Read(frame, canPick, observe) is { } label &&
            (phase != "exitPrompt" || label.Name is "victory" or "defeat"))
        {
            signals.Add(label);
            phase = label.Name;
        }
        if (phase is "myAction" or "opponentAction" or "elementalTuning" or "diceLack" ||
            observe && phase is "artifactTarget" or "target" or "cardPayment")
            dice = _dice.Recognize(frame, roll: false);

        // 没有可靠的首发位置或完整的八骰布局，就不对这一帧给出策略建议。
        var showOpening = phase == "roll" || (phase == "characterPick" && canPick);
        var reroll = phase == "roll" && opening != null
            ? dice.Select((die, index) => opening.KeepElements.Contains(die.Element) ? 0 : index + 1)
                .Where(index => index > 0).ToArray()
            : null;
        var markers = phase == "roll" ? TcgRollMarkers.Read(frame, dice, reroll) : null;
        return new Result(frame.Width, frame.Height, phase, signals, dice, cards, showOpening ? opening : null, reroll, markers);
    }

    /// <summary>按照原版 Recognition.json 中的区域分别检查各标志，兼容按宽和按高缩放的窗口。</summary>
    private List<Signal> FindSignals(Mat frame)
    {
        var w = frame.Width;
        var h = frame.Height;
        var scales = new[] { h / 1080d, w / 1920d }.Distinct().ToArray();
        // 手柄 HUD 的沙漏可能比桌面小一档，平板还会稍大。其他文字区域沿用原版比例。
        var turnScales = scales.Concat(new[] { 0.825, 0.95, 1.05, 1.225 }.Select(factor => h / 1080d * factor)).Distinct().ToArray();
        using var gray = frame.CvtColor(ColorConversionCodes.BGR2GRAY);
        // 每个标志独立匹配全部比例，按模板原顺序汇总，避免并发完成顺序改变判定结果。
        var icons = _icons.ToArray();
        var hits = new Signal?[icons.Length];
        Parallel.For(0, icons.Length, new ParallelOptions { MaxDegreeOfParallelism = 4 }, i =>
        {
            var (key, (image, threshold)) = icons[i];
            var region = key switch
            {
                "RoundEndButton" or "InOpponentAction" or "EndPhase" => new Rect(0, 0, w / 5, h),
                "InCharacterPick" => new Rect(w / 2, h / 2, w - w / 2, h - h / 2),
                "ExitDuelButton" => new Rect(0, h / 2, w / 2, h - h / 2),
                "ElementalTuningConfirmButton" => new Rect(0, h / 2, w, h - h / 2),
                "ElementalDiceLackWarning" => new Rect(w - w / 2, 0, w / 2, h),
                _ => new Rect(0, 0, w, h)
            };
            using var area = new Mat(image.Channels() == 1 ? gray : frame, region);
            using var scores = new Mat();
            Signal? best = null;
            var turnIcon = key is "RoundEndButton" or "InOpponentAction" or "EndPhase";
            foreach (var scale in turnIcon ? turnScales : scales)
            {
                using var icon = image.Resize(default, scale, scale,
                    scale < 1 ? InterpolationFlags.Area : InterpolationFlags.Linear);
                Cv2.MatchTemplate(area, icon, scores, TemplateMatchModes.CCoeffNormed);
                Cv2.MinMaxLoc(scores, out _, out var score, out _, out var point);
                if (!double.IsFinite(score) || score < threshold || (best != null && score <= best.Score))
                    continue;
                // 归一化相关系数会忽略通道偏色，额外核对金色或蓝色沙漏，拒绝灰色的过渡帧。
                if (key is "RoundEndButton" or "InOpponentAction")
                {
                    using var hit = new Mat(area, new Rect(point, icon.Size()));
                    var color = Cv2.Mean(hit);
                    var warm = color.Val2 - color.Val0;
                    if (key == "RoundEndButton" ? warm < 35 : warm > -6)
                        continue;
                }
                best = new Signal(key, region.X + point.X + icon.Width / 2, region.Y + point.Y + icon.Height / 2, score);
            }
            hits[i] = best;
        });
        var signals = hits.OfType<Signal>().ToList();
        // 鼠标悬停、高亮和语言都会改变调和按钮文字。保留原版文字模板，另查按钮上方的转换符号。
        if (signals.All(s => s.Name != "ElementalTuningConfirmButton") && FindTuningPanel(frame, gray) is { } panel)
            signals.Add(panel);
        // 只有换牌候选或未命中专用图标时才查五卡排列，避免对局中的手牌预览触发开局。
        if (signals.All(s => s.Name == "ConfirmButton") && TcgOpeningHand.Matches(gray))
            signals.Add(new Signal("StartingHandLayout", w / 2, h / 2, 1));
        return signals;
    }

    /// <summary>调和面板下部有棕底双箭头，正下方是亮白或金色确认按钮。二者须同时出现。</summary>
    private static Signal? FindTuningPanel(Mat frame, Mat gray)
    {
        var h = frame.Height;
        var center = frame.Width / 2;
        var half = (int)(h * 0.042);
        var top = (int)(h * 0.70);
        using var area = new Mat(gray, new Rect(center - half, top, half * 2, (int)(h * 0.16)));
        using var arrows = new Mat(33, 39, MatType.CV_8UC1, Scalar.All(0));
        foreach (var x in new[] { 7, 22 })
        {
            var points = new[] { new Point(x, 6), new Point(x + 10, 16), new Point(x, 26) };
            Cv2.Polylines(arrows, new[] { points }, false, Scalar.All(255), 5, LineTypes.AntiAlias);
        }

        // 检查箭头周围的底色和按钮的横向亮区，排除战斗快进图标以及孤立的双箭头。
        using var scores = new Mat();
        foreach (var factor in new[] { 0.95, 1.06 })
        {
            var scale = factor * h / 1080;
            using var icon = arrows.Resize(default, scale, scale, InterpolationFlags.Area);
            Cv2.MatchTemplate(area, icon, scores, TemplateMatchModes.CCoeffNormed);
            Cv2.MinMaxLoc(scores, out _, out var score, out _, out var point);
            if (!double.IsFinite(score) || score < 0.80)
                continue;
            var x = center - half + point.X;
            var y = top + point.Y;
            using var hit = new Mat(frame, new Rect(x, y, icon.Width, icon.Height));
            var brown = Cv2.Mean(hit);
            if (brown.Val2 - brown.Val0 < 25 || brown.Val1 is < 65 or > 155)
                continue;
            var buttonY = y + h / 10;
            var buttonHeight = h / 25;
            if (buttonY + buttonHeight > h)
                continue;
            using var button = new Mat(frame, new Rect(center - h / 8, buttonY, h / 4, buttonHeight));
            using var bright = button.InRange(new Scalar(109, 183, 211), Scalar.All(255));
            if (Cv2.CountNonZero(bright) > button.Total() * 0.58)
                return new Signal("ElementalTuningConfirmButton", center, buttonY + buttonHeight / 2, score);
        }
        return null;
    }

    /// <summary>保留冲突和不完整的证据。通用确定按钮同时用于换牌与重投，单独出现不能证明是七圣。</summary>
    private static string Classify(List<Signal> signals, List<TcgDiceVision.Die> dice, int height)
    {
        var names = signals.Select(s => s.Name).ToHashSet();
        // 叠层优先于底下的回合标志，尤其是我方出战角色被打倒时。
        var overlays = new[] { "ExitDuelButton", "CharacterTakenOut", "ElementalTuningConfirmButton", "ElementalDiceLackWarning" }
            .Where(names.Contains).ToArray();
        if (overlays.Length > 1)
            return "conflict";
        if (overlays.Length == 1)
            return overlays[0] switch
            {
                "CharacterTakenOut" => "characterTakenOut",
                "ElementalTuningConfirmButton" => "elementalTuning",
                "ElementalDiceLackWarning" => "diceLack",
                _ => "exitPrompt"
            };

        var phases = new[] { "InCharacterPick", "RoundEndButton", "InOpponentAction", "EndPhase" }
            .Where(names.Contains).ToArray();
        if (phases.Length > 1 || (phases.Length == 1 && dice.Count >= 4))
            return "conflict";
        if (phases.Length == 1)
            return phases[0] switch
            {
                "InCharacterPick" => "characterPick",
                "RoundEndButton" => "myAction",
                "InOpponentAction" => "opponentAction",
                _ => "endPhase"
            };
        if (dice.Count >= 2)
            return IsRollLayout(dice, height) ? "roll" : "partialRoll";
        if (names.Contains("StartingHandLayout"))
            return "initialHand";
        return names.Contains("ConfirmButton") ? "confirmOnly" : "unknown";
    }

    /// <summary>原版要求八骰且上下各四颗。进一步排除同一行错位、重叠以及异常聚集的候选。</summary>
    private static bool IsRollLayout(List<TcgDiceVision.Die> dice, int height)
    {
        if (dice.Count != 8 || dice.Count(die => die.Y < height / 2) != 4)
            return false;
        foreach (var row in dice.Chunk(4))
        {
            if (row.Max(die => die.Y) - row.Min(die => die.Y) > height * 0.10)
                return false;
            for (var i = 1; i < row.Length; i++)
                if (row[i].X - row[i - 1].X < height * 0.08)
                    return false;
        }
        return true;
    }

    /// <summary>释放离线批次持有的 OpenCV 资源。</summary>
    public void Dispose()
    {
        foreach (var (image, _) in _icons.Values)
            image.Dispose();
        _icons.Clear();
        _dice.Dispose();
        _cards.Dispose();
        _phaseText.Dispose();
    }
}
