import CoreGraphics
import CoreText
import Foundation
import Vision
import os

/// 识别结果同时保留文本和置信度，便于界面判断识别质量。
struct ItemNameResult: Decodable, Sendable {
    let text: String
    let confidence: Float
}

/// 优先用 Paddle 识别交互提示右侧的名称，未读出文字时交给 Vision。
actor ItemNameRecognizer {
    /// 缓存同一画面区域的 OCR 结果，避免 F 提示停留时每帧重复识别。
    private struct CacheEntry {
        let key: CacheKey
        let result: ItemNameResult
    }

    /// 画面区域和像素指纹共同决定缓存是否可复用。
    struct CacheKey: Equatable, Sendable {
        let imageWidth: Int
        let imageHeight: Int
        let x: Int
        let y: Int
        let width: Int
        let height: Int
        let fingerprint: UInt64
    }

    struct Sample: Sendable {
        let image: CGImage
        let key: CacheKey
    }

    private var cache: CacheEntry?
    private var isWarmedUp = false
    /// 拾取独立维护 Vision 设备的重试状态，与剧情识别互不影响。
    private let vision: StoryTextRecognition
    /// 两种设备都失败时只暂停 Vision，仍允许 Paddle 识别新画面。
    private var retryVisionAt: ContinuousClock.Instant?
    /// 仅记录故障，不记录物品名或画面。
    private static let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "AutoPick")

    /// 离线测试可以替换系统请求，模拟连续识别失败。
    init(vision: StoryTextRecognition = StoryTextRecognition()) {
        self.vision = vision
    }

    /// 提前加载 Vision 中文模型，避免第一次识别等待模型初始化。
    func warmUp() async {
        guard !isWarmedUp else { return }
        isWarmedUp = true
        if let image = Self.warmUpImage() {
            _ = try? performRecognition(on: image)
        }
    }

    func recognize(in image: CGImage, prompt: PickPrompt,
                   paddle: PickPromptRecognizer? = nil, pickKey: String = "F") async throws -> ItemNameResult {
        try Task.checkCancellation()
        guard let sample = Self.prepare(in: image, prompt: prompt) else { return ItemNameResult(text: "", confidence: 0) }
        return try await recognize(sample, paddle: paddle, pickKey: pickKey)
    }

    /// 裁剪当前文字区域，并为后备结果提供可以跨帧核验的像素指纹。
    nonisolated static func prepare(in image: CGImage, prompt: PickPrompt) -> Sample? {
        let minX = max(0, prompt.textX)
        let minY = max(0, prompt.textY)
        let maxX = min(image.width, prompt.textX + prompt.textWidth)
        let maxY = min(image.height, prompt.textY + prompt.textHeight)
        guard maxX - minX > 2, maxY - minY > 2,
              let cropped = image.cropping(to: CGRect(x: minX, y: minY,
                                                      width: maxX - minX, height: maxY - minY)),
              let fingerprint = Self.fingerprint(of: cropped) else {
            return nil
        }
        let key = CacheKey(imageWidth: image.width, imageHeight: image.height, x: minX, y: minY,
                           width: maxX - minX, height: maxY - minY, fingerprint: fingerprint)
        return Sample(image: cropped, key: key)
    }

    func recognize(_ sample: Sample, paddle: PickPromptRecognizer? = nil, pickKey: String = "F") async throws -> ItemNameResult {
        try Task.checkCancellation()
        let key = sample.key
        if let cache, cache.key == key {
            return cache.result
        }

        // 一次识别恢复后再缓存成功名称，避免首帧读空影响后续帧。
        let paddleResult = try? await paddle?.recognizeName(in: sample.image, pickKey: pickKey)
        try Task.checkCancellation()
        let result: ItemNameResult
        // 与原版一致：Paddle 返回非空文本即采用，不用额外置信度门槛反复转 Vision。
        if let paddleResult, !paddleResult.text.isEmpty {
            result = paddleResult
        } else {
            // 单帧识别失败不能终止共享取帧任务，否则正在显示的导航也会被清除。
            if let retryVisionAt, ContinuousClock.now < retryVisionAt {
                return ItemNameResult(text: "", confidence: 0)
            }
            do {
                result = try performRecognition(on: sample.image)
                retryVisionAt = nil
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if retryVisionAt == nil {
                    Self.logger.notice("拾取名称识别暂时不可用，已跳过未确认的物品，稍后重试。")
                }
                retryVisionAt = .now + .seconds(1)
                return ItemNameResult(text: "", confidence: 0)
            }
        }
        try Task.checkCancellation()
        if !result.text.isEmpty {
            cache = CacheEntry(key: key, result: result)
        }
        return result
    }

    /// 对已经裁剪的名称区域执行 Vision 文字识别。
    private func performRecognition(on image: CGImage) throws -> ItemNameResult {
        // 默认设备异常时，用全新的 CPU 请求重读同一张名称图。
        let candidates = try vision.read(image)
            .compactMap { observation -> (text: String, confidence: Float, box: CGRect)? in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                return (candidate.string, candidate.confidence, observation.boundingBox)
            }
            .sorted { lhs, rhs in
                if abs(lhs.box.midY - rhs.box.midY) > 0.02 { return lhs.box.midY > rhs.box.midY }
                return lhs.box.minX < rhs.box.minX
            }
        let text = candidates.map(\.text).joined()
        let confidence = candidates.map(\.confidence).max() ?? 0
        return ItemNameResult(text: text, confidence: confidence)
    }

    /// 用灰度像素的 64 位指纹判断名称区域是否与上一帧完全相同。
    private nonisolated static func fingerprint(of image: CGImage) -> UInt64? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else {
                return false
            }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            context.flush()
            return true
        }
        guard drawn else { return nil }

        var fingerprint: UInt64 = 14_695_981_039_346_656_037
        for pixel in pixels {
            fingerprint = (fingerprint ^ UInt64(pixel)) &* 1_099_511_628_211
        }
        return fingerprint
    }

    /// 用一小段中文触发 Vision 中文模型初始化，而不是只加载通用识别器。
    private static func warmUpImage() -> CGImage? {
        let width = 128
        let height = 48
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.setFillColor(CGColor(gray: 0.15, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: CTFontCreateWithName("PingFang SC" as CFString, 28, nil),
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "薄荷", attributes: attributes))
        context.textPosition = CGPoint(x: 8, y: 8)
        CTLineDraw(line, context)
        return context.makeImage()
    }
}
