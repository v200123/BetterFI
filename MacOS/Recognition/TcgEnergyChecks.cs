using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>使用原版充能图标验证角色卡的满格判定，独立于游戏和手柄输入。</summary>
internal static class TcgEnergyChecks
{
    /// <summary>同时检查两格、三格、部分充能和无法确认槽数的画面。</summary>
    internal static void Run(string assets)
    {
        var directory = Path.Combine(assets, "1920x1080");
        using var vision = new TcgCardVision(directory);
        using var full = Cv2.ImRead(Path.Combine(directory, "other", "满能量.png"), ImreadModes.Color);
        using var empty = Cv2.ImRead(Path.Combine(directory, "other", "空能量.png"), ImreadModes.Color);
        using var frame = new Mat(1080, 1920, MatType.CV_8UC3, Scalar.All(54));

        // 第一张两格全满，第二张三格全满，第三张只亮了三格中的前两格。
        for (var i = 0; i < 3; i++)
        {
            var card = new Rect(667 + i * 210, i == 1 ? 591 : 632, 165, 282);
            Cv2.Rectangle(frame, card, new Scalar(218, 250, 248), 3);
            for (var slot = 0; slot < (i == 0 ? 2 : 3); slot++)
            {
                var icon = i == 2 && slot == 2 ? empty : full;
                using var patch = new Mat(frame, new Rect(card.X + 164 - icon.Width / 2,
                    card.Y + 37 + 32 * slot - icon.Height / 2, icon.Width, icon.Height));
                icon.CopyTo(patch);
            }
        }
        if (vision.Recognize(frame) is not [{ FullEnergy: 2 }, { Active: true, FullEnergy: 3 }, { FullEnergy: null }])
            throw new InvalidOperationException("七圣应区分两格全满、三格全满及三格仅亮两格。");
        using var reduced = frame.Resize(new Size(1280, 720), interpolation: InterpolationFlags.Area);
        if (vision.Recognize(reduced) is not [{ FullEnergy: 2 }, { FullEnergy: 3 }, { FullEnergy: null }])
            throw new InvalidOperationException("七圣缩放至 720p 后充能判定不一致。");

        // 手柄界面将卡框间距从 210 缩至约 189，画面本身仍是 720p。
        using var pad = new Mat(720, 1280, MatType.CV_8UC3, Scalar.All(54));
        using (var viewport = new Mat(pad, new Rect(64, 36, 1152, 648)))
            Cv2.Resize(frame, viewport, viewport.Size(), interpolation: InterpolationFlags.Area);
        if (vision.Recognize(pad) is not [{ FullEnergy: 2 }, { FullEnergy: 3 }, { FullEnergy: null }])
            throw new InvalidOperationException("七圣手柄的小卡框应按实际间距核对充能。");
        Cv2.ImEncode(".jpg", pad, out var data, new ImageEncodingParam(ImwriteFlags.JpegQuality, 85));
        using var compressed = Cv2.ImDecode(data, ImreadModes.Color);
        if (vision.Recognize(compressed) is not [{ FullEnergy: 2 }, { FullEnergy: 3 }, { FullEnergy: null }])
            throw new InvalidOperationException("七圣手柄画面压缩后充能判定不一致。");

        // 遮挡末端、缺中间一格、三格中末格不明，均不应沿用上一帧的结果。
        Cv2.Rectangle(frame, new Rect(818, 720, 26, 26), Scalar.All(90), -1);
        Cv2.Rectangle(frame, new Rect(1028, 648, 26, 26), Scalar.All(90), -1);
        Cv2.Rectangle(frame, new Rect(1238, 720, 26, 26), Scalar.All(220), -1);
        if (vision.Recognize(frame) is not [{ FullEnergy: null }, { FullEnergy: null }, { FullEnergy: null }])
            throw new InvalidOperationException("七圣遮挡、缺格或亮色覆盖时应放弃满充能判定。");
    }
}
