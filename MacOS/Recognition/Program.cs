using System.Text.Json;
using BetterFI.Mac.Recognition;
using System.Buffers.Binary;
using System.Diagnostics;
using BetterGenshinImpact.Core.Recognition.OpenCv.TemplateMatch;
using Microsoft.ML.OnnxRuntime;
using OpenCvSharp;

try
{
    // 逐步出牌只读取本帧，不装载策略，也不接收值守建议。
    if (args is ["--tcg-observe", var observationAssets])
        return TcgObservation.Run(observationAssets);

    // 每个七圣任务独享策略游标和当前帧证据。识别器不持有控制游戏的权限。
    if (args is ["--tcg-duel", var duelAssets, var duelStrategy])
        return TcgDuelSession.Run(duelAssets, duelStrategy);

    // 辅助牌只能由主程序明确启用。旧版参数仍采用原来的技能策略。
    if (args is ["--tcg-duel", var supportAssets, var supportStrategy, "--support"])
        return TcgDuelSession.Run(supportAssets, supportStrategy, support: true);

    if (args is ["--tcg-duel-replay", var supportRoot, var supportPlan, "--support", .. var supportFrames])
        return TcgDuelSession.Run(supportRoot, supportPlan, supportFrames, support: true);

    if (args is ["--tcg-duel-replay", var duelRoot, var planFile, .. var frames])
        return TcgDuelSession.Run(duelRoot, planFile, frames);

    // 七圣召唤只接受本地文件，不启动截图器或发送输入。
    if (args is ["--tcg-offline", var tcgDirectory, var strategy, .. var files])
        return TcgVision.Inspect(tcgDirectory, strategy, files);

    // 低分辨率回归单独运行，避免影响正常预览的坐标和原始输入。
    if (args is ["--tcg-replay-720p", var replayDirectory, var replayStrategy, .. var replayFiles])
        return TcgVision.Inspect(replayDirectory, replayStrategy, replayFiles, limitTo720p: true);

    if (args is ["--tcg-self-test", var tcgTestDirectory])
    {
        TcgChecks.Run(tcgTestDirectory);
        return 0;
    }

    if (args is ["--story-stream", var storyAssets])
        return AutoStoryVision.Run(storyAssets);

    if (args is ["--story-self-test", var storyTestAssets])
    {
        AutoStoryVision.SelfTest(storyTestAssets);
        return 0;
    }

    if (args is ["--story-vad", var voiceModel])
        return AutoStoryVad.Run(voiceModel);

    if (args is ["--music-stream", var musicAssets])
        return MusicGameVision.Run(musicAssets);

    if (args is ["--music-self-test", var musicTestAssets])
    {
        MusicGameVision.SelfTest(musicTestAssets);
        return 0;
    }

    if (args is ["--map-stream", var mapAssetDirectory, var mapUiDirectory, var scene, var method])
        return MapRecognitionStream.Run(mapAssetDirectory, mapUiDirectory, scene, method);

    if (args is ["--map-self-test", var selfTestAssetDirectory])
    {
        MapRecognitionStream.SelfTest(selfTestAssetDirectory);
        return 0;
    }

    if (args is ["--quick-teleport-self-test", var teleportMapAssets, var teleportUiAssets])
    {
        MapRecognitionStream.QuickTeleportSelfTest(teleportMapAssets, teleportUiAssets);
        return 0;
    }

    // 独立战斗的画面与条件表达式检查只使用离线夹具。
    if (args is ["--combat-self-test", var combatMapAssets, var combatUiAssets])
    {
        MapRecognitionStream.CombatSelfTest(combatMapAssets, combatUiAssets);
        return 0;
    }

    if (args is ["--map-mask-self-test", var maskMapAssets, var maskUiAssets])
    {
        MapRecognitionStream.MapMaskSelfTest(maskMapAssets, maskUiAssets);
        return 0;
    }

    if (args is ["--skill-cooldown-self-test", var skillAssets])
    {
        SkillCooldownVision.SelfTest(skillAssets, AppContext.BaseDirectory);
        return 0;
    }

    if (args is ["--stream" or "--region-stream", var streamTemplatePath])
    {
        var cropped = args[0] == "--region-stream";
        using var streamTemplate = LoadGrayImage(streamTemplatePath);
        var assetDirectory = Path.GetDirectoryName(streamTemplatePath) ?? ".";
        using var settingsTemplate = LoadOptionalGrayImage(Path.Combine(assetDirectory, "icon_settings.png"));
        using var chatTemplate = LoadOptionalGrayImage(Path.Combine(assetDirectory, "icon_option.png"));
        using var lTemplate = LoadOptionalGrayImage(Path.Combine(assetDirectory, "L.png"));
        using var input = Console.OpenStandardInput();
        var header = new byte[8];
        var pixels = Array.Empty<byte>();
        var options = new JsonSerializerOptions(JsonSerializerDefaults.Web);
        using var itemOcr = cropped ? new PickItemOcr(Path.Combine(AppContext.BaseDirectory, "PickOcr")) : null;
        var transitionState = new PromptTransitionState();
        while (true)
        {
            var firstByte = input.ReadByte();
            if (firstByte < 0)
                return 0;

            header[0] = (byte)firstByte;
            input.ReadExactly(header.AsSpan(1));
            var width = BinaryPrimitives.ReadInt32LittleEndian(header);
            var height = BinaryPrimitives.ReadInt32LittleEndian(header.AsSpan(4));
            // 区域协议用零尺寸标记名称识别，再读取实际文字区域的宽高。
            if (width == 0 && height == 0 && itemOcr is not null)
            {
                input.ReadExactly(header);
                var textWidth = BinaryPrimitives.ReadInt32LittleEndian(header);
                var textHeight = BinaryPrimitives.ReadInt32LittleEndian(header.AsSpan(4));
                var result = itemOcr.Read(input, textWidth, textHeight);
                Console.WriteLine(JsonSerializer.Serialize(new
                {
                    text = result?.Text ?? "",
                    confidence = result?.Score ?? 0
                }, options));
                Console.Out.Flush();
                continue;
            }
            if (width is < 800 or > 3888 || height is < 450 or > 1080)
                throw new ArgumentException("识别帧尺寸超出允许范围。");

            var scrollVisible = false;
            var needsName = false;
            var needsExcludedName = false;
            var transitionWaitExpired = false;
            var ocrEngine = PickOcrEngine.Automatic;
            if (cropped)
            {
                var flag = input.ReadByte();
                if (flag < 0)
                    return 0;
                scrollVisible = (flag & 1) != 0;
                needsName = (flag & 2) != 0;
                needsExcludedName = (flag & 4) != 0;
                transitionWaitExpired = (flag & 8) != 0;
                ocrEngine = (flag >> 4) switch
                {
                    (int)PickOcrEngine.Yap => PickOcrEngine.Yap,
                    (int)PickOcrEngine.Paddle => PickOcrEngine.Paddle,
                    _ => PickOcrEngine.Automatic
                };
            }
            // 区域协议保留原画面尺寸，像素覆盖提示搜索区、图标留边与整段名称。
            var scale = height / 1080d;
            var padding = (int)Math.Ceiling(4 * scale);
            var left = cropped ? (int)(width / 2d + 105 * scale) : 0;
            var top = cropped ? (int)(315 * scale) - padding : 0;
            var cropWidth = cropped ? width - left : width;
            var cropHeight = cropped ? (int)(460 * scale) + 2 * padding : height;
            var length = checked(cropWidth * cropHeight);
            if (pixels.Length != length)
                pixels = new byte[length];
            input.ReadExactly(pixels);
            using var image = Mat.FromPixelData(cropHeight, cropWidth, MatType.CV_8UC1, pixels);
            var matchStarted = Stopwatch.GetTimestamp();
            var match = cropped
                ? MatchPromptRegion(image, new Size(width, height), new Point(left, top), 1, 1,
                    streamTemplate, settingsTemplate, chatTemplate, lTemplate, scrollVisible, transitionState)
                : MatchPrompt(image, streamTemplate, settingsTemplate, chatTemplate);
            match = match with { MatchMilliseconds = (int)Stopwatch.GetElapsedTime(matchStarted).TotalMilliseconds };
            if (cropped && match.Detected && (match.IsExcludedIcon ? needsExcludedName : needsName)
                && !match.IsLKeyPresent && (!match.IsTransitioning || transitionWaitExpired) && itemOcr is not null)
            {
                var textLeft = match.TextX - left;
                var textTop = match.TextY - top;
                var textWidth = match.TextWidth;
                var textHeight = match.TextHeight;
                if (textLeft >= 0 && textTop >= 0 && textWidth > 0 && textHeight > 0
                    && textLeft + textWidth <= image.Width && textTop + textHeight <= image.Height)
                {
                    using var textRegion = new Mat(image, new Rect(textLeft, textTop, textWidth, textHeight));
                    var nameStarted = Stopwatch.GetTimestamp();
                    var (name, engine, hasVisibleText) = itemOcr.ReadGray(textRegion, ocrEngine);
                    match = match with
                    {
                        Text = name?.Text ?? "",
                        Confidence = name?.Score ?? 0,
                        NameAttempted = true,
                        NameEngine = engine,
                        NameHasVisibleText = hasVisibleText,
                        NameMilliseconds = (int)Stopwatch.GetElapsedTime(nameStarted).TotalMilliseconds
                    };
                }
            }
            Console.WriteLine(JsonSerializer.Serialize(match, options));
            Console.Out.Flush();
        }
    }

    if (args is ["--self-test", var fixturePath])
    {
        using var fixture = LoadGrayImage(fixturePath);
        var fixtureDirectory = Path.GetDirectoryName(fixturePath) ?? ".";
        using var settings = LoadOptionalGrayImage(Path.Combine(fixtureDirectory, "icon_settings.png"));
        using var chat = LoadOptionalGrayImage(Path.Combine(fixtureDirectory, "icon_option.png"));
        using var lTemplate = LoadOptionalGrayImage(Path.Combine(fixtureDirectory, "L.png"));
        using var frame = new Mat(new Size(1920, 1080), MatType.CV_8UC1, Scalar.Black);
        using (var target = new Mat(frame, new Rect(1100, 400, fixture.Width, fixture.Height)))
        {
            fixture.CopyTo(target);
        }

        var match = MatchPrompt(frame, fixture, settings, chat);
        if (!match.Detected || match.IsTransitioning || match.IsExcludedIcon || match.X != 1100 || match.Y != 400)
            throw new InvalidOperationException($"模板匹配结果异常：{match}");

        if (lTemplate is not null)
        {
            using var lFrame = new Mat(new Size(1920, 1080), MatType.CV_8UC1, Scalar.Black);
            using (var target = new Mat(lFrame, new Rect(1100, 400, fixture.Width, fixture.Height)))
                fixture.CopyTo(target);
            using (var target = new Mat(lFrame, new Rect(1810, 550, lTemplate.Width, lTemplate.Height)))
                lTemplate.CopyTo(target);
            if (!MatchPrompt(lFrame, fixture, settings, chat, lTemplate).IsLKeyPresent)
                throw new InvalidOperationException("L 键排除判断未生效。");
        }

        foreach (var icon in new[] { settings, chat })
        {
            if (icon is null)
                continue;

            using var iconFrame = new Mat(new Size(1920, 1080), MatType.CV_8UC1, Scalar.Black);
            using (var target = new Mat(iconFrame, new Rect(1100, 400, fixture.Width, fixture.Height)))
                fixture.CopyTo(target);
            using (var target = new Mat(iconFrame, new Rect(1157, 400, icon.Width, icon.Height)))
                icon.CopyTo(target);
            if (!MatchPrompt(iconFrame, fixture, settings, chat).IsExcludedIcon)
                throw new InvalidOperationException("偏移后的对话或设置图标未触发排除。");
        }

        using var resized = new Mat();
        Cv2.Resize(frame, resized, new Size(1280, 720), interpolation: InterpolationFlags.Area);
        if (!MatchPrompt(resized, fixture, settings, chat).Detected)
            throw new InvalidOperationException("缩小后的帧未识别模板。");

        using var narrowerFrame = new Mat(frame, new Rect(96, 0, 1728, 1080));
        using var windowFrame = new Mat();
        Cv2.CopyMakeBorder(narrowerFrame, windowFrame, 36, 0, 0, 0, BorderTypes.Constant, Scalar.Black);
        var narrowerMatch = MatchPrompt(windowFrame, fixture, settings, chat);
        if (!narrowerMatch.Detected || Math.Abs(narrowerMatch.X - 1004) > 2 || Math.Abs(narrowerMatch.Y - 436) > 2)
            throw new InvalidOperationException($"带标题栏的 16:10 窗口匹配结果异常：{narrowerMatch}");

        using var wideFrame = new Mat(new Size(2560, 1080), MatType.CV_8UC1, Scalar.Black);
        using (var target = new Mat(wideFrame, new Rect(1420, 400, fixture.Width, fixture.Height)))
            fixture.CopyTo(target);
        if (!MatchPrompt(wideFrame, fixture, settings, chat).Detected)
            throw new InvalidOperationException("宽屏上的 F 提示未命中。");

        frame.SetTo(Scalar.Black);
        using (var outside = new Mat(frame, new Rect(500, 400, fixture.Width, fixture.Height)))
        {
            fixture.CopyTo(outside);
        }
        if (MatchPrompt(frame, fixture, settings, chat).Detected)
            throw new InvalidOperationException("搜索区域之外的模板被误识别。");

        foreach (var row in new[] { 400, 470, 540, 610 })
        {
            using var target = new Mat(frame, new Rect(1100, row, fixture.Width, fixture.Height));
            fixture.CopyTo(target);
        }
        if (!MatchPrompt(frame, fixture, settings, chat).Detected)
            throw new InvalidOperationException("多个 F 提示中未找到匹配项。");

        frame.SetTo(Scalar.Black);
        using (var target = new Mat(frame, new Rect(1100, 400, fixture.Width, fixture.Height)))
            fixture.CopyTo(target);
        for (var row = 399; row < 404; row++)
        {
            for (var column = -1; column <= 285; column++)
                frame.Set(row, 1215 + column, (byte)Math.Clamp(255 - column * 255 / 284, 0, 255));
        }
        if (!MatchPrompt(frame, fixture, settings, chat).IsTransitioning)
            throw new InvalidOperationException("拾取列表动画判断未生效。");

        Console.WriteLine("模板命中、缩放、宽屏、L 键与图标排除检查通过。");
        return 0;
    }

    if (args is not [var framePath, var templatePath])
        throw new ArgumentException("用法：BetterFI.Mac.Recognition <截图 PNG> <F 键模板 PNG>");

    using var screenshot = LoadGrayImage(framePath);
    using var template = LoadGrayImage(templatePath);
    Console.WriteLine(JsonSerializer.Serialize(MatchPrompt(screenshot, template), new JsonSerializerOptions(JsonSerializerDefaults.Web)));
    return 0;
}
catch (Exception exception)
{
    Console.Error.WriteLine(exception.Message);
    return 1;
}
finally
{
    // 各模式先释放会话。退出前统一释放 ONNX 环境，避免原生图标与世界识别库析构顺序冲突。
    if (OrtEnv.IsCreated)
        OrtEnv.Instance().Dispose();
}

/// <summary>以 Windows 拾取任务的 1080P 搜索区域和默认阈值检查 F 键提示。</summary>
static PromptMatch MatchPrompt(Mat screenshot, Mat template, Mat? settingsTemplate = null, Mat? chatTemplate = null,
    Mat? lTemplate = null)
{
    var aspect = screenshot.Width / (double)screenshot.Height;
    if (screenshot.Width < 800 || screenshot.Height < 450 || aspect is < 1.249 or > 3.601)
        throw new ArgumentException($"游戏画面尺寸超出识别范围：{screenshot.Width} × {screenshot.Height}。");

    var resize = Math.Min(1080d / screenshot.Height, 1);
    var size = new Size((int)Math.Round(screenshot.Width * resize), (int)Math.Round(screenshot.Height * resize));
    if (resize == 1)
        return MatchPromptRegion(screenshot, size, default, 1, 1, template, settingsTemplate, chatTemplate, lTemplate);

    using var referenceFrame = new Mat();
    Cv2.Resize(screenshot, referenceFrame, size, interpolation: InterpolationFlags.Area);
    return MatchPromptRegion(referenceFrame, size, default, screenshot.Width / (double)size.Width,
        screenshot.Height / (double)size.Height, template, settingsTemplate, chatTemplate, lTemplate);
}

/// <summary>用局部灰度图匹配提示，并将局部坐标换算回完整截图坐标。</summary>
static PromptMatch MatchPromptRegion(Mat frame, Size referenceSize, Point origin, double imageScaleX,
    double imageScaleY, Mat template, Mat? settingsTemplate, Mat? chatTemplate, Mat? lTemplate = null,
    bool scrollVisible = false, PromptTransitionState? transitionState = null)
{
    var scale = referenceSize.Height / 1080d;
    var region = new Rect((int)(referenceSize.Width / 2d + 105 * scale) - origin.X, (int)(315 * scale) - origin.Y,
        (int)(110 * scale), (int)(460 * scale));
    using var searchArea = new Mat(frame, region);
    var position = default(Point);
    var score = double.NegativeInfinity;
    var promptHeight = 0;
    using var resizedTemplate = new Mat();
    foreach (var factor in new[] { 1d, 0.9d, 1.1d })
    {
        Cv2.Resize(template, resizedTemplate, default, scale * factor, scale * factor, InterpolationFlags.Linear);
        var (location, candidateScore) = TemplateMatchHelper.MatchTemplate(searchArea, resizedTemplate, TemplateMatchModes.CCoeffNormed);
        if (double.IsFinite(candidateScore) && candidateScore > score)
        {
            (position, score) = (location, candidateScore);
            promptHeight = resizedTemplate.Height;
        }
    }

    var confidence = double.IsFinite(score) ? Math.Clamp(score, -1, 1) : 0;
    var detected = confidence >= 0.8;
    var promptPoint = position + region.Location;
    var transitioning = false;
    if (detected)
    {
        var candidate = IsPickListTransitioning(frame, promptPoint, scale);
        transitioning = transitionState is null
            ? candidate
            : transitionState.Update(frame, promptPoint, scale, candidate);
    }
    else
    {
        transitionState?.Reset();
    }
    var excludedIcon = detected && HasNonPickIcon(frame, promptPoint, promptHeight,
        scale, settingsTemplate, chatTemplate);
    var lKeyPresent = detected && HasLKey(frame, referenceSize, origin, scale, lTemplate);
    var promptX = promptPoint.X + origin.X;
    var promptY = promptPoint.Y + origin.Y;
    // PlayCover 的 F 提示与名称间距略小于 Windows，起点前移可避免首字被裁掉。
    var textX = promptX + 96 * scale;
    var textWidth = 304 * scale;
    return new PromptMatch(detected, confidence,
        (int)Math.Round(promptX * imageScaleX), (int)Math.Round(promptY * imageScaleY),
        (int)Math.Round(textX * imageScaleX), (int)Math.Round(promptY * imageScaleY),
        Math.Max(1, (int)Math.Round(textWidth * imageScaleX)),
        Math.Max(1, (int)Math.Round(promptHeight * imageScaleY)), transitioning, excludedIcon,
        lKeyPresent, !detected && scrollVisible);
}

/// <summary>检查右缘 L 键模板，千星奇遇等场景不应触发拾取。</summary>
static bool HasLKey(Mat frame, Size referenceSize, Point origin, double scale, Mat? template)
{
    if (template is null || template.Empty())
        return false;

    var fullRect = new Rect(
        (int)(referenceSize.Width - 110 * scale),
        (int)(550 * scale),
        (int)(70 * scale),
        (int)(100 * scale));
    var localRect = new Rect(fullRect.X - origin.X, fullRect.Y - origin.Y, fullRect.Width, fullRect.Height);
    localRect.Intersect(new Rect(0, 0, frame.Width, frame.Height));
    if (localRect.Width <= 0 || localRect.Height <= 0)
        return false;

    using var l = new Mat();
    Cv2.Resize(template, l, default, scale, scale, InterpolationFlags.Area);
    if (l.Width > localRect.Width || l.Height > localRect.Height)
        return false;
    using var area = new Mat(frame, localRect);
    var (_, score) = TemplateMatchHelper.MatchTemplate(area, l, TemplateMatchModes.CCoeffNormed);
    return double.IsFinite(score) && score >= 0.8;
}

/// <summary>检查 F 与物品名称之间的图标，识别对话和设置类交互。</summary>
static bool HasNonPickIcon(Mat frame, Point prompt, int promptHeight, double scale,
    Mat? settingsTemplate, Mat? chatTemplate)
{
    var padding = (int)Math.Ceiling(4 * scale);
    var left = Math.Max(0, prompt.X + (int)(60 * scale) - padding);
    var right = Math.Min(frame.Width, prompt.X + (int)(115 * scale) + padding);
    var top = Math.Max(0, prompt.Y - padding);
    var bottom = Math.Min(frame.Height, prompt.Y + promptHeight + padding);
    if (left >= right || top >= bottom)
        return false;

    using var iconArea = new Mat(frame, new Rect(left, top, right - left, bottom - top));
    return MatchesTemplate(iconArea, settingsTemplate, scale) || MatchesTemplate(iconArea, chatTemplate, scale);
}

/// <summary>在指定区域执行一次模板匹配，模板不存在时返回 false。</summary>
static bool MatchesTemplate(Mat source, Mat? template, double scale)
{
    if (template is null || template.Empty())
        return false;

    using var resized = new Mat();
    Cv2.Resize(template, resized, default, scale, scale, InterpolationFlags.Area);
    if (resized.Width > source.Width || resized.Height > source.Height)
        return false;
    var (_, score) = TemplateMatchHelper.MatchTemplate(source, resized, TemplateMatchModes.CCoeffNormed);
    return double.IsFinite(score) && score >= 0.8;
}

/// <summary>沿用 AutoPickTrigger 对文字区域顶部三行的 Sobel 梯度判断，跳过拾取中的动画。</summary>
static bool IsPickListTransitioning(Mat frame, Point prompt, double scale)
{
    var left = prompt.X + (int)(115 * scale);
    var width = (int)(285 * scale);
    if (left < 0 || left + width > frame.Width || prompt.Y < 0 || prompt.Y + 3 > frame.Height)
        return true;

    using var strip = new Mat(frame, new Rect(left, prompt.Y, width, 3));
    using var gradient = strip.Sobel(MatType.CV_32F, 1, 0);
    return gradient.Mean().Val0 < -3;
}

/// <summary>读取截图或模板，拒绝无法解码的文件。</summary>
static Mat LoadGrayImage(string path)
{
    var image = Cv2.ImRead(path, ImreadModes.Grayscale);
    if (!image.Empty())
        return image;

    image.Dispose();
    throw new IOException($"无法读取图像：{path}");
}

/// <summary>读取可选的图标模板，资源缺失时返回 null。</summary>
static Mat? LoadOptionalGrayImage(string path)
{
    if (!File.Exists(path))
        return null;
    var image = Cv2.ImRead(path, ImreadModes.Grayscale);
    return image.Empty() ? null : image;
}

/// <summary>
/// 保存上一帧名称顶部色带。只有梯度提示变化且画面确实变化时才视为列表动画，
/// 避免明亮静止背景每帧都阻止拾取。
/// </summary>
internal sealed class PromptTransitionState
{
    private byte[]? _previous;
    private int _x;
    private int _y;
    private int _width;
    private int _height;

    public void Reset()
    {
        _previous = null;
    }

    public bool Update(Mat frame, Point prompt, double scale, bool gradientCandidate)
    {
        if (!gradientCandidate)
        {
            Reset();
            return false;
        }

        var left = prompt.X + (int)(115 * scale);
        var width = (int)(285 * scale);
        var top = prompt.Y;
        var height = Math.Min(3, frame.Height - top);
        if (left < 0 || width <= 0 || top < 0 || height <= 0 || left + width > frame.Width)
        {
            Reset();
            return true;
        }

        using var strip = new Mat(frame, new Rect(left, top, width, height));
        using var contiguous = new Mat();
        strip.CopyTo(contiguous);
        contiguous.GetArray(out byte[] current);
        var sameLocation = _previous is not null && _x == left && _y == top
            && _width == width && _height == height;
        var samePixels = sameLocation && current.AsSpan().SequenceEqual(_previous);
        _previous = current;
        _x = left;
        _y = top;
        _width = width;
        _height = height;

        // 第一帧没有基线时先等一帧；相同画面后续返回稳定。
        return !samePixels;
    }
}

/// <summary>输出可供 macOS 客户端解析的识别结果，坐标使用原截图像素。</summary>
internal readonly record struct PromptMatch(bool Detected, double Score, int X, int Y,
    int TextX, int TextY, int TextWidth, int TextHeight, bool IsTransitioning, bool IsExcludedIcon,
    bool IsLKeyPresent, bool RequiresScroll, string Text = "", float Confidence = 0,
    int MatchMilliseconds = 0, int NameMilliseconds = 0, bool NameAttempted = false, string NameEngine = "",
    bool? NameHasVisibleText = null);
