import CoreGraphics
import Foundation
import Vision

/// 仅在奖励标题和单排卡片同时命中时生成调试图。此处不推断物品名称或数量。
enum DebugRewardRecognition {
    /// 复用剧情的 Vision 设备回退，独立保存本功能的故障冷却时间。
    private static let reader = StoryTextRecognition()

    /// 以画面中心为锚点适配宽高比。仅截取原版 1080P 的 1480×220 奖励条带。
    static func annotatedBand(in image: CGImage) -> CGImage? {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let scale = min(width / 1920, height / 1080)
        guard scale >= 0.5, !Task.isCancelled else { return nil }
        let band = CGRect(x: width / 2 - 740 * scale, y: height / 2 - 96 * scale,
                          width: 1480 * scale, height: 220 * scale)
        guard let crop = image.cropping(to: band.integral) else { return nil }
        let cards = cardRects(in: crop)
        guard !cards.isEmpty, !Task.isCancelled, hasRewardTitle(in: image, scale: scale),
              let output = context(width: 1480, height: 220) else { return nil }
        output.draw(crop, in: CGRect(x: 0, y: 0, width: 1480, height: 220))
        output.setStrokeColor(red: 0.1, green: 1, blue: 0.2, alpha: 1)
        output.setLineWidth(2)
        for card in cards {
            // 分析结果相对图像左上角，绘制路径则以左下角为原点。
            output.stroke(CGRect(x: card.minX, y: 220 - card.maxY, width: card.width, height: card.height))
        }
        return output.makeImage()
    }

    /// 仅复核卡片上方的居中标题，整行匹配避免把「可能获得奖励」当作已经领奖。
    private static func hasRewardTitle(in image: CGImage, scale: CGFloat) -> Bool {
        let area = CGRect(x: CGFloat(image.width) / 2 - 330 * scale,
                          y: CGFloat(image.height) / 2 - 390 * scale, width: 660 * scale, height: 290 * scale)
        guard let title = image.cropping(to: area.integral),
              let lines = try? reader.read(title, background: true) else { return false }
        return lines.contains { line in
            guard abs(line.boundingBox.midX - 0.5) < 0.12, line.boundingBox.height >= 0.055,
                  let result = line.topCandidates(1).first, result.confidence >= 0.5 else { return false }
            let text = result.string.filter { $0.isLetter || $0.isNumber }
            return ["获得", "获得奖励", "获得物品", "获得道具", "恭喜获得", "挑战达成"].contains(text)
        }
    }

    /// 在半尺寸条带中用等价于 HSV 饱和度 ≤20、明度 190～249 的条件寻找数量底色。
    private static func cardRects(in band: CGImage) -> [CGRect] {
        let width = 740, height = 110, stride = width + 2
        guard let sample = context(width: width, height: height), let bytes = sample.data else { return [] }
        sample.interpolationQuality = .low
        sample.draw(band, in: CGRect(x: 0, y: 0, width: width, height: height))
        let rgb = bytes.assumingMemoryBound(to: UInt8.self)
        // 四边各补一个空像素，连通域不会绕行到相邻行。
        var mask = [Bool](repeating: false, count: stride * (height + 2))
        for y in 0..<height {
            for x in 0..<width {
                let p = y * sample.bytesPerRow + 4 * x
                let value = max(rgb[p], rgb[p + 1], rgb[p + 2])
                if value >= 190, value <= 249,
                   Int(value - min(rgb[p], rgb[p + 1], rgb[p + 2])) * 255 <= 20 * Int(value) {
                    mask[(y + 1) * stride + x + 1] = true
                }
            }
        }

        // 与原版 DetectCardRects 一致，仅保留尺寸、面积和高度符合数量条的八连通域。
        var strips = [CGRect]()
        let neighbors = [-stride - 1, -stride, -stride + 1, -1, 1, stride - 1, stride, stride + 1]
        var queue = [Int]()
        for start in mask.indices where mask[start] {
            mask[start] = false
            queue.removeAll(keepingCapacity: true)
            queue.append(start)
            var i = 0, left = width, right = 0, top = height, bottom = 0
            while i < queue.count {
                let p = queue[i], x = p % stride - 1, y = p / stride - 1
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
                for delta in neighbors where mask[p + delta] {
                    mask[p + delta] = false
                    queue.append(p + delta)
                }
                i += 1
            }
            let strip = CGRect(x: left * 2, y: top * 2, width: (right - left + 1) * 2, height: (bottom - top + 1) * 2)
            if queue.count >= 300, (69...169).contains(strip.width), (15...76).contains(strip.height), strip.midY >= 88 {
                strips.append(strip)
            }
        }

        // 按底边中位数排除偏离主行的高亮块，再统一回推完整的 125×153 卡片。
        guard !strips.isEmpty else { return [] }
        strips.sort { $0.maxY < $1.maxY }
        let median = strips[strips.count / 2].maxY
        let row = strips.filter { abs($0.maxY - median) <= 76 }
        let bottom = row[row.count / 2].maxY
        let bounds = CGRect(x: 0, y: 0, width: 1480, height: 220)
        return row.map { CGRect(x: $0.midX - 62, y: bottom - 153, width: 125, height: 153) }
            .filter { bounds.contains($0) }
    }

    /// 固定通道顺序，兼容窗口捕获的 BGRA 和本地图片的不同色彩空间。
    private static func context(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }
}
