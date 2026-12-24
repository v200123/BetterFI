import CoreGraphics
import Foundation
import Vision
import os

/// 视觉辅助进程返回的图标位置，使用缩放帧左上角坐标。
struct AutoStoryBox: Decodable, Hashable, Sendable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    let selected: Bool
    let orange: Bool
    var service: AutoStoryService?

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// 自动剧情在当前帧可用的界面信号。
struct AutoStoryObservation: Decodable, Sendable {
    let talk: Bool
    let controllerTalk: Bool
    /// 普通手柄对白依据操作栏和选项状态推进。没有操作栏的黑底叙事单独复核右下角的「继续」。
    var controllerAdvance: Bool
    /// 识别进程返回的黑底手柄「继续」候选文字框，旧版进程缺省为空。
    let controllerContinue: AutoStoryBox?
    let controllerFocusY: Int?
    /// 独立于历史选择状态的当前邀约焦点，保留左右列位置。
    let controllerHangoutFocus: AutoStoryBox?
    /// 右上角好感度图标可用于限制手柄跳过文字的识别范围。
    let controllerHangoutHearts: Bool
    let black: Bool
    let interaction: Bool
    let map: Bool
    let main: Bool
    let goodsScreen: Bool
    let reward: Bool
    let closePage: Bool
    let characterPopup: Bool
    let triangle: AutoStoryBox?
    let exclamation: AutoStoryBox?
    let skip: AutoStoryBox?
    let confirm: AutoStoryBox?
    let collect: AutoStoryBox?
    let repeatExpedition: AutoStoryBox?
    let options: [AutoStoryBox]
    let hangout: [AutoStoryBox]
    let goods: [AutoStoryBox]

    private enum CodingKeys: String, CodingKey {
        case talk, controllerTalk, controllerAdvance, controllerContinue, controllerFocusY
        case controllerHangoutFocus, controllerHangoutHearts
        case black, interaction, map, main, goodsScreen, reward, closePage, characterPopup
        case triangle, exclamation, skip, confirm, collect, options, hangout, goods
        case repeatExpedition = "repeat"
    }
}

/// 将窗口内容缩放到原版识图尺寸，并在图标指示的选项区域运行 Vision。
actor AutoStoryVision {
    /// 同一套尺寸约束用于开流前的窗口和裁剪后的实际内容。
    struct UnsupportedFrameSize: LocalizedError {
        let width: Int
        let height: Int

        var errorDescription: String? {
            "自动剧情等待可识别画面（当前 \(width) × \(height) 像素，至少需要 800 × 450）。请还原或放大原神窗口。"
        }
    }

    nonisolated static func recognitionSize(width: Int, height: Int) throws -> CGSize {
        let scale = min(1, 1080 / Double(height), 1920 / Double(width))
        let size = CGSize(width: (Double(width) * scale).rounded(), height: (Double(height) * scale).rounded())
        guard size.width >= 800, size.height >= 450 else {
            throw UnsupportedFrameSize(width: width, height: height)
        }
        return size
    }

    struct Checks: OptionSet, Sendable {
        let rawValue: UInt8
        static let popups = Self(rawValue: 1)
        static let goods = Self(rawValue: 2)
        static let hangout = Self(rawValue: 4)
        static let daily = Self(rawValue: 8)
        static let expedition = Self(rawValue: 16)
        static let goodsConfirm = Self(rawValue: 32)
        static let expeditionRepeat = Self(rawValue: 64)
        static let goodsDeliver = Self(rawValue: 128)
    }

    struct Frame: Sendable {
        let observation: AutoStoryObservation
        let image: CGImage
        let size: CGSize
        let content: CGRect

        func point(_ box: AutoStoryBox) -> CGPoint {
            CGPoint(x: box.rect.midX / size.width, y: box.rect.midY / size.height)
        }
    }

    struct Option: Sendable {
        let box: AutoStoryBox
        let text: String
        let orange: Bool

        var service: AutoStoryService? { box.service ?? AutoStoryService.recognize(text, orange: orange) }
    }

    /// 同一选项的像素未变化时，延迟和语音等待期间可直接复用之前的 OCR。
    private struct TextCache {
        let pixels: Data?
        let text: String
    }

    /// 手柄只复用同一页的文字。焦点每次从新帧取，不能随文字一起缓存。
    private struct ReplyPage {
        /// 失焦、停止或更换窗口后，旧会话即使画面相似也不能复用。
        let session: UInt64
        /// 截图原始尺寸和内容位置，区分窗口与全屏之间的切换。
        let size: CGSize
        let content: CGRect
        /// 完整列表包含服务和橙色标志，任务图标单独记录。
        let rows: [AutoStoryBox]
        let taskIcon: AutoStoryBox?
        /// 始终和提交给 OCR 时的每一行对比，避免逐帧变化累积。
        let pixels: [Data]
        /// 模型第一次载入可能耗时数秒。只有完成的结果才开始计时，命中缓存不延长有效期。
        var readyAt: ContinuousClock.Instant?

        /// 浅色字的实心笔画必须在新旧两帧中相互覆盖。忽略半透明底色和抗锯齿边缘的轻微亮度变化。
        func matches(_ other: ReplyPage) -> Bool {
            guard session == other.session, size == other.size, content == other.content,
                  rows == other.rows, taskIcon == other.taskIcon else { return false }
            if let readyAt, ContinuousClock.now - readyAt >= .seconds(2) { return false }
            for (before, after) in zip(pixels, other.pixels) where before != after {
                guard before.count == after.count else { return false }
                var ink = 0
                var changed = 0
                // 按像素检查而非全行相似度，长句只换末字也要重读。暗字只允许完全一致的图像。
                for (a, b) in zip(before, after) where max(a, b) >= 185 {
                    if min(a, b) >= 145 { ink += 1 }
                    else {
                        changed += 1
                        if changed > 2 { return false }
                    }
                }
                if ink < 8 { return false }
            }
            return true
        }
    }

    /// 同一时间只允许一批普通手柄回复占用文字模型。
    private var replyTask: Task<Void, Never>?
    /// 等待识别时只记录原图特征，整批文字读全后才可交给触发器。
    private var replies: (page: ReplyPage, lines: [String]?)?

    private let process = AutoStoryProcess(arguments: ["--story-stream", Bundle.main.resourceURL?
        .appending(path: "AutoStory").path ?? ""])
    private var textCache: [AutoStoryBox: TextCache] = [:]
    /// 默认设备和 CPU 都无法识别时，普通单行回复可以交给独立的 Paddle 模型。
    private let textRecognition: StoryTextRecognition
    /// 仅使用单行识别协议，不占用自动拾取的工作进程和模板状态。
    private let optionReader = PickPromptRecognizer()
    /// 两次系统识别都失败后暂时直接使用 Paddle，避免每帧重试。
    private var retryVisionAfter: ContinuousClock.Instant?
    /// 只记录识别后端变化，不记录选项文字。
    private static let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "StoryOCR")
    /// 首次载入文字模型可能超过帧有效期，单独复核操作文字，始终只保留一项任务。
    private var continueTask: Task<Void, Never>?
    /// 只在当前黑底叙事的文字图像完全一致时复用结果。
    private var continueCache: (pixels: Data, allowed: Bool)?
    private let colors = CGColorSpace(name: CGColorSpace.sRGB)!

    /// 测试可替换系统请求的执行入口，真实的图标、文字模型和后续判定保持不变。
    init(textRecognition: StoryTextRecognition = StoryTextRecognition()) {
        self.textRecognition = textRecognition
    }

    /// 在用户切回游戏前启动持久识别进程并加载首批模板。
    func warmUp() async {
        guard let context = CGContext(data: nil, width: 800, height: 450, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colors, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue),
              let image = context.makeImage() else { return }
        _ = try? await recognize(image, checks: [], key: "F")
    }

    func recognize(_ source: CGImage, checks: Checks, key: String) async throws -> Frame? {
        try Task.checkCancellation()
        let cropped = MapCaptureContent.crop(source)
        let image = cropped.image
        let size = try Self.recognitionSize(width: image.width, height: image.height)
        let width = Int(size.width)
        let height = Int(size.height)
        let headerSize = 12
        var message = Data(count: headerSize + width * height * 4)
        let encoded = message.withUnsafeMutableBytes { buffer -> Bool in
            buffer.storeBytes(of: UInt32(width).littleEndian, toByteOffset: 0, as: UInt32.self)
            buffer.storeBytes(of: UInt32(height).littleEndian, toByteOffset: 4, as: UInt32.self)
            buffer[8] = checks.rawValue
            buffer[9] = key.utf8.first ?? 70
            guard let context = CGContext(data: buffer.baseAddress?.advanced(by: headerSize),
                                          width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: colors, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue |
                                            CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard encoded else { return nil }
        var reply = try await process.request(AutoStoryObservation.self, payload: message)
        // 只在独立的黑底叙事候选帧中识别操作文字。普通手柄对白和回复不增加 OCR 开销。
        if let prompt = reply.controllerContinue {
            let transform = CGAffineTransform(scaleX: CGFloat(image.width) / size.width,
                                              y: CGFloat(image.height) / size.height)
            let rect = prompt.rect.applying(transform).integral
            reply.controllerAdvance = false
            if let crop = image.cropping(to: rect) {
                reply.controllerAdvance = canContinue(crop)
            }
        } else if continueTask != nil || continueCache != nil {
            clearContinue()
        }
        if reply.options.isEmpty && reply.hangout.isEmpty { textCache.removeAll() }
        if !reply.controllerTalk || reply.options.isEmpty || !reply.hangout.isEmpty || reply.controllerHangoutHearts {
            clearReplies()
        }
        return Frame(observation: reply, image: image, size: size, content: cropped.rectangle)
    }

    /// 识别任务不持有按键权限。文字变化时只允许后续新帧使用对应图像的识别结果。
    private func canContinue(_ crop: CGImage) -> Bool {
        guard let pixels = fingerprint(crop) else { return false }
        if let cached = continueCache, cached.pixels == pixels { return cached.allowed }
        guard continueTask == nil else { return false }
        continueTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let label = try? self.readContinueLabel(crop)
            await self.finishContinue(pixels: pixels, label: label)
        }
        return false
    }

    /// 放大后系统可能漏掉很短的提示。仅在没有读到文字时用原尺寸复核，绝不覆盖其他操作提示。
    nonisolated private func readContinueLabel(_ crop: CGImage) throws -> String {
        let label = try readLines([crop], layout: .footer).joined()
        guard label.isEmpty, !Task.isCancelled else { return label }
        return try readLines([crop]).joined()
    }

    /// 若场景已切换，丢弃迟到的结果；系统识别出错时允许下帧重试。
    private func finishContinue(pixels: Data, label: String?) {
        guard !Task.isCancelled else { return }
        continueTask = nil
        continueCache = label.map { (pixels, Self.isContinueLabel($0)) }
    }

    /// 离开黑底叙事后不沿用上一个画面的推进许可。
    private func clearContinue() {
        continueTask?.cancel()
        continueTask = nil
        continueCache = nil
    }

    /// 按键图标已由识别进程排除。只接受完整的继续提示，排除继续挑战、确认、取消等操作。
    nonisolated static func isContinueLabel(_ text: String) -> Bool {
        let label = AutoHangoutRoute.normalize(text).lowercased()
        return ["继续", "繼續", "continue", "続ける"].contains(label)
    }

    /// 全屏下文字识别可能比画面有效期长。只提交识别，不等待模型，更不在异步回调中按键。
    func controllerOptions(in frame: Frame, session: UInt64) -> [Option]? {
        let rows = frame.observation.options.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        guard !rows.isEmpty else { clearReplies(); return [] }
        let size = CGSize(width: frame.image.width, height: frame.image.height)
        let transform = CGAffineTransform(scaleX: size.width / frame.size.width, y: size.height / frame.size.height)
        var crops = [CGImage]()
        var pixels = [Data]()
        for row in rows {
            let rect = row.rect.applying(transform).integral
            guard let crop = frame.image.cropping(to: rect), crop.width > 8, crop.height > 8,
                  let sample = fingerprint(crop) else { clearReplies(); return nil }
            crops.append(crop)
            pixels.append(sample)
        }
        let page = ReplyPage(session: session, size: size, content: frame.content, rows: rows,
                             taskIcon: frame.observation.exclamation, pixels: pixels)
        if let replies, replies.page.matches(page) {
            guard let lines = replies.lines else { return nil }
            return zip(rows, lines).map { Option(box: $0, text: $1, orange: $0.orange) }
        }

        // 页已变化时旧结果作废。正在执行的系统请求退出前不堆积后续任务。
        clearReplies()
        guard replyTask == nil else { return nil }
        replies = (page, nil)
        replyTask = Task(priority: .userInitiated) {
            defer { replyTask = nil }
            guard let lines = try? await readOptions(crops, hangout: false), !Task.isCancelled,
                  lines.count == rows.count else { replies = nil; return }
            replies?.lines = lines
            replies?.page.readyAt = .now
        }
        return nil
    }

    /// 取消后由任务自己清空句柄，防止迟到的结果覆盖新列表。
    private func clearReplies() {
        replyTask?.cancel()
        replies = nil
    }

    /// 把变动的选项文字排在同一张小图上，只提交一次 OCR。
    func options(in frame: Frame, hangout: Bool) async throws -> [Option] {
        let boxes = (hangout ? frame.observation.hangout : frame.observation.options)
            .sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        let bounds = CGRect(origin: .zero, size: frame.size)
        let transform = CGAffineTransform(scaleX: Double(frame.image.width) / bounds.width,
                                          y: Double(frame.image.height) / bounds.height)
        var updated: [AutoStoryBox: TextCache] = [:]
        var pending: [(box: AutoStoryBox, crop: CGImage, pixels: Data?)] = []
        defer { textCache = updated }
        for box in boxes {
            try Task.checkCancellation()
            let area: CGRect
            if hangout {
                let left = box.rect.midX < bounds.midX
                let start = left ? bounds.width * 0.02 : box.rect.maxX
                let end = left ? box.rect.minX : bounds.width * 0.98
                // 原版要求选项外侧有足够的文字空间，排除靠边的误匹配。
                guard end - start >= bounds.width / 8 else { continue }
                area = CGRect(x: start, y: box.rect.minY - box.rect.height * 0.67,
                              width: max(0, end - start), height: box.rect.height * 2.34)
            } else {
                area = box.rect
            }
            let pixelsRect = area.intersection(bounds).applying(transform).integral
            guard !pixelsRect.isEmpty, let crop = frame.image.cropping(to: pixelsRect),
                  crop.width > 8, crop.height > 8 else { continue }
            let pixels = fingerprint(crop)
            if let pixels, let previous = textCache[box], previous.pixels == pixels {
                updated[box] = previous
            } else {
                pending.append((box, crop, pixels))
            }
        }
        guard let text = try await readOptions(pending.map(\.crop), hangout: hangout) else { return [] }
        try Task.checkCancellation()
        for (item, text) in zip(pending, text) {
            updated[item.box] = TextCache(pixels: item.pixels, text: text)
        }
        return boxes.compactMap { box in
            guard let row = updated[box] else { return nil }
            return Option(box: box, text: row.text, orange: box.orange)
        }
    }

    /// 保留每行和气泡的对应关系。缺少任何一条备用结果时都等下一帧，避免绕过暂停词或误选服务。
    nonisolated private func readOptions(_ crops: [CGImage], hangout: Bool) async throws -> [String]? {
        // 同步 Vision 请求在识别器之外运行，图标和焦点检测可继续处理新帧。
        try Task.checkCancellation()
        guard !crops.isEmpty else { return [] }
        // 邀约可能有多行文字，不能按单行回复裁剪。
        if hangout { return try readLines(crops) }
        var lines = Array(repeating: "", count: crops.count)
        if await retryVisionAfter.map({ $0 <= .now }) ?? true {
            do {
                // 仅改变 Vision 的输入图，保留原始裁图供 Paddle 复核及新帧比对。
                lines = try readLines(crops, layout: .reply)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                await pauseVision()
            }
        }
        // Vision 偶尔只返回部分行。保留有效结果，只复核缺字的行，空结果不能写入缓存。
        for index in crops.indices where lines[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try Task.checkCancellation()
            // F 只指定工作进程启动时加载的模板，单行协议不会查找图标或发送按键。
            let result = try await optionReader.recognizeName(in: crops[index], pickKey: "F")
            try Task.checkCancellation()
            guard result.confidence >= 0.65, !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            lines[index] = result.text
        }
        return lines
    }

    /// 切换后端的状态仍由当前识别器串行维护。
    private func pauseVision() {
        retryVisionAfter = .now + .seconds(15)
        Self.logger.notice("系统无法识别剧情选项，暂时切换到本地 Paddle 逐行复核。")
    }

    /// 手柄的已读跳过提示在底部操作栏，普通的自动播放与确认标志不能触发跳过。
    func showsControllerSkip(in frame: Frame) throws -> Bool {
        let image = frame.image
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let footer = CGRect(x: width * 0.53, y: height * 0.895, width: width * 0.32, height: height * 0.085)
        guard let crop = image.cropping(to: footer.integral) else { return false }
        let text = try readLines([crop], layout: .footer).joined()
        return AutoHangoutRoute.hasSkipPrompt(text)
    }

    /// 普通回复按单行放大，邀约和原尺寸提示保留默认布局，操作栏单独配置识别语言。
    private enum TextLayout { case original, reply, footer }

    /// 只缩短单行左右的空白，保留原图颜色、标点和完整行高。弱光或背景过亮时可保留整行。
    nonisolated static func replyTextRegion(_ image: CGImage) -> CGImage {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let data = context.data else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // 亮字和有明显明暗变化的列都要保留，避免只截取一段高亮文字而丢掉较暗的首尾。
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        func hasInk(_ x: Int) -> Bool {
            var lo = 255, hi = 0
            for y in 0..<height {
                let value = Int(pixels[y * width + x])
                lo = min(lo, value)
                hi = max(hi, value)
                if hi > 170 || hi - lo > 60 { return true }
            }
            return false
        }
        // 像素指针由灰度上下文所有。首尾各留少量空白，避免贴边笔画被识别器截断。
        return withExtendedLifetime(context) {
            let columns = 0..<width
            guard let first = columns.first(where: hasInk), let last = columns.last(where: hasInk),
                  last > first else { return image }
            let margin = 6
            let start = max(0, first - margin), end = min(width, last + 1 + margin)
            guard start > 0 || end < width else { return image }
            return image.cropping(to: CGRect(x: start, y: 0, width: end - start, height: height)) ?? image
        }
    }

    /// 将同页选项拼成一张图，只发起一次 Vision 请求，按行中心还原原有顺序。
    nonisolated private func readLines(_ images: [CGImage], layout: TextLayout = .original) throws -> [String] {
        guard !images.isEmpty else { return [] }
        let crops = layout == .reply ? images.map(Self.replyTextRegion) : images
        var rows: [CGRect] = []
        var y = 12
        for crop in crops {
            // 操作栏和普通回复放大两倍后再交给 Vision，限制长行宽度以控制拼图开销。
            let width = layout == .original ? min(960, crop.width) : min(1280, crop.width * 2)
            let height = max(1, crop.height * width / crop.width)
            rows.append(CGRect(x: 0, y: y, width: width, height: height))
            y += height + 16
        }
        let width = Int(rows.map(\.width).max() ?? 0)
        guard let context = CGContext(data: nil, width: width, height: y, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colors, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else {
            return Array(repeating: "", count: crops.count)
        }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: y))
        for (image, row) in zip(crops, rows) {
            context.draw(image, in: CGRect(x: row.minX, y: CGFloat(y) - row.maxY, width: row.width, height: row.height))
        }
        guard let sheet = context.makeImage() else { return Array(repeating: "", count: crops.count) }
        let observations = try textRecognition.read(sheet, footer: layout == .footer)
        return rows.map { row in
            observations.filter { row.minY <= (1 - $0.boundingBox.midY) * CGFloat(y)
                && (1 - $0.boundingBox.midY) * CGFloat(y) <= row.maxY }
                .compactMap { $0.topCandidates(1).first?.string }.joined()
        }
    }

    func close() async {
        clearContinue()
        clearReplies()
        textCache.removeAll()
        retryVisionAfter = nil
        await optionReader.close()
        await process.close()
    }

    private func fingerprint(_ crop: CGImage) -> Data? {
        let width = min(360, crop.width)
        let height = min(36, crop.height)
        var result = Data(count: width * height)
        let success = result.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return success ? result : nil
    }
}
