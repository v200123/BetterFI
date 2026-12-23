import AppKit

/// 仅用内存图像和本机 Vision 验证奖励条带，不连接游戏、读取用户截图或写入调试目录。
@main
@MainActor
struct DebugRewardRecognitionChecks {
    /// 按游戏画面中心绘制近似原版尺寸的奖励卡片与标题。
    private static func page(_ title: String, width: Int, height: Int, count: Int, shift: CGFloat = 0,
                             stripColor: CGFloat = 0.9) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(gray: 0.15, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        let scale = min(CGFloat(width) / 1920, CGFloat(height) / 1080)
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let heading = NSAttributedString(string: title, attributes: [
            .font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.white
        ])
        heading.draw(at: CGPoint(x: shift - heading.size().width / 2, y: 220))
        for index in 0..<count {
            let x = (CGFloat(index) - CGFloat(count - 1) / 2) * 146 - 62
            context.setFillColor(red: 0.45, green: 0.29, blue: 0.57, alpha: 1)
            context.fill(CGRect(x: x, y: -75, width: 125, height: 153))
            context.setFillColor(gray: stripColor, alpha: 1)
            context.fill(CGRect(x: x, y: -75, width: 125, height: 28))
            NSAttributedString(string: "100", attributes: [
                .font: NSFont.systemFont(ofSize: 19), .foregroundColor: NSColor.black
            ]).draw(at: CGPoint(x: x + 45, y: -72))
        }
        return context.makeImage()!
    }

    /// 框线必须落在真实卡片位置，不只检查输出尺寸。
    private static func check(_ image: CGImage, count: Int) {
        guard let band = DebugRewardRecognition.annotatedBand(in: image) else {
            preconditionFailure("漏识别 \(image.width)×\(image.height) 的 \(count) 张奖励卡片")
        }
        precondition(band.width == 1480 && band.height == 220)
        let data = band.dataProvider!.data!
        let bytes = CFDataGetBytePtr(data)!
        for index in 0..<count {
            let left = 740 + (2 * index - count + 1) * 73 - 62
            let hasBorder = (left - 3...left + 3).contains { x in
                let p = band.bytesPerRow * 110 + 4 * x
                return bytes[p] < 60 && bytes[p + 1] > 235 && bytes[p + 2] < 80
            }
            precondition(hasBorder, "第 \(index + 1) 张卡片没有正确框选")
        }
    }

    /// 正样本覆盖不同屏幕比例、分辨率及奖励数量，负样本分别干扰标题、位置、条带颜色和数量。
    static func main() {
        check(page("获得奖励", width: 1920, height: 1080, count: 4), count: 4)
        check(page("获得物品", width: 1440, height: 900, count: 3), count: 3)
        check(page("获得", width: 1280, height: 720, count: 1), count: 1)
        for image in [page("", width: 1920, height: 1080, count: 4),
                      page("可能获得奖励", width: 1920, height: 1080, count: 4),
                      page("获得奖励", width: 1920, height: 1080, count: 4, shift: 180),
                      page("获得奖励", width: 1920, height: 1080, count: 0),
                      page("获得物品", width: 1440, height: 900, count: 4, stripColor: 1)] {
            precondition(DebugRewardRecognition.annotatedBand(in: image) == nil, "非结算页被错误保存")
        }
        print("奖励页局部标题复核、16:9 和 16:10 条带定位、单卡与多卡框选、五组负样本检查通过。")
    }
}
