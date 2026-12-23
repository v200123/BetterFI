using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>手柄邀约的双列图标、历史选择和当前焦点判断。</summary>
internal sealed partial class AutoStoryVision
{
    /// <summary>按图标实际外轮廓适配手柄缩放，保留原版对勾和三点气泡的语义。</summary>
    private void ReadControllerHangout(Mat gray, Mat color, Result result, double scale)
    {
        var w = gray.Width;
        var h = gray.Height;
        var bounds = new Rect(0, 0, w, h);
        var candidates = new List<Box>();
        // 文字朝屏幕外侧延伸，图标在角色左右。避开底部字幕和两边的按键说明。
        foreach (var start in new[] { 25, 56 })
        {
            var area = new Rect(w * start / 100, h / 6, w * 19 / 100, h * 61 / 100);
            using var light = new Mat(gray, area);
            using var rgb = new Mat(color, area);
            using var bubbles = light.Threshold(206, 255, ThresholdTypes.Binary);
            using var checks = rgb.InRange(new Scalar(0, 176, 105), new Scalar(138, 255, 225));
            ReadIcons(bubbles, area, false);
            ReadIcons(checks, area, true);
            // 亮背景可能与气泡外轮廓连成一片。改从内部暗点找候选，再用原版掩码复核。
            ReadBrightBubbles(bubbles, area);
        }
        if (candidates.Count == 0)
            return;

        // 普通回复也有三点图标。只在存在独立邀约特征时接管，避免覆盖普通回复的选择规则。
        var arrows = candidates.Where(HasArrow).ToList();
        var highlights = candidates.Where(HasBlueHighlight).ToList();
        if (!result.ControllerHangoutHearts && !candidates.Any(icon => icon.Selected) &&
            !(highlights.Count > 0 && (arrows.Count > 0 || candidates.Count >= 2)))
            return;

        result.Hangout.AddRange(candidates);
        // 高亮带和三角均可定位。两者冲突时返回空焦点，等待动画结束。
        var marked = arrows.Union(highlights).ToList();
        if (marked.Count == 1)
            result.ControllerHangoutFocus = marked[0];

        // 通过颜色分割后按实际尺寸校验图标，避免在半透明背景上整屏多尺度匹配。
        void ReadIcons(Mat mask, Rect area, bool selected)
        {
            Cv2.FindContours(mask, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
            foreach (var contour in contours)
            {
                var rect = Cv2.BoundingRect(contour);
                if (rect.Width < 29 * scale || rect.Width > 59 * scale || rect.Height < 21 * scale ||
                    rect.Height > 52 * scale || rect.Width < rect.Height * 0.85 || rect.Width > rect.Height * 1.85)
                    continue;

                var icon = new Rect(rect.Location + area.Location, rect.Size);
                if (selected)
                {
                    // 将绿勾归一化到原版模板尺寸，比较二值轮廓。颜色相近的场景装饰不能充当已选标志。
                    var (reference, _) = GetTemplate("hangout_selected", 1, color: false, masked: false);
                    using var check = new Mat(mask, rect);
                    using var normalized = check.Resize(reference.Size());
                    using var score = new Mat();
                    Cv2.MatchTemplate(normalized, reference, score, TemplateMatchModes.CCoeffNormed);
                    var confidence = score.At<float>(0, 0);
                    if (!float.IsFinite(confidence) || confidence < 0.55)
                        continue;
                }
                else if (Cv2.ContourArea(contour) < 0.49 * rect.Width * rect.Height || !HasHangoutDots(gray, icon))
                {
                    continue;
                }
                candidates.Add(Box.From(icon, selected));
            }
        }

        // 将并排的三个暗点连接成短横条。只在条纹附近比对模板，避免对两列全图做掩码匹配。
        void ReadBrightBubbles(Mat bubbles, Rect area)
        {
            // 模板的暗点间距约 6.5 像素，使用奇数宽度以免缩放后偏移中心。
            var span = 2 * (int)Math.Round(3.25 * scale) + 1;
            using var kernel = Cv2.GetStructuringElement(MorphShapes.Rect, new Size(span, 1));
            using var dark = new Mat();
            Cv2.BitwiseNot(bubbles, dark);
            Cv2.MorphologyEx(dark, dark, MorphTypes.Close, kernel);
            Cv2.FindContours(dark, out Point[][] stripes, out _, RetrievalModes.List, ContourApproximationModes.ApproxSimple);
            foreach (var contour in stripes)
            {
                var dots = Cv2.BoundingRect(contour);
                if (dots.Width < 18 * scale || dots.Width > 38 * scale || dots.Height < 3 * scale ||
                    dots.Height > 10 * scale || dots.Width < dots.Height * 3 || dots.Width > dots.Height * 6)
                    continue;

                // 原版 48 × 44 气泡的点列宽 30，顶部距图标上沿 17。按实测点列宽度还原图标。
                // 缩放取整可让两端各相差一个像素，接近标准比例时优先用画面缩放。
                var factor = Math.Abs(dots.Width - 30 * scale) < 2 ? scale : dots.Width / 30d;
                var width = (int)Math.Round(48 * factor);
                var icon = new Rect(area.X + dots.X + (dots.Width - width) / 2,
                    area.Y + dots.Y - (int)Math.Round(17 * factor), width, (int)Math.Round(44 * factor));
                if ((icon & bounds) != icon || candidates.Any(previous =>
                        Math.Abs(previous.X - icon.X) < icon.Width / 2 && Math.Abs(previous.Y - icon.Y) < icon.Height / 2))
                    continue;

                var (reference, mask) = GetTemplate("hangout_unselected", 1, color: false, masked: true);
                using var patch = new Mat(gray, icon);
                using var normalized = patch.Resize(reference.Size());
                using var score = new Mat();
                Cv2.MatchTemplate(normalized, reference, score, TemplateMatchModes.CCoeffNormed, mask!);
                var confidence = score.At<float>(0, 0);
                // 半透明暗点可能被亮背景填充。分数偏低时再逐行确认三点，避免误收文字或场景装饰。
                if (float.IsFinite(confidence) && confidence is >= 0.65f and <= 1.001f &&
                    (confidence >= 0.8f || HasHangoutDots(gray, icon, threshold: 225)))
                    candidates.Add(Box.From(icon, false));
            }
        }

        // 三角指向文字，左侧图标的三角在右边且朝左。先镜像到同一方向再做轮廓判断。
        bool HasArrow(Box icon)
        {
            var left = icon.X < w / 2;
            var width = (int)(52 * scale);
            var center = icon.Y + icon.Height / 2;
            var area = new Rect(left ? icon.X + icon.Width : icon.X - width,
                center - (int)(17 * scale), width, (int)(34 * scale)) & bounds;
            using var slice = new Mat(gray, area);
            // 亮背景下提高阈值以分离纯白箭头。没有清晰三角或蓝色光带时仍等待下一帧。
            var threshold = Math.Clamp(Cv2.Mean(slice).Val0 + 8, 212, 252);
            using var white = slice.Threshold(threshold, 255, ThresholdTypes.Binary);
            if (left)
                Cv2.Flip(white, white, FlipMode.Y);
            Cv2.FindContours(white, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
            return contours.Any(contour => IsRightSelector(contour, scale) &&
                Math.Abs(Cv2.BoundingRect(contour).Y + Cv2.BoundingRect(contour).Height / 2 - area.Height / 2) <= 8 * scale);
        }

        // 比较文字区域中线和上下两侧的蓝色光带，排除天空、水面等整片蓝色背景。
        bool HasBlueHighlight(Box icon)
        {
            var center = icon.Y + icon.Height / 2;
            var width = (int)(230 * scale);
            var x = icon.X + icon.Width / 2 - (icon.X < w / 2 ? width : 0);
            var span = (int)(40 * scale);
            var middle = Coverage(center);
            return middle >= 0.33 && middle - Math.Max(Coverage(center - span), Coverage(center + span)) > 0.22;

            // 只对图标外侧小区域统计青蓝底色。文字和纯白图标不计入。
            double Coverage(int y)
            {
                var band = new Rect(x, y - (int)(8 * scale), width, (int)(16 * scale)) & bounds;
                using var strip = new Mat(color, band);
                using var hsv = strip.CvtColor(ColorConversionCodes.BGR2HSV);
                using var blue = hsv.InRange(new Scalar(88, 45, 155), new Scalar(108, 180, 255));
                return Cv2.CountNonZero(blue) / (double)(band.Width * band.Height);
            }
        }
    }

    /// <summary>用气泡中间一行的三个暗点及相邻白色间隙过滤浅色文字与圆形装饰。</summary>
    private static bool HasHangoutDots(Mat gray, Rect box, byte threshold = 206)
    {
        var top = box.Y + (int)(box.Height * 0.34);
        var bottom = box.Y + (int)(box.Height * 0.58);
        for (var y = top; y <= bottom; ++y)
        {
            var dots = 0;
            var inside = false;
            for (var x = box.X + box.Width / 8; x < box.Right - box.Width / 8; x++)
            {
                var dark = gray.At<byte>(y, x) < threshold;
                if (dark && !inside)
                    dots++;
                inside = dark;
            }
            if (dots == 3)
                return true;
        }
        return false;
    }

    /// <summary>邀约右上角的好感度图标等距成排，可区分仅右侧有气泡的邀约与普通回复。</summary>
    private static bool HasHangoutHearts(Mat gray, double scale)
    {
        var area = new Rect(gray.Width * 3 / 4, 0, gray.Width / 4, gray.Height / 6);
        using var slice = new Mat(gray, area);
        using var white = slice.Threshold(215, 255, ThresholdTypes.Binary);
        Cv2.FindContours(white, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        var hearts = contours.Select(Cv2.BoundingRect).Where(rect => rect.Width >= 17 * scale &&
            rect.Width <= 33 * scale && rect.Height >= 14 * scale && rect.Height <= 30 * scale).ToList();
        return hearts.Any(first => hearts.Count(next => Math.Abs(next.Y - first.Y) <= 3 * scale &&
            Math.Abs(next.Width - first.Width) <= 3 * scale && next.X >= first.X && next.X - first.X < 82 * scale) >= 3);
    }
}
