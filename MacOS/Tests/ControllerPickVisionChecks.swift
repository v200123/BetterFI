import AppKit
import CoreGraphics
import CoreText
import Foundation
import Vision
import os

/// 独立合成手柄交互行，不读取真实画面，不申请权限，也不向游戏发键。
@main
struct ControllerPickVisionChecks {
    /// 负例只改变一项画面证据，验证不能单靠颜色或名称触发。
    private enum Scene: CaseIterable {
        case normal, noIcon, wrongButton, wrongColor, noDisk, noName, iconOnly, bottomBar, duplicate, otherRow
    }

    /// 用左上角为原点的 1080 高参考坐标绘制按键、图标和中文名称。
    private static func frame(width: Int, height: Int, scene: Scene, magnification: CGFloat = 1,
                              name: String = "甜甜花", list: Bool = false, fontSize: CGFloat = 27,
                              quantity: String? = nil, ink: CGColor = CGColor(gray: 1, alpha: 1)) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.35, green: 0.47, blue: 0.17, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let scale = CGFloat(height) / 1080
        context.scaleBy(x: scale, y: scale)
        let center = CGFloat(width) / (2 * scale)

        // 每次调用可绘制一行，测试列表中同时存在多个 X 的情况。
        func draw(x: CGFloat, y: CGFloat) {
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: x, y: 1080 - y)
            context.scaleBy(x: magnification, y: magnification)
            context.setFillColor(CGColor(gray: 0.18, alpha: 1))
            context.fill(CGRect(x: 31, y: -25, width: 260, height: 50))
            if scene != .noDisk {
                context.setFillColor(CGColor(gray: 0.23, alpha: 1))
                context.fillEllipse(in: CGRect(x: -24, y: -24, width: 48, height: 48))
            }
            context.setStrokeColor(scene == .wrongColor ? CGColor(srgbRed: 0.25, green: 0.89, blue: 0.28, alpha: 1)
                                   : CGColor(srgbRed: 0.31, green: 0.73, blue: 0.99, alpha: 1))
            context.setLineWidth(4)
            if scene == .wrongButton {
                context.addLines(between: [CGPoint(x: -8, y: 10), .zero, CGPoint(x: 8, y: 10)])
                context.move(to: .zero)
                context.addLine(to: CGPoint(x: 0, y: -10))
            } else {
                context.move(to: CGPoint(x: -8, y: 10))
                context.addLine(to: CGPoint(x: 8, y: -10))
                context.move(to: CGPoint(x: 8, y: 10))
                context.addLine(to: CGPoint(x: -8, y: -10))
            }
            context.strokePath()
            if list {
                // PlayCover 实测相对 X 的位置，箭头、物品图标和文字间各有一段空白。
                context.setFillColor(CGColor(gray: 0.95, alpha: 1))
                context.addLines(between: [CGPoint(x: 33, y: -9), CGPoint(x: 43, y: 0), CGPoint(x: 33, y: 9)])
                context.fillPath()
                context.fill(CGRect(x: 58, y: -10, width: 3, height: 20))
                for dx in [76, 84, 92, 100] {
                    context.fill(CGRect(x: dx, y: -10, width: 4, height: 20))
                }
                // 数量角标叠在物品图标右下角。模拟与图标连成宽区域的白色数字。
                if let quantity {
                    context.setFillColor(CGColor(gray: 0.09, alpha: 1))
                    context.fillEllipse(in: CGRect(x: 95, y: -30, width: 30, height: 30))
                    let digits = NSAttributedString(string: quantity, attributes: [
                        NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("PingFangSC-Semibold" as CFString, 21, nil),
                        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
                    ])
                    context.textPosition = CGPoint(x: quantity.count == 1 ? 104 : 98, y: -22)
                    CTLineDraw(CTLineCreateWithAttributedString(digits), context)
                }
                // 第二行仅有物品名。第一行无文字时不得串到第二行。
                let other = NSAttributedString(string: "甜甜花", attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("PingFangSC-Semibold" as CFString, 32, nil),
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
                ])
                context.textPosition = CGPoint(x: 131, y: -98)
                CTLineDraw(CTLineCreateWithAttributedString(other), context)
                if scene == .noName { return }
            }
            let icon = !list && scene != .noIcon && scene != .bottomBar && scene != .noName
            if icon {
                context.setFillColor(CGColor(gray: 0.95, alpha: 1))
                context.fillEllipse(in: CGRect(x: 43, y: -16, width: 32, height: 32))
            }
            guard scene != .noName, scene != .iconOnly else { return }
            let text = NSAttributedString(string: scene == .bottomBar ? "自动" : name, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("PingFangSC-Semibold" as CFString, fontSize, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink
            ])
            context.textPosition = CGPoint(x: list ? 131 : (icon ? 88 : 43), y: scene == .otherRow ? 55 : -fontSize * 0.37)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        if scene == .bottomBar { draw(x: center * 2 - 250, y: 1010) }
        else { draw(x: center + 160, y: 481) }
        if scene == .duplicate { draw(x: center + 160, y: 552) }
        return context.makeImage()!
    }

    /// 模拟游戏内的系统 OCR 故障，确认失败帧不触发拾取，也不会中断下一帧。
    private static func checkVisionRecovery(image: CGImage, prompt: PickPrompt, filter: PickNameFilter) async throws {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let reader = ItemNameRecognizer(vision: StoryTextRecognition { _, _ in
            let index = attempts.withLock { $0 += 1; return $0 }
            if index <= 2 { throw NSError(domain: "TextRecognition.CRImageReaderError", code: 1) }
            // 恢复后模拟成功识别空白帧，避免让故障注入依赖本机 Vision 的可用性。
        })
        // 默认设备和 CPU 都报错后，下一帧应跳过 Vision，不缓存错误或沿用旧名称。
        for _ in 0..<2 {
            let result = try await reader.recognize(in: image, prompt: prompt)
            precondition(result.text.isEmpty && !filter.controllerDecision(result.text).shouldPick)
        }
        precondition(attempts.withLock { $0 } == 2)
        try await Task.sleep(for: .milliseconds(1050))
        for _ in 0..<2 {
            _ = try await reader.recognize(in: image, prompt: prompt)
        }
        precondition(attempts.withLock { $0 } == 4, "故障恢复后应解除限频，重新读取名称")

        // 主动停止必须正常传播，不可当成可重试的识别故障。
        let cancelled = ItemNameRecognizer(vision: StoryTextRecognition { _, _ in throw CancellationError() })
        do {
            _ = try await cancelled.recognize(in: image, prompt: prompt)
            preconditionFailure("取消信号被吞掉")
        } catch is CancellationError {}
        print("手柄拾取 OCR 设备回退、失败跳过、限频恢复和取消检查通过。")
    }

    /// 核对原图坐标、名称首字和负例拒绝结果。
    static func main() async throws {
        var checked = 0
        for (width, height) in [(800, 450), (1280, 720), (1728, 1080), (1858, 1080), (1920, 1080), (2560, 1440)] {
            for scene in Scene.allCases {
                let prompt = ControllerPickVision.detect(in: frame(width: width, height: height, scene: scene))
                if scene == .normal || scene == .noIcon {
                    guard let prompt else { fatalError("未识别 \(width) × \(height) \(scene)") }
                    let scale = Double(height) / 1080
                    let start = Double(width) / 2 + Double(scene == .normal ? 248 : 203) * scale
                    precondition(abs(Double(prompt.textX) - start) < 12 * scale, "首字位置不符 \(width) \(scene) \(prompt)")
                    precondition(abs(Double(prompt.textY + prompt.textHeight / 2) - 481 * scale) < 4)
                    precondition(Double(prompt.textX + prompt.textWidth) >= start + 76 * scale)
                    precondition(prompt.detected && !prompt.requiresScroll)
                } else {
                    precondition(prompt == nil, "误识别 \(width) × \(height) \(scene)")
                }
                checked += 1
            }
        }
        for scale in [0.85, 1.15] {
            let test = frame(width: 1920, height: 1080, scene: .normal, magnification: scale)
            precondition(ControllerPickVision.detect(in: test) != nil, "未适配界面缩放 \(scale)")
            checked += 1
        }
        for height in [720, 900, 1080, 1440] {
            let width = height * 16 / 9
            let scale = Double(height) / 1080
            let selected = frame(width: width, height: height, scene: .normal, name: "霜仙花", list: true, fontSize: 34)
            guard let row = ControllerPickVision.detect(in: selected) else { fatalError("列表首行漏检 \(height)") }
            let start = Double(row.x) + 131 * scale
            precondition(abs(Double(row.textX) - start) < 10 * scale && Double(row.textX + row.textWidth) > start + 95 * scale,
                         "应跳过箭头和图标，完整包含首行物品名 \(row)")
            let blank = frame(width: width, height: height, scene: .noName, list: true)
            precondition(ControllerPickVision.detect(in: blank) == nil, "不能读入第二行名称或只读到图标")
            checked += 2
        }
        for name in ["盐", "糖", "土豆", "胡萝卜", "白萝卜"] {
            let image = frame(width: 1920, height: 1080, scene: .noIcon, name: name)
            guard let row = ControllerPickVision.detect(in: image) else { fatalError("短名漏检 \(name)") }
            precondition(row.textX - row.x < 53, "不能把首字当图标 \(name)")
            checked += 1
        }
        // 物品名中的引号占一整字宽。引号两侧的空隙不应被当作图标边界或文字结尾。
        for name in ["「霜仙花」的种子", "「自由」的哲学"] {
            for scene in [Scene.normal, .noIcon] {
                let image = frame(width: 1920, height: 1080, scene: scene, name: name)
                guard let row = ControllerPickVision.detect(in: image) else { fatalError("带引号名称漏检 \(name)") }
                let start = row.x + (scene == .normal ? 88 : 43)
                precondition(row.textX <= start + 20 && row.textX + row.textWidth >= start + name.count * 27 - 10,
                             "带引号名称两端不能截断 \(row)")
                checked += 1
            }
        }
        // 白色数量角标和彩色名称需要独立定位。连成一块时不能把数字作为首字。
        let green = CGColor(srgbRed: 0.68, green: 1, blue: 0.15, alpha: 1)
        for height in [720, 900, 1080, 1440] {
            let scale = Double(height) / 1080
            for (quantity, ink) in [("2", CGColor(gray: 0.8, alpha: 1)), ("12", green), (nil, green)] {
                let sample = frame(width: height * 16 / 9, height: height, scene: .normal, name: "异海之块",
                                   list: true, fontSize: 34, quantity: quantity, ink: ink)
                guard let row = ControllerPickVision.detect(in: sample) else { fatalError("掉落列表漏检 \(height)") }
                let first = Double(row.textX - row.x) / scale
                precondition((122...138).contains(first) && Double(row.textWidth) / scale >= 132,
                             "名称框应排除角标并保留所有文字 \(row)")
                checked += 1
            }
        }
        print("手柄拾取检测通过 \(checked) 组合成画面，覆盖多分辨率、数量角标、彩色名称、同行名称和歧义拒绝。")
        let resources = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let rules = try PickNameRules(resources: resources)
        let filter = PickNameFilter(enabled: true, rules: rules, excludedNames: "苹果")
        let unfiltered = PickNameFilter(enabled: false, rules: rules)
        let whitelist = PickNameFilter(enabled: true, mode: .whitelist, rules: rules,
                                       excludedNames: "薄荷", allowedNames: "测试物品")
        precondition(filter.controllerDecision("薄荷").shouldPick)
        precondition(!filter.controllerDecision("苹果").shouldPick)
        precondition(!whitelist.controllerDecision("薄荷").shouldPick)
        precondition(whitelist.controllerDecision("测试物品").shouldPick)
        for name in ["2异海凝珠", "２ 异海凝珠", "12异海凝珠"] {
            precondition(PickNameFilter.controllerName(name) == "异海凝珠" && filter.controllerDecision(name).shouldPick)
        }
        precondition(!filter.controllerDecision("2苹果").shouldPick)
        precondition(!whitelist.controllerDecision("2薄荷").shouldPick)
        for interaction in ["", "凯瑟琳", "自动", "对话", "烹饪", "调查", "观景点", "进入秘境",
                            "2调查", "2对话", "2凯瑟琳", "2", "2异海凝珠任务", "异海2凝珠", "1234异海凝珠"] {
            precondition(!filter.controllerDecision(interaction).shouldPick)
            precondition(!unfiltered.controllerDecision(interaction).shouldPick)
        }
        precondition(unfiltered.decide("对话").shouldPick, "保留原键鼠关闭过滤行为")

        // 使用打包的名称识别和真实名单验证从像素到候选的全流程，不调用输入接口。
        let worker = PickPromptRecognizer(resources: resources)
        let ocr = ItemNameRecognizer()
        await worker.warmUp()
        await ocr.warmUp()
        let image = frame(width: 1858, height: 1080, scene: .normal)
        let prompt = try await worker.detectController(in: image)!
        try await checkVisionRecovery(image: image, prompt: prompt, filter: filter)
        let result = try await ocr.recognize(in: image, prompt: prompt, paddle: worker)
        let list = frame(width: 1863, height: 1080, scene: .normal, name: "霜仙花", list: true, fontSize: 34)
        let selected = try await worker.detectController(in: list)!
        let flower = try await ocr.recognize(in: list, prompt: selected, paddle: worker)
        precondition(flower.text == "霜仙花" && filter.controllerDecision(flower.text).shouldPick, "手柄列表 OCR 返回 \(flower.text)")
        for (name, ink) in [("异海凝珠", CGColor(gray: 0.8, alpha: 1)), ("异海之块", green)] {
            let drop = frame(width: 1863, height: 1080, scene: .normal, name: name, list: true,
                             fontSize: 34, quantity: "2", ink: ink)
            let row = try await worker.detectController(in: drop)!
            let label = try await ocr.recognize(in: drop, prompt: row, paddle: worker)
            precondition(label.text == name && filter.controllerDecision(label.text).shouldPick, "角标或彩色名称 OCR 返回 \(label.text)")
        }
        await worker.close()
        precondition(result.text == "甜甜花" && filter.controllerDecision(result.text).shouldPick, "OCR 返回 \(result.text)")

        // 复播旧帧、目标变化、消失、失效及交互后冷却都不能直接触发拾取。
        let item = ControllerPickCandidate(prompt: prompt, name: result.text)
        let other = ControllerPickCandidate(prompt: prompt, name: "薄荷")
        let moved = ControllerPickCandidate(prompt: prompt.scaled(xScale: 1, yScale: 1.2), name: "薄荷")
        let start = ContinuousClock.now
        var tracker = ControllerPickTracker()
        precondition(tracker.shouldCheck(at: start, lastInput: nil))
        precondition(!tracker.shouldCheck(at: start, lastInput: nil))
        precondition(!tracker.confirmed(item, at: start))
        precondition(!tracker.confirmed(other, at: start + .milliseconds(80)))
        precondition(!tracker.confirmed(moved, at: start + .milliseconds(160)))
        precondition(!tracker.confirmed(nil, at: start + .milliseconds(240)))
        precondition(!tracker.confirmed(item, at: start + .milliseconds(320)))
        precondition(!tracker.confirmed(item, at: start + .milliseconds(750)))
        let sent = start + .milliseconds(830)
        precondition(tracker.confirmed(item, at: sent))
        precondition(!tracker.shouldCheck(at: sent + .milliseconds(100), lastInput: sent))
        precondition(tracker.shouldCheck(at: sent + .milliseconds(130), lastInput: sent))
        precondition(!tracker.confirmed(item, at: sent + .milliseconds(130)))
        // 固定一行，反馈未变化时不能按原频率连续点击。两次新帧确认也适用于重试。
        var input = ControllerPickTracker()
        func step(_ ms: Int, _ target: ControllerPickCandidate?, fresh: Bool = true) -> ControllerPickTracker.Action {
            input.action(for: target, at: start + .milliseconds(ms), fresh: fresh)
        }
        precondition(step(0, item) == .wait && step(60, item) == .press)
        input.didSend(item, retry: false, released: start + .milliseconds(125))
        precondition(step(250, item) == .wait && step(310, item) == .wait)
        precondition(step(400, item) == .wait && step(460, item) == .retry)
        input.didSend(item, retry: true, released: start + .milliseconds(610))
        precondition(step(750, item) == .wait && step(810, item) == .wait)
        precondition(step(960, item) == .unchanged && step(1020, item) == .unchanged)
        precondition(step(1080, nil) == .wait && input.awaitingResponse)
        precondition(step(1700, item) == .unchanged && step(1770, nil, fresh: false) == .wait)
        precondition(step(1840, item) == .unchanged && step(1900, item) == .retry)
        input.didSend(item, retry: true, released: start + .milliseconds(2050))
        // 新目标无需等待旧目标的冷却。提示连续消失后再出现，同名物品仍可拾取。
        precondition(step(2190, other) == .wait && step(2250, other) == .press)
        input.didSend(other, retry: false, released: start + .milliseconds(2315))
        precondition(step(2450, nil) == .wait && step(2510, nil) == .wait && !input.awaitingResponse)
        precondition(step(2570, other) == .wait && step(2630, other) == .press)
        print("手柄拾取 OCR、黑白名单、目标复核和冷却检查通过。")
    }
}
