import CoreGraphics
import Foundation
import ImageIO

/// 用原版图标合成游戏界面，不需要启动游戏或提交兑换码。
enum RedeemMenuChecks {
    /// 覆盖分辨率、非 16:9、深色工具栏、过渡帧和其他页面的同名按钮。
    static func run(resources: URL) {
        /// 使用构建产物中的真实模板。
        func load(_ name: String) -> CGImage {
            let url = resources.appending(path: "AutoStory/\(name).png")
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                fatalError("缺少兑换码入口模板 \(name)")
            }
            return image
        }
        let paimon = load("paimon_menu"), arrow = load("esc_return_button"), gear = load("MapSettingsButton")
        let closeIcon = load("page_close")
        for (width, height) in [(1920, 1080), (1280, 720), (1920, 1200), (2560, 1440)] {
            let scale = min(CGFloat(width) / 1920, CGFloat(height) / 1080)
            let gearY = CGFloat(height) - 255 * scale
            /// 将左上原点的预期中心转到绘图上下文的左下原点。
            func frame(_ icons: [(CGImage, CGFloat, CGFloat)], invert: Bool = false, touch: Bool = false) -> CGImage {
                let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                context.setFillColor(CGColor(gray: 0.20, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.interpolationQuality = .medium
                for (icon, x, y) in icons {
                    // 复现触屏布局中派蒙、设置齿轮和返回键使用不同比例的情况。
                    let factor: CGFloat = touch ? (icon === paimon ? 1.28 : (icon === gear ? 1.7 : 1)) : 1
                    let w = (CGFloat(icon.width) * scale * factor).rounded()
                    let h = (CGFloat(icon.height) * scale * factor).rounded()
                    let rect = CGRect(x: (x * scale - w / 2).rounded(), y: (CGFloat(height) - y - h / 2).rounded(),
                                      width: w, height: h)
                    context.draw(icon, in: rect)
                    if invert && (icon === gear || icon === closeIcon) {
                        context.setBlendMode(.difference)
                        context.setFillColor(CGColor(gray: 1, alpha: 1))
                        context.fill(rect)
                    }
                }
                return context.makeImage()!
            }
            /// 原有键鼠路径与控制器路径使用相同的图片。
            func recognize(_ icons: [(CGImage, CGFloat, CGFloat)], invert: Bool = false) -> RedeemMenuRecognition.Target? {
                RedeemMenuRecognition.target(in: frame(icons, invert: invert), resources: resources)
            }
            let hud = (paimon, CGFloat(46), 42 * scale)
            let back = (arrow, CGFloat(45), 47 * scale)
            let settings = (gear, CGFloat(45), gearY)
            guard case .openMenu(let point) = recognize([hud]) else { fatalError("\(width) 派蒙入口识别失败") }
            precondition(abs(point.x * CGFloat(width) - 46 * scale) < 3 && abs(point.y * CGFloat(height) - 42 * scale) < 3)
            guard case .openSettings(let target) = recognize([back, settings], invert: width == 1280) else {
                fatalError("\(width) 设置入口识别失败")
            }
            precondition(abs(target.x * CGFloat(width) - 45 * scale) < 3 && abs(target.y * CGFloat(height) - gearY) < 3)
            precondition(recognize([]) == nil)
            precondition(recognize([back]) == nil)
            precondition(recognize([settings]) == nil)
            precondition(recognize([back, (gear, 45, CGFloat(height) - 63 * scale)]) == nil)
            precondition(recognize([back, settings, (paimon, 102, 48 * scale)]) == nil)
            precondition(recognize([back, settings, (gear, 45, gearY - 86 * scale)]) == nil)
            precondition(recognize([hud, (paimon, 102, 48 * scale)]) == nil)

            // 包含和不包含 macOS 标题栏时，触屏入口都必须返回实测位置。时钟和退出所在区域不能替代齿轮。
            for offset: CGFloat in [0, 32] {
                let touchHUD = (paimon, CGFloat(73), (69 + offset) * scale)
                let touchBack = (arrow, CGFloat(60), (60 + offset) * scale)
                let touchGear = (gear, CGFloat(60), CGFloat(height) * 0.82)
                let world = frame([touchHUD], touch: true)
                let menu = frame([touchBack, touchGear], invert: true, touch: true)
                guard case .openMenu(let first) = RedeemMenuRecognition.target(in: world, resources: resources),
                      case .openSettings(let second) = RedeemMenuRecognition.target(in: menu, resources: resources)
                else { fatalError("\(width) 触屏派蒙或设置齿轮未识别") }
                precondition(hypot(first.x * CGFloat(width) - 73 * scale, first.y * CGFloat(height) - touchHUD.2) < 4)
                precondition(hypot(second.x * CGFloat(width) - 60 * scale, second.y * CGFloat(height) - touchGear.2) < 4)
                let exitOnly = frame([touchBack, (gear, 60, CGFloat(height) * 0.94)], invert: true, touch: true)
                precondition(RedeemMenuRecognition.target(in: exitOnly, resources: resources) == nil)
            }

            // 手柄不要求出现键鼠版返回箭头，但单独的齿轮和不完整的名片均不足以进入设置。
            var page = RedeemCodePage([], controller: true, allowMenu: true)
            page.readIcons(in: frame([hud]), resources: resources, returning: false)
            precondition(page.location == .world && page.navigate == .click(point))
            var gearOnly = RedeemCodePage([.init("世界等级", 0.15, 0.24)], controller: true, allowMenu: true)
            gearOnly.readIcons(in: frame([settings]), resources: resources, returning: false)
            precondition(gearOnly.location == nil)
            var profile = RedeemCodePage([.init("世界等级", 0.15, 0.24), .init("队伍配置", 0.23, 0.51)],
                                         controller: true, allowMenu: true)
            profile.readIcons(in: frame([settings]), resources: resources, returning: false)
            precondition(profile.location == .menu && profile.back == nil)
            var returning = RedeemCodePage([], controller: true, allowMenu: true)
            returning.readIcons(in: frame([back, settings]), resources: resources, returning: true)
            guard case .click(let arrowPoint) = returning.back else { fatalError("未识别菜单返回图标") }
            precondition(returning.location == .menu && abs(arrowPoint.y * CGFloat(height) - back.2) < 3)
            let close = (closeIcon, CGFloat(width) / scale - 55, 60 * scale)
            let settingsFrame = frame([close])
            precondition(RedeemMenuRecognition.back(in: settingsFrame, resources: resources, settings: true) != nil)
            precondition(RedeemMenuRecognition.back(in: settingsFrame, resources: resources, settings: false) == nil)
            // 触屏账户页是浅底深色关闭图标，不得在派蒙菜单上当作返回键。
            let touchClose = frame([(closeIcon, CGFloat(width) / scale - 95, 92 * scale)], invert: true)
            precondition(RedeemMenuRecognition.back(in: touchClose, resources: resources, settings: true) != nil)
            precondition(RedeemMenuRecognition.back(in: touchClose, resources: resources, settings: false) == nil)
        }
        print("兑换码入口、设置齿轮、归一化坐标和不确定画面检查通过")
    }
}
