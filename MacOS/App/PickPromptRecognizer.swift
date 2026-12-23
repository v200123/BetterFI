import CoreGraphics
import Darwin
import Foundation
import os

/// 在一次任务内复用识别进程，通过管道传输缩小后的灰度像素。
actor PickPromptRecognizer {
    // 等待管道就绪时占用专用队列，避免定时轮询和识别请求之间的 actor 重入。
    private let queue = DispatchSerialQueue(label: "BetterFI.PickRecognition", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private static let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "AutoPick")

    /// 选窗变化时可能暂时收到小图，调用方可以清除捕获缓存并重试。
    struct UnsupportedFrameSize: LocalizedError {
        let width: Int
        let height: Int

        var errorDescription: String? {
            "游戏画面 \(width) × \(height) 超出拾取识别范围。"
        }
    }

    private let resources: URL?
    private var process: Process?
    private var input: Pipe?
    private var output: Pipe?
    private var templateName: String?

    init(resources: URL? = Bundle.main.resourceURL) {
        self.resources = resources
    }

    /// 在用户开启自动拾取时提前启动工作进程，给 Paddle 模型留出加载时间。
    func warmUp(pickKey: String = "F") {
        // 发出识别请求的任务负责切换模板。预热不能关闭正在读写的识别管道。
        guard process?.isRunning != true else { return }
        do {
            try startIfNeeded(templateName: pickKey)
        } catch {
            close()
            // 预热失败不影响首次识别，正式请求会再次尝试并报告错误。
        }
    }

    func close() {
        try? input?.fileHandleForWriting.close()
        try? output?.fileHandleForReading.close()
        if let process, process.isRunning {
            process.terminate()
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        process = nil
        input = nil
        output = nil
        templateName = nil
    }

    /// 在识别队列中保留手柄提示的颜色。键鼠模板只用于原识别路径及名称服务的预热。
    func detectController(in image: CGImage) throws -> PickPrompt? {
        try Task.checkCancellation()
        return ControllerPickVision.detect(in: image)
    }

    func detect(in image: CGImage, pixels: PickFramePixels? = nil, pickKey: String = "F", needsName: Bool = false,
                needsExcludedName: Bool = false, transitionWaitExpired: Bool = false,
                ocrEngine: PickOCREngine = .automatic) throws -> PickPrompt {
        try Task.checkCancellation()
        let started = ContinuousClock.now
        let scale = min(1080 / Double(image.height), 1)
        let width = Int((Double(image.width) * scale).rounded())
        let height = Int((Double(image.height) * scale).rounded())
        guard width >= 800, width <= 3888, height >= 450, height <= 1080,
              (1.25...3.6).contains(Double(image.width) / Double(image.height)) else {
            throw UnsupportedFrameSize(width: image.width, height: image.height)
        }
        do {
            try startIfNeeded(templateName: pickKey)
            let workerReadyAt = ContinuousClock.now
            // 与识别进程使用相同的搜索区和图标留边，保留右侧 L 图标及名称区域。
            let templateScale = Double(height) / 1080
            let left = Int(Double(width) / 2 + 105 * templateScale)
            let padding = Int(ceil(4 * templateScale))
            let top = Int(315 * templateScale) - padding
            let bottom = Int(315 * templateScale) + Int(460 * templateScale) + padding
            let cropWidth = width - left
            let cropHeight = bottom - top
            let headerSize = 2 * MemoryLayout<UInt32>.size + 1
            var request = Data(count: headerSize + cropWidth * cropHeight)
            try request.withUnsafeMutableBytes { buffer in
                buffer.storeBytes(of: UInt32(width).littleEndian, as: UInt32.self)
                buffer.storeBytes(of: UInt32(height).littleEndian, toByteOffset: MemoryLayout<UInt32>.size, as: UInt32.self)
                let destination = buffer.baseAddress!.advanced(by: headerSize)
                let scrollVisible: Bool
                if let visible = pixels?.copyGray(to: destination, width: cropWidth, height: cropHeight,
                                                 left: left, top: top, contentWidth: width, contentHeight: height) {
                    scrollVisible = visible
                } else {
                    guard let context = CGContext(data: destination, width: cropWidth, height: cropHeight,
                                                  bitsPerComponent: 8, bytesPerRow: cropWidth,
                                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                        throw failure("无法转换游戏画面。")
                    }
                    context.interpolationQuality = .medium
                    context.draw(image, in: CGRect(x: -left, y: bottom - height, width: width, height: height))
                    scrollVisible = scrollIndicatorVisible(in: image, referenceWidth: width, referenceHeight: height)
                }
                let flags = (scrollVisible ? 1 : 0) | (needsName ? 2 : 0)
                    | (needsExcludedName ? 4 : 0) | (transitionWaitExpired ? 8 : 0) | ocrEngine.requestFlags
                buffer.storeBytes(of: UInt8(flags), toByteOffset: 2 * MemoryLayout<UInt32>.size, as: UInt8.self)
            }
            let preparedAt = ContinuousClock.now
            let (response, sentAt) = try exchange(request)
            let prompt = try JSONDecoder().decode(PickPrompt.self, from: response)
            let finishedAt = ContinuousClock.now
            if prompt.detected, finishedAt - started >= .milliseconds(25) {
                let startTime = (workerReadyAt - started) / .milliseconds(1)
                let prepareTime = (preparedAt - workerReadyAt) / .milliseconds(1)
                let writeTime = (sentAt - preparedAt) / .milliseconds(1)
                let responseTime = (finishedAt - sentAt) / .milliseconds(1)
                Self.logger.debug("\(pickKey, privacy: .public) 识别较慢 · 进程准备 \(Int(startTime)) ms · 灰度转换 \(Int(prepareTime)) ms · 管道写入 \(Int(writeTime)) ms · 等待响应 \(Int(responseTime)) ms · 模板和图标 \(prompt.matchMilliseconds ?? 0) ms · 名称 \(prompt.nameMilliseconds ?? 0) ms")
            }
            return prompt.scaled(xScale: Double(image.width) / Double(width),
                                 yScale: Double(image.height) / Double(height))
        } catch {
            close()
            throw error
        }
    }

    /// 从原图取竖条采样原版滚动图标的黄、白三点；颜色顺序与上下方向无关。
    private func scrollIndicatorVisible(in image: CGImage, referenceWidth: Int, referenceHeight: Int) -> Bool {
        let scale = Double(referenceHeight) / 1080
        let centerX = Double(referenceWidth) / 2 + 102 * scale
        let topY = 524 * scale
        let sourceX = Int((centerX * Double(image.width) / Double(referenceWidth)).rounded())
        let sourceY = Int((topY * Double(image.height) / Double(referenceHeight)).rounded())
        let stripHeight = max(3, Int((30 * scale * Double(image.height) / Double(referenceHeight)).rounded()) + 1)
        let x = min(max(0, sourceX), image.width - 1)
        let y = min(max(0, sourceY), image.height - 1)
        let height = min(stripHeight, image.height - y)
        guard height >= 3,
              let strip = image.cropping(to: CGRect(x: x, y: y, width: 1, height: height)) else {
            return false
        }

        var pixels = [UInt8](repeating: 0, count: height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: height,
                                          bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                              | CGBitmapInfo.byteOrder32Little.rawValue) else {
                return false
            }
            context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: height))
            return true
        }
        guard drawn else { return false }

        return PickFramePixels.hasScrollColors(height: height) { row in
            let offset = row * 4
            return (pixels[offset], pixels[offset + 1], pixels[offset + 2])
        }
    }

    /// 通过同一个工作进程，用原版 Paddle 模型识别已经裁剪好的物品名称。
    func recognizeName(in image: CGImage, pickKey: String) throws -> ItemNameResult {
        try Task.checkCancellation()
        do {
            try startIfNeeded(templateName: pickKey)
            let width = image.width
            let height = image.height
            guard (3...4096).contains(width), (3...512).contains(height) else {
                throw failure("拾取文字区域尺寸超出允许范围。")
            }
            let headerSize = 4 * MemoryLayout<UInt32>.size
            // 零帧宽标记名称识别请求，随后传入原图文字区域的宽、高。
            var request = Data(count: headerSize + width * height * 4)
            try request.withUnsafeMutableBytes { buffer in
                buffer.storeBytes(of: UInt32(width).littleEndian, toByteOffset: 2 * MemoryLayout<UInt32>.size, as: UInt32.self)
                buffer.storeBytes(of: UInt32(height).littleEndian, toByteOffset: 3 * MemoryLayout<UInt32>.size, as: UInt32.self)
                let format = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                guard let context = CGContext(data: buffer.baseAddress?.advanced(by: headerSize), width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format) else {
                    throw failure("无法转换拾取文字区域。")
                }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }

            let (response, _) = try exchange(request)
            return try JSONDecoder().decode(ItemNameResult.self, from: response)
        } catch {
            close()
            throw error
        }
    }

    /// 管道就绪时立即读写。每次 poll 最多阻塞 20 ms，以便检查取消。
    private func exchange(_ request: Data) throws -> (Data, sentAt: ContinuousClock.Instant) {
        let deadline = ContinuousClock.now + .seconds(3)
        guard let input, let output else { throw failure("识别进程未启动。") }
        var sent = 0
        while sent < request.count {
            try check(deadline: deadline)
            let count = request.withUnsafeBytes { buffer in
                Darwin.write(input.fileHandleForWriting.fileDescriptor, buffer.baseAddress!.advanced(by: sent), request.count - sent)
            }
            if count > 0 { sent += count }
            else if count == 0 || errno == EAGAIN { try wait(input.fileHandleForWriting.fileDescriptor, for: POLLOUT, until: deadline) }
            else if errno != EINTR { throw failure("识别进程已断开。") }
        }

        let sentAt = ContinuousClock.now
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while response.last != 10 {
            try check(deadline: deadline)
            let count = Darwin.read(output.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
            if count > 0 { response.append(contentsOf: buffer.prefix(count)) }
            else if count == 0 { throw failure("识别进程已退出。") }
            else if errno == EAGAIN { try wait(output.fileHandleForReading.fileDescriptor, for: POLLIN, until: deadline) }
            else if errno != EINTR { throw failure("读取识别结果失败。") }
            guard response.count <= 4096 else { throw failure("识别结果格式异常。") }
        }
        return (response, sentAt)
    }

    private func wait(_ fd: Int32, for event: Int32, until deadline: ContinuousClock.Instant) throws {
        var descriptor = pollfd(fd: fd, events: Int16(event), revents: 0)
        while true {
            try check(deadline: deadline)
            let ready = poll(&descriptor, 1, 20)
            if ready > 0 {
                guard descriptor.revents & descriptor.events != 0 else { throw failure("识别管道已断开。") }
                return
            }
            if ready < 0, errno != EINTR { throw failure("无法等待识别管道。") }
        }
    }

    private func startIfNeeded(templateName: String) throws {
        if let process, process.isRunning, self.templateName == templateName { return }
        close()
        guard let resources else { throw CocoaError(.fileNoSuchFile) }
        let template = resources.appending(path: "\(templateName).png")
        guard FileManager.default.fileExists(atPath: template.path) else {
            throw failure("缺少 \(templateName) 键的识别模板。")
        }
        let worker = Process()
        let input = Pipe()
        let output = Pipe()
        worker.executableURL = resources.appending(path: "Recognition/BetterFI.Mac.Recognition")
        worker.arguments = ["--region-stream", template.path]
        worker.standardInput = input
        worker.standardOutput = output
        worker.standardError = FileHandle.nullDevice
        try worker.run()
        self.process = worker
        self.input = input
        self.output = output
        self.templateName = templateName
        try input.fileHandleForReading.close()
        try output.fileHandleForWriting.close()
        for descriptor in [input.fileHandleForWriting.fileDescriptor, output.fileHandleForReading.fileDescriptor] {
            guard fcntl(descriptor, F_SETFL, O_NONBLOCK) != -1 else { throw failure("无法配置识别管道。") }
        }
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw failure("无法配置识别管道中断处理。")
        }
    }

    private func check(deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw failure("识别超时，任务已停止。") }
    }

    private func failure(_ message: String) -> NSError {
        NSError(domain: "io.bettergi.mac.recognition", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
