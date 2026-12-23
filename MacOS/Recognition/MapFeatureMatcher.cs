using System.Runtime.InteropServices;
using OpenCvSharp;
using OpenCvSharp.Features2D;

namespace BetterFI.Mac.Recognition;

/// <summary>按原版的 SIFT 特征定位地图中心，近距离跟踪时只匹配附近的特征块。</summary>
internal sealed class MapFeatureMatcher : IDisposable
{
    /// <summary>遮罩按地图实际的平移、缩放及小地图旋转约束拟合。</summary>
    public enum Projection { Homography, Rotating, AxisAligned }

    private readonly KeyPoint[] _points;
    private readonly Mat _descriptors;
    /// <summary>只有直接从灰度 PNG 读取的描述子能无损还原为单字节。</summary>
    private readonly bool _byteSource;
    private readonly SIFT _sift = SIFT.Create();
    private FlannBasedMatcher? _globalMatcher;
    private readonly Dictionary<(int X, int Y), List<int>> _blocks = new();

    /// <summary>读取原版预计算特征，或对小地图场景的资源图在内存中创建特征。</summary>
    public MapFeatureMatcher(string prefix, string? imagePath, Point? focus = null)
    {
        _descriptors = new Mat();
        try
        {
            if (File.Exists(prefix + "_SIFT.kp.bin"))
            {
                _points = MemoryMarshal.Cast<byte, KeyPoint>(File.ReadAllBytes(prefix + "_SIFT.kp.bin")).ToArray();
                using var encoded = Cv2.ImRead(prefix + "_SIFT.mat.png", ImreadModes.Grayscale);
                encoded.ConvertTo(_descriptors, MatType.CV_32FC1);
                _byteSource = true;
            }
            else if (imagePath is not null)
            {
                using var image = Cv2.ImRead(imagePath, ImreadModes.Grayscale);
                // 分层小地图只为粗定位周围的区域建索引，避免在后台对整张高清图构建特征金字塔。
                var bounds = new Rect(0, 0, image.Width, image.Height);
                var area = focus is { } p ? new Rect(p.X - 512, p.Y - 512, 1024, 1024) & bounds : bounds;
                using var patch = new Mat(image, area);
                _sift.DetectAndCompute(patch, null, out _points, _descriptors);
                // 后续投影仍使用完整图层的像素坐标。
                if (area.X != 0 || area.Y != 0)
                {
                    for (var i = 0; i < _points.Length; i++)
                        _points[i].Pt += new Point2f(area.X, area.Y);
                }
            }
            else
            {
                throw new IOException($"缺少地图特征：{prefix}");
            }

            if (_points.Length != _descriptors.Rows || _descriptors.Cols != 128)
                throw new IOException($"地图特征尺寸不一致：{prefix}");

            for (var index = 0; index < _points.Length; index++)
            {
                var cell = Cell(_points[index].Pt);
                if (!_blocks.TryGetValue(cell, out var block))
                    _blocks[cell] = block = [];
                block.Add(index);
            }
        }
        catch
        {
            Dispose();
            throw;
        }
    }

    /// <summary>返回截图像素坐标到地图图像坐标的变换。筛掉不满足地图缩放几何条件的结果。</summary>
    public Mat? Match(Mat gray, Mat? mask, Point2f? near, double minScale, double maxScale,
        Projection projection = Projection.Homography)
    {
        using var query = new Mat();
        using var emptyMask = new Mat();
        _sift.DetectAndCompute(gray, mask ?? emptyMask, out var keypoints, query);
        if (keypoints.Length < 8)
            return null;

        if (near is { } hint)
        {
            var (x, y) = Cell(hint);
            var indices = new List<int>();
            for (var row = y - 1; row <= y + 1; row++)
                for (var col = x - 1; col <= x + 1; col++)
                    if (_blocks.TryGetValue((col, row), out var block))
                        indices.AddRange(block);

            if (indices.Count < 8)
                return null;

            using var descriptors = new Mat(indices.Count, _descriptors.Cols, _descriptors.Type());
            // 索引回收后只把当前区域恢复为浮点，匹配时仍使用原有 L2 距离。
            if (_descriptors.Type() == MatType.CV_8UC1)
            {
                CopyRows<byte>(descriptors, indices);
                descriptors.ConvertTo(descriptors, MatType.CV_32FC1);
            }
            else
            {
                CopyRows<float>(descriptors, indices);
            }
            using var matcher = new BFMatcher(NormTypes.L2);
            return Estimate(matcher.KnnMatch(query, descriptors, 2), keypoints, indices, gray.Size(), minScale, maxScale, projection);
        }

        return Estimate(GlobalMatcher.KnnMatch(query, 2), keypoints, null, gray.Size(), minScale, maxScale, projection);
    }

    /// <summary>根据附近地图块的行号提取同类型描述子，保持关键点顺序。</summary>
    private void CopyRows<T>(Mat destination, List<int> indices) where T : unmanaged
    {
        var sourceRows = _descriptors.AsRows<T>();
        var destinationRows = destination.AsRows<T>();
        for (var i = 0; i < indices.Count; i++)
            sourceRows[indices[i]].CopyTo(destinationRows[i]);
    }

    /// <summary>提前构建全图索引，让第一张实时画面只承担匹配耗时。</summary>
    public void PrepareGlobalSearch() => _ = GlobalMatcher;

    /// <summary>局部跟踪稳定后只保留原始描述子和分块，跨区时仍能用同一数据重建全图索引。</summary>
    public void ReleaseGlobalSearch()
    {
        _globalMatcher?.Dispose();
        _globalMatcher = null;
        if (_byteSource && _descriptors.Type() == MatType.CV_32FC1)
            _descriptors.ConvertTo(_descriptors, MatType.CV_8UC1);
    }

    /// <summary>路线按需构建索引，遮罩可显式预热同一个索引。</summary>
    private FlannBasedMatcher GlobalMatcher
    {
        get
        {
            if (_globalMatcher is not null)
                return _globalMatcher;

            var matcher = new FlannBasedMatcher();
            try
            {
                if (_descriptors.Type() == MatType.CV_8UC1)
                    _descriptors.ConvertTo(_descriptors, MatType.CV_32FC1);
                matcher.Add([_descriptors]);
                matcher.Train();
                _globalMatcher = matcher;
                return matcher;
            }
            catch
            {
                matcher.Dispose();
                throw;
            }
        }
    }

    /// <summary>以通过距离比检验的特征对估计变换，并验证内点和中心位置。</summary>
    private Mat? Estimate(DMatch[][] matches, KeyPoint[] query, List<int>? indices, Size size,
        double minScale, double maxScale, Projection projection)
    {
        var source = new List<Point2d>();
        var target = new List<Point2d>();
        foreach (var pair in matches)
        {
            if (pair.Length < 2 || pair[0].Distance >= 0.72 * pair[1].Distance)
                continue;
            var match = pair[0];
            var trainPoint = _points[indices is null ? match.TrainIdx : indices[match.TrainIdx]].Pt;
            var queryPoint = query[match.QueryIdx].Pt;
            source.Add(new Point2d(queryPoint.X, queryPoint.Y));
            target.Add(new Point2d(trainPoint.X, trainPoint.Y));
        }
        if (source.Count < 7)
            return null;

        if (projection != Projection.Homography)
            return EstimateOverlay(source, target, size, minScale, maxScale, projection);

        using var inliers = new Mat();
        var transform = Cv2.FindHomography(source, target, HomographyMethods.Ransac, 4, inliers);
        if (!transform.Empty() && Cv2.CountNonZero(inliers) >= Math.Max(7, source.Count * 0.24))
        {
            var center = Project(transform, size.Width / 2d, size.Height / 2d);
            var right = Project(transform, size.Width / 2d + 20, size.Height / 2d);
            var bottom = Project(transform, size.Width / 2d, size.Height / 2d + 20);
            var scaleX = (right.X - center.X) / 20;
            var scaleY = (bottom.Y - center.Y) / 20;
            if (scaleX >= minScale && scaleX <= maxScale && scaleY >= minScale && scaleY <= maxScale
                && Math.Abs(scaleX / scaleY - 1) < 0.23
                && Math.Abs(right.Y - center.Y) < scaleX * 4 && Math.Abs(bottom.X - center.X) < scaleY * 4)
                return transform;
        }
        transform.Dispose();
        return null;
    }

    /// <summary>在截图像素中筛选误差并要求内点覆盖多个方向，避免局部误匹配放大到地图边缘。</summary>
    private static Mat? EstimateOverlay(List<Point2d> source, List<Point2d> target, Size size,
        double minScale, double maxScale, Projection projection)
    {
        using var sourcePoints = Mat.FromArray(source.Select(point => new Point2f((float)point.X, (float)point.Y)));
        using var targetPoints = Mat.FromArray(target.Select(point => new Point2f((float)point.X, (float)point.Y)));
        using var inliers = new Mat();
        using var inverse = Cv2.EstimateAffinePartial2D(targetPoints, sourcePoints, inliers,
            ransacReprojThreshold: 1.5);
        if (inverse is null || inverse.Empty() || Cv2.CountNonZero(inliers) < Math.Max(7, source.Count * 0.24))
            return null;

        var spread = Enumerable.Range(0, source.Count).Where(i => inliers.At<byte>(i, 0) != 0).ToArray();
        if (spread.Max(i => source[i].X) - spread.Min(i => source[i].X) < size.Width * 0.15
            || spread.Max(i => source[i].Y) - spread.Min(i => source[i].Y) < size.Height * 0.15)
            return null;

        var inverseScale = double.Hypot(inverse.At<double>(0, 0), inverse.At<double>(1, 0));
        var scale = 1 / inverseScale;
        if (!double.IsFinite(scale) || scale < minScale || scale > maxScale)
            return null;

        if (projection == Projection.Rotating)
        {
            var transform = new Mat();
            Cv2.InvertAffineTransform(inverse, transform);
            return transform;
        }

        // 大地图平移和缩放时坐标轴保持水平、垂直，消除匹配噪声带来的微小旋转。
        var angle = Math.Atan2(inverse.At<double>(1, 0), inverse.At<double>(0, 0));
        if (Math.Abs(angle) > 0.02)
            return null;
        var anchor = new Point2d(spread.Average(i => source[i].X), spread.Average(i => source[i].Y));
        var position = new Point2d(spread.Average(i => target[i].X), spread.Average(i => target[i].Y));
        var aligned = Cv2.GetRotationMatrix2D(new Point2f(), 0, scale);
        aligned.Set(0, 2, position.X - anchor.X * scale);
        aligned.Set(1, 2, position.Y - anchor.Y * scale);
        return aligned;
    }

    /// <summary>将一个截图像素点投影到资源图坐标。</summary>
    public static Point2d Project(Mat transform, double x, double y)
    {
        var divisor = transform.Rows == 2
            ? 1
            : transform.At<double>(2, 0) * x + transform.At<double>(2, 1) * y + transform.At<double>(2, 2);
        return new Point2d(
            (transform.At<double>(0, 0) * x + transform.At<double>(0, 1) * y + transform.At<double>(0, 2)) / divisor,
            (transform.At<double>(1, 0) * x + transform.At<double>(1, 1) * y + transform.At<double>(1, 2)) / divisor);
    }

    /// <summary>把训练特征归入 512 像素的局部搜索块。</summary>
    private static (int X, int Y) Cell(Point2f point) => ((int)Math.Floor(point.X / 512), (int)Math.Floor(point.Y / 512));

    public void Dispose()
    {
        _globalMatcher?.Dispose();
        _descriptors.Dispose();
        _sift.Dispose();
    }
}
