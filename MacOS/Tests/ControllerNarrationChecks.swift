import AppKit
import ImageIO

/// 在独立进程中合成黑底白字和手柄操作栏，只运行视觉识别，不发送真实输入。
@main
struct ControllerNarrationChecks {
    /// 使用随应用打包的菱形图标，合成带有指定提示文字的画面。
    @MainActor
    static func frame(label: String, diamond: CGImage, offset: Int = 0) -> CGImage {
        let ctx = CGContext(data: nil, width: 1864, height: 1080, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1864, height: 1080))
        ctx.draw(diamond, in: CGRect(x: 912, y: 51 + offset, width: 40, height: 44))
        ctx.setFillColor(CGColor(red: 1, green: 0.7, blue: 0, alpha: 1))
        ctx.addLines(between: [CGPoint(x: 924, y: 65 + offset), CGPoint(x: 940, y: 65 + offset),
                               CGPoint(x: 932, y: 58 + offset)])
        ctx.fillPath()
        ctx.setFillColor(CGColor(gray: 0.25, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 1649, y: 46, width: 54, height: 54))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)

        // 位置与真实的 1864 × 1080 画面相同，正文与账号信息无关。
        func draw(_ text: String, at point: CGPoint, size: CGFloat, color: NSColor = .white) {
            let line = NSAttributedString(string: text, attributes: [
                .font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: color
            ])
            line.draw(at: CGPoint(x: point.x, y: point.y - line.size().height / 2))
        }
        draw("故事还在继续", at: CGPoint(x: 802, y: 620), size: 40)
        draw("A", at: CGPoint(x: 1666, y: 73), size: 27, color: .systemGreen)
        draw(label, at: CGPoint(x: 1720, y: 73), size: 27)
        return ctx.makeImage()!
    }

    /// 首帧只能提出候选。确认后更换提示文字，旧帧识别结果不得继续生效。
    @MainActor
    static func main() async throws {
        let url = Bundle.main.resourceURL!.appending(path: "AutoStory/controller_advance.png")
        let diamond = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil)!
        // 完整的多语言提示才可推进，提示中带有别的操作时禁止按键。
        for label in ["继续", "繼續", "Continue", "続ける"] {
            precondition(AutoStoryVision.isContinueLabel(label))
        }
        let vision = AutoStoryVision()
        await vision.warmUp()
        let pages = [frame(label: "继续", diamond: diamond), frame(label: "继续", diamond: diamond, offset: 3)]
        let initial = try await vision.recognize(pages[0], checks: [], key: "F")!.observation
        precondition(initial.controllerContinue != nil && initial.controllerTalk && !initial.controllerAdvance)
        // 全新测试程序首次运行时，系统可能需要编译文字识别模型。
        let deadline = ContinuousClock.now + .seconds(90)
        var confirmed = 0
        while ContinuousClock.now < deadline, confirmed < 2 {
            try await Task.sleep(for: .milliseconds(200))
            let result = try await vision.recognize(pages[confirmed], checks: [], key: "F")!.observation
            if result.controllerAdvance { confirmed += 1 }
        }
        precondition(confirmed == 2, "未能在菱形动画的两个位置确认继续提示")
        for label in ["确认", "取消", "继续挑战", "跳过", ""] {
            precondition(!AutoStoryVision.isContinueLabel(label))
            let page = frame(label: label, diamond: diamond)
            for _ in 0..<3 {
                let negative = try await vision.recognize(page, checks: [], key: "F")!.observation
                precondition(!negative.controllerAdvance)
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        // 空白操作栏会清除上一页的许可。相同文字再次出现也需要重新复核。
        let returned = try await vision.recognize(pages[0], checks: [], key: "F")!.observation
        precondition(returned.controllerContinue != nil && !returned.controllerAdvance)
        await vision.close()
        print("黑底手柄叙事的继续提示、动画复核及切换提示后失效检查通过")
    }
}
