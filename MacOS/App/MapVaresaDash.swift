import CoreGraphics
import Foundation

/// 单个路线段内的瓦雷莎疾冲状态。只读取游戏画面，不发送操作。
struct MapVaresaDash {
    /// 没有观察到夜魂条时，不能把未显示误判为已经耗尽。
    private var sawNightsoul = false
    /// 上次按下战技的时间，避免同一充能被连续触发。
    private var lastCast: ContinuousClock.Instant?

    /// 飞行、跳跃及起跳前一段禁用。给滑行减速预留原版的 50 米距离。
    static func canEnter(mode: String, nextMode: String?, distance: Double) -> Bool {
        (mode == "run" || mode == "dash") && nextMode != "jump" && distance > 50
    }

    /// 首次需要青色菱形充能；接续时还要看到本轮粉色夜魂条下降。
    mutating func shouldCast(in frame: CGImage, at now: ContinuousClock.Instant = .now) -> Bool {
        let width = Double(frame.width)
        let height = Double(frame.height)
        let scale = width / 1920
        if let lastCast {
            // 角色相对画面中心定位，留出跑动时夜魂条上下漂移的范围。
            let bar = CGRect(x: width / 2 - 169 * scale, y: height / 2 - 120 * scale,
                             width: 70 * scale, height: 240 * scale)
            guard let pink = Self.mask(frame, region: bar, matches: { r, g, b in
                r >= 160 && (80...225).contains(g) && (95...245).contains(b) && r - g > 30 && b - g > -10
            }) else { return false }
            let pixels = Double(pink.count(where: { $0 })) / (scale * scale)
            if pixels >= 100 { sawNightsoul = true }
            guard sawNightsoul, pixels < 800, now - lastCast >= .milliseconds(500) else { return false }
        }

        // 技能图标锚定在右下角，适配 16:10 窗口。
        let charges = CGRect(x: width - 254 * scale, y: height - 136 * scale,
                             width: 40 * scale, height: 18 * scale).integral
        guard let cyan = Self.mask(frame, region: charges, matches: { r, g, b in
            r <= 30 && (200...240).contains(g) && b >= 225
        }), Self.hasCharge(cyan, width: Int(charges.width), scale: scale) else { return false }
        lastCast = now
        sawNightsoul = false
        return true
    }

    /// 仅为待识别的小区域分配像素缓存，按 RGB 通道阈值生成掩码。
    private static func mask(_ frame: CGImage, region: CGRect,
                             matches: (Int, Int, Int) -> Bool) -> [Bool]? {
        guard CGRect(x: 0, y: 0, width: frame.width, height: frame.height).contains(region.integral),
              let crop = frame.cropping(to: region.integral),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                                      bytesPerRow: crop.width * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { return nil }
        context.draw(crop, in: CGRect(origin: .zero, size: region.integral.size))
        return withExtendedLifetime(context) {
            let pixels = data.assumingMemoryBound(to: UInt8.self)
            return stride(from: 0, to: crop.width * crop.height * 4, by: 4).map { i in
                matches(Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
            }
        }
    }

    /// 按四邻域连通面积排除零散噪点和高亮图标，任意一个有效充能即可施放。
    private static func hasCharge(_ cyan: [Bool], width: Int, scale: Double) -> Bool {
        let minimum = max(3, Int((8 * scale * scale).rounded()))
        let maximum = max(60, Int((300 * scale * scale).rounded()))
        var remaining = cyan
        for start in remaining.indices where remaining[start] {
            remaining[start] = false
            var stack = [start]
            var area = 0
            while let current = stack.popLast() {
                area += 1
                for next in [current - width, current + width, current - 1, current + 1]
                    where remaining.indices.contains(next) && remaining[next] {
                    if abs(current - next) == 1 && current / width != next / width { continue }
                    remaining[next] = false
                    stack.append(next)
                }
            }
            if (minimum...maximum).contains(area) { return true }
        }
        return false
    }
}
