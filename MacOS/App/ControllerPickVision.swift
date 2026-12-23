import CoreGraphics
import Foundation

/// 手柄交互提示的几何与颜色检测。只定位 X 及同行文字，名称判断交给原有拾取规则。
enum ControllerPickVision {
    /// 归一化到 1080 高的局部像素，范围以屏幕中心为基准，排除底部操作栏。
    nonisolated static func detect(in image: CGImage) -> PickPrompt? {
        let scale = Double(image.height) / 1080
        let ratio = Double(image.width) / Double(image.height)
        guard image.width >= 800, image.height >= 450, (1.25...3.6).contains(ratio) else { return nil }
        let left = Int(Double(image.width) / 2 + 30 * scale)
        let top = Int(270 * scale)
        let size = min(810, Int(Double(image.width - left) / scale))
        let height = 540
        let rect = CGRect(x: left, y: top, width: Int(Double(size) * scale), height: Int(Double(height) * scale))
        let format = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let crop = image.cropping(to: rect),
              let context = CGContext(data: nil, width: size, height: height, bitsPerComponent: 8,
                                      bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format),
              let data = context.data else { return nil }
        context.interpolationQuality = .low
        context.draw(crop, in: CGRect(x: 0, y: 0, width: size, height: height))
        return withExtendedLifetime(context) {
            let pixels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt32.self), count: size * height)
            guard let button = uniqueButton(pixels, stride: size, height: height),
                  let label = nameBounds(pixels, stride: size, x: button.x, y: button.y,
                                         glyphHeight: button.glyphHeight) else { return nil }
            // 直接换回原图像素，保留文字周边留白供 Paddle 和 Vision 识别。
            let sx = rect.width / Double(size), sy = rect.height / Double(height)
            let textLeft = left + Int(Double(label.lowerBound) * sx)
            let textTop = top + Int(Double(button.y - 22) * sy)
            return PickPrompt(detected: true, score: button.score,
                              x: left + Int(Double(button.x) * sx), y: top + Int(Double(button.y) * sy),
                              textX: textLeft, textY: textTop,
                              textWidth: min(image.width - textLeft, Int(ceil(Double(label.count) * sx))),
                              textHeight: Int(ceil(44 * sy)), isTransitioning: false, isExcludedIcon: false,
                              isLKeyPresent: false, requiresScroll: false, text: "", confidence: 0,
                              nameHasVisibleText: true)
        }
    }

    /// 在交互列中提取蓝色连通域。多个可信 X 同时出现时无法判断焦点，直接跳过。
    private static func uniqueButton(_ pixels: UnsafeBufferPointer<UInt32>, stride width: Int, height: Int)
        -> (x: Int, y: Int, glyphHeight: Int, score: Double)? {
        let columns = 430
        // 四周留一圈零值，八邻域扩展不会跨行。
        var mask = [UInt8](repeating: 0, count: columns * height)
        for y in 12..<(height - 12) {
            for x in 12..<(columns - 12) {
                let p = pixels[y * width + x]
                let b = Int(p & 255)
                if b < 145 { continue }
                let g = Int((p >> 8) & 255), r = Int((p >> 16) & 255)
                if b - r >= 46, b - g >= 12, g > r { mask[y * columns + x] = 1 }
            }
        }
        let offsets = [-columns - 1, -columns, -columns + 1, -1, 1, columns - 1, columns, columns + 1]
        var points: [Int] = []
        var found: (x: Int, y: Int, glyphHeight: Int, score: Double)?
        for index in mask.indices where mask[index] != 0 {
            points.removeAll(keepingCapacity: true)
            points.append(index)
            mask[index] = 0
            var left = index % columns, right = left
            let top = index / columns
            var bottom = top, cursor = 0
            while cursor < points.count {
                let point = points[cursor]
                cursor += 1
                left = min(left, point % columns)
                right = max(right, point % columns)
                bottom = max(bottom, point / columns)
                for offset in offsets where mask[point + offset] != 0 {
                    mask[point + offset] = 0
                    points.append(point + offset)
                }
            }
            let w = right - left + 1, h = bottom - top + 1
            let cx = (right + left) / 2, cy = (bottom + top) / 2
            guard (10...30).contains(w), (12...34).contains(h), w * 10 >= h * 6, w * 10 <= h * 12,
                  cx >= 48, cy >= 48, cy < height - 48 else { continue }
            // X 的四端、斜线交点均须出现。剔除蓝色方块、箭头、竖线和字母 Y。
            var parts = 0, diagonal = 0
            for point in points {
                let dx = Double(point % columns - left) / Double(w - 1) - 0.5
                let dy = Double(point / columns - top) / Double(h - 1) - 0.5
                if abs(abs(dx) - abs(dy)) <= 0.21 { diagonal += 1 }
                if abs(dx) <= 0.14, abs(dy) <= 0.14 { parts |= 16 }
                if abs(dx) >= 0.25, abs(dy) >= 0.25 { parts |= 1 << ((dx > 0 ? 1 : 0) + (dy > 0 ? 2 : 0)) }
            }
            let score = Double(diagonal) / Double(points.count)
            guard parts == 31, score >= 0.80, points.count >= w * h / 7,
                  hasButtonDisk(pixels, stride: width, x: cx, y: cy, glyphHeight: h) else { continue }
            if found != nil { return nil }
            found = (cx, cy, h, score)
        }
        return found
    }

    /// 用深灰圆底的内圈和外缘复核字形，避免把地图上的蓝色交叉纹理当成交互键。
    private static func hasButtonDisk(_ pixels: UnsafeBufferPointer<UInt32>, stride width: Int,
                                      x: Int, y: Int, glyphHeight: Int) -> Bool {
        var dark = 0, edge = 0
        for i in 0..<16 {
            let angle = Double(i) * .pi / 8
            let dx = cos(angle) * Double(glyphHeight), dy = sin(angle) * Double(glyphHeight)
            // 在同一方向采样，外缘可有亮边，也可能是与底色不同的场景背景。
            func pixel(_ radius: Double) -> UInt32 {
                pixels[(y + Int((dy * radius).rounded())) * width + x + Int((dx * radius).rounded())]
            }
            let p = pixel(0.74)
            let b = Int(p & 255), g = Int((p >> 8) & 255), r = Int((p >> 16) & 255)
            let peak = max(b, g, r)
            guard (16...135).contains(peak), peak - min(b, g, r) <= 55 else { continue }
            dark += 1
            for radius in [0.96, 1.10, 1.25, 1.4] {
                let outside = pixel(radius)
                if abs(Int(outside & 255) - b) + abs(Int((outside >> 8) & 255) - g)
                    + abs(Int((outside >> 16) & 255) - r) >= 54 {
                    edge += 1
                    break
                }
            }
        }
        return dark >= 12 && edge >= 5
    }

    /// 与原版 TextRectExtractor 的灰度阈值一致。绿色等掉落名称即使蓝色分量很低也能形成笔画。
    private static func isTextPixel(_ pixel: UInt32) -> Bool {
        let r = Int((pixel >> 16) & 255), g = Int((pixel >> 8) & 255), b = Int(pixel & 255)
        return 77 * r + 150 * g + 29 * b > 160 * 256
    }

    /// 沿 X 所在行分离选择箭头、物品图标和名称。各段间距随手柄界面缩放。
    private static func nameBounds(_ pixels: UnsafeBufferPointer<UInt32>, stride width: Int,
                                   x: Int, y: Int, glyphHeight: Int)
        -> Range<Int>? {
        let start = x + 32, end = min(x + 410, width)
        var columns: [Int] = []
        for column in start..<end {
            var count = 0
            for row in (y - 18)...(y + 18) {
                if isTextPixel(pixels[row * width + column]) { count += 1 }
            }
            if count >= 2 { columns.append(column) }
        }
        // 实际手柄列表有两个间隔。只跳过第一个会把花朵图标当作整段文字。
        let unit = min(26, max(16, glyphHeight))
        let nameLimit = x + 8 * unit
        guard var first = columns.first, first <= nameLimit else { return nil }
        let hasPointer = first - x < unit * 19 / 10
        var last = first
        for column in columns.dropFirst() {
            let gap = column - last
            // 箭头与高亮框左边缘可能分开，保留两者直至到达图标区域。
            if hasPointer && column - x < 3 * unit {
                last = column
                continue
            }
            // 数量角标紧贴图标右下方，连起来比普通图标宽。仅在箭头之后的图标区放宽，
            // 并要求后方仍有分隔和完整名称，避免跳过无图标行的前几个字。
            let countedIcon = hasPointer && first - x >= 3 * unit && last - x <= unit * 13 / 2
                && column - x >= unit * 11 / 2
            if gap >= max(9, unit * 9 / 20), last - first <= unit * 17 / 10 || countedIcon,
               first - x <= unit * 9 / 2, column >= x + 3 * unit, column <= nameLimit {
                first = column
            } else if gap > max(21, unit) {
                // 全角右引号后可能留出约 20 像素空白，仍需保留后面的「的种子」等文字。
                break
            }
            last = column
        }
        // 列表只有箭头和物品图标时，不能把图案的细节送入名称识别。
        if hasPointer && last - x <= unit * 11 / 2 && last - first <= unit * 17 / 10 { return nil }
        guard last - first >= 16 else { return nil }
        // 至少有两行横向扫过多个独立笔画，且笔画分布在中心线上下。
        var strokes = 0, above = false, below = false
        for row in (y - 15)...(y + 15) {
            var previous = false, runs = 0
            for column in first...last {
                let ink = isTextPixel(pixels[row * width + column])
                if ink && !previous { runs += 1 }
                previous = ink
            }
            if runs >= 3 { strokes += 1 }
            // 单字「盐」「糖」的上半部笔画较少，仍要求上下都有笔画且整行有足够细节。
            if runs >= 2 {
                if row <= y - 4 { above = true }
                if row >= y + 4 { below = true }
            }
        }
        guard strokes >= 4, above, below else { return nil }
        return (first - 5)..<min(width, last + 8)
    }
}
