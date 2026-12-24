using System.Buffers.Binary;
using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Serialization;
using BetterGenshinImpact.Core.Recognition.OpenCv.TemplateMatch;
using BetterGenshinImpact.GameTask.Common.Map.MiniMap;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>为 macOS 路线执行提供小地图定位、镜头朝向、大地图范围和传送界面识别。</summary>
internal sealed partial class MapRecognitionStream : IDisposable
{
    private readonly string _root;
    private readonly string _uiDirectory;
    private readonly string _scene;
    private readonly string _fishModelPath;
    private MapFishingVision? _fish;
    private readonly string _method;
    private readonly Point2d _origin;
    private readonly double _miniScale;
    private readonly MiniMapPreprocessor _preprocessor = new();
    private readonly Dictionary<string, Mat> _uiTemplates = new();
    // 与 Windows QuickTeleportAssets 的候选传送图标一致。
    private static readonly string[] QuickTeleportIcons =
    [
        "TeleportWaypoint", "StatueOfTheSeven", "Domain", "Domain2", "ObsidianTotemPole",
        "PortableWaypoint", "Mansion", "SubSpaceWaypoint", "NodKraiMeetingPoint", "TabletOfTona",
        "MarkTransPointMoonTower", "SnezhnayaMeetingPoint", "StygianOnslaught", "TheCatsTail", "Train",
        "Novokitezhgrad"
    ];
    private MapFeatureMatcher? _miniFeatures;
    private MapFeatureMatcher[]? _undergroundFeatures;
    private MapFeatureMatcher? _bigFeatures;
    private MapTemplateMatcher? _templateMatcher;
    /// <summary>队伍和战技识别只在冷却提示进程首次收到对应命令时初始化。</summary>
    private SkillCooldownVision? _skillCooldown;
    private Point2f? _lastPosition;
    /// <summary>最近一次可信的遮罩位置和投影，仅用于同一画面范围内的地形跟踪。</summary>
    private MiniMapPose? _lastMiniMapPose;
    /// <summary>仅保留最近一次 SIFT 定位的实机画面，短时匹配时不累积漂移。</summary>
    private (MiniMapPose Pose, Mat Gray)? _miniMapReference;
    /// <summary>上次全图搜索完成的时刻，避免连续搜索拖住后续实时帧。</summary>
    private long? _lastMiniMapGlobalSearch;
    /// <summary>仅实时小地图低负载模式回收全图索引，独立路线任务保持原行为。</summary>
    private bool _economyMask;
    /// <summary>低负载模式下连续局部定位的起始时间，短暂过场不触发重建。</summary>
    private long? _localSince;
    /// <summary>回收索引后允许一次短时漏识，下一帧仍失败才重建。</summary>
    private bool _releasedGlobalIndex;
    /// <summary>全图索引已回收且局部识别失败，等待下一帧复核。</summary>
    private bool _pendingGlobalSearch;

    private MapRecognitionStream(string root, string uiDirectory, string scene, string method)
    {
        _scene = scene;
        _method = method;
        _root = Path.Combine(root, scene);
        _fishModelPath = Path.Combine(root, "..", "MapModels", "bgi_fish.onnx");
        _uiDirectory = uiDirectory;
        (_origin, _miniScale) = scene switch
        {
            "Teyvat" => (new Point2d(16384, 12288), 2d),
            "TheChasm" or "Enkanomiya" or "AncientSacredMountain" or "TempleOfSpace" => (new Point2d(2048, 2048), 1d),
            "SeaOfBygoneEras" => (new Point2d(6144, 3072), 1d),
            "MoonCanon" => (new Point2d(11264, 4096), 1d),
            _ => throw new ArgumentException($"未知地图：{scene}")
        };
        if (!Directory.Exists(_root))
            throw new DirectoryNotFoundException($"缺少地图资源：{scene}");
    }

    /// <summary>读取命令字节和图像帧，逐行返回 JSON，识别失败返回空值。</summary>
    public static int Run(string root, string uiDirectory, string scene, string method)
    {
        using var worker = new MapRecognitionStream(root, uiDirectory, scene, method);
        using var input = Console.OpenStandardInput();
        var header = new byte[4];
        // 同一进程复用一块接收缓冲，避免每帧在大对象堆重新分配 JPEG 数组。
        var buffer = Array.Empty<byte>();
        var options = new JsonSerializerOptions(JsonSerializerDefaults.Web);
        // 战斗历史仅保存在这条管道内，切换任务后不共享条件计时。
        CombatConditionSession? combatConditions = null;
        while (input.ReadByte() is var command && command >= 0)
        {
            input.ReadExactly(header);
            var length = BinaryPrimitives.ReadInt32LittleEndian(header);
            if (command == 15 && length == 0)
            {
                worker.PrepareMiniMapMask();
                Console.WriteLine("true");
                Console.Out.Flush();
                continue;
            }
            if (length is <= 0 or > 16_000_000)
                throw new ArgumentException("地图识别帧大小超出范围。");
            if (length > buffer.Length)
                buffer = new byte[Math.Min(16_000_000, Math.Max(length, buffer.Length * 2))];
            var bytes = buffer.AsSpan(0, length);
            input.ReadExactly(bytes);
            // 条件查询仅传递 JSON 状态，无需解码截图。
            if (command == 21)
            {
                combatConditions ??= new CombatConditionSession();
                Console.WriteLine(JsonSerializer.Serialize(combatConditions.Choose(bytes)));
                Console.Out.Flush();
                continue;
            }
            worker._economyMask = command is 18 or 19;
            // 低负载模式仅在识别到大地图后才请求整帧。其他命令保留原来的图像格式。
            using var image = command == 19 ? DecodeMaskStrips(bytes) : Cv2.ImDecode(bytes, ImreadModes.Color);
            if (image.Empty())
                throw new ArgumentException("无法解码地图识别帧。");
            var result = command switch
            {
                0 => worker.Locate(image, reset: false),
                1 => worker.FindMap(image),
                2 => worker.FindUi(image),
                3 => worker.Locate(image, reset: true),
                4 => worker.FindActionUi(image),
                5 => FindCombatTarget(image, Math.Min(image.Width / 1920d, 1d), out _),
                6 => worker.FindFishingUi(image),
                7 => worker.FindFish(image),
                8 => worker.ReadHeading(image),
                9 => worker.FindQuickTeleport(image),
                10 => worker.FindMapMask(image, showMiniMap: false),
                11 or 18 => worker.FindMapMask(image, showMiniMap: true),
                19 => worker.FindMaskInWindow(image, showMiniMap: true, locatePoints: true, partial: true),
                12 => worker.SkillCooldown.Inspect(image, identifyTeam: false),
                13 => worker.SkillCooldown.Inspect(image, identifyTeam: true),
                14 => worker.SkillCooldown.ReadNumber(image),
                16 => worker.FindMapMask(image, showMiniMap: true, locatePoints: false),
                17 => GuideMapMatcher.Match(image),
                // 5 保留路线点的单坐标返回，独立战斗使用单独的完整状态帧。
                20 => worker.InspectCombat(image),
                22 => worker.InspectCombatSkills(image),
                23 => worker.SkillCooldown.Inspect(image, identifyTeam: false, allowPartialParty: true),
                24 => worker.SkillCooldown.Inspect(image, identifyTeam: true, allowPartialParty: true),
                25 => worker.FindCombatWorld(image),
                26 => FindCombatDamage(image),
                27 => InspectSandroneOverheat(image),
                _ => throw new ArgumentException("未知地图识别命令。")
            };
            Console.WriteLine(JsonSerializer.Serialize(result, options));
            Console.Out.Flush();
        }
        return 0;
    }

    /// <summary>复用图像请求管道，不加载地图特征。</summary>
    private SkillCooldownVision SkillCooldown => _skillCooldown ??= new SkillCooldownVision(
        Path.Combine(_uiDirectory, "..", "SkillCooldown"), AppContext.BaseDirectory);

    /// <summary>先搜索上一帧位置，必要时重新全局定位。坐标统一转换成原版路线坐标。</summary>
    private object? Locate(Mat frame, bool reset)
    {
        if (reset)
            _lastPosition = null;
        using var normalized = GetMiniMap(frame);
        var (heading, confidence) = _preprocessor.PredictRotationWithConfidence(normalized);

        Point2f? position = null;
        if (_method == "TemplateMatch" && _scene is "Teyvat" or "TheChasm" or "Enkanomiya")
        {
            _templateMatcher ??= new MapTemplateMatcher(_root);
            var (template, mask) = _preprocessor.GetMiniMapAndMask(normalized);
            using (template)
            using (mask)
                position = _templateMatcher.Match(template, mask, _lastPosition);
        }

        if (position is null)
        {
            using var gray = new Mat();
            Cv2.CvtColor(normalized, gray, ColorConversionCodes.BGR2GRAY);
            using var roiMask = CreateMiniMapMask(gray.Size());
            var point = LastMiniMapFeaturePosition();
            using var ground = MatchMiniMapGround(gray, roiMask, point);
            if (ground is not null)
                position = ToMiniMapPosition(ground);
            else if (_scene is "SeaOfBygoneEras" or "AncientSacredMountain")
            {
                _undergroundFeatures ??= Directory.EnumerateFiles(_root, "*_-*_1024.webp").Order()
                    .Select(file => new MapFeatureMatcher(Path.ChangeExtension(file, null), file)).ToArray();
                foreach (var features in _undergroundFeatures)
                {
                    using var underground = features.Match(gray, roiMask, point, 0.25, 6)
                        ?? (point is null ? null : features.Match(gray, roiMask, null, 0.25, 6));
                    if (underground is null)
                        continue;
                    position = ToMiniMapPosition(underground);
                    break;
                }
            }
        }

        if (position is not { } found || !float.IsFinite(found.X) || !float.IsFinite(found.Y))
            return null;
        _lastPosition = found;
        return new { found.X, found.Y, Heading = float.IsFinite(heading) ? heading : 0, Confidence = float.IsFinite(confidence) ? confidence : 0 };
    }

    /// <summary>只读取朝向，适用于镜头位于没有可匹配地图贴图的区域。</summary>
    private object? ReadHeading(Mat frame)
    {
        using var minimap = GetMiniMap(frame);
        var (heading, confidence) = _preprocessor.PredictRotationWithConfidence(minimap);
        return float.IsFinite(heading) && confidence >= 0.2 ? heading : null;
    }

    /// <summary>使用原版左上角范围截取并归一化小地图。</summary>
    private static Mat GetMiniMap(Mat frame, Rect? area = null)
    {
        using var mini = new Mat(frame, area ?? GetMiniMapRect(frame));
        var normalized = new Mat();
        Cv2.Resize(mini, normalized, new Size(212, 212), interpolation: InterpolationFlags.Linear);
        return normalized;
    }

    /// <summary>小地图提取与遮罩绘制使用同一块像素区域。</summary>
    private static Rect GetMiniMapRect(Mat frame)
    {
        var scale = Math.Min(frame.Width / 1920d, 1d);
        return new Rect((int)Math.Round(62 * scale), (int)Math.Round(19 * scale),
            (int)Math.Round(212 * scale), (int)Math.Round(212 * scale));
    }

    /// <summary>排除小地图外缘控件和玩家箭头，只用地图底图定位。</summary>
    private static Mat CreateMiniMapMask(Size size, int outerRadius = 72, int innerRadius = 16)
    {
        var mask = new Mat(size, MatType.CV_8U, Scalar.Black);
        var center = new Point(size.Width / 2, size.Height / 2);
        Cv2.Circle(mask, center, outerRadius, Scalar.White, -1);
        Cv2.Circle(mask, center, innerRadius, Scalar.Black, -1);
        return mask;
    }

    /// <summary>将上一帧的游戏位置换回 SIFT 特征图坐标。</summary>
    private Point2f? LastMiniMapFeaturePosition() => _lastPosition is { } last
        ? new Point2f((float)((_origin.X - last.X) * _miniScale), (float)((_origin.Y - last.Y) * _miniScale))
        : null;

    /// <summary>优先匹配附近的特征，失败时搜索整张底图。</summary>
    private Mat? MatchMiniMapGround(Mat gray, Mat mask, Point2f? nearby, bool allowRotation = false, bool searchGlobalAfterMiss = true)
    {
        _miniFeatures ??= OpenFeatures(big: false);
        var projection = allowRotation ? MapFeatureMatcher.Projection.Rotating : MapFeatureMatcher.Projection.Homography;
        return _miniFeatures.Match(gray, mask, nearby, 0.25, 6, projection)
            ?? (nearby is null || !searchGlobalAfterMiss ? null : _miniFeatures.Match(gray, mask, null, 0.25, 6, projection));
    }

    /// <summary>将已按小地图中心估计的投影转换为路线坐标。</summary>
    private Point2f ToMiniMapPosition(Mat transform)
    {
        var center = MapFeatureMatcher.Project(transform, 106, 106);
        return new Point2f((float)(_origin.X - center.X / _miniScale), (float)(_origin.Y - center.Y / _miniScale));
    }

    /// <summary>用原版大地图特征计算截图左右和上下边界对应的游戏坐标。</summary>
    private object? FindMap(Mat frame)
    {
        var ui = FindUi(frame);
        if (ui.MapControl is null && ui.Close is null)
            return null;
        using var gray = frame.CvtColor(ColorConversionCodes.BGR2GRAY);
        return ProjectMap(gray);
    }

    /// <summary>从已确认的大地图灰度图定位四边，遮罩沿用控件检测时的转换结果。</summary>
    private object? ProjectMap(Mat gray, MapFeatureMatcher.Projection projection = MapFeatureMatcher.Projection.Homography)
    {
        var resize = _scene == "Teyvat" ? 0.25 : 0.65;
        using var query = new Mat();
        Cv2.Resize(gray, query, default, resize, resize, InterpolationFlags.Area);
        var features = _scene == "Teyvat" ? _bigFeatures ??= OpenFeatures(big: true) : _miniFeatures ??= OpenFeatures(big: false);
        using var transform = features.Match(query, null, null, 0.05, 45, projection);
        if (transform is null)
            return null;
        var centerX = query.Width / 2d;
        var centerY = query.Height / 2d;
        var topLeft = MapFeatureMatcher.Project(transform, 0, centerY);
        var bottomRight = MapFeatureMatcher.Project(transform, query.Width, centerY);
        var top = MapFeatureMatcher.Project(transform, centerX, 0);
        var bottom = MapFeatureMatcher.Project(transform, centerX, query.Height);
        var scale = _scene == "Teyvat" ? 0.25 : 1;
        var bounds = new { Left = _origin.X - topLeft.X / scale, Right = _origin.X - bottomRight.X / scale,
            Top = _origin.Y - top.Y / scale, Bottom = _origin.Y - bottom.Y / scale };
        if (!(new[] { bounds.Left, bounds.Right, bounds.Top, bounds.Bottom }).All(double.IsFinite)
            || bounds.Left <= bounds.Right || bounds.Top <= bounds.Bottom)
            return null;
        return bounds;
    }

    /// <summary>在靠近原版界面位置的区域匹配大地图、传送按钮和目标图标。</summary>
    private MapUi FindUi(Mat frame)
    {
        using var gray = new Mat();
        Cv2.CvtColor(frame, gray, ColorConversionCodes.BGR2GRAY);
        var s = Math.Min(frame.Width / 1920d, 1d);
        var w = frame.Width;
        var h = frame.Height;
        return new MapUi(
            FindMapControl(gray),
            FindIcon(gray, "MapCloseButton", w - 140 * s, 8 * s, 130 * s, 95 * s, s, 0.78, false),
            FindIcon(gray, "GoTeleport", w - 625 * s, h - 150 * s, 615 * s, 145 * s, s, 0.81, false),
            FindIcon(gray, "MapChoose", w - 560 * s, 0, 280 * s, 90 * s, s, 0.78, false),
            FindIcon(gray, "TeleportWaypoint", w - 665 * s, 70 * s, 655 * s, h - 170 * s, s, 0.87, false),
            FindIcon(gray, "MapUndergroundToGroundButton", w - 140 * s, 220 * s, 130 * s, 650 * s, s, 0.82, false));
    }

    /// <summary>只在大地图上识别直接传送按钮或已展开的候选列表。</summary>
    private QuickTeleportUi FindQuickTeleport(Mat frame)
    {
        using var normalized = NormalizeMapMaskFrame(frame);
        using var gray = normalized.CvtColor(ColorConversionCodes.BGR2GRAY);
        var (w, h, s) = (gray.Width, gray.Height, gray.Width / 1920d);
        if (FindMapControl(gray) is null)
            return new QuickTeleportUi(false, null, []);

        var teleport = FindIcon(gray, "GoTeleport", w - 500 * s, h - 120 * s, 160 * s, 115 * s, s, 0.85, false);
        if (teleport is not null
            || FindIcon(gray, "MapCloseButton", w - 114 * s, 12 * s, 72 * s, 72 * s, s, 0.83, false) is not null
            || FindIcon(gray, "MapChoose", w - 490 * s, 0, 122 * s, 78 * s, s, 0.83, false) is not null)
            return new QuickTeleportUi(true, teleport, []);

        return new QuickTeleportUi(true, null, FindTeleportLabels(gray, s));
    }

    /// <summary>使用原版地图控件和派蒙图标区分两种遮罩，其他界面返回空。</summary>
    private MapMaskUi FindMapMask(Mat frame, bool showMiniMap, bool locatePoints = true)
    {
        using var normalized = NormalizeMapMaskFrame(frame);
        using var windowGray = normalized.CvtColor(ColorConversionCodes.BGR2GRAY);
        return FindMaskInWindow(windowGray, showMiniMap, locatePoints, partial: false);
    }

    /// <summary>从左侧和顶部两张原比例图恢复控件区。只在原始宽度不超过 1920 时使用。</summary>
    private static Mat DecodeMaskStrips(ReadOnlySpan<byte> data)
    {
        if (data.Length < 6)
            throw new ArgumentException("缺少地图分区。");
        var split = BinaryPrimitives.ReadInt32LittleEndian(data);
        if (split <= 0 || split >= data.Length - 4)
            throw new ArgumentException("地图分区长度错误。");
        using var left = Cv2.ImDecode(data.Slice(4, split), ImreadModes.Color);
        using var top = Cv2.ImDecode(data[(4 + split)..], ImreadModes.Color);
        var w = top.Width;
        var h = left.Height;
        if (left.Empty() || top.Empty() || w is < 800 or > 1920 || h is < 450 or > 1440 ||
            left.Width < w / 3 || left.Width > w || top.Height < h / 10 + w / 16 || top.Height > h)
            throw new ArgumentException("地图分区尺寸错误。");

        // 先拼灰度图，未传输的区域不参与任何模板匹配或大地图投影。
        var gray = new Mat(h, w, MatType.CV_8UC1, Scalar.Black);
        using var header = new Mat(gray, new Rect(0, 0, w, top.Height));
        using var sidebar = new Mat(gray, new Rect(0, 0, left.Width, h));
        Cv2.CvtColor(top, header, ColorConversionCodes.BGR2GRAY);
        Cv2.CvtColor(left, sidebar, ColorConversionCodes.BGR2GRAY);
        return gray;
    }

    /// <summary>完整和分区画面共用标题栏识别、圆框定位及游戏坐标转换。</summary>
    private MapMaskUi FindMaskInWindow(Mat windowGray, bool showMiniMap, bool locatePoints, bool partial)
    {
        var top = MiniMapOverlayBounds.GameContentTop(windowGray);
        if (top == 0)
            return FindMapMaskInGame(windowGray, showMiniMap, locatePoints, partial);

        var area = new Rect(0, top, windowGray.Width, windowGray.Height - top);
        using var gray = new Mat(windowGray, area);
        var result = FindMapMaskInGame(gray, showMiniMap, locatePoints, partial);
        return result with { Content = new UiRegion(0, top / (double)windowGray.Height, 1, area.Height / (double)windowGray.Height) };
    }

    /// <summary>只在游戏画面内识别地图，标题栏位置由调用者投影回整帧。</summary>
    private MapMaskUi FindMapMaskInGame(Mat gray, bool showMiniMap, bool locatePoints, bool partial)
    {
        if (FindMapControl(gray) is not null || HasTouchMapControl(gray))
        {
            ResetMiniMapTracking(keepReference: showMiniMap);
            return new MapMaskUi(partial ? null : ProjectMap(gray, MapFeatureMatcher.Projection.AxisAligned), null, MapMaskStatus.BigMap);
        }
        if (!showMiniMap)
        {
            ResetMiniMapTracking();
            return new MapMaskUi(null, null, MapMaskStatus.Disabled);
        }

        var scale = gray.Width / 1920d;
        var mainHud = FindIcon(gray, "paimon_menu", 0, 0, 145 * scale, 130 * scale, scale, 0.82, false)
            ?? FindIcon(gray, "paimon_menu", 0, 0, gray.Width / 4d, gray.Height / 4d, scale, 0.82, false);
        var rect = GetMiniMapRect(gray);
        if (mainHud is null)
        {
            var pageClose = FindIcon(gray, "page_close_white", gray.Width - 130 * scale, 0, 130 * scale, 110 * scale, scale, 0.85, false);
            if (pageClose is not null)
            {
                ResetMiniMapTracking(keepReference: true);
                return new MapMaskUi(null, null, MapMaskStatus.OtherInterface);
            }

            // PlayCover 触屏布局的派蒙和圆框会一起放大、平移，不能沿用桌面版的固定裁剪区域。
            if (FindTouchMiniMap(gray, scale) is not { } touch)
                return new MapMaskUi(null, null, MapMaskStatus.MainHudNotFound);
            rect = touch;
        }

        // 方位和主播对齐只需要小地图圆框，即使当前地形没有收录在提瓦特底图中也能工作。
        if (rect.Width < 2 || rect.X < 0 || rect.Y < 0 || rect.Right > gray.Width || rect.Bottom > gray.Height)
            return new MapMaskUi(null, null, MapMaskStatus.MainHudNotFound);
        rect = MiniMapOverlayBounds.Locate(gray, rect);
        var hudArea = MiniMapArea(rect, gray.Size());
        if (!locatePoints)
            return new MapMaskUi(null, null, MapMaskStatus.MiniMapHud, HudArea: hudArea);

        var mini = FindMiniMapMask(gray, rect);
        var status = mini is null ? MapMaskStatus.TerrainNotFound
            : mini.Tracked ? MapMaskStatus.Tracked : MapMaskStatus.Located;
        return new MapMaskUi(null, mini, status, HudArea: hudArea);
    }

    /// <summary>只在左上角匹配不同触屏比例。由派蒙中心和相对距离估算圆框，再交给圆周检测微调。</summary>
    private Rect? FindTouchMiniMap(Mat gray, double scale)
    {
        // 窗口模式和全屏模式的安全区不同。以图标为基准计算偏移，避开对顶部黑边高度的假设。
        ReadOnlySpan<double> factors = [1.25, 1.15, 1.3, 1.2, 1.35, 1.4, 1.08, 0.92];
        foreach (var factor in factors)
        {
            var s = scale * factor;
            var menu = FindIcon(gray, "paimon_menu", 0, 0, 160 * scale, 215 * scale, s, 0.82, false);
            if (menu is null)
                continue;
            var side = (int)Math.Round(212 * s);
            return new Rect((int)Math.Round(menu.X * gray.Width + 6 * s),
                (int)Math.Round(menu.Y * gray.Height - 36 * s), side, side);
        }
        return null;
    }

    /// <summary>仅供地图遮罩识别触屏版左下角齿轮。点位仍需通过地图特征定位，不改变自动传送的点击条件。</summary>
    private bool HasTouchMapControl(Mat gray)
    {
        var scale = gray.Width / 1920d;
        ReadOnlySpan<double> factors = [1.7, 1.5, 1.3, 1.15, 1.6, 1.4, 1.8];
        foreach (var factor in factors)
        {
            if (FindIcon(gray, "MapSettingsButton", 0, gray.Height - 165 * scale, 165 * scale,
                    165 * scale, scale * factor, 0.85, false) is not null)
                return true;
        }
        return false;
    }

    /// <summary>离开主界面时暂停跟踪，返回后可以用当前小地图地形复核保留的参考帧。</summary>
    private void ResetMiniMapTracking(bool keepReference = false)
    {
        _lastMiniMapPose = null;
        _lastMiniMapGlobalSearch = null;
        _localSince = null;
        _pendingGlobalSearch = false;
        if (!keepReference)
        {
            _miniMapReference?.Gray.Dispose();
            _miniMapReference = null;
        }
    }

    /// <summary>在不占用任何实时画面的情况下准备小地图首次定位所需的索引。</summary>
    private void PrepareMiniMapMask()
    {
        (_miniFeatures ??= OpenFeatures(big: false)).PrepareGlobalSearch();
    }

    /// <summary>返回小地图的实际中心、朝向和可视范围，供浮窗对齐标点。</summary>
    private MiniMaskViewport? FindMiniMapMask(Mat frame, Rect rect)
    {
        using var normalized = GetMiniMap(frame, rect);
        using var terrainMask = CreateMiniMapMask(normalized.Size(), outerRadius: 86, innerRadius: 30);
        var frameSize = frame.Size();
        // 仅当视口、位置和全部小地图像素都未变化时复用最近一次直接匹配。
        // 每隔一段时间仍做精修，等待分层底图加载，不能用跟踪结果反复续期。
        if (_economyMask && _miniMapReference is { } reference && reference.Pose == _lastMiniMapPose
            && reference.Pose.Area == rect && reference.Pose.FrameSize == frameSize
            && _localSince is not null && Stopwatch.GetElapsedTime(reference.Pose.VerifiedAt).TotalMilliseconds < 400
            && Cv2.Norm(normalized, reference.Gray, NormTypes.L1) == 0)
            return StoreMiniMapViewport(reference.Pose, reference.Gray);

        var returningToMiniMap = _lastMiniMapPose is null && _miniMapReference is not null;
        if (returningToMiniMap && TrackMiniMapPose(normalized, terrainMask, rect, frameSize) is { } resumed)
            return StoreMiniMapViewport(resumed);

        using var mask = CreateMiniMapMask(normalized.Size());
        // 尝试附近地形，再决定是否让全图搜索占用识别进程。
        var nearby = LastMiniMapFeaturePosition();
        using var local = nearby is { } hint
            ? MatchMiniMapGround(normalized, mask, hint, allowRotation: true, searchGlobalAfterMiss: false)
            : null;
        var justSearched = _lastMiniMapGlobalSearch is { } lastSearch
            && Stopwatch.GetElapsedTime(lastSearch).TotalMilliseconds < 450;
        if (local is not null
            && ReadMiniMapPose(local, normalized, terrainMask, rect, frameSize, refine: !justSearched) is { } located)
        {
            _pendingGlobalSearch = false;
            _localSince ??= Stopwatch.GetTimestamp();
            if (_economyMask && !_releasedGlobalIndex && Stopwatch.GetElapsedTime(_localSince.Value).TotalSeconds >= 12)
            {
                _miniFeatures?.ReleaseGlobalSearch();
                _releasedGlobalIndex = true;
            }
            return StoreMiniMapViewport(located, normalized);
        }

        if (!returningToMiniMap && TrackMiniMapPose(normalized, terrainMask, rect, frameSize) is { } tracked)
            return StoreMiniMapViewport(tracked);

        if (justSearched || (_lastMiniMapPose is { } recent && Stopwatch.GetElapsedTime(recent.VerifiedAt).TotalMilliseconds < 200))
            return null;

        _localSince = null;
        if (_economyMask && _releasedGlobalIndex && !_pendingGlobalSearch)
        {
            _pendingGlobalSearch = true;
            return null;
        }
        _pendingGlobalSearch = false;
        _releasedGlobalIndex = false;
        using var global = MatchMiniMapGround(normalized, mask, null, allowRotation: true);
        // 先交付 SIFT 位置，让新帧有机会绘制，再按需加载精修用的分层底图。
        var found = global is null ? null : ReadMiniMapPose(global, normalized, terrainMask, rect, frameSize, refine: false);
        _lastMiniMapGlobalSearch = Stopwatch.GetTimestamp();
        // 提瓦特地表索引不含部分遗迹和建筑内部。分层候选在后台查找，当前帧仍可显示方位和主播。
        if (found is null && _scene == "Teyvat")
        {
            _templateMatcher ??= new MapTemplateMatcher(_root);
            if (_templateMatcher.MatchOverlayFloor(normalized, mask) is { } floor)
            {
                using var transform = floor.Transform;
                found = ReadMiniMapPose(transform, normalized, terrainMask, rect, frameSize, refine: false,
                    floor.Origin, floor.Scale);
            }
        }
        return found is { } pose ? StoreMiniMapViewport(pose, normalized) : null;
    }

    /// <summary>从 SIFT 变换读出世界坐标并尝试亚像素校正。</summary>
    private MiniMapPose? ReadMiniMapPose(Mat transform, Mat normalized, Mat terrainMask, Rect rect, Size frameSize,
        bool refine, Point2d? layerOrigin = null, double? layerScale = null)
    {
        // OpenCV 的整数坐标在像素中心，212 像素宽的裁剪区域的几何中心是 105.5。
        var middle = (normalized.Width - 1) / 2d;
        var sample = MapFeatureMatcher.Project(transform, middle, middle);
        // 各分层的原点和像素比例由本地地图清单定义，不与地表坐标混用。
        var origin = layerOrigin ?? _origin;
        var scale = layerScale ?? _miniScale;
        var center = new Point2d(origin.X - sample.X / scale, origin.Y - sample.Y / scale);
        var step = new Point2d(-transform.At<double>(0, 0) / scale, -transform.At<double>(1, 0) / scale);
        if (!double.IsFinite(center.X) || !double.IsFinite(center.Y) || !double.IsFinite(step.X) || !double.IsFinite(step.Y))
            return null;

        if (refine)
        {
            try
            {
                _templateMatcher ??= new MapTemplateMatcher(_root);
                center = _templateMatcher.RefineOverlayCenter(normalized, terrainMask, center, step, loadInBackground: true);
            }
            catch (OpenCVException)
            {
                // 底图无法用于复核时仍可绘制特征匹配得到的位置。
            }
        }
        return new MiniMapPose(center, step, rect, frameSize, normalized.Width, Stopwatch.GetTimestamp());
    }

    /// <summary>验证新帧地形后，才用上一笔位置和方向恢复定位。</summary>
    private MiniMapPose? TrackMiniMapPose(Mat normalized, Mat terrainMask, Rect rect, Size frameSize)
    {
        try
        {
            // 每次都直接与 SIFT 验证过的实机画面比较，因此连续跟踪不会累积误差。
            if (_miniMapReference is { } reference && reference.Pose.FrameSize == frameSize
                && AlignMiniMapPose(reference.Pose, rect) is { } aligned
                && MapTemplateMatcher.TrackOverlayFrame(normalized, terrainMask, reference.Gray, aligned.Scale, aligned.Offset) is { } offset)
            {
                var pose = aligned.Pose;
                var moved = OffsetMiniMapCenter(pose, offset);
                return pose with { Center = moved };
            }
            if (_lastMiniMapPose is not { } last || last.FrameSize != frameSize
                || Stopwatch.GetElapsedTime(last.VerifiedAt).TotalMilliseconds >= 900
                || AlignMiniMapPose(last, rect) is not { } seed)
                return null;

            var center = _templateMatcher?.TrackOverlayCenter(normalized, terrainMask,
                seed.Pose.Center, seed.Pose.Step, loadInBackground: true);
            return center is { } found ? seed.Pose with { Center = found } : null;
        }
        catch (OpenCVException)
        {
            return null;
        }
    }

    /// <summary>补偿圆边估计的小幅变化，让参考图和新的裁剪范围使用同一组坐标。</summary>
    private static (MiniMapPose Pose, double Scale, Point2d Offset)? AlignMiniMapPose(MiniMapPose pose, Rect rect)
    {
        var scale = rect.Width / (double)pose.Area.Width;
        var dx = (rect.X - pose.Area.X + (rect.Width - pose.Area.Width) / 2d) * pose.SampleSize / pose.Area.Width;
        var dy = (rect.Y - pose.Area.Y + (rect.Height - pose.Area.Height) / 2d) * pose.SampleSize / pose.Area.Width;
        if (Math.Abs(scale - 1) > 0.03 || double.Hypot(dx, dy) > 6)
            return null;

        var offset = new Point2d(dx, dy);
        var center = OffsetMiniMapCenter(pose, offset);
        var step = new Point2d(pose.Step.X * scale, pose.Step.Y * scale);
        return (pose with { Center = center, Step = step, Area = rect }, scale, offset);
    }

    /// <summary>将参考帧内的像素位移换算为旋转后的小地图世界坐标。</summary>
    private static Point2d OffsetMiniMapCenter(MiniMapPose pose, Point2d offset) =>
        new(pose.Center.X + offset.X * pose.Step.X - offset.Y * pose.Step.Y,
            pose.Center.Y + offset.X * pose.Step.Y + offset.Y * pose.Step.X);

    /// <summary>发布当前帧的变换，并留下下一帧局部定位的已验证位置。</summary>
    private MiniMaskViewport StoreMiniMapViewport(MiniMapPose pose, Mat? reference = null)
    {
        if (reference is not null && !ReferenceEquals(reference, _miniMapReference?.Gray))
        {
            var gray = reference.Clone();
            _miniMapReference?.Gray.Dispose();
            _miniMapReference = (pose, gray);
        }
        _lastMiniMapPose = pose;
        _lastPosition = new Point2f((float)pose.Center.X, (float)pose.Center.Y);
        var right = new UiPoint(pose.Step.X * pose.SampleSize / 2, pose.Step.Y * pose.SampleSize / 2);
        var area = MiniMapArea(pose.Area, pose.FrameSize);
        return new MiniMaskViewport(new UiPoint(pose.Center.X, pose.Center.Y), right, area, Tracked: reference is null);
    }

    /// <summary>识别、地形对齐和绘制共用游戏内容内的归一化圆框。</summary>
    private static UiRegion MiniMapArea(Rect rect, Size frame) =>
        new(rect.X / (double)frame.Width, rect.Y / (double)frame.Height,
            rect.Width / (double)frame.Width, rect.Height / (double)frame.Height);

    /// <summary>按比例缩放原生像素，传送和遮罩都用 1920 像素宽的基准。</summary>
    private static Mat NormalizeMapMaskFrame(Mat frame)
    {
        const int referenceWidth = 1920;
        if (frame.Width <= referenceWidth)
            return new Mat(frame, new Rect(0, 0, frame.Width, frame.Height));
        var normalized = new Mat();
        var height = (int)Math.Round(frame.Height * (referenceWidth / (double)frame.Width));
        Cv2.Resize(frame, normalized, new Size(referenceWidth, height), interpolation: InterpolationFlags.Area);
        return normalized;
    }

    /// <summary>按图标轮廓判断大地图，防止背景纯色造成掩膜匹配误报。</summary>
    private UiPoint? FindMapControl(Mat gray)
    {
        var s = Math.Min(gray.Width / 1920d, 1d);
        // 使用 0.68.0 的控件范围，设置按钮从底边定位。PlayCover 高窗口的按钮有少量向左上偏移。
        var inset = gray.Height * 16 > gray.Width * 9 ? 10 * s : 0;
        return FindIcon(gray, "MapScaleButton", 35 * s - inset, 440 * s, 35 * s + inset, 200 * s, s, 0.79, false)
            ?? FindIcon(gray, "MapSettingsButton", 33 * s - inset, gray.Height - 84 * s - inset,
                48 * s + inset, 48 * s + inset, s, 0.85, false);
    }

    /// <summary>将候选图标右方的文字区域按从上到下的顺序交给 OCR。</summary>
    private IReadOnlyList<UiRegion> FindTeleportLabels(Mat gray, double scale)
    {
        var s = scale;
        var bounds = new Rect(0, 0, gray.Width, gray.Height);
        var icons = new Rect(gray.Width - (int)(650 * s), (int)(100 * s),
            (int)(50 * s), gray.Height - (int)(200 * s)) & bounds;
        if (icons.Width < 2 || icons.Height < 2)
            return [];
        using var search = new Mat(gray, icons);
        using var resized = new Mat();
        using var scores = new Mat();
        var matches = new List<(Rect Icon, double Score)>();
        foreach (var name in QuickTeleportIcons)
        {
            var template = GetUiTemplate(name);
            if (template.Empty())
                continue;
            Cv2.Resize(template, resized, default, s, s, InterpolationFlags.Area);
            if (resized.Width > search.Width || resized.Height > search.Height)
                continue;
            Cv2.MatchTemplate(search, resized, scores, TemplateMatchModes.CCoeffNormed);
            for (var attempt = 0; attempt < 16; attempt++)
            {
                Cv2.MinMaxLoc(scores, out _, out var score, out _, out var position);
                if (score < 0.80 || !double.IsFinite(score))
                    break;
                matches.Add((new Rect(icons.X + position.X, icons.Y + position.Y, resized.Width, resized.Height), score));
                var top = Math.Max(0, position.Y - resized.Height / 2);
                var bottom = Math.Min(scores.Height, position.Y + resized.Height / 2 + 1);
                using var row = scores.RowRange(top, bottom);
                row.SetTo(Scalar.All(-1));
            }
        }

        var rows = new List<Rect>();
        foreach (var (icon, _) in matches.OrderByDescending(match => match.Score))
        {
            if (rows.All(row => Math.Abs(MidY(row) - MidY(icon)) > 18 * s))
                rows.Add(icon);
        }
        return rows.OrderBy(MidY).Take(16).Select(icon =>
        {
            var label = new Rect(icon.Right, icon.Y - (int)(8 * s), (int)(200 * s), icon.Height + (int)(16 * s)) & bounds;
            return new UiRegion(label.X / (double)gray.Width, label.Y / (double)gray.Height,
                label.Width / (double)gray.Width, label.Height / (double)gray.Height);
        }).ToArray();
    }

    /// <summary>候选图标用中心行去重，不受图标本身的高矮影响。</summary>
    private static double MidY(Rect icon) => icon.Y + icon.Height / 2d;

    /// <summary>使用原版菜单、确认和加载模板核验带界面跳转的路线动作。</summary>
    private object FindActionUi(Mat frame)
    {
        using var gray = new Mat();
        Cv2.CvtColor(frame, gray, ColorConversionCodes.BGR2GRAY);
        var scale = Math.Min(frame.Width / 1920d, 1d);
        var w = frame.Width;
        var h = frame.Height;
        return new
        {
            Main = FindIcon(gray, "paimon_menu", 0, 0, 95 * scale, 105 * scale, scale, 0.82, false),
            Menu = FindIcon(gray, "menu_bag", 0, 0, w / 2d, h, scale, 0.84, false),
            Close = FindIcon(gray, "page_close_white", w - 130 * scale, 0, 130 * scale, 110 * scale, scale, 0.85, false),
            ExitConfirm = FindIcon(gray, "confirm", w * 0.48, h * 0.43, w * 0.50, h * 0.54, scale, 0.84, false),
            EnterGame = FindIcon(gray, "exit_welcome", 0, h * 0.5, w, h * 0.5, scale, 0.86, false),
            Wonderland = FindIcon(gray, "wonderland_close", w * 0.68, 0, w * 0.32, h * 0.3, scale, 0.86, false),
            Confirm = FindIcon(gray, "btn_black_confirm", w * 0.35, h * 0.36, w * 0.64, h * 0.63, scale, 0.85, false),
            BackToTeyvat = FindIcon(gray, "btn_back_teyvat", 0, h * 0.5, w * 0.65, h * 0.5, scale, 0.85, false),
            PartyChoose = FindIcon(gray, "party_btn_choose_view", 0, h * 0.65, w * 0.30, h * 0.35, scale, 0.83, false),
            PartyList = FindIcon(gray, "party_btn_delete", w * 0.25, h - 125 * scale, w * 0.5, 125 * scale, scale, 0.86, false),
            PartyListConfirm = FindIcon(gray, "btn_white_confirm", 0, h * 0.70, w * 0.25, h * 0.30, scale, 0.85, false),
            PartyApply = FindIcon(gray, "btn_white_confirm", w * 0.75, h * 0.70, w * 0.25, h * 0.30, scale, 0.85, false),
            LowHealth = IsLowHealth(frame, scale)
        };
    }

    /// <summary>在底部血条位置按原版红色范围判断当前角色是否低血量。</summary>
    private static bool IsLowHealth(Mat frame, double scale)
    {
        var x = (int)Math.Round(frame.Width / 2d - 152 * scale);
        var y = (int)Math.Round(frame.Height - 70 * scale);
        using var region = new Mat(frame, new Rect(Math.Max(0, x - 9), Math.Max(0, y - 3), 18, 7));
        using var mask = new Mat();
        Cv2.InRange(region, new Scalar(74, 74, 237), new Scalar(107, 107, 255), mask);
        return Cv2.CountNonZero(mask) >= 11;
    }

    /// <summary>在原版血条搜索区域提取连续的红色色带。</summary>
    private static UiPoint? FindCombatTarget(Mat frame, double s, out UiRegion? bounds)
    {
        bounds = null;
        var rect = new Rect((int)(200 * s), 0, (int)(1300 * s), Math.Min((int)(900 * s), frame.Height));
        if (rect.Width <= 0 || rect.Height <= 0)
            return null;
        using var crop = new Mat(frame, rect);
        using var mask = new Mat();
        Cv2.InRange(crop, new Scalar(78, 78, 237), new Scalar(105, 105, 255), mask);
        using var labels = new Mat();
        using var stats = new Mat();
        using var centroids = new Mat();
        var count = Cv2.ConnectedComponentsWithStats(mask, labels, stats, centroids,
            PixelConnectivity.Connectivity4, MatType.CV_32S);
        UiPoint? nearest = null;
        var distance = double.PositiveInfinity;
        for (var i = 1; i < count; i++)
        {
            var width = stats.At<int>(i, 2);
            var height = stats.At<int>(i, 3);
            if (width < 18 * s || height < 2 * s || height > 15 * s || width < height * 5)
                continue;

            var point = new UiPoint((rect.X + centroids.At<double>(i, 0)) / frame.Width,
                                   centroids.At<double>(i, 1) / frame.Height);
            if (Math.Abs(point.X - 0.5) < distance)
            {
                nearest = point;
                bounds = new UiRegion((rect.X + stats.At<int>(i, 0)) / (double)frame.Width,
                    stats.At<int>(i, 1) / (double)frame.Height, width / (double)frame.Width, height / (double)frame.Height);
                distance = Math.Abs(point.X - 0.5);
            }
        }
        return nearest;
    }

    /// <summary>检查鱼饵与抛竿界面，同时给出拉条所需的鼠标方向。</summary>
    private object FindFishingUi(Mat frame)
    {
        using var gray = new Mat();
        Cv2.CvtColor(frame, gray, ColorConversionCodes.BGR2GRAY);
        var s = Math.Min(frame.Width / 1920d, 1d);
        var w = frame.Width;
        var h = frame.Height;
        var exit = FindIcon(gray, "exit_fishing", w - 150 * s, h - 160 * s, 150 * s, 160 * s, s, 0.8, false);
        return new
        {
            Exit = exit,
            Bait = FindIcon(gray, "switch_bait", w * 0.5, h * 0.75, w * 0.5, h * 0.25, s, 0.76, false),
            Wait = FindIcon(gray, "wait_bite", w * 0.75, h * 0.5, w * 0.25, h * 0.5, s, 0.76, false),
            Lift = FindIcon(gray, "lift_rod", w * 0.75, h * 0.5, w * 0.25, h * 0.5, s, 0.77, false),
            Confirm = FindIcon(gray, "btn_white_confirm", w * 0.35, h * 0.55, w * 0.65, h * 0.45, s, 0.83, false),
            BaitCards = MapFishingVision.GetBaitCenters(gray),
            Reel = exit is null ? null : MapFishingVision.ShouldHold(frame)
        };
    }

    /// <summary>使用原版鱼类模型识别鱼群和鱼饵落点。</summary>
    private object FindFish(Mat frame)
    {
        _fish ??= new MapFishingVision(_fishModelPath);
        return _fish.Recognize(frame);
    }

    /// <summary>返回匹配图标中心的归一化位置，供 macOS 将截图映射到窗口坐标。</summary>
    private UiPoint? FindIcon(Mat frame, string name, double x, double y, double width, double height,
        double scale, double threshold, bool masked)
    {
        var region = new Rect((int)x, (int)y, (int)width, (int)height) & new Rect(0, 0, frame.Width, frame.Height);
        var template = GetUiTemplate(name);
        if (template.Empty())
            return null;

        using var resized = new Mat();
        Cv2.Resize(template, resized, default, scale, scale, InterpolationFlags.Area);
        if (region.Width < resized.Width || region.Height < resized.Height)
            return null;
        using var search = new Mat(frame, region);
        using var mask = new Mat();
        if (masked)
            Cv2.Threshold(resized, mask, 1, 255, ThresholdTypes.Binary);
        var method = masked ? TemplateMatchModes.CCorrNormed : TemplateMatchModes.CCoeffNormed;
        var (point, value) = TemplateMatchHelper.MatchTemplate(search, resized, method, masked ? mask : null);
        if (!double.IsFinite(value) || value < threshold)
            return null;
        return new UiPoint((region.X + point.X + resized.Width / 2d) / frame.Width,
            (region.Y + point.Y + resized.Height / 2d) / frame.Height);
    }

    /// <summary>在同一识别进程内复用原版灰度模板。</summary>
    private Mat GetUiTemplate(string name)
    {
        if (!_uiTemplates.TryGetValue(name, out var template))
        {
            template = Cv2.ImRead(Path.Combine(_uiDirectory, name + ".png"), ImreadModes.Grayscale);
            _uiTemplates.Add(name, template);
        }
        return template;
    }

    /// <summary>打开当前地图的原版特征资源。</summary>
    private MapFeatureMatcher OpenFeatures(bool big)
    {
        var size = _scene == "Teyvat" ? (big ? 256 : 2048) : 1024;
        var prefix = Path.Combine(_root, $"{_scene}_0_{size}");
        var image = File.Exists(prefix + ".png") ? prefix + ".png" : null;
        return new MapFeatureMatcher(prefix, image);
    }

    /// <summary>用地图资源本身截取一块作为夹具，验证原生库与原版坐标能配合使用。</summary>
    public static void SelfTest(string mapAssetDirectory)
    {
        var prefix = Path.Combine(mapAssetDirectory, "Teyvat", "Teyvat_0_256");
        using var map = Cv2.ImRead(prefix + ".png", ImreadModes.Grayscale);
        using var features = new MapFeatureMatcher(prefix, prefix + ".png");
        var area = new Rect(4200, 2350, 400, 300);
        using var query = new Mat(map, area);
        using var transform = features.Match(query, null, new Point2f(4400, 2500), 0.9, 1.1)
            ?? throw new InvalidOperationException("原版地图特征校验未找到位置。");
        var result = MapFeatureMatcher.Project(transform, 200, 150);
        if (Math.Abs(result.X - 4400) > 2 || Math.Abs(result.Y - 2500) > 2)
            throw new InvalidOperationException($"原版地图特征坐标错误：{result}");
        Console.WriteLine("原版提瓦特地图 SIFT 特征与坐标校验通过。");
        using var globalTransform = features.Match(query, null, null, 0.9, 1.1)
            ?? throw new InvalidOperationException("原版地图全局定位校验未找到位置。");
        var global = MapFeatureMatcher.Project(globalTransform, 200, 150);
        if (Math.Abs(global.X - result.X) > 2 || Math.Abs(global.Y - result.Y) > 2)
            throw new InvalidOperationException("地图全局和局部识别结果不一致。");
        CheckLayerResources(mapAssetDirectory);
        var model = Path.Combine(mapAssetDirectory, "..", "MapModels", "bgi_fish.onnx");
        using var fishing = new MapFishingVision(model);
        using var blank = new Mat(850, 1280, MatType.CV_8UC3, Scalar.All(114));
        _ = fishing.Recognize(blank);
        Console.WriteLine("原版鱼类 ONNX 模型前向推理通过。");
    }

    /// <summary>用打包模板检查地图门控、直传和候选排序，覆盖原生及缩小的 16:10 帧。</summary>
    public static void QuickTeleportSelfTest(string mapAssetDirectory, string uiDirectory)
    {
        using var worker = new MapRecognitionStream(mapAssetDirectory, uiDirectory, "Teyvat", "SIFT");
        foreach (var icon in QuickTeleportIcons)
        {
            if (worker.GetUiTemplate(icon).Empty())
                throw new InvalidOperationException($"缺少快速传送模板：{icon}");
        }

        using var frame = new Mat(1200, 1920, MatType.CV_8UC3, Scalar.All(96));
        Put("GoTeleport", 1464, 1112);
        if (worker.FindQuickTeleport(frame).InMap)
            throw new InvalidOperationException("地图外的传送按钮被误识别。");

        Put("MapSettingsButton", 31, 1110);
        using var scaled = new Mat();
        foreach (var size in new[] { new Size(1600, 1000), new Size(2880, 1800) })
        {
            Cv2.Resize(frame, scaled, size, interpolation: InterpolationFlags.Linear);
            var button = worker.FindQuickTeleport(scaled);
            if (!button.InMap || button.Teleport is not { } point
                || Math.Abs(point.X * 1920 - 1484.5) > 3 || Math.Abs(point.Y * 1200 - 1133) > 3)
                throw new InvalidOperationException($"16:10 帧中的传送按钮位置异常：{size}");
        }

        frame.SetTo(Scalar.All(96));
        Put("MapScaleButton", 34, 502);
        Put("Domain", 1278, 360);
        Put("TeleportWaypoint", 1278, 280);
        Put("Novokitezhgrad", 1273, 440);
        foreach (var size in new[] { new Size(1600, 1000), frame.Size() })
        {
            Cv2.Resize(frame, scaled, size, interpolation: InterpolationFlags.Linear);
            var list = worker.FindQuickTeleport(scaled);
            if (!list.InMap || list.Teleport is not null || list.Labels.Count != 3
                || Math.Abs(list.Labels[0].Y * 1200 - 272) > 3 || Math.Abs(list.Labels[1].Y * 1200 - 352) > 3
                || Math.Abs(list.Labels[2].Y * 1200 - 432) > 3)
                throw new InvalidOperationException($"含新基捷城的候选传送项文字区域或顺序异常：{size}");
        }

        Put("MapCloseButton", 1822, 22);
        if (worker.FindQuickTeleport(frame).Labels.Count != 0)
            throw new InvalidOperationException("未选中点位时不应识别候选。");

        // 16:9 下只接受新版控件区，避免旧版宽范围把场景装饰识别为地图。
        frame.SetTo(Scalar.All(96));
        using var wide = frame.RowRange(0, 1080);
        Put("MapScaleButton", 38, 401);
        if (worker.FindQuickTeleport(wide).InMap || worker.FindUi(wide).MapControl is not null)
            throw new InvalidOperationException("误命中了新版地图缩放按钮范围之外的图案。");
        Put("MapSettingsButton", 40, 1003);
        if (!worker.FindQuickTeleport(wide).InMap || worker.FindUi(wide).MapControl is null)
            throw new InvalidOperationException("快速传送和路线未能按底边识别地图设置按钮。");
        Console.WriteLine("快速传送地图门控、按钮坐标与候选排序校验通过。");

        // 按原版识别区域放置夹具，供缩放和候选排序检查共用。
        void Put(string name, int x, int y)
        {
            var template = worker.GetUiTemplate(name);
            using var target = new Mat(frame, new Rect(x, y, template.Width, template.Height));
            Cv2.CvtColor(template, target, ColorConversionCodes.GRAY2BGR);
        }
    }

    /// <summary>用原版蒙德底图回放不同角度和比例的小地图，验证绘制坐标及开关门控。</summary>
    public static void MapMaskSelfTest(string mapAssetDirectory, string uiDirectory)
    {
        using var worker = new MapRecognitionStream(mapAssetDirectory, uiDirectory, "Teyvat", "SIFT");
        using var city = Cv2.ImRead(Path.Combine(mapAssetDirectory, "Teyvat", "City_102_gray.webp"), ImreadModes.Grayscale);
        using var patch = new Mat(city, new Rect(city.Width / 2 - 106, city.Height / 2 - 106, 212, 212));
        using var frame = new Mat(1200, 1920, MatType.CV_8UC1, Scalar.All(96));
        using var output = new Mat(frame, GetMiniMapRect(frame));
        var icon = worker.GetUiTemplate("paimon_menu");
        using var header = new Mat(frame, new Rect(15, 21, icon.Width, icon.Height));
        icon.CopyTo(header);

        foreach (var (angle, zoom) in new[] { (0d, 1d), (37d, 0.85d), (90d, 1d) })
        {
            using var matrix = Cv2.GetRotationMatrix2D(new Point2f(106, 106), angle, zoom);
            Cv2.WarpAffine(patch, output, matrix, patch.Size(), InterpolationFlags.Linear);
            using var scaled = new Mat();
            Cv2.Resize(frame, scaled, new Size(1728, 1080), interpolation: InterpolationFlags.Area);
            using var color = scaled.CvtColor(ColorConversionCodes.GRAY2BGR);
            var mini = worker.FindMapMask(color, showMiniMap: true).Mini
                ?? throw new InvalidOperationException($"未定位旋转 {angle}° 的小地图。");
            var rotation = Math.Atan2(-mini.HalfWidth.Y, -mini.HalfWidth.X) * 180 / Math.PI;
            var radius = double.Hypot(mini.HalfWidth.X, mini.HalfWidth.Y);
            if (Math.Abs(mini.Center.X + 782) > 3 || Math.Abs(mini.Center.Y - 2276.5) > 3
                || Math.Abs(rotation - angle) > 4 || Math.Abs(radius - 106 / (3 * zoom)) > 3
                || Math.Abs(mini.Area.Width * scaled.Width - 191) > 0.01)
                throw new InvalidOperationException($"小地图投影与回放不一致：{mini}");
        }
        using var disabled = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (worker.FindMapMask(disabled, showMiniMap: false) is not { Mini: null, Status: MapMaskStatus.Disabled })
            throw new InvalidOperationException("小地图遮罩关闭时仍返回标点视口。");

        using var wideHeader = new Mat(frame, new Rect(160, 21, icon.Width, icon.Height));
        header.SetTo(Scalar.All(96));
        icon.CopyTo(wideHeader);
        using var movedMenu = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (worker.FindMapMask(movedMenu, showMiniMap: true).Status != MapMaskStatus.Located)
            throw new InvalidOperationException("派蒙图标移出窄搜索区后未重新定位。");
        wideHeader.SetTo(Scalar.All(96));
        icon.CopyTo(header);
        output.SetTo(Scalar.All(96));
        using var flatTerrain = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (worker.FindMapMask(flatTerrain, showMiniMap: true) is not { Status: MapMaskStatus.TerrainNotFound, HudArea: not null })
            throw new InvalidOperationException("主界面缺少地形特征时没有报告定位失败。");
        if (worker.FindMapMask(flatTerrain, showMiniMap: true, locatePoints: false)
            is not { Status: MapMaskStatus.MiniMapHud, Mini: null, HudArea: not null })
            throw new InvalidOperationException("未选择资源点时方位显示缺少小地图圆框。");
        header.SetTo(Scalar.All(96));
        using var noMenu = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (worker.FindMapMask(noMenu, showMiniMap: true) is not { Mini: null, Status: MapMaskStatus.MainHudNotFound })
            throw new InvalidOperationException("未检测到派蒙图标时没有报告主界面识别失败。");
        if (worker.FindMapMask(noMenu, showMiniMap: true, locatePoints: false).HudArea != null)
            throw new InvalidOperationException("离开主界面时仍在显示小地图方位。");
        var close = worker.GetUiTemplate("page_close_white");
        using var closeRegion = new Mat(frame, new Rect(frame.Width - close.Width - 18, 22, close.Width, close.Height));
        close.CopyTo(closeRegion);
        using var otherPage = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (worker.FindMapMask(otherPage, showMiniMap: true) is not { Mini: null, Status: MapMaskStatus.OtherInterface })
            throw new InvalidOperationException("菜单页未报告退出小地图场景。");
        worker.CheckMiniMapBounds(patch, icon);
        worker.CheckMiniMapWithTitleBar(patch, icon);
        worker.CheckTouchMapMask(patch, icon);
        MapTemplateMatcher.CheckOverlayFloor(worker._root);
        worker.CheckMiniMapTerrainRefinement();
        worker.CheckMiniMapTerrainTracking(icon);
        worker.CheckEconomyMask(patch, icon);
        GuideMapChecks.Run(city, mapAssetDirectory);
        Console.WriteLine("小地图遮罩识别、旋转、比例、裁剪、开关门控及主播相对位置校验通过。");
    }

    /// <summary>离线检查分区传输、全图索引回收后的局部查询与跨区重建，不依赖计时等待。</summary>
    private void CheckEconomyMask(Mat patch, Mat icon)
    {
        using var frame = new Mat(1080, 1920, MatType.CV_8UC1, Scalar.All(96));
        using var mini = new Mat(frame, GetMiniMapRect(frame));
        using var menu = new Mat(frame, new Rect(15, 21, icon.Width, icon.Height));
        patch.CopyTo(mini);
        icon.CopyTo(menu);
        _economyMask = true;
        ResetMiniMapTracking();
        _lastPosition = null;
        using var gray = Snapshot();
        var before = FindMaskInWindow(gray, true, true, partial: true).Mini
            ?? throw new InvalidOperationException("分区小地图首次定位失败。");
        _localSince = Stopwatch.GetTimestamp() - Stopwatch.Frequency * 13;
        _lastMiniMapGlobalSearch = null;
        _lastMiniMapPose = null;
        _miniMapReference?.Gray.Dispose();
        _miniMapReference = null;
        if (FindMaskInWindow(gray, true, true, partial: true).Mini == null || !_releasedGlobalIndex)
            throw new InvalidOperationException("局部定位稳定后未释放全图索引。");

        // 清除上一帧缓存但保留坐标，强制从压缩后的局部描述子匹配。
        ResetMiniMapTracking();
        var after = FindMaskInWindow(gray, true, true, partial: true).Mini;
        if (after == null || double.Hypot(before.Center.X - after.Center.X, before.Center.Y - after.Center.Y) > 2)
            throw new InvalidOperationException("全图索引回收后局部位置发生偏移。");
        ResetMiniMapTracking();
        _lastPosition = null;
        if (FindMaskInWindow(gray, true, true, partial: true).Mini != null ||
            FindMaskInWindow(gray, true, true, partial: true).Mini == null)
            throw new InvalidOperationException("连续失去局部位置后未恢复全图搜索。");
        var gear = GetUiTemplate("MapSettingsButton");
        using var control = new Mat(frame, new Rect(40, 1003, gear.Width, gear.Height));
        gear.CopyTo(control);
        using var map = Snapshot();
        if (FindMaskInWindow(map, true, true, partial: true) is not { Status: MapMaskStatus.BigMap, Map: null })
            throw new InvalidOperationException("大地图不能从缺少地形的分区图直接计算坐标。");
        _economyMask = false;
        Console.WriteLine("低负载分区、索引回收、局部坐标和全图重建校验通过。");

        // 与 Swift 相同的左侧全高、顶部全宽 JPEG 组合。
        Mat Snapshot()
        {
            using var left = frame.ColRange(0, 656);
            using var top = frame.RowRange(0, 244);
            var a = left.ImEncode(".jpg");
            var b = top.ImEncode(".jpg");
            var data = new byte[4 + a.Length + b.Length];
            BinaryPrimitives.WriteInt32LittleEndian(data, a.Length);
            a.CopyTo(data, 4);
            b.CopyTo(data, 4 + a.Length);
            return DecodeMaskStrips(data);
        }
    }

    /// <summary>近邻特征丢失时，应从当前帧恢复位置并拒绝无纹理或已经失效的旧姿态。</summary>
    private void CheckMiniMapTerrainTracking(Mat icon)
    {
        using var ground = Cv2.ImRead(Path.Combine(_root, "MapBack_2_gray.webp"), ImreadModes.Grayscale);
        var region = new Rect(3739, 2689, 212, 212);
        var expected = new Point2d(2318 - region.X - 105.5, 5120 - region.Y - 105.5);
        using var patch = new Mat(ground, region);
        using var rotated = new Mat();
        Cv2.Rotate(patch, rotated, RotateFlags.Rotate90Clockwise);

        using var frame = new Mat(1200, 1920, MatType.CV_8UC1, Scalar.All(96));
        var rect = GetMiniMapRect(frame);
        using var terrain = new Mat(frame, rect);
        using var header = new Mat(frame, new Rect(15, 21, icon.Width, icon.Height));
        icon.CopyTo(header);
        foreach (var (sample, step) in new[] { (patch, new Point2d(-1, 0)), (rotated, new Point2d(0, 1)) })
        {
            // 模拟局部特征搜索未返回结果，但上次验证的地形及方向仍可复用。
            _lastPosition = new Point2f(90_000, 90_000);
            _lastMiniMapPose = new MiniMapPose(new Point2d(expected.X + 4, expected.Y - 3), step,
                rect, frame.Size(), patch.Width, Stopwatch.GetTimestamp());
            sample.CopyTo(terrain);
            using var color = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
            var result = FindMapMask(color, showMiniMap: true);
            if (result is not { Status: MapMaskStatus.Tracked, Mini: { } mini }
                || double.Hypot(mini.Center.X - expected.X, mini.Center.Y - expected.Y) > 0.35
                || double.Hypot(mini.HalfWidth.X - 106 * step.X, mini.HalfWidth.Y - 106 * step.Y) > 0.01)
                throw new InvalidOperationException($"小地图漏识后的局部地形跟踪错误：{result}");
        }

        terrain.SetTo(Scalar.All(96));
        _lastPosition = new Point2f(90_000, 90_000);
        using var flat = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (FindMapMask(flat, showMiniMap: true) is not { Mini: null, Status: MapMaskStatus.TerrainNotFound })
            throw new InvalidOperationException("无纹理画面继续绘制了旧小地图位置。");

        patch.CopyTo(terrain);
        using var mask = CreateMiniMapMask(patch.Size(), outerRadius: 86, innerRadius: 30);
        using var shifted = new Mat(ground, new Rect(region.X + 4, region.Y - 3, region.Width, region.Height));
        if (MapTemplateMatcher.TrackOverlayFrame(shifted, mask, patch) is not { } offset
            || double.Hypot(offset.X - 4, offset.Y + 3) > 0.25)
            throw new InvalidOperationException("使用上一张实机画面跟踪时，未还原当前地形位移。");
        using var largerCrop = new Mat(ground, new Rect(region.X + 2, region.Y - 3, 216, 216));
        using var resized = new Mat();
        Cv2.Resize(largerCrop, resized, patch.Size(), interpolation: InterpolationFlags.Linear);
        if (MapTemplateMatcher.TrackOverlayFrame(resized, mask, patch, 216d / 212, new Point2d(4, -1)) is not { } motion
            || double.Hypot(motion.X, motion.Y) > 0.25)
            throw new InvalidOperationException("圆边轻微缩放或偏移被误算成玩家位置变化。");

        var verifiedAt = Stopwatch.GetTimestamp() - 10 * Stopwatch.Frequency;
        StoreMiniMapViewport(new MiniMapPose(expected, new Point2d(-1, 0), rect, frame.Size(), patch.Width, verifiedAt), patch);
        using var mapFrame = new Mat(frame.Size(), MatType.CV_8UC1, Scalar.All(96));
        var mapButton = GetUiTemplate("MapSettingsButton");
        using var mapButtonRegion = new Mat(mapFrame, new Rect(25, mapFrame.Height - 90, mapButton.Width, mapButton.Height));
        mapButton.CopyTo(mapButtonRegion);
        using var map = mapFrame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (FindMapMask(map, showMiniMap: true) is not { Status: MapMaskStatus.BigMap, Mini: null })
            throw new InvalidOperationException("进入大地图时没有暂停小地图遮罩。");
        mapButtonRegion.SetTo(Scalar.All(96));
        var closeButton = GetUiTemplate("page_close_white");
        using var closeRegion = new Mat(mapFrame, new Rect(mapFrame.Width - closeButton.Width - 18, 22, closeButton.Width, closeButton.Height));
        closeButton.CopyTo(closeRegion);
        using var closingMap = mapFrame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (FindMapMask(closingMap, showMiniMap: true) is not { Status: MapMaskStatus.OtherInterface, Mini: null })
            throw new InvalidOperationException("退图动画只剩关闭按钮时，仍返回了地图遮罩。");

        // 即使已超出旧姿态有效期、近邻特征不可用，回到同一片地形也能首帧复核位置。
        _lastPosition = new Point2f(90_000, 90_000);
        shifted.CopyTo(terrain);
        using var returned = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (FindMapMask(returned, showMiniMap: true) is not { Status: MapMaskStatus.Tracked, Mini: { } restored }
            || double.Hypot(restored.Center.X - (expected.X - 4), restored.Center.Y - (expected.Y + 3)) > 0.35)
            throw new InvalidOperationException("关闭大地图后的第一帧未按当前地形恢复小地图位置。");
        terrain.SetTo(Scalar.All(96));
        if (TrackMiniMapPose(terrain, mask, rect, frame.Size()) is not null)
            throw new InvalidOperationException("背景换成无纹理画面后仍沿用了地图切换前的位置。");
        patch.CopyTo(terrain);
        ResetMiniMapTracking();
        if (TrackMiniMapPose(terrain, mask, rect, frame.Size()) is not null)
            throw new InvalidOperationException("离开主界面后仍尝试复用旧小地图位置。");
        Console.WriteLine("小地图漏识恢复、旋转跟踪、大地图返回首帧复核和无纹理拒绝校验通过。");
    }

    /// <summary>标题栏计入帧高后，小地图仍按包括标题栏的坐标绘制。</summary>
    private void CheckMiniMapWithTitleBar(Mat patch, Mat icon)
    {
        const int width = 1920;
        const int height = 1200;
        const int title = 54;
        foreach (var gray in new[] { 247, 38 })
        {
            using var frame = new Mat(height + title, width, MatType.CV_8UC1, Scalar.All(gray));
            using var game = new Mat(frame, new Rect(0, title, width, height));
            game.SetTo(Scalar.All(96));
            using var terrain = new Mat(game, GetMiniMapRect(game));
            patch.CopyTo(terrain);
            using var header = new Mat(game, new Rect(15, 21, icon.Width, icon.Height));
            icon.CopyTo(header);
            using var color = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
            var result = FindMapMask(color, showMiniMap: true);
            var mini = result.Mini
                ?? throw new InvalidOperationException("带标题栏的窗口未定位小地图。");
            if (result.Content is not { } content
                || Math.Abs(content.Y * frame.Height - title) > 1
                || Math.Abs((content.Y + content.Height * mini.Area.Y) * frame.Height - (19 + title)) > 1
                || double.Hypot(mini.Center.X + 782, mini.Center.Y - 2276.5) > 3)
                throw new InvalidOperationException($"标题栏偏移没有计入小地图绘制坐标：{mini}");
        }
    }

    /// <summary>离线回放 PlayCover 窗口和全屏布局，按实测图标、圆心和安全区分别绘制。</summary>
    private void CheckTouchMapMask(Mat patch, Mat icon)
    {
        foreach (var (width, height, top, factor, px, py, x, y, radius) in new[]
        {
            (1478, 859, 28, 1.25, 73, 69, 209, 156, 133),
            (1858, 1080, 35, 1.25, 73, 69, 209, 156, 133),
            (1920, 1080, 0, 1.15, 68, 129, 198, 210, 124)
        })
        {
            var scale = width / 1920d;
            using var frame = new Mat(height, width, MatType.CV_8UC1, Scalar.All(242));
            using var game = new Mat(frame, new Rect(0, top, width, height - top));
            game.SetTo(Scalar.All(80));
            var center = new Point((int)Math.Round(x * scale), (int)Math.Round(y * scale));
            var r = (int)Math.Round(radius * scale);
            using var hud = new Mat(game, new Rect(center.X - r, center.Y - r, r * 2, r * 2));
            using var circle = new Mat(hud.Size(), MatType.CV_8UC1, Scalar.Black);
            Cv2.Circle(circle, new Point(r, r), r - 1, Scalar.White, -1);
            using var terrain = patch.Resize(hud.Size());
            terrain.CopyTo(hud, circle);
            Cv2.Circle(game, center, r, Scalar.All(212), 2, LineTypes.AntiAlias);
            using var menu = icon.Resize(default, scale * factor, scale * factor, InterpolationFlags.Area);
            using var target = new Mat(game, new Rect((int)(px * scale) - menu.Width / 2,
                (int)(py * scale) - menu.Height / 2, menu.Width, menu.Height));
            menu.CopyTo(target);
            using var color = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
            var result = FindMapMask(color, showMiniMap: true);
            if (result is not { Mini: { } mini, HudArea: { } area }
                || Math.Abs((area.X + area.Width / 2) * width - center.X) > 4
                || Math.Abs((area.Y + area.Height / 2) * game.Height - center.Y) > 4
                || Math.Abs(area.Width * width - r * 2) > 8
                || double.Hypot(mini.Center.X + 782, mini.Center.Y - 2276.5) > 4)
                throw new InvalidOperationException($"触屏小地图圆框或点位投影异常：{width} × {height}，{result}");
        }

        // 放大的触屏齿轮只能触发地图遮罩，不能扩大自动传送的输入范围。
        using var atlas = Cv2.ImRead(Path.Combine(_root, "Teyvat_0_256.png"), ImreadModes.Grayscale);
        using var part = new Mat(atlas, new Rect(4180, 2360, 480, 270));
        using var big = part.Resize(new Size(1920, 1080));
        using var gear = GetUiTemplate("MapSettingsButton").Resize(default, 1.7, 1.7, InterpolationFlags.Area);
        using var button = new Mat(big, new Rect(53, 979, gear.Width, gear.Height));
        gear.CopyTo(button);
        using var map = big.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (FindMapMask(map, showMiniMap: true) is not { Status: MapMaskStatus.BigMap, Map: not null }
            || FindQuickTeleport(map).InMap)
            throw new InvalidOperationException("触屏大地图遮罩定位或与快速传送的隔离异常。");
        Console.WriteLine("PlayCover 触屏派蒙、小地图圆心和大地图点位投影校验通过。");
    }

    /// <summary>用偏移并缩小的圆形地形校验定位和绘制使用同一小地图范围。</summary>
    private void CheckMiniMapBounds(Mat patch, Mat icon)
    {
        const int width = 1920;
        const int height = 1200;
        const int radius = 88;
        var center = new Point(190, 143);
        var area = new Rect(center.X - radius, center.Y - radius, 2 * radius, 2 * radius);
        using var frame = new Mat(height, width, MatType.CV_8UC1, Scalar.All(42));
        if (MiniMapOverlayBounds.Locate(frame, GetMiniMapRect(frame)) != GetMiniMapRect(frame))
            throw new InvalidOperationException("没有圆周证据时未保留原版小地图范围。");

        using var minimap = new Mat(frame, area);
        using var terrain = new Mat();
        Cv2.Resize(patch, terrain, area.Size);
        using var circle = new Mat(area.Size, MatType.CV_8UC1, Scalar.Black);
        Cv2.Circle(circle, new Point(radius, radius), radius - 1, Scalar.White, -1, LineTypes.AntiAlias);
        terrain.CopyTo(minimap, circle);
        Cv2.Circle(frame, center, radius, Scalar.All(238), 2, LineTypes.AntiAlias);
        using var header = new Mat(frame, new Rect(15, 21, icon.Width, icon.Height));
        icon.CopyTo(header);

        using var color = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        var mini = FindMapMask(color, showMiniMap: true).Mini
            ?? throw new InvalidOperationException("偏移并缩放后未定位圆形小地图。");
        var x = (mini.Area.X + mini.Area.Width / 2) * width;
        var y = (mini.Area.Y + mini.Area.Height / 2) * height;
        if (double.Hypot(x - center.X, y - center.Y) > 3
            || Math.Abs(mini.Area.Width * width - area.Width) > 6
            || double.Hypot(mini.Center.X + 782, mini.Center.Y - 2276.5) > 3)
            throw new InvalidOperationException($"小地图识别范围与绘制范围不一致：{mini}");
        Console.WriteLine("小地图真实圆边、缩放和偏移校验通过。");
    }

    /// <summary>用世界坐标已知的野外地形检查亚像素校正、旋转方向和无纹理回退。</summary>
    private void CheckMiniMapTerrainRefinement()
    {
        using var ground = Cv2.ImRead(Path.Combine(_root, "MapBack_2_gray.webp"), ImreadModes.Grayscale);
        var region = new Rect(3739, 2689, 212, 212);
        // mapback_info.json 中 MapBack_2 的左上角为 (2318, 5120)，每像素一个世界单位。
        var expected = new Point2d(2318 - region.X - 105.5, 5120 - region.Y - 105.5);
        using var patch = new Mat(ground, region);
        using var rotated = new Mat();
        Cv2.Rotate(patch, rotated, RotateFlags.Rotate90Clockwise);
        using var mask = CreateMiniMapMask(patch.Size(), outerRadius: 86, innerRadius: 30);
        var matcher = _templateMatcher ??= new MapTemplateMatcher(_root);
        foreach (var (sample, step) in new[] { (patch, new Point2d(-1, 0)), (rotated, new Point2d(0, 1)) })
        {
            foreach (var (dx, dy) in new[] { (0.75, -1.25), (-1.3, 0.65) })
            {
                var seed = new Point2d(expected.X + dx, expected.Y + dy);
                var result = matcher.RefineOverlayCenter(sample, mask, seed, step);
                if (result.DistanceTo(expected) > 0.25)
                    throw new InvalidOperationException($"小地图地形校正偏离已知位置：期望 {expected}，得到 {result}。");
            }
        }
        using var flat = new Mat(patch.Size(), MatType.CV_8UC1, Scalar.All(96));
        if (matcher.RefineOverlayCenter(flat, mask, expected, new Point2d(-1, 0)) != expected)
            throw new InvalidOperationException("小地图无地形纹理时改变了原始定位。");

        using var coldMatcher = new MapTemplateMatcher(_root);
        var coldSeed = new Point2d(expected.X + 0.75, expected.Y - 1.25);
        var direction = new Point2d(-1, 0);
        if (coldMatcher.RefineOverlayCenter(patch, mask, coldSeed, direction, loadInBackground: true) != coldSeed)
            throw new InvalidOperationException("小地图首帧未先交付特征定位结果。");
        var deadline = Stopwatch.StartNew();
        var refined = coldSeed;
        while (refined == coldSeed && deadline.Elapsed < TimeSpan.FromSeconds(10))
        {
            Thread.Sleep(25);
            refined = coldMatcher.RefineOverlayCenter(patch, mask, coldSeed, direction, loadInBackground: true);
        }
        if (refined.DistanceTo(expected) > 0.25)
            throw new InvalidOperationException("后台底图加载后未恢复小地图精修。");
        Console.WriteLine("小地图地形后台加载、亚像素校正和低置信度回退校验通过。");
    }

    /// <summary>检查分层地图在坐标转换后能重新定位一次局部切片。</summary>
    private static void CheckLayerResources(string root)
    {
        var directory = Path.Combine(root, "Enkanomiya");
        var descriptor = Path.Combine(directory, "mapback_abyssalpalace_info.json");
        using var manifest = JsonDocument.Parse(File.ReadAllBytes(descriptor));
        var layer = manifest.RootElement[0];
        var name = layer.GetProperty("LayerId").GetString();
        var left = layer.GetProperty("Left").GetDouble();
        var top = layer.GetProperty("Top").GetDouble();
        var scale = layer.GetProperty("Scale").GetDouble();
        using var gray = Cv2.ImRead(Path.Combine(directory, name + "_gray.webp"), ImreadModes.Grayscale);
        using var color = Cv2.ImRead(Path.Combine(directory, name + "_color.webp"), ImreadModes.Color);
        using var map = new MapTemplateMatcher(directory);
        using var patch = new Mat();
        using var mask = new Mat(156, 156, MatType.CV_8UC1, Scalar.Black);
        Cv2.Circle(mask, new Point(78, 78), 68, Scalar.White, -1);
        for (var i = 1; i <= 4; i++)
        {
            var centerX = color.Width * i / 5;
            var centerY = color.Height / 2;
            var roi = new Rect(centerX - 26, centerY - 26, 52, 52);
            using var sample = new Mat(color, roi);
            Cv2.Resize(sample, patch, new Size(156, 156), interpolation: InterpolationFlags.Cubic);
            var expected = new Point2f((float)(left - centerX * 5 / scale), (float)(top - centerY * 5 / scale));
            var found = map.Match(patch, mask, expected);
            if (found is not { } position || position.DistanceTo(expected) > 10)
                continue;
            Console.WriteLine("原版渊下宫分层模板与坐标校验通过。");
            return;
        }
        throw new InvalidOperationException("分层地图模板校验未定位到资源切片。");
    }

    public void Dispose()
    {
        _miniMapReference?.Gray.Dispose();
        _miniFeatures?.Dispose();
        if (_undergroundFeatures is not null)
            foreach (var features in _undergroundFeatures)
                features.Dispose();
        _bigFeatures?.Dispose();
        _templateMatcher?.Dispose();
        _skillCooldown?.Dispose();
        _burstVision?.Dispose();
        _combatWorld?.Dispose();
        _preprocessor.Dispose();
        _fish?.Dispose();
        foreach (var template in _uiTemplates.Values)
            template.Dispose();
    }

    /// <summary>一帧内识别到的传送界面控件。</summary>
    private sealed record MapUi(UiPoint? MapControl, UiPoint? Close, UiPoint? Teleport, UiPoint? Choose, UiPoint? Waypoint, UiPoint? Ground);

    /// <summary>快速传送的一帧识别结果，候选区域仍需确认名称。</summary>
    private sealed record QuickTeleportUi(bool InMap, UiPoint? Teleport, IReadOnlyList<UiRegion> Labels);

    /// <summary>按有效截图尺寸归一化的候选名称区域。</summary>
    private sealed record UiRegion(double X, double Y, double Width, double Height);

    /// <summary>当前画面命中的大地图或小地图视口。</summary>
    private sealed record MapMaskUi(object? Map, MiniMaskViewport? Mini, MapMaskStatus Status, UiRegion? Content = null,
        UiRegion? HudArea = null);

    /// <summary>分别报告界面判断与地形匹配的结果。</summary>
    [JsonConverter(typeof(JsonStringEnumConverter<MapMaskStatus>))]
    private enum MapMaskStatus { Disabled, BigMap, OtherInterface, MainHudNotFound, TerrainNotFound, Located, Tracked, MiniMapHud }

    /// <summary>小地图绘制所需的世界坐标中心、向右半径和归一化截图区域。</summary>
    private sealed record MiniMaskViewport(UiPoint Center, UiPoint HalfWidth, UiRegion Area, bool Tracked);

    /// <summary>带裁剪边界和 SIFT 最近校验时间的小地图投影。</summary>
    private sealed record MiniMapPose(Point2d Center, Point2d Step, Rect Area, Size FrameSize, int SampleSize, long VerifiedAt);

    /// <summary>图标的截图归一化坐标。</summary>
    private sealed record UiPoint(double X, double Y);
}
