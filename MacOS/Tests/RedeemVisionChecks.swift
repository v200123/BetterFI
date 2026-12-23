import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// 在内存中绘制简体中文界面，调用正式的 Vision 识别流程，不访问游戏或剪贴板。
enum RedeemVisionChecks {
    /// 文字和预期中心均使用截图左上角原点的归一化坐标。
    private typealias Label = (text: String, x: CGFloat, y: CGFloat)

    /// 每个标签独立绘制，测试中不直接向识别器提供任何文字或位置。
    private static func frame(_ labels: [Label], width: Int, paimon: CGImage? = nil) -> CGImage {
        let height = width * 9 / 16
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.94, green: 0.92, blue: 0.88, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let paimon {
            let scale = CGFloat(width) / 1920
            context.draw(paimon, in: CGRect(x: 28 * scale, y: CGFloat(height) - 63 * scale,
                                            width: CGFloat(paimon.width) * scale, height: CGFloat(paimon.height) * scale))
        }
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 38 * CGFloat(height) / 1080, nil)
        for label in labels {
            let text = NSAttributedString(string: label.text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.22, alpha: 1)
            ])
            let line = CTLineCreateWithAttributedString(text)
            let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
            context.textPosition = CGPoint(x: label.x * CGFloat(width) - bounds.midX,
                                           y: (1 - label.y) * CGFloat(height) - bounds.midY)
            CTLineDraw(line, context)
        }
        return context.makeImage()!
    }

    /// 测试入口与正式调用一致，关闭图标导航以隔离文字识别。
    static func run() async throws {
        /// 保持与运行中相同的 OCR 请求配置和置信度判断。
        func read(_ labels: [Label], width: Int = 1920, controller: Bool = false) async throws -> RedeemCodePage {
            try await RedeemCodePage.read(frame(labels, width: width), controller: controller, allowMenu: false)
        }
        /// 误差上限约为半个字，验证 Vision 坐标已正确翻转。
        func near(_ control: RedeemCodePage.Control?, _ label: Label) -> Bool {
            guard case .click(let point) = control else { return false }
            return abs(point.x - label.x) < 0.012 && abs(point.y - label.y) < 0.018
        }
        let title: Label = ("兑换奖励", 0.5, 0.30)
        let paste: Label = ("粘贴", 0.67, 0.46)
        let clear: Label = ("清除", 0.67, 0.46)
        let confirm: Label = ("兑换", 0.61, 0.66)
        let testCode: Label = ("TEST1234ABCD", 0.43, 0.46)

        // 同一窗口内粘贴和清除互斥，输入框内容必须逐字符相符。
        for width in [1920, 1280] {
            let empty = try await read([title, ("请输入兑换码", 0.43, 0.46), paste, confirm], width: width)
            precondition(empty.location == .dialog && empty.hasEmptyPrompt && near(empty.paste, paste) && near(empty.confirm, confirm)
                         && empty.codes.isEmpty && empty.clear == nil && empty.result == nil,
                         "\(width) 空窗口识别异常 \(empty)")
            let filled = try await read([title, testCode, clear, confirm], width: width)
            precondition(filled.location == .dialog && !filled.hasEmptyPrompt && filled.codes == [testCode.text] && filled.paste == nil
                         && near(filled.clear, clear) && near(filled.confirm, confirm) && filled.result == nil,
                         "\(width) 填入测试码后识别异常 \(filled)")
            // 同一空白弹窗反复出现时，最多补点一次；按钮变成清除后只按完整读数提交。
            var flow = RedeemCodeFlow(codes: [testCode.text])
            precondition(flow.next(empty) == .paste(empty.paste!, testCode.text))
            precondition(flow.next(empty) == .wait && flow.next(empty) == .wait)
            precondition(flow.next(empty) == .retryPaste(empty.paste!))
            precondition(flow.next(filled) == .input(filled.confirm!))
            precondition(flow.next(filled) == .wait && flow.pendingResult)
        }

        // 验证设置、账户以及手柄明确标注面键时的导航目标。
        let phrase = try await read([title, ("测试中文口令", 0.43, 0.46), clear, confirm])
        precondition(phrase.codes == ["测试中文口令"], "国服中文口令识别异常 \(phrase)")
        let account: Label = ("账户", 0.12, 0.68)
        let settings = try await read([("控制", 0.12, 0.25), ("声音", 0.12, 0.46), account])
        precondition(settings.location == .settings && near(settings.navigate, account), "设置页识别异常 \(settings)")
        let next: Label = ("前往兑换", 0.82, 0.39)
        let entry = try await read([account, ("兑换码", 0.35, 0.39), next])
        precondition(entry.location == .account && near(entry.navigate, next), "账户页识别异常 \(entry)")
        // 仿照 PlayCover 触屏账户页排列多行相似的跳转按钮，核对 Vision 返回的实际目标。
        let touchNext: Label = ("前往兑换", 0.865, 0.341)
        let touch = try await read([("控制", 0.115, 0.16), ("声音", 0.115, 0.415), ("账户", 0.115, 0.67),
                                    ("用户中心", 0.365, 0.265), ("点击跳转", 0.865, 0.265),
                                    ("兑换码", 0.354, 0.341), touchNext, ("点击跳转", 0.865, 0.417),
                                    ("点击跳转", 0.865, 0.494)], width: 1658)
        precondition(touch.location == .account && near(touch.navigate, touchNext), "触屏账户页识别异常 \(touch)")
        let controller = try await read([title, ("X 粘贴", 0.67, 0.46), ("A 兑换", 0.61, 0.66)], controller: true)
        precondition(controller.paste == .button("X") && controller.confirm == .button("A"),
                     "手柄面键识别异常 \(controller)")

        // 单独的按钮、区域外的成功字样、重复按钮都不能授权提交。
        let unrelated = try await read([paste, confirm, ("兑换成功", 0.1, 0.06)])
        precondition(unrelated.result == nil && unrelated.location == nil && unrelated.confirm == nil)
        let duplicate = try await read([title, confirm, ("兑换", 0.66, 0.77)])
        precondition(duplicate.location == .dialog && duplicate.confirm == nil)

        // 失败、限流和成功使用不同处置策略，保留底层窗口以模拟悬浮错误提示。
        let expired = try await read([title, testCode, clear, confirm, ("兑换码已过期", 0.5, 0.56)])
        precondition(expired.result == .rejected && expired.codes == [testCode.text] && near(expired.clear, clear),
                     "过期反馈或输入框识别异常 \(expired)")
        let invalid = try await read([("兑换码错误", 0.5, 0.48)])
        precondition(invalid.result == .rejected && invalid.confirm == nil, "错误反馈识别异常 \(invalid)")
        let blocked = try await read([("操作过于频繁，请稍后再试", 0.5, 0.48)])
        precondition(blocked.result == .blocked, "限流反馈识别异常 \(blocked)")
        let close: Label = ("确认", 0.5, 0.64)
        let accepted = try await read([("兑换成功", 0.5, 0.42), close])
        precondition(accepted.result == .accepted && near(accepted.confirm, close), "成功反馈识别异常 \(accepted)")
        print("兑换码 Vision 离线检查通过，覆盖简体中文导航、手柄面键、输入框、重复按钮与兑换反馈")
    }

    /// 从实际模板和绘制出的文字开始，完整回放手柄兑换全程，不发送输入或写入剪贴板。
    static func runNavigation(resources: URL) async throws {
        let url = resources.appending(path: "AutoStory/paimon_menu.png")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let icon = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fatalError("缺少派蒙图标") }
        for width in [1280, 1920] {
            let code = "TEST1234ABCD"
            var flow = RedeemCodeFlow(codes: [code], menuEntry: .keyboard(36))
            /// 与任务一致，在每帧中重新识别，不从期望结果反推页面。
            func verify(_ labels: [Label], _ expected: RedeemCodeFlow.Step, hud: Bool = false) async throws {
                let image = frame(labels, width: width, paimon: hud ? icon : nil)
                let page = try await RedeemCodePage.read(image, controller: true, allowMenu: flow.allowMenu,
                                                        returning: flow.returning, resources: resources)
                let step = flow.next(page)
                precondition(step == expected, "\(width) 预期 \(expected)，实际 \(step)，\(page)")
            }
            let back: Label = ("B 返回", 0.87, 0.95)
            let menu: [Label] = [("世界等级", 0.14, 0.19), ("队伍配置", 0.29, 0.43), ("Y 设置", 0.65, 0.95), back]
            let account: [Label] = [("兑换码", 0.34, 0.44), ("A 前往兑换", 0.78, 0.44), back]
            let empty: [Label] = [("兑换奖励", 0.5, 0.3), ("X 粘贴", 0.39, 0.95), ("A 兑换", 0.63, 0.95), back]
            try await verify([], .input(.menuKey(36)), hud: true)
            try await verify(menu, .input(.button("Y")))
            try await verify([("控制", 0.12, 0.18), ("声音", 0.12, 0.32), ("A 账户", 0.12, 0.64), back],
                             .input(.button("A")))
            try await verify(account, .input(.button("A")))
            try await verify(empty, .paste(.button("X"), code))
            try await verify([empty[0], (code, 0.43, 0.46), ("X 清除", 0.67, 0.46), empty[2], back], .input(.button("A")))
            try await verify([("兑换成功", 0.5, 0.42), ("A 确认", 0.62, 0.65)], .input(.button("A")))
            // 弹窗即使叠在派蒙图标上也优先关闭，不能提前认定已返回。
            try await verify(empty, .input(.button("B")), hud: true)
            try await verify(account, .input(.button("B")))
            try await verify(menu, .input(.button("B")))
            try await verify([], .finish, hud: true)
            precondition(flow.accepted == 1 && flow.index == 1)
        }
        print("720p 和 1080p 手柄兑换全程 Vision 回放通过")
    }
}
