import AppKit
import Vision
import os

/// 只在内存中绘制手柄回复并记录决策，绝不连接游戏、请求录屏或发送按键。
@main
@MainActor
struct ControllerReplyChecks {
    /// 不依赖系统 OCR 返回的具体字符串，检查裁图没有丢失较暗的末字、上下边界和左右留白。
    static func checkReplyTextRegion() {
        let context = CGContext(data: nil, width: 240, height: 40, bitsPerComponent: 8, bytesPerRow: 240,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        context.setFillColor(gray: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 40))
        let blank = context.makeImage()!
        precondition(AutoStoryVision.replyTextRegion(blank) === blank, "空行仍需交给后备识别")

        // 首字高亮，末字靠下且只靠局部明暗差可辨认。两者间的空白必须保留。
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 20, y: 20, width: 12, height: 20))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 108, y: 0, width: 12, height: 20))
        let region = AutoStoryVision.replyTextRegion(context.makeImage()!)
        precondition(region.width == 112 && region.height == 40, "选项首尾或留白不完整")

        // 浅色背景上的暗字无法通过亮点推断边界，应保持整行。
        context.setFillColor(gray: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 40))
        context.setFillColor(gray: 0.1, alpha: 1)
        context.fill(CGRect(x: 60, y: 8, width: 18, height: 24))
        let light = context.makeImage()!
        precondition(AutoStoryVision.replyTextRegion(light) === light, "浅色背景不应裁掉暗字")
        print("普通回复空行、低亮度末字与浅色背景裁剪检查通过")
    }

    /// 使用真实的气泡与手柄工具栏模板，按出现识别异常时的窗口尺寸合成两行选项。
    static func frame(focus: Int?, blank: Bool = false, single: Bool = false, width: Int = 1863,
                      shade: CGFloat = 0.17, last: String = "等一下再去", choices: Bool = true) -> CGImage {
        let context = CGContext(data: nil, width: width, height: 1080, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: 1080))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

        // 模板和焦点位置均沿用识别进程中的自检坐标。
        func place(_ name: String, x: Int, y: Int) {
            let url = Bundle.main.resourceURL!.appending(path: "AutoStory/\(name).png")
            let icon = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil)!
            context.draw(icon, in: CGRect(x: x, y: 1080 - y - icon.height, width: icon.width, height: icon.height))
        }
        place("controller_hide", x: 270, y: 1000)
        place("controller_history", x: 113, y: 1000)
        guard choices else { return context.makeImage()! }
        // 1845 宽的全屏内容中右侧文字被裁到 516 像素，两行焦点分别位于 561 和 651。
        let x = width == 1845 ? 1295 : 1110
        for (index, text) in ["一起去看看", last].enumerated() {
            if single && index == 1 { break }
            let y = width == 1845 ? 561 + index * 90 : 535 + index * 60
            place("icon_option", x: x, y: y - 5)
            if index == focus {
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.addLines(between: [CGPoint(x: x - 40, y: 1080 - y + 11), CGPoint(x: x - 29, y: 1080 - y),
                                           CGPoint(x: x - 40, y: 1080 - y - 11)])
                context.fillPath()
            }
            if blank && index == 1 { continue }
            let label = NSAttributedString(string: text, attributes: [
                .font: NSFont.boldSystemFont(ofSize: 27), .foregroundColor: NSColor.white
            ])
            label.draw(at: CGPoint(x: CGFloat(x + 45), y: CGFloat(1080 - y) - label.size().height / 2))
        }
        return context.makeImage()!
    }

    /// 模拟系统默认请求失败和所有 Vision 请求失败。备用模型仍然使用安装包内的真实识别数据。
    static func check(forcePaddle: Bool) async throws {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let text = StoryTextRecognition { image, request in
            let attempt = attempts.withLock { $0 += 1; return $0 }
            if forcePaddle || attempt == 1 { throw NSError(domain: "TextRecognition.CRImageReaderError", code: 1) }
            try VNImageRequestHandler(cgImage: image).perform([request])
        }
        let vision = AutoStoryVision(textRecognition: text)
        let settings = AutoStorySettings()
        settings[.choice] = AutoStorySettings.Choice.last.rawValue
        settings[.controllerInput] = "true"
        let trigger = AutoStoryTrigger(settings: settings, audio: AutoStoryAudio(), vision: vision)
        trigger.controllerModeEnabled = true
        let first = try await vision.recognize(frame(focus: 0), checks: [], key: "F")!
        let second = try await vision.recognize(frame(focus: 1), checks: [], key: "F")!
        precondition(first.observation.controllerTalk && !first.observation.controllerAdvance)
        precondition(first.observation.options.count == 2 && first.observation.controllerFocusY == 535)
        precondition(second.observation.controllerFocusY == 595)
        var replies: [AutoStoryVision.Option] = []
        // 系统首次编译 CPU 识别模型可能需要数十秒，不能把预热时间计入按键帧的预算。
        let deadline = ContinuousClock.now + .seconds(90)
        repeat {
            replies = await vision.controllerOptions(in: first, session: 0) ?? []
            if !replies.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        if !forcePaddle {
            // 系统请求重试一次后应恢复，不能由其他模型的结果掩盖测试故障。
            precondition(attempts.withLock { $0 } == 2)
        }
        precondition(replies.map(\.text) == ["一起去看看", "等一下再去"], "选项顺序错误 \(replies.map(\.text))")
        var keys = [String]()
        // 测试只记录要发送的按键，使用显式的过期画面检查验证输入保护。
        func step(_ page: AutoStoryVision.Frame, valid: Bool = true) async throws {
            try await trigger.processController(page, now: .now, valid: { valid }) { button, _ in
                keys.append(button.rawValue)
                return true
            }
        }
        // 即使手柄分项已开且识别到完整回复，总开关关闭时也不能按键。
        trigger.controllerModeEnabled = false
        try await step(first)
        try await step(second)
        precondition(keys.isEmpty && settings.enabled(.controllerInput))
        trigger.controllerModeEnabled = true
        try await step(first, valid: false)
        let unknown = try await vision.recognize(frame(focus: nil), checks: [], key: "F")!
        try await step(unknown)
        precondition(keys.isEmpty, "过期或焦点不明时不应确认")
        settings[.choice] = AutoStorySettings.Choice.manual.rawValue
        try await step(first)
        precondition(keys.isEmpty, "手动选择设置必须保留")
        settings[.choice] = AutoStorySettings.Choice.last.rawValue
        try await step(first)
        precondition(keys == ["方向键下"], "应先移动一行 \(keys)")
        try await Task.sleep(for: .milliseconds(400))
        try await step(second)
        precondition(keys == ["方向键下", "A"], "应在焦点更新后确认 \(keys)")
        precondition(attempts.withLock { $0 } == 2, "同一批选项不应反复请求故障设备")
        trigger.reset()
        settings[.choice] = AutoStorySettings.Choice.random.rawValue
        try await step(first)
        precondition(keys.count == 2, "重置后不能沿用之前的回复")
        let until = ContinuousClock.now + .seconds(5)
        while keys.count == 2, ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(100))
            try await step(first)
        }
        if keys.last == "方向键下" {
            try await Task.sleep(for: .milliseconds(400))
            try await step(second)
        }
        precondition(keys.count >= 3 && keys.last == "A", "随机选项没有完成确认")
        precondition(attempts.withLock { $0 } == (forcePaddle ? 2 : 3), "重置后应复核文字并保留故障冷却")
        if forcePaddle {
            trigger.reset()
            let missing = try await vision.recognize(frame(focus: 0, blank: true), checks: [], key: "F")!
            let count = keys.count
            try await step(missing)
            try await Task.sleep(for: .milliseconds(400))
            try await step(missing)
            precondition(keys.count == count, "模型未读清完整列表时发生了输入")
        }
        await trigger.close()
        print("\(forcePaddle ? "Paddle" : "CPU") 备用识别、焦点移动、确认、随机和手动选择检查通过")
    }

    /// 系统成功返回却没读出字时，备用模型需要重新取字，单条无焦点回复仍须连续复核。
    static func checkSingleReply() async throws {
        let vision = AutoStoryVision(textRecognition: StoryTextRecognition { _, _ in })
        let settings = AutoStorySettings()
        settings[.choice] = AutoStorySettings.Choice.random.rawValue
        settings[.controllerInput] = "true"
        let trigger = AutoStoryTrigger(settings: settings, audio: AutoStoryAudio(), vision: vision)
        trigger.controllerModeEnabled = true
        let image = frame(focus: nil, single: true)
        let deadline = ContinuousClock.now + .seconds(5)
        var keys = [String]()
        var passes = 0
        repeat {
            let page = try await vision.recognize(image, checks: [], key: "F")!
            precondition(page.observation.options.count == 1 && page.observation.controllerFocusY == nil)
            try await trigger.processController(page, now: .now, valid: { true }) { button, message in
                precondition(message == "一起去看看")
                keys.append(button.rawValue)
                return true
            }
            passes += 1
            if !keys.isEmpty { break }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        precondition(passes >= 2 && keys == ["A"], "单条无焦点回复未完成复核")
        await trigger.close()
        print("空结果重新识别与单条无焦点回复复核通过")
    }

    /// 用全屏及裁剪后的实际尺寸模拟慢速系统 OCR。真实模型在旧焦点上识别，只有新焦点可确认。
    static func checkSlowReply(width: Int) async throws {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let vision = AutoStoryVision(textRecognition: StoryTextRecognition { image, request in
            if width == 1845 {
                // 两条短回复只保留文字与边距。每行放大为 80 像素，上方和行间留白不变。
                precondition(image.width < 516 && image.width.isMultiple(of: 2) && image.height == 204,
                             "短回复拼图尺寸异常 \(image.width) × \(image.height)")
            }
            attempts.withLock { $0 += 1 }
            Thread.sleep(forTimeInterval: 0.32)
            try VNImageRequestHandler(cgImage: image).perform([request])
        })
        let settings = AutoStorySettings()
        settings[.choice] = AutoStorySettings.Choice.last.rawValue
        settings[.controllerInput] = "true"
        let trigger = AutoStoryTrigger(settings: settings, audio: AutoStoryAudio(), vision: vision)
        trigger.controllerModeEnabled = true
        await vision.warmUp()
        var keys = [String]()
        var elapsed = Duration.zero
        // 将图标识别、文字复核和选项决策都算进画面有效期，过期帧不得输入。
        func step(_ image: CGImage, expired: Bool = false) async throws {
            let start = ContinuousClock.now
            let page = try await vision.recognize(image, checks: [], key: "F")!
            precondition(page.observation.options.count == 2 && page.observation.controllerTalk)
            if width == 1845 {
                precondition(page.observation.controllerFocusY == (image === initial ? 561 : 651))
                // 预处理仅作用于 Vision 拼图，原始游戏选项框仍保留完整的点击和缓存范围。
                let bounds = CGRect(origin: .zero, size: page.size)
                precondition(page.observation.options.allSatisfy {
                    $0.rect.intersection(bounds).size == CGSize(width: 516, height: 40)
                })
            }
            try await trigger.processController(page, now: start, valid: {
                !expired && ContinuousClock.now - start < .milliseconds(200)
            }) { button, message in
                elapsed = ContinuousClock.now - start
                precondition(!expired && message == "等一下再去" && elapsed < .milliseconds(200))
                keys.append(button.rawValue)
                return true
            }
        }
        let initial = frame(focus: 0, width: width)
        let current = frame(focus: 1, width: width, shade: 0.29)
        let started = ContinuousClock.now
        try await step(initial)
        try await step(current)
        precondition(keys.isEmpty && ContinuousClock.now - started < .milliseconds(320), "文字识别阻塞了后续取帧")
        try await Task.sleep(for: .milliseconds(500))
        try await step(current, expired: true)
        precondition(keys.isEmpty, "识别完成后不能用过期画面按键")
        let deadline = ContinuousClock.now + .seconds(90)
        repeat {
            try await step(current)
            if !keys.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        precondition(keys == ["A"] && attempts.withLock { $0 } == 1, "应只识别一次，依据最新焦点确认 \(keys)")
        await trigger.close()
        print("\(width)×1080 慢速识别通过，额外延迟 320 ms，OCR 1 次，确认帧耗时 \(elapsed)")
    }

    /// 文字位置和行数不变但末字变化时，拒绝旧结果。消失、切换会话和切换尺寸都需要重新读字。
    static func checkPageChange() async throws {
        let vision = AutoStoryVision()
        let first = try await vision.recognize(frame(focus: 1, width: 1920), checks: [], key: "F")!
        let next = try await vision.recognize(frame(focus: 1, width: 1920, last: "等一下再说"), checks: [], key: "F")!
        precondition(first.observation.options.sorted { $0.y < $1.y } == next.observation.options.sorted { $0.y < $1.y })
        // 复用测试识别器检查同一会话，等待完整文字后再切换页面。
        func read(_ page: AutoStoryVision.Frame) async throws -> String? {
            let deadline = ContinuousClock.now + .seconds(5)
            repeat {
                if let rows = await vision.controllerOptions(in: page, session: 1) { return rows.last?.text }
                try await Task.sleep(for: .milliseconds(50))
            } while ContinuousClock.now < deadline
            return nil
        }
        let original = try await read(first)
        precondition(original == "等一下再去")
        let changed = await vision.controllerOptions(in: next, session: 1)
        precondition(changed == nil, "相同位置的末字变化不能沿用旧回复")
        let updated = try await read(next)
        precondition(updated == "等一下再说")
        let hidden = try await vision.recognize(frame(focus: nil, width: 1920, choices: false), checks: [], key: "F")!
        precondition(hidden.observation.options.isEmpty)
        let returned = await vision.controllerOptions(in: next, session: 1)
        precondition(returned == nil, "重新出现的选项必须重新读字")
        // 当前任务尚未完成便更换会话，不能接受任何迟到的结果。
        let reset = await vision.controllerOptions(in: next, session: 2)
        precondition(reset == nil)
        try await Task.sleep(for: .milliseconds(350))
        let late = await vision.controllerOptions(in: next, session: 2)
        precondition(late == nil, "丢弃上一会话的未完成识别")
        let restored = try await read(next)
        precondition(restored == updated)
        let resized = try await vision.recognize(frame(focus: 1, width: 1863, last: "等一下再说"), checks: [], key: "F")!
        precondition(resized.observation.options.sorted { $0.y < $1.y } == next.observation.options.sorted { $0.y < $1.y },
                     "比较尺寸时要求行位置一致 \(resized.observation.options) \(next.observation.options)")
        let result = await vision.controllerOptions(in: resized, session: 1)
        precondition(result == nil, "切换尺寸后不能复用旧选项")
        await vision.close()
        print("末字变化、选项消失、会话失效和全屏切换检查通过")
    }

    /// 用真实选项识别和按键记录器检查暂停、切换瞬间及单独启用回复。
    static func checkQuickSwitch() async throws {
        let settings = AutoStorySettings()
        let savedSynopsis = UserDefaults.standard.object(forKey: "StorySynopsisOptions")
        defer { UserDefaults.standard.set(savedSynopsis, forKey: "StorySynopsisOptions") }
        settings[.controllerInput] = "true"
        settings[.choice] = AutoStorySettings.Choice.random.rawValue
        settings[.optionDelay] = "100"
        settings.advanceIntervalMilliseconds = 600
        settings[.quick] = "false"
        settings.synopsis.enabled = false
        let vision = AutoStoryVision(textRecognition: StoryTextRecognition { _, _ in
            throw NSError(domain: "TextRecognition.CRImageReaderError", code: 1)
        })
        let trigger = AutoStoryTrigger(settings: settings, audio: AutoStoryAudio(), vision: vision)
        trigger.controllerModeEnabled = true
        await trigger.prepare()
        let plain = try await vision.recognize(frame(focus: nil, choices: false), checks: [], key: "F")!
        let first = try await vision.recognize(frame(focus: 0), checks: [], key: "F")!
        let second = try await vision.recognize(frame(focus: 1), checks: [], key: "F")!
        precondition(plain.observation.controllerAdvance && first.observation.options.count == 2)
        var keys = [String]()
        func step(_ page: AutoStoryVision.Frame) async throws {
            try await trigger.processController(page, now: .now, valid: { true }) { button, _ in
                keys.append(button.rawValue)
                return true
            }
        }

        // 保留随机选择和优先规则。即使为简介识别文字，也不应代按确认。
        try await step(plain)
        try await step(first)
        settings.synopsis.enabled = true
        settings[.custom] = "true"
        settings[.priorities] = "一起去看看"
        for _ in 0..<6 {
            try await step(first)
            try await Task.sleep(for: .milliseconds(150))
        }
        precondition(keys.isEmpty && settings.choice == .random, "暂停时仍有按键 \(keys)")

        // 快进时选择最后一行，在移动刚完成时关闭快进，不能补发确认。
        settings[.custom] = "false"
        settings[.choice] = AutoStorySettings.Choice.last.rawValue
        settings[.quick] = "true"
        let until = ContinuousClock.now + .seconds(6)
        while keys.isEmpty, ContinuousClock.now < until {
            try await step(first)
            if keys.isEmpty { try await Task.sleep(for: .milliseconds(130)) }
        }
        precondition(keys == ["方向键下"], "快进开启后应先移动焦点 \(keys)")
        settings[.quick] = "false"
        for _ in 0..<6 {
            try await Task.sleep(for: .milliseconds(150))
            try await step(second)
        }
        precondition(keys == ["方向键下"], "暂停后继续确认了旧回复 \(keys)")

        // 单独恢复自动回复时，对白仍由用户推进。再次打开快进后普通台词恢复确认。
        settings[.replyWithoutQuick] = "true"
        try await step(plain)
        precondition(keys == ["方向键下"])
        let resumeUntil = ContinuousClock.now + .seconds(6)
        while keys.count == 1, ContinuousClock.now < resumeUntil {
            try await step(second)
            try await Task.sleep(for: .milliseconds(130))
        }
        precondition(keys == ["方向键下", "A"], "独立回复未生效 \(keys)")
        settings[.replyWithoutQuick] = "false"
        try await Task.sleep(for: .milliseconds(800))
        try await step(plain)
        precondition(keys.count == 2)
        settings[.quick] = "true"
        try await step(plain)
        precondition(keys == ["方向键下", "A", "A"] && settings.advanceIntervalMilliseconds == 600)
        await trigger.close()
        print("暂停对白及回复、简介只读、移动后取消确认、独立自动回复和恢复快进检查通过")
    }

    /// 仅使用独立测试进程的偏好域，结束时恢复原有测试设置。
    static func main() async throws {
        let defaults = UserDefaults.standard
        let key = "AutoStorySettings"
        let saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }
        defaults.removeObject(forKey: key)
        checkReplyTextRegion()
        try await check(forcePaddle: true)
        try await checkSingleReply()
        try await check(forcePaddle: false)
        try await checkSlowReply(width: 1920)
        try await checkSlowReply(width: 1845)
        try await checkPageChange()
        defaults.removeObject(forKey: key)
        try await checkQuickSwitch()
    }
}
