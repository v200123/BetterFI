import CoreGraphics
import Foundation
import ImageIO

/// 只负责识别兑换码任务的菜单和返回图标，不发出输入。位置以游戏截图左上角为原点，取值 0…1。
enum RedeemMenuRecognition {
    /// 已通过图标确认的下一步及其实际中心位置。
    enum Target: Equatable {
        case openMenu(CGPoint)
        case openSettings(CGPoint)
    }

    /// 各图标在触屏和桌面界面中的缩放比例及前景色不同。
    private enum IconKind { case paimon, arrow, gear, close }

    /// 读取与自动剧情共用的原版模板，缺少资源时不按固定坐标操作。
    private static func icon(_ name: String, resources: URL) -> CGImage? {
        let url = resources.appending(path: "AutoStory/\(name).png")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// 仅在已确认的菜单或设置页面中查找返回箭头、右上角关闭按钮。
    static func back(in image: CGImage, resources: URL, settings: Bool) -> CGPoint? {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let scale = min(width / 1920, height / 1080)
        guard scale >= 0.5, width > height else { return nil }
        let corner = CGRect(x: 0, y: 0, width: 146 * scale, height: 130 * scale).integral
        if let arrow = icon("esc_return_button", resources: resources),
           let point = locate(arrow, in: image, region: corner, scale: scale, kind: .arrow) {
            return CGPoint(x: point.x / width, y: point.y / height)
        }
        guard settings, let close = icon("page_close", resources: resources),
              let point = locate(close, in: image, region: corner.offsetBy(dx: width - corner.width, dy: 0),
                                 scale: scale, kind: .close) else { return nil }
        return CGPoint(x: point.x / width, y: point.y / height)
    }

    /// 离线测试和实际游戏使用同一条识别路径。
    static func target(in image: CGImage, resources: URL, profileVisible: Bool = false) -> Target? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = min(width / 1920, height / 1080)
        guard scale >= 0.5, width > height else { return nil }

        guard let paimon = icon("paimon_menu", resources: resources),
              let arrow = icon("esc_return_button", resources: resources) else { return nil }
        let corner = CGRect(x: 0, y: 0, width: 146 * scale, height: 130 * scale).integral
        let menu = locate(paimon, in: image, region: corner, scale: scale, kind: .paimon)
        let back = locate(arrow, in: image, region: corner, scale: scale, kind: .arrow)
        if let menu, back == nil, !profileVisible {
            return .openMenu(CGPoint(x: menu.x / width, y: menu.y / height))
        }

        // 聊天等界面也有返回箭头。必须再找到同列设置齿轮，且避开地图底部的设置按钮。
        // 手柄布局可能没有返回箭头，此时须先读到派蒙名片和菜单项，才在左边栏寻找唯一的齿轮。
        guard menu == nil, back != nil || profileVisible,
              let gear = icon("MapSettingsButton", resources: resources) else { return nil }
        let strip = CGRect(x: max(0, (back?.x ?? 0) - 48 * scale), y: height * 0.65,
                           width: (back == nil ? 140 : 96) * scale, height: height * 0.23).integral
        guard let settings = locate(gear, in: image, region: strip, scale: scale, kind: .gear) else { return nil }
        if let back, abs(settings.x - back.x) > 24 * scale { return nil }
        return .openSettings(CGPoint(x: settings.x / width, y: settings.y / height))
    }

    /// 在统一缩放的小图上计算灰度归一化相关系数。触屏设置页的关闭图标和菜单齿轮可能反色。
    private static func locate(_ template: CGImage, in image: CGImage, region: CGRect,
                               scale: CGFloat, kind: IconKind) -> CGPoint? {
        let threshold = kind == .gear ? 0.76 : 0.81
        let allowInversion = kind == .gear || kind == .close
        // 触屏派蒙约为桌面模板的 1.28 倍，齿轮约为 1.7 倍。返回图标保持原范围，避免放宽其他页面的匹配。
        let sizes: [Double]
        switch kind {
        case .gear:
            sizes = [0.8, 0.9, 1, 1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8]
        case .paimon:
            sizes = [0.9, 1, 1.1, 1.2, 1.25, 1.3, 1.35, 1.4]
        case .arrow, .close:
            sizes = [0.9, 1, 1.1]
        }
        return locate(template, in: image, region: region, scale: scale, sizes: sizes,
                      sampling: 0.625, threshold: threshold, allowInversion: allowInversion)
    }

    /// 菜单与启动页共用灰度匹配及候选去重。各调用方指定自己的搜索区域、采样比例和模板尺度。
    static func locate(_ template: CGImage, in image: CGImage, region: CGRect, scale: CGFloat,
                       sizes: [Double], sampling: Double, threshold: Double, allowInversion: Bool = false) -> CGPoint? {
        let ratio = sampling / scale
        let w = Int((region.width * ratio).rounded())
        let h = Int((region.height * ratio).rounded())
        guard w > 0, h > 0, let crop = image.cropping(to: region),
              let pixels = grayscale(crop, width: w, height: h) else { return nil }
        var best = threshold
        var center: CGPoint?
        for size in sizes {
            let tw = Int((Double(template.width) * sampling * size).rounded())
            let th = Int((Double(template.height) * sampling * size).rounded())
            guard tw > 0, th > 0, tw <= w, th <= h,
                  let pattern = grayscale(template, width: tw, height: th) else { continue }
            let count = Double(pattern.count)
            let mean = pattern.reduce(0, +) / count
            let centered = pattern.map { $0 - mean }
            let energy = centered.reduce(0) { $0 + $1 * $1 }
            guard energy > 0 else { continue }
            for y in 0...(h - th) {
                for x in 0...(w - tw) {
                    var sum = 0.0, squares = 0.0, product = 0.0
                    for row in 0..<th {
                        let start = (y + row) * w + x
                        for col in 0..<tw {
                            let value = pixels[start + col]
                            sum += value
                            squares += value * value
                            product += value * centered[row * tw + col]
                        }
                    }
                    let variance = squares - sum * sum / count
                    guard variance > 64 * count else { continue }
                    let score = (allowInversion ? abs(product) : product) / (variance * energy).squareRoot()
                    guard score > threshold else { continue }
                    let point = CGPoint(x: region.minX + (CGFloat(x) + CGFloat(tw) / 2) * region.width / CGFloat(w),
                                        y: region.minY + (CGFloat(y) + CGFloat(th) / 2) * region.height / CGFloat(h))
                    // 各尺度下的相邻匹配只取最高分，出现两个分离的候选则放弃。
                    if let center, hypot(center.x - point.x, center.y - point.y) > 14 * scale { return nil }
                    if score > best {
                        best = score
                        center = point
                    }
                }
            }
        }
        return center
    }

    /// 截图与模板使用一致的颜色转换和缩放方式。
    private static func grayscale(_ image: CGImage, width: Int, height: Int) -> [Double]? {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels.map(Double.init) : nil
    }
}
