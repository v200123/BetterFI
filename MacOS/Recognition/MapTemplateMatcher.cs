using System.Diagnostics;
using System.Text.Json;
using BetterGenshinImpact.Core.Recognition.OpenCv.TemplateMatch;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>使用原版分层地图的色彩图粗定位，再用灰度图精定位。</summary>
internal sealed class MapTemplateMatcher : IDisposable
{
    private const int RoughSize = 52;
    private const int ExactSize = 260;
    private const double MinimumConfidence = 0.95;
    private readonly Layer[] _layers;
    private Layer? _cachedLayer;
    private Mat? _cachedExact;
    private Mat? _cachedColor;
    /// <summary>精定位扫描只保留当前地面底图，并缓存已读图层的尺寸。</summary>
    private readonly Dictionary<string, Size> _overlaySizes = new();
    /// <summary>最近一次加载的地面底图及其地图坐标范围。</summary>
    private Layer? _overlayLayer;
    /// <summary>当前地面底图的原始灰度像素。</summary>
    private Mat? _overlayTerrain;
    /// <summary>遮罩继续定位时，后台至多解码一张精修用的底图。</summary>
    private (Layer Layer, Task<Mat> Image)? _overlayLoad;
    /// <summary>分层地图仅缓存一个候选区域，任何时候最多执行一次后台搜索。</summary>
    private (Layer Layer, MapFeatureMatcher Features)? _overlayFloor;
    /// <summary>小地图离开地表时按缩略图选择候选，不让解码底图阻塞方位绘制。</summary>
    private Task<(Layer Layer, MapFeatureMatcher Features)?>? _floorSearch;
    /// <summary>室内小地图可能没有收录，限制全图层扫描频率。</summary>
    private long? _lastFloorSearch;

    /// <summary>仅索引清单，匹配时按需解码对应图层，控制大地图的内存占用。</summary>
    public MapTemplateMatcher(string directory)
    {
        _layers = Directory.EnumerateFiles(directory, "*.json")
            .SelectMany(path => JsonSerializer.Deserialize<Layer[]>(File.ReadAllBytes(path)) ?? [])
            .Where(layer => layer.Scale > 0 && Path.GetFileName(layer.LayerId) == layer.LayerId)
            .OrderBy(layer => layer.Floor != 0)
            .ThenBy(layer => !layer.LayerId.StartsWith("MapBack", StringComparison.OrdinalIgnoreCase))
            .ToArray();
        foreach (var layer in _layers)
            layer.Directory = directory;
    }

    /// <summary>按上一帧的位置筛选图层。只有全局定位才搜索整张图。</summary>
    public Point2f? Match(Mat template, Mat mask, Point2f? hint)
    {
        if (_layers.Length == 0 || Cv2.CountNonZero(mask) < 512)
            return null;

        using var rough = Resize(template, RoughSize, InterpolationFlags.Area);
        using var roughMask = Resize(mask, RoughSize, InterpolationFlags.Nearest);
        using var templateGray = new Mat();
        Cv2.CvtColor(template, templateGray, ColorConversionCodes.BGR2GRAY);
        using var exact = Resize(templateGray, ExactSize, InterpolationFlags.Cubic);
        using var exactMask = Resize(mask, ExactSize, InterpolationFlags.Nearest);
        var roughQuality = new TemplateMatchNormalizer(rough, roughMask);
        var exactQuality = new TemplateMatchNormalizer(exact, exactMask);
        var candidates = _layers.Where(layer => hint is null || (layer.Left - hint.Value.X >= -200 && layer.Top - hint.Value.Y >= -200));
        foreach (var layer in candidates.OrderBy(layer => layer != _cachedLayer))
        {
            using var decoded = layer == _cachedLayer && _cachedColor is not null
                ? null : Cv2.ImRead(layer.ColorPath, ImreadModes.Color);
            var color = decoded ?? _cachedColor!;
            if (color.Empty())
                continue;
            var roughRegion = hint is { } center
                ? SearchRect(layer.ImagePoint(center, 5), (int)(50 * layer.Scale), RoughSize) & Bounds(color)
                : Bounds(color);
            if (roughRegion.Width < RoughSize || roughRegion.Height < RoughSize)
                continue;

            using var search = new Mat(color, roughRegion);
            var (candidate, difference) = TemplateMatchHelper.MatchTemplate(search, rough, TemplateMatchModes.SqDiff, roughMask);
            roughQuality.Reset();
            if (!double.IsFinite(difference) || !roughQuality.Update(Math.Max(0, difference)) || roughQuality.Confidence() < MinimumConfidence)
                continue;

            var seed = layer.GamePoint(roughRegion.X + candidate.X + RoughSize / 2f, roughRegion.Y + candidate.Y + RoughSize / 2f, 5);
            var gray = LoadExact(layer, color);
            var region = SearchRect(layer.ImagePoint(seed, 1), 20, ExactSize) & Bounds(gray);
            if (region.Width < ExactSize || region.Height < ExactSize)
                continue;
            using var exactSearch = new Mat(gray, region);
            var (position, error) = TemplateMatchHelper.MatchTemplateSubPix(exactSearch, exact, TemplateMatchModes.SqDiff, exactMask);
            exactQuality.Reset();
            if (double.IsFinite(error) && exactQuality.Update(Math.Max(0, error)) && exactQuality.Confidence() >= MinimumConfidence)
                return layer.GamePoint(region.X + position.X + ExactSize / 2f, region.Y + position.Y + ExactSize / 2f, 1);
        }
        return null;
    }

    /// <summary>用特征定位给出的缩放和旋转将附近底图采样到截图，复核亚像素平移。</summary>
    public Point2d RefineOverlayCenter(Mat gray, Mat mask, Point2d center, Point2d step, bool loadInBackground = false) =>
        MatchOverlayCenter(gray, mask, center, step, padding: 4, maxOffset: 2, minimumScore: 0.70, loadInBackground) ?? center;

    /// <summary>特征暂时不足时，用最近的朝向和比例与底图重新验证当前帧。</summary>
    public Point2d? TrackOverlayCenter(Mat gray, Mat mask, Point2d center, Point2d step, bool loadInBackground = false) =>
        MatchOverlayCenter(gray, mask, center, step, padding: 10, maxOffset: 8, minimumScore: 0.80, loadInBackground);

    /// <summary>底图纹理与实机不同的场景，可用最近已定位的实机帧验证局部位移。</summary>
    public static Point2d? TrackOverlayFrame(Mat gray, Mat mask, Mat reference, double scale = 1, Point2d offset = default)
    {
        const int padding = 10;
        var area = new Rect(padding, padding, gray.Width - 2 * padding, gray.Height - 2 * padding);
        using var aligned = new Mat();
        if (scale != 1 || offset.X != 0 || offset.Y != 0)
        {
            var middle = (gray.Width - 1) / 2d;
            using var warp = Mat.FromArray(new[,]
            {
                { scale, 0d, (1 - scale) * middle + offset.X },
                { 0d, scale, (1 - scale) * middle + offset.Y }
            });
            Cv2.WarpAffine(reference, aligned, warp, gray.Size(), InterpolationFlags.Linear | InterpolationFlags.WarpInverseMap);
        }
        using var referenceEdges = TerrainEdges(aligned.Empty() ? reference : aligned);
        using var currentEdges = TerrainEdges(gray);
        using var template = new Mat(currentEdges, area);
        using var templateMask = new Mat(mask, area);
        Cv2.MeanStdDev(template, out _, out var texture, templateMask);
        if (texture.Val0 < 1)
            return null;
        return MatchOverlayShift(referenceEdges, template, templateMask, padding, maxOffset: 8, minimumScore: 0.88);
    }

    /// <summary>在附近的同一张底图上搜索当前位置，返回通过置信度检查的亚像素位置。</summary>
    private Point2d? MatchOverlayCenter(Mat gray, Mat mask, Point2d center, Point2d step,
        int padding, double maxOffset, double minimumScore, bool loadInBackground)
    {
        var half = (gray.Width - 1) / 2d + padding;
        var span = double.Hypot(step.X, step.Y) * half * Math.Sqrt(2);
        var layer = OverlayLayer(center, span, loadInBackground);
        if (layer is null || _overlayTerrain is null)
            return null;

        var scale = layer.Scale;
        var x = step.X * scale;
        var y = step.Y * scale;
        using var warp = Mat.FromArray(new[,]
        {
            { -x, y, (layer.Left - center.X) * scale + (x - y) * half },
            { -y, -x, (layer.Top - center.Y) * scale + (x + y) * half }
        });
        using var terrain = new Mat();
        Cv2.WarpAffine(_overlayTerrain, terrain, warp, new Size(gray.Width + 2 * padding, gray.Height + 2 * padding),
            InterpolationFlags.Linear | InterpolationFlags.WarpInverseMap);
        using var templateEdges = TerrainEdges(gray);
        using var terrainEdges = TerrainEdges(terrain);
        var shift = MatchOverlayShift(terrainEdges, templateEdges, mask, padding, maxOffset, minimumScore);
        return shift is { } offset
            ? new Point2d(center.X + offset.X * step.X - offset.Y * step.Y, center.Y + offset.X * step.Y + offset.Y * step.X)
            : null;
    }

    /// <summary>从遮罩相关性的峰值读取有限的亚像素位移。</summary>
    private static Point2d? MatchOverlayShift(Mat search, Mat template, Mat mask, int padding, double maxOffset, double minimumScore)
    {
        using var scores = new Mat();
        Cv2.MatchTemplate(search, template, scores, TemplateMatchModes.CCoeffNormed, mask);
        Cv2.MinMaxLoc(scores, out _, out var score, out _, out var peak);
        if (!double.IsFinite(score) || score < minimumScore || score > 1.01 || peak.X <= 0 || peak.Y <= 0 ||
            peak.X >= scores.Width - 1 || peak.Y >= scores.Height - 1)
            return null;

        var dx = peak.X - padding + PeakOffset(scores.At<float>(peak.Y, peak.X - 1), score, scores.At<float>(peak.Y, peak.X + 1));
        var dy = peak.Y - padding + PeakOffset(scores.At<float>(peak.Y - 1, peak.X), score, scores.At<float>(peak.Y + 1, peak.X));
        if (!double.IsFinite(dx) || !double.IsFinite(dy) || double.Hypot(dx, dy) > maxOffset)
            return null;

        return new Point2d(dx, dy);
    }

    /// <summary>用峰值两侧的分数拟合亚像素坐标。</summary>
    private static double PeakOffset(double left, double center, double right)
    {
        var curvature = left + right - 2 * center;
        return curvature < -1e-6 ? Math.Clamp((left - right) / (2 * curvature), -0.5, 0.5) : 0;
    }

    /// <summary>小地图有昼夜调色和滤镜。使用平滑后的地形轮廓比较局部位移。</summary>
    private static Mat TerrainEdges(Mat gray)
    {
        using var smooth = new Mat();
        Cv2.GaussianBlur(gray, smooth, new Size(0, 0), 1.2);
        var edges = new Mat();
        Cv2.Laplacian(smooth, edges, MatType.CV_32F);
        return edges;
    }

    /// <summary>选择覆盖当前位置的原版地面底图，分层或缺图时继续沿用特征定位。</summary>
    private Layer? OverlayLayer(Point2d center, double span, bool loadInBackground)
    {
        bool Covers(Layer layer, Size size) =>
            (layer.Left - center.X - span) * layer.Scale >= 0 &&
            (layer.Top - center.Y - span) * layer.Scale >= 0 &&
            (layer.Left - center.X + span) * layer.Scale < size.Width &&
            (layer.Top - center.Y + span) * layer.Scale < size.Height;

        bool CacheIfCovered(Layer layer, Mat image)
        {
            var size = image.Size();
            _overlaySizes[layer.LayerId] = size;
            if (image.Empty() || !Covers(layer, size))
            {
                image.Dispose();
                return false;
            }
            _overlayTerrain?.Dispose();
            _overlayTerrain = image;
            _overlayLayer = layer;
            return true;
        }

        if (_overlayLoad is { } pending && pending.Image.IsCompleted)
        {
            _overlayLoad = null;
            if (CacheIfCovered(pending.Layer, pending.Image.GetAwaiter().GetResult()))
                return pending.Layer;
        }

        if (_overlayLayer is { } active && _overlayTerrain is { } terrain)
        {
            if (Covers(active, terrain.Size()))
                return active;
            _overlayTerrain.Dispose();
            _overlayTerrain = null;
            _overlayLayer = null;
        }

        foreach (var layer in _layers.Where(layer => layer.Floor == 0 &&
                     layer.LayerId.StartsWith("MapBack", StringComparison.OrdinalIgnoreCase) &&
                     center.X + span <= layer.Left && center.Y + span <= layer.Top))
        {
            if (_overlaySizes.TryGetValue(layer.LayerId, out var size) && !Covers(layer, size))
                continue;
            if (loadInBackground)
            {
                _overlayLoad ??= (layer, Task.Run(() => Cv2.ImRead(layer.GrayPath, ImreadModes.Grayscale)));
                return null;
            }
            if (CacheIfCovered(layer, Cv2.ImRead(layer.GrayPath, ImreadModes.Grayscale)))
                return layer;
        }
        return null;
    }

    /// <summary>保留当前分层的灰度图供后续帧复用，及时释放上一张图。</summary>
    private Mat LoadExact(Layer layer, Mat color)
    {
        if (_cachedLayer == layer && _cachedExact is not null)
            return _cachedExact;
        _cachedExact?.Dispose();
        _cachedColor?.Dispose();
        _cachedLayer = layer;
        _cachedExact = Cv2.ImRead(layer.GrayPath, ImreadModes.Grayscale);
        _cachedColor = color.Clone();
        return _cachedExact;
    }

    /// <summary>缩略图只用于筛选候选。必须由当前帧重新匹配出可靠的旋转、缩放和位置才能绘制点位。</summary>
    public (Mat Transform, Point2d Origin, double Scale)? MatchOverlayFloor(Mat gray, Mat mask)
    {
        if (_floorSearch is { IsCompleted: true } pending)
        {
            _floorSearch = null;
            if (pending.GetAwaiter().GetResult() is { } found)
            {
                _overlayFloor?.Features.Dispose();
                _overlayFloor = found;
            }
        }
        if (_overlayFloor is { } floor)
        {
            var match = floor.Features.Match(gray, mask, null, 0.25, 6, MapFeatureMatcher.Projection.Rotating);
            if (match is not null)
                return (match, new Point2d(floor.Layer.Left, floor.Layer.Top), floor.Layer.Scale);
        }
        if (_floorSearch is not null || (_lastFloorSearch is { } last && Stopwatch.GetElapsedTime(last).TotalSeconds < 5))
            return null;

        // 只保留已经裁好的小地图副本。没有纹理的过场画面不参与分层搜索。
        Cv2.MeanStdDev(gray, out _, out var deviation, mask);
        if (deviation.Val0 < 8)
            return null;
        _lastFloorSearch = Stopwatch.GetTimestamp();
        var sample = gray.Clone();
        _floorSearch = Task.Run(() =>
        {
            using (sample)
            {
                try
                {
                    return FindOverlayFloor(sample);
                }
                catch (Exception error) when (error is OpenCVException or IOException)
                {
                    // 可选图层损坏时仍保留地表定位、方位与主播标记。
                    return null;
                }
            }
        });
        return null;
    }

    /// <summary>锁北时比较触屏与桌面常见视野。裁掉外围 HUD，只用相关度较高的候选建立局部特征索引。</summary>
    private (Layer Layer, MapFeatureMatcher Features)? FindOverlayFloor(Mat sample)
    {
        using var touch = Resize(sample, 70, InterpolationFlags.Area);
        using var desktop = Resize(sample, RoughSize, InterpolationFlags.Area);
        using var touchCenter = new Mat(touch, new Rect(17, 17, 36, 36));
        using var desktopCenter = new Mat(desktop, new Rect(13, 13, 26, 26));
        using var scores = new Mat();
        var best = 0.65;
        Layer? candidate = null;
        var focus = new Point();
        foreach (var layer in _layers)
        {
            if (!layer.LayerId.StartsWith("LayeredMap_", StringComparison.Ordinal)
                && !layer.LayerId.StartsWith("City_", StringComparison.Ordinal))
                continue;
            using var preview = Cv2.ImRead(layer.ColorPath, ImreadModes.Grayscale);
            Compare(touchCenter);
            Compare(desktopCenter);

            // 原版彩色缩略图的一个像素对应精细灰度图的五个像素。
            void Compare(Mat center)
            {
                if (preview.Width < center.Width || preview.Height < center.Height)
                    return;
                Cv2.MatchTemplate(preview, center, scores, TemplateMatchModes.CCoeffNormed);
                Cv2.MinMaxLoc(scores, out _, out var score, out _, out var point);
                if (!double.IsFinite(score) || score <= best)
                    return;
                best = score;
                candidate = layer;
                focus = new Point((point.X + center.Width / 2) * 5, (point.Y + center.Height / 2) * 5);
            }
        }
        if (candidate is null || !File.Exists(candidate.GrayPath))
            return null;
        var features = new MapFeatureMatcher(Path.ChangeExtension(candidate.GrayPath, null), candidate.GrayPath, focus);
        return (candidate, features);
    }

    /// <summary>用本地图层生成离线样本，验证后台候选不能在另一张不相关的画面上直接显示。</summary>
    internal static void CheckOverlayFloor(string directory)
    {
        using var matcher = new MapTemplateMatcher(directory);
        using var ruins = Cv2.ImRead(Path.Combine(directory, "LayeredMap_3390402_gray.webp"), ImreadModes.Grayscale);
        using var region = new Mat(ruins, new Rect(317, 264, 350, 350));
        using var sample = Resize(region, 212, InterpolationFlags.Area);
        using var mask = new Mat(sample.Size(), MatType.CV_8UC1, Scalar.Black);
        Cv2.Circle(mask, new Point(106, 106), 72, Scalar.White, -1);
        Cv2.Circle(mask, new Point(106, 106), 16, Scalar.Black, -1);
        if (matcher.MatchOverlayFloor(sample, mask) is not null || matcher._floorSearch is null)
            throw new InvalidOperationException("首次分层搜索没有异步执行。");
        matcher._floorSearch.GetAwaiter().GetResult();
        var match = matcher.MatchOverlayFloor(sample, mask)
            ?? throw new InvalidOperationException("未能按当前画面复核分层地图。");
        using var transform = match.Transform;
        var p = MapFeatureMatcher.Project(transform, 105.5, 105.5);
        using var blank = new Mat(sample.Size(), MatType.CV_8UC1, Scalar.All(80));
        if (double.Hypot(match.Origin.X - p.X / match.Scale - 3368.5, match.Origin.Y - p.Y / match.Scale - 2341) > 2
            || matcher.MatchOverlayFloor(blank, mask) is not null)
            throw new InvalidOperationException("分层地图坐标或空白帧拒绝异常。");
        Console.WriteLine("地下小地图候选筛选、坐标复核和空白帧拒绝校验通过。");
    }

    /// <summary>生成与原版采样尺寸一致的模板副本。</summary>
    private static Mat Resize(Mat source, int side, InterpolationFlags interpolation)
    {
        var result = new Mat();
        Cv2.Resize(source, result, new Size(side, side), interpolation: interpolation);
        return result;
    }

    /// <summary>在预测中心外扩搜索窗口，并为整张匹配模板预留尺寸。</summary>
    private static Rect SearchRect(Point center, int radius, int side)
        => new(center.X - radius - side / 2, center.Y - radius - side / 2, radius * 2 + side, radius * 2 + side);

    /// <summary>返回 OpenCV 图像的有效像素范围。</summary>
    private static Rect Bounds(Mat image) => new(0, 0, image.Width, image.Height);

    public void Dispose()
    {
        _overlayFloor?.Features.Dispose();
        if (_floorSearch is { } search)
        {
            _floorSearch = null;
            search.GetAwaiter().GetResult()?.Features.Dispose();
        }
        _cachedExact?.Dispose();
        _cachedColor?.Dispose();
        _overlayTerrain?.Dispose();
        if (_overlayLoad is { } pending)
        {
            _overlayLoad = null;
            try
            {
                pending.Image.GetAwaiter().GetResult().Dispose();
            }
            catch (OpenCVException)
            {
                // 识别流已关闭，失败的底图解码没有需要回收的图像。
            }
        }
    }

    /// <summary>原版地图清单所定义的坐标变换和资源名称。</summary>
    private sealed class Layer
    {
        public string Directory { get; set; } = "";
        public string LayerId { get; set; } = "";
        public double Scale { get; set; } = 1;
        public double Left { get; set; }
        public double Top { get; set; }
        public int Floor { get; set; }
        public bool IsOverSize { get; set; }

        public string ColorPath => Path.Combine(Directory, LayerId + "_color.webp");
        public string GrayPath => Path.Combine(Directory, LayerId + (IsOverSize ? "_gray.png" : "_gray.webp"));

        public Point ImagePoint(Point2f position, double zoom)
            => new((int)Math.Round((Left - position.X) * Scale / zoom), (int)Math.Round((Top - position.Y) * Scale / zoom));

        public Point2f GamePoint(float x, float y, double zoom)
            => new((float)(Left - x * zoom / Scale), (float)(Top - y * zoom / Scale));
    }
}
