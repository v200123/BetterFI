import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// 合成界面离线检查，不启动 BetterFI，不连接游戏。传入资源目录和可选的 --vision 执行系统文字识别。
@main
struct GameEntryVisionChecks {
    /// 使用生产代码的数据转换和置信度规则。
    private typealias Line = GameEntryVision.Line
    /// 图标中心以左上角为原点。
    private typealias Icon = (path: String, x: CGFloat, y: CGFloat)

    /// 合成画面保留原始间隔，验证 Vision 的分词结果。
    private typealias Label = (text: String, x: CGFloat, y: CGFloat)

    /// 不同尺寸下分别绘制图标、标签和空白背景。
    private static func frame(_ resources: URL, _ icons: [Icon] = [], labels: [Label] = [],
                              width: Int = 1920, height: Int = 1080, iconScale: CGFloat = 1) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let scale = min(CGFloat(width) / 1920, CGFloat(height) / 1080)
        for icon in icons {
            let url = resources.appending(path: "\(icon.path).png")
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fatalError("缺少 \(icon.path)") }
            let w = (CGFloat(image.width) * scale * iconScale).rounded()
            let h = (CGFloat(image.height) * scale * iconScale).rounded()
            context.draw(image, in: CGRect(x: (icon.x * CGFloat(width) - w / 2).rounded(),
                                           y: ((1 - icon.y) * CGFloat(height) - h / 2).rounded(), width: w, height: h))
        }
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 38 * scale, nil)
        for label in labels {
            let text = NSAttributedString(string: label.text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
            ])
            let line = CTLineCreateWithAttributedString(text)
            let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
            context.textPosition = CGPoint(x: label.x * CGFloat(width) - bounds.midX,
                                           y: (1 - label.y) * CGFloat(height) - bounds.midY)
            CTLineDraw(line, context)
        }
        return context.makeImage()!
    }

    /// 位置和场景一起验证，防止把 Vision 的左下原点用于真实点击。
    static func main() throws {
        let resources = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let blank = frame(resources)
        /// 未提供图片时，使用没有任何图标的背景。
        func scene(_ lines: [Line], _ image: CGImage = blank) -> GameEntryScene {
            GameEntryVision.classify(lines, in: image, resources: resources)
        }
        let prompt = Line("点击进入", 0.5, 0.81)
        for text in ["点 击 进 入", "点击任意处进入游戏", "TAP TO BEGIN", "Click to Begin"] {
            let line = Line(text, 0.52, 0.83)
            precondition(scene([line]) == .enter(line.point))
        }

        // 边角常驻标签不阻止进门，居中的同名弹窗仍需人工处理。
        let corners = [Line("适龄提示", 0.07, 0.92), Line("已登录", 0.12, 0.09), Line("退出登录", 0.96, 0.56)]
        precondition(scene(corners + [prompt]) == .enter(prompt.point))
        precondition(scene(corners + [prompt, Line("是否退出登录", 0.5, 0.44)]) == .manual)
        precondition(scene([prompt, Line("登录", 0.04, 0.09)]) == .manual)

        // 弹窗出现时，底层残留的登录门文字不授权操作。
        for title in ["选择服务器", "切换账号", "登录", "注册", "验证码", "适龄提示", "同意", "请阅读用户协议",
                      "隐私政策", "确认", "是否更新", "更新", "购买", "进入游戏", "Log In", "Verification Code",
                      "Privacy Policy", "Select Server", "Update Now", "Cancel"] {
            precondition(scene([prompt, Line(title, 0.49, 0.45, confidence: 0.2)]) == .manual, title)
        }
        for lines in [[], [Line("进入", 0.5, 0.83)], [Line("点击进入活动", 0.5, 0.83)], [Line("点击进入", 0.1, 0.78)],
                      [Line("点击进入", 0.5, 0.36)], [Line("点击进入", 0.5, 0.81, confidence: 0.1)],
                      [prompt, Line("点击进入", 0.51, 0.9)], [prompt, Line("活动", 0.56, 0.81)],
                      [prompt, Line("正在检查更新", 0.5, 0.61)], [Line("正在验证游戏资源", 0.5, 0.82)],
                      [Line("正在登录", 0.5, 0.78)], [Line("正在自动登录", 0.5, 0.78)],
                      [prompt, Line("正在验证", 0.5, 0.58)]] {
            precondition(scene(lines) == .unknown)
        }

        // 每次启动都从触屏进入。即使 UID、等级和血量都可见，缺少派蒙入口也不能报成功。
        let hud: Icon = ("AutoStory/paimon_menu", 0.03, 0.05)
        let uid = Line("UID: 123456789", 0.92, 0.96)
        let hp = Line("15222 / 18888", 0.5, 0.91)
        precondition(scene([uid]) == .unknown && scene([uid, hp]) == .unknown)
        let stats = [uid, hp, Line("Lv.90", 0.4, 0.91)]
        precondition(scene(stats) == .unknown)
        precondition(scene(stats + [prompt]) == .enter(prompt.point))
        precondition(scene([], frame(resources, [("AutoStory/esc_return_button", 0.03, 0.05)])) == .unknown)
        let claim = Line("点击领取", 0.5, 0.84)
        let daily = Line("点击领取今日空月祝福奖励", 0.501, 0.808)
        let remaining = Line("剩余13天", 0.5, 0.857)
        let close = Line("点击任意位置关闭", 0.5, 0.83)
        let title = Line("获得", 0.5, 0.28)
        precondition(scene([claim]) == .unknown && scene([title, close]) == .unknown)
        precondition(scene([daily, remaining]) == .unknown)
        for (width, height) in [(1920, 1080), (1280, 800)] {
            /// 用真实图标构造该尺寸的截图。
            func icons(_ items: [Icon]) -> CGImage { frame(resources, items, width: width, height: height) }
            // 触屏派蒙入口通常比随包的桌面模板大约 28%。
            precondition(scene([], icons([hud])) == .world)
            let touchWorld = frame(resources, [hud], width: width, height: height, iconScale: 1.28)
            precondition(scene([], touchWorld) == .world && scene(stats, touchWorld) == .world)
            precondition(scene([Line("验证", 0.5, 0.4)], touchWorld) == .manual)
            let door: Icon = ("GameLoading/enter_game", 0.5, 0.81)
            let entry = icons([door])
            guard case .enter(let point) = scene([], entry) else { fatalError("\(width) 未识别入口模板") }
            precondition(abs(point.x - door.x) < 0.005 && abs(point.y - door.y) < 0.005)
            precondition(scene([Line("点击进入活动", 0.51, 0.81)], entry) == .unknown)
            precondition(scene([prompt], icons([door, ("GameLoading/choose_enter_game", 0.5, 0.58)])) == .manual)
            for name in ["girl_moon", "welkin_moon_logo"] {
                let moon = icons([("GameLoading/\(name)", 0.5, 0.69)])
                precondition(scene([claim], moon) == .welkin(claim.point), "\(width) \(name)")
                precondition(scene([claim, Line("购买", 0.67, 0.74)], moon) == .manual)
                precondition(scene([], moon) == .unknown)
            }
            // 触屏版的整句提示在底座下方，剩余天数每天变化，不参与点击定位。
            let touchMoon = frame(resources, [("GameLoading/welkin_moon_logo", 0.5, 0.662)],
                                  width: width, height: height, iconScale: 1.22)
            precondition(scene([daily, remaining], touchMoon) == .welkin(daily.point))
            precondition(scene([daily, Line("立即续费", 0.5, 0.45)], touchMoon) == .manual)
            precondition(scene([daily, claim], touchMoon) == .unknown)
            precondition(scene([Line(daily.label + "活动", 0.5, 0.81)], touchMoon) == .unknown)
            precondition(scene([Line(daily.label, 0.5, 0.32)], touchMoon) == .unknown)
            precondition(scene([Line(daily.label, 0.5, 0.81, confidence: 0.2)], touchMoon) == .unknown)
            let card = icons([("AutoStory/primogem", 0.5, 0.48)])
            precondition(scene([title, close], card) == .reward(close.point))
            precondition(scene([close], card) == .unknown && scene([title], card) == .unknown)
        }
        print("自动进入游戏离线判别通过，已检查弹窗、登录门、月卡、原石和大世界。")

        // 真实 Vision 可按需独立运行，打包时只依赖上方确定性检查。
        guard CommandLine.arguments.contains("--vision") else { return }
        for text in ["点击进入", "点击任意处进入游戏", "TAP TO BEGIN"] {
            let image = frame(resources, labels: [(text, 0.51, 0.81)])
            guard case .enter(let target) = try GameEntryVision.read(image, resources: resources)
            else { fatalError("未识别 \(text)") }
            precondition(abs(target.x - 0.51) < 0.012 && abs(target.y - 0.81) < 0.02)
        }
        // 还原带 macOS 标题栏的窗口比例，通过系统 OCR 验证完整文案与图标配合。
        let welkin = frame(resources, [("GameLoading/welkin_moon_logo", 0.5, 0.662)],
                           labels: [(daily.label, 0.5, 0.808), (remaining.label, 0.5, 0.857)],
                           width: 1920, height: 1116, iconScale: 1.22)
        let claimScene = try GameEntryVision.read(welkin, resources: resources)
        guard case .welkin(let target) = claimScene
        else { fatalError("未识别触屏空月祝福") }
        precondition(abs(target.x - 0.5) < 0.012 && abs(target.y - 0.808) < 0.02)
        let receipt = frame(resources, [("AutoStory/primogem", 0.5, 0.48)],
                            labels: [("获得", 0.5, 0.28), ("90", 0.5, 0.56), ("点击空白处关闭", 0.5, 0.78)],
                            width: 1920, height: 1116, iconScale: 1.22)
        let rewardScene = try GameEntryVision.read(receipt, resources: resources)
        guard case .reward(let dismiss) = rewardScene else { fatalError("未识别触屏原石奖励") }
        precondition(abs(dismiss.x - 0.5) < 0.012 && abs(dismiss.y - 0.78) < 0.02)
        let dialog = frame(resources, labels: [("点击进入", 0.5, 0.81), ("用户协议与隐私政策", 0.5, 0.34)])
        let blocked = try GameEntryVision.read(dialog, resources: resources)
        let world = try GameEntryVision.read(frame(resources, [hud]), resources: resources)
        precondition(blocked == .manual && world == .world)
        // 可从月卡页直接接手。领取后等动画结束，再关闭原石页并复核大世界。
        var flow = GameEntryFlow()
        let sequence = [claimScene, claimScene, .unknown, rewardScene, rewardScene, world, world, world]
        let expected: [GameEntryFlow.Step] = [.wait, .tap(target), .wait, .wait, .tap(dismiss), .wait, .wait, .ready]
        for (second, scene) in sequence.enumerated() {
            precondition(flow.observe(scene, elapsed: .seconds(second)) == expected[second])
        }
        print("自动进入游戏系统 OCR 合成画面检查通过。")
    }
}
