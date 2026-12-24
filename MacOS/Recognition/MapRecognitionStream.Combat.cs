using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>自动战斗复用地图识别器的模板、槽位和图像传输，不触发地图特征加载。</summary>
internal sealed partial class MapRecognitionStream
{
    /// <summary>首次检测敌人和掉落物时载入世界模型。</summary>
    private CombatWorldVision? _combatWorld;
    /// <summary>首次判定出战角色的爆发状态时载入图标分类器。</summary>
    private CombatBurstVision? _burstVision;

    /// <summary>让显示比例改变时的屏幕中心与原版红温特征参考坐标对齐。</summary>
    private static bool InspectSandroneOverheat(Mat frame)
    {
        var scale = Math.Min(frame.Width / 1920d, frame.Height / 1080d);
        var width = (int)Math.Round(1920 * scale);
        var height = (int)Math.Round(1080 * scale);
        if (width < 320 || height < 180)
            return false;
        var rectangle = new Rect((frame.Width - width) / 2, (frame.Height - height) / 2, width, height);
        using var crop = new Mat(frame, rectangle);
        using var normalized = new Mat();
        var reference = crop;
        if (width != 1920 || height != 1080)
        {
            Cv2.Resize(crop, normalized, new Size(1920, 1080), interpolation: InterpolationFlags.Linear);
            reference = normalized;
        }
        // 无纹理的暗场会与训练用的环形色相接近，先确认准星特征区有可见结构。
        using var aim = new Mat(reference, new Rect(1088, 510, 24, 68));
        Cv2.MeanStdDev(aim, out _, out var deviation);
        return Math.Max(deviation.Val0, Math.Max(deviation.Val1, deviation.Val2)) >= 2
            && SandroneOverheat.IsDetected(reference);
    }

    /// <summary>从原版模型资源包读取场上角色的爆发图标模型。</summary>
    private static string BurstModelPath() =>
        Path.Combine(AppContext.BaseDirectory, "SkillCooldown", "q_classify_sim.onnx");

    /// <summary>确认游戏 HUD 后才查找敌人，避免把菜单或剧情中的红色图形当成血条。</summary>
    private CombatUi InspectCombat(Mat frame)
    {
        using var gray = frame.CvtColor(ColorConversionCodes.BGR2GRAY);
        var scale = Math.Min(frame.Width / 1920d, 1d);
        var playable = FindIcon(gray, "paimon_menu", 0, 0, frame.Width / 4d, frame.Height / 4d,
                           scale, 0.82, false) is not null ||
                       FindIcon(gray, "in_domain", 0, 0, frame.Width / 4d, frame.Height / 4d,
                           scale, 0.82, false) is not null;
        // PlayCover 手柄界面可能使用放大、平移后的派蒙图标，沿用地图遮罩的多尺度检测。
        // 出现页面关闭按钮时跳过补测，避免在菜单中将背景识别成可操作场景。
        if (!playable && FindIcon(gray, "page_close_white", frame.Width - 130 * scale, 0,
                130 * scale, 110 * scale, scale, 0.85, false) is null)
            playable = FindTouchMiniMap(gray, scale) is not null;

        if (playable)
        {
            var experience = HasEliteExperience(frame, gray, scale);
            var target = FindCombatTarget(frame, scale, out var bounds);
            return new CombatUi(true, target, bounds, false, false, experience, IsSwimming(frame, scale), false);
        }

        // 原版以白块和黄色编队进度条同时出现确认可以换队。坐标以画面水平中心为基准。
        var x = frame.Width / 2d - 192 * scale;
        var y = (int)Math.Round(50 * scale);
        var white = frame.At<Vec3b>(y, (int)Math.Round(x));
        var yellow = frame.At<Vec3b>(y, (int)Math.Round(x + 22 * scale));
        var loading = white.Item0 >= 240 && white.Item1 >= 240 && white.Item2 >= 240 &&
                      yellow.Item0 <= 100 && yellow.Item1 >= 200 && yellow.Item2 >= 200;
        var party = !loading && FindIcon(gray, "party_btn_choose_view", 0, frame.Height * 0.65,
            frame.Width * 0.30, frame.Height * 0.35, scale, 0.83, false) is not null;
        var revive = !loading && !party && FindIcon(gray, "fight_confirm", frame.Width * 0.2, frame.Height * 0.42,
            frame.Width * 0.6, frame.Height * 0.49, scale, 0.86, false) is not null;
        return new CombatUi(false, null, null, loading, party, false, false, revive);
    }

    /// <summary>按原版模板和左侧经验值字样的特征色共同确认精英经验。</summary>
    private bool HasEliteExperience(Mat frame, Mat gray, double scale)
    {
        foreach (var name in new[] { "experience_57", "experience_58", "experience_60" })
        {
            var match = FindIcon(gray, name, frame.Width * 0.145, frame.Height * 0.5,
                frame.Width * 0.025, frame.Height * 0.22, scale, 0.90, true);
            if (match is null)
                continue;
            var template = GetUiTemplate(name);
            // FindIcon 返回模板中点。原版色样以模板左上角为基准向左取 147 个参考像素。
            var x = (int)Math.Round(match.X * frame.Width - Math.Round(template.Width * scale) / 2 - 147 * scale);
            var y = (int)Math.Round(match.Y * frame.Height - Math.Round(template.Height * scale) / 2);
            var radius = scale < 1 ? 1 : 0;
            var probe = new Rect(x - radius, y - radius, radius * 2 + 1, radius * 2 + 1)
                & new Rect(0, 0, frame.Width, frame.Height);
            if (probe.Width <= 0 || probe.Height <= 0)
                continue;
            using var pixels = new Mat(frame, probe);
            using var mask = new Mat();
            Cv2.InRange(pixels, new Scalar(200, 200, 150), new Scalar(255, 255, 200), mask);
            if (Cv2.CountNonZero(mask) > 0)
                return true;
        }
        return false;
    }

    /// <summary>战斗画面、敌方血条及编队探测的可见状态。</summary>
    private sealed record CombatUi(bool Playable, UiPoint? Target, UiRegion? TargetBounds, bool PartyLoading,
        bool PartyOpen, bool EliteExperience, bool Swimming, bool ReviveCandidate);

    /// <summary>归一化元素色命中的伤害数字框。</summary>
    private static UiRegion? FindCombatDamage(Mat frame)
    {
        var scale = Math.Min(frame.Width / 1920d, 1d);
        return CombatDamageVision.Find(frame, scale) is { } box
            ? new UiRegion(box.X / (double)frame.Width, box.Y / (double)frame.Height,
                box.Width / (double)frame.Width, box.Height / (double)frame.Height) : null;
    }

    /// <summary>识别右下角鼠标/游泳图标中，与原版一致的黄色区域。</summary>
    private static bool IsSwimming(Mat frame, double scale)
    {
        var rect = new Rect(frame.Width - (int)Math.Round(101 * scale), frame.Height - (int)Math.Round(55 * scale),
            Math.Max(1, (int)Math.Round(9 * scale)), Math.Max(1, (int)Math.Round(11 * scale)));
        rect &= new Rect(0, 0, frame.Width, frame.Height);
        if (rect.Width == 0 || rect.Height == 0)
            return false;
        using var crop = new Mat(frame, rect);
        using var mask = new Mat();
        Cv2.InRange(crop, new Scalar(39, 223, 242), new Scalar(44, 233, 255), mask);
        return Cv2.CountNonZero(mask) > 0;
    }

    /// <summary>运行原版世界模型，供战后拾取和真值检测使用。</summary>
    private CombatWorldVision.Detection[] FindCombatWorld(Mat frame)
    {
        _combatWorld ??= new CombatWorldVision(Path.Combine(AppContext.BaseDirectory, "MapModels", "bgi_world.onnx"));
        return _combatWorld.Detect(frame);
    }

    /// <summary>场上角色读取爆发图标，后台角色通过队伍栏的能量圆环判断。</summary>
    private object InspectCombatSkills(Mat frame)
    {
        var hud = SkillCooldown.Inspect(frame, identifyTeam: false, allowPartialParty: true);
        var scale = Math.Min(frame.Width / 1920d, 1d);
        var burstReady = new List<int>();
        for (var slot = 0; hud?.ActiveSlot is int active && slot < hud.SlotCount; slot++)
        {
            if (active == slot)
            {
                _burstVision ??= new CombatBurstVision(BurstModelPath());
                if (_burstVision.IsReady(frame))
                    burstReady.Add(slot + 1);
                continue;
            }
            var area = new Rect((int)(frame.Width - 336 * scale), (int)((216 + hud.SlotGap * slot + hud.OffsetY) * scale),
                (int)(64 * scale), (int)(84 * scale)) & new Rect(0, 0, frame.Width, frame.Height);
            if (area.Width < 10 || area.Height < 10)
                continue;
            using var crop = new Mat(frame, area);
            using var gray = crop.CvtColor(ColorConversionCodes.BGR2GRAY);
            var brightness = Cv2.Mean(gray).Val0;
            using var edges = new Mat();
            Cv2.Canny(gray, edges, brightness * 0.9, brightness * 2);
            if (Cv2.HoughCircles(edges, HoughModes.Gradient, 1.2, Math.Max(1, 20 * scale), 90, 25,
                Math.Max(1, (int)(25 * scale)), Math.Max(2, (int)(34 * scale))).Length > 0)
                burstReady.Add(slot + 1);
        }
        return new { ActiveSlot = hud?.ActiveSlot, BurstReady = burstReady, LowHealth = IsLowHealth(frame, scale) };
    }

    /// <summary>覆盖菜单中的假血条、战斗画面和编队进度条的正负样本。</summary>
    public static void CombatSelfTest(string mapAssetDirectory, string uiDirectory)
    {
        using var worker = new MapRecognitionStream(mapAssetDirectory, uiDirectory, "Teyvat", "SIFT");
        using var frame = new Mat(1200, 1920, MatType.CV_8UC3, Scalar.All(96));
        Cv2.Rectangle(frame, new Rect(918, 355, 80, 5), new Scalar(90, 90, 255), -1);
        if (worker.InspectCombat(frame) is not { Playable: false, Target: null, PartyLoading: false })
            throw new InvalidOperationException("非游戏画面中的红色条形误触发战斗。");
        var icon = worker.GetUiTemplate("paimon_menu");
        using var hud = new Mat(frame, new Rect(16, 20, icon.Width, icon.Height));
        Cv2.CvtColor(icon, hud, ColorConversionCodes.GRAY2BGR);
        if (worker.InspectCombat(frame) is not { Playable: true, Target: { } target } ||
            Math.Abs(target.X - 0.5) > 0.01)
            throw new InvalidOperationException("战斗画面中的血条坐标错误。");
        // 手柄界面没有数字槽位时，仍由主界面图标和敌人血条共同确认。
        using (var controller = frame.Clone())
        {
            using var top = new Mat(controller, new Rect(0, 0, 480, 300));
            top.SetTo(Scalar.All(96));
            using var largeIcon = icon.Resize(default, 1.25, 1.25, InterpolationFlags.Area);
            using var anchor = new Mat(controller, new Rect(35, 80, largeIcon.Width, largeIcon.Height));
            Cv2.CvtColor(largeIcon, anchor, ColorConversionCodes.GRAY2BGR);
            if (worker.InspectCombat(controller) is not { Playable: true, TargetBounds: not null })
                throw new InvalidOperationException("手柄画面中的放大派蒙和敌方血条识别失败。");
            var close = worker.GetUiTemplate("page_close_white");
            using var button = new Mat(controller, new Rect(1820, 16, close.Width, close.Height));
            Cv2.CvtColor(close, button, ColorConversionCodes.GRAY2BGR);
            if (worker.InspectCombat(controller).Playable)
                throw new InvalidOperationException("菜单中的放大派蒙不应启动战斗。");
        }
        frame.Set(1145, 1819, new Vec3b(41, 227, 249));
        if (!worker.InspectCombat(frame).Swimming)
            throw new InvalidOperationException("16:10 战斗画面中的游泳鼠标图标识别失败。");
        var experience = worker.GetUiTemplate("experience_57");
        using var number = new Mat(frame, new Rect(282, 730, experience.Width, experience.Height));
        Cv2.CvtColor(experience, number, ColorConversionCodes.GRAY2BGR);
        if (worker.InspectCombat(frame).EliteExperience)
            throw new InvalidOperationException("只有数字模板时误识别为精英经验。");
        using var label = new Mat(frame, new Rect(134, 729, 3, 3));
        label.SetTo(new Scalar(229, 232, 178));
        if (!worker.InspectCombat(frame).EliteExperience)
            throw new InvalidOperationException("16:10 精英经验的模板或特征色识别失败。");
        using var reduced = new Mat();
        Cv2.Resize(frame, reduced, new Size(1440, 900), interpolation: InterpolationFlags.Area);
        if (!worker.InspectCombat(reduced).EliteExperience)
            throw new InvalidOperationException("缩放后的精英经验特征色位置错误。");
        Cv2.PutText(frame, "40295", new Point(820, 465), HersheyFonts.HersheySimplex, 1.1, new Scalar(0, 155, 255), 3);
        if (FindCombatDamage(frame) is not { } damage || damage.X is < 0.4 or > 0.55)
            throw new InvalidOperationException("元素伤害数字色块坐标错误。");
        frame.SetTo(Scalar.All(96));
        frame.Set(50, 768, new Vec3b(250, 250, 250));
        if (worker.InspectCombat(frame).PartyLoading)
            throw new InvalidOperationException("缺少黄色进度条仍报告编队加载。");
        frame.Set(50, 790, new Vec3b(44, 235, 255));
        if (worker.InspectCombat(frame) is not { Playable: false, PartyLoading: true })
            throw new InvalidOperationException("未识别到有效的编队加载进度条。");
        Console.WriteLine("战斗 HUD、敌方血条和编队进度条校验通过。");
        CombatConditionSession.SelfTest();
        CombatBurstVision.SelfTest(BurstModelPath());
        using var aimFrame = new Mat(1080, 1920, MatType.CV_8UC3, Scalar.All(0));
        if (InspectSandroneOverheat(aimFrame) || InspectSandroneOverheat(frame))
            throw new InvalidOperationException("均匀暗场被误识别为桑多涅红温。");
        Cv2.Rectangle(aimFrame, new Rect(1094, 516, 3, 5), new Scalar(255, 0, 255), -1);
        Cv2.Rectangle(aimFrame, new Rect(1104, 562, 7, 14), new Scalar(43, 0, 255), -1);
        using var tallFrame = new Mat(1200, 1920, MatType.CV_8UC3, Scalar.All(0));
        using var content = new Mat(tallFrame, new Rect(0, 60, 1920, 1080));
        aimFrame.CopyTo(content);
        if (!InspectSandroneOverheat(aimFrame) || !InspectSandroneOverheat(tallFrame))
            throw new InvalidOperationException("桑多涅红温合成样本的 16:9 或 16:10 参考坐标错误。");
        using var blank = new Mat(800, 1280, MatType.CV_8UC3, Scalar.All(114));
        _ = worker.FindCombatWorld(blank);
        Console.WriteLine("原版世界 ONNX 模型前向推理通过。");
    }

}
