import CoreML
import Foundation
import Vision
import os

/// 剧情、拾取等文字识别共用故障恢复逻辑。默认计算设备出错后，用全新请求在 CPU 上重读当前图像。
struct StoryTextRecognition: Sendable {
    /// 只替换请求执行入口，离线检查可以模拟系统识别器报错。
    typealias Perform = @Sendable (CGImage, VNRecognizeTextRequest) throws -> Void
    /// 黑底文字在独立任务上读取，只在访问重试时间时加锁。
    private let retryAfter = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
    /// 实际运行 Vision 的入口。
    private let perform: Perform
    /// 不记录对话内容或图片。
    private static let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "StoryOCR")

    /// 每个识别器持有自己的冷却状态，不阻塞其他剧情任务。
    init(perform: @escaping Perform = { image, request in
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
    }) {
        self.perform = perform
    }

    /// 短时间内跳过失效的默认设备，避免持续向系统提交相同的失败请求。
    func read(_ image: CGImage, footer: Bool = false, background: Bool = false) throws -> [VNRecognizedTextObservation] {
        try Task.checkCancellation()
        if retryAfter.withLock({ $0.map { $0 <= .now } ?? true }) {
            do {
                return try recognize(image, footer: footer, background: background, cpu: false)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                retryAfter.withLock { $0 = .now + .seconds(30) }
                Self.logger.notice("系统文字识别异常，暂时改用 CPU 复核。")
            }
        }
        return try recognize(image, footer: footer, background: background, cpu: true)
    }

    /// 保持语言、精度与排版一致，避免把加载失败误当成没有文字。
    private func recognize(_ image: CGImage, footer: Bool, background: Bool, cpu: Bool) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = footer ? ["zh-Hans", "en-US", "ja-JP"] : ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        request.preferBackgroundProcessing = background
        if cpu {
            for (stage, devices) in try request.supportedComputeStageDevices {
                for case .cpu(let device) in devices {
                    request.setComputeDevice(.cpu(device), for: stage)
                }
            }
        }
        try Task.checkCancellation()
        try perform(image, request)
        try Task.checkCancellation()
        return (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
    }
}
