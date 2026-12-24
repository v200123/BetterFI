import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 每次路线任务在一个子进程内复用地图特征，取消和超时会终止进程。
actor MapRecognitionWorker {
    /// 与地图识别器的命令字节一一对应。
    enum Command: UInt8 {
        case locate = 0
        case mapBounds = 1
        case interface = 2
        case relocate = 3
        case actionInterface = 4
        case combatTarget = 5
        case fishingInterface = 6
        case fish = 7
        case heading = 8
        case quickTeleport = 9
        case mapMask = 10
        case mapMaskWithMiniMap = 11
        case skillCooldownHUD = 12
        case skillCooldownTeam = 13
        case skillCooldownNumber = 14
        case prepareMiniMapMask = 15
        /// 只找主界面的小地图圆框，跳过小地图底图定位。
        case mapMaskWithHUD = 16
        /// 两个方形裁剪区并排发送，匹配相对位置。
        case guideMapOffset = 17
        /// 实时点位遮罩使用同样的完整画面，允许释放暂时不用的全图搜索索引。
        case mapMaskEconomy = 18
        /// 原尺寸左侧与顶部，两张 JPEG 之间按左侧字节数分隔。
        case mapMaskStrips = 19
        /// 独立战斗所需界面和血条状态，路线战斗仍只使用 combatTarget。
        case combatFrame = 20
        /// 条件 JSON 的状态快照与上一动作记录。
        case combatCondition = 21
        /// 爆发就绪槽位与队伍血量。
        case combatSkills = 22
        /// 可操控槽位与出战角色。
        case combatParty = 23
        /// 额外识别头像及角色文字区域。
        case combatTeam = 24
        /// 世界模型检测的敌人与掉落物。
        case combatWorld = 25
        /// 伤害数字的归一化区域。
        case combatDamage = 26
        /// 桑多涅重击的特殊状态。
        case sandroneOverheat = 27
    }

    private let scene: MapRouteScene
    private let method: String
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?

    init(scene: MapRouteScene, method: String) {
        self.scene = scene
        self.method = method
    }

    /// 没有画面也可初始化小地图定位索引。
    func prepareMiniMapMask() async throws {
        let _: Bool = try await request(Bool.self, command: .prepareMiniMapMask, image: nil)
    }

    /// 传输一张图片并解码一条结果。
    func recognize<Result: Decodable & Sendable>(_ type: Result.Type, command: Command, image: CGImage) async throws -> Result {
        try await request(type, command: command, image: image)
    }

    /// 仅传输两个小地图，保持左右顺序与图像坐标方向。复用地图进程，避免多加载一份索引。
    func guideOffset(player: CGImage, guide: CGImage) async throws -> CGPoint? {
        let side = 160
        guard let context = CGContext(data: nil, width: side * 2, height: side, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(player, in: CGRect(x: 0, y: 0, width: side, height: side))
        context.draw(guide, in: CGRect(x: side, y: 0, width: side, height: side))
        guard let pair = context.makeImage() else { return nil }
        let offset = try await request(MapMaskProjection.MiniViewport.Vector?.self, command: .guideMapOffset, image: pair)
        return offset.map { CGPoint(x: $0.x, y: $0.y) }
    }

    /// 战斗条件传递可编码的状态，与截图请求共用同一进程和取消逻辑。
    func chooseCombatAction<State: Encodable & Sendable>(_ state: State) async throws -> Int? {
        try await request(Int?.self, command: .combatCondition, payload: JSONEncoder().encode(state))
    }

    /// 地图命令可以只提交命令字，战斗求值和图像识别都先转换为字节流。
    private func request<Result: Decodable & Sendable>(_ type: Result.Type, command: Command, image: CGImage?) async throws -> Result {
        try Task.checkCancellation()
        let data = try image.map { try encode($0, command: command) } ?? Data()
        return try await request(type, command: command, payload: data)
    }

    /// 逐条读写同一识别进程中的带长度请求。
    private func request<Result: Decodable & Sendable>(_ type: Result.Type, command: Command, payload encoded: Data) async throws -> Result {
        do {
            try Task.checkCancellation()
            try start()
            guard let input, let output else { throw MapRouteError("地图识别进程未启动。") }
            guard encoded.count <= 16_000_000 else { throw MapRouteError("识别请求超出大小限制。") }
            var request = Data([command.rawValue])
            var length = UInt32(encoded.count).littleEndian
            withUnsafeBytes(of: &length) { request.append(contentsOf: $0) }
            request.append(encoded)

            let timeout: Duration = switch command {
            case .skillCooldownHUD, .skillCooldownTeam, .skillCooldownNumber, .combatFrame, .combatCondition,
                 .combatSkills, .combatParty, .combatTeam, .combatDamage, .sandroneOverheat: .seconds(3)
            case .combatWorld: .seconds(8)
            case .interface, .quickTeleport, .guideMapOffset: .seconds(5)
            default: .seconds(45)
            }
            let deadline = ContinuousClock.now + timeout
            var sent = 0
            while sent < request.count {
                try check(deadline)
                let count = request.withUnsafeBytes { buffer in
                    Darwin.write(input.fileDescriptor, buffer.baseAddress!.advanced(by: sent), request.count - sent)
                }
                if count > 0 { sent += count }
                else if count < 0 && errno != EAGAIN && errno != EINTR { throw MapRouteError("地图识别进程已断开。") }
                else { try await Task.sleep(for: .milliseconds(1)) }
            }

            var response = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while !response.contains(10) {
                try check(deadline)
                let count = Darwin.read(output.fileDescriptor, &buffer, buffer.count)
                if count > 0 { response.append(contentsOf: buffer.prefix(count)) }
                else if count == 0 { throw MapRouteError("地图识别进程已退出。请检查地图资源和运行库。") }
                else if errno != EAGAIN && errno != EINTR { throw MapRouteError("读取地图识别结果失败。") }
                else { try await Task.sleep(for: .milliseconds(4)) }
                guard response.count <= (command == .combatWorld ? 8192 : 4096) else { throw MapRouteError("地图识别结果格式异常。") }
            }
            return try JSONDecoder().decode(type, from: response)
        } catch {
            close()
            throw error
        }
    }

    /// 定位和朝向只读取左上角。与识别进程 GetMiniMapRect 共用 1920 宽度基准，
    /// 保留原始横向比例和 JPEG 边缘余量，避免为无关的整幅游戏画面编解码。
    nonisolated static func mapInput(_ image: CGImage, command: Command) -> CGImage {
        switch command {
        case .locate, .relocate, .heading:
            // 小地图底边在基准画布的第 231 行。保留至少一个完整 JPEG 编码块。
            let width = min(image.width, 1920)
            let height = min(image.height, Int(ceil(231 * Double(width) / 1920)) + 19)
            guard width < image.width || height < image.height else { return image }
            return image.cropping(to: CGRect(x: 0, y: 0, width: width, height: height)) ?? image
        default:
            return image
        }
    }

    /// 仅在识别进程无需归一化的横屏尺寸使用分区。
    nonisolated static func supportsMaskStrips(_ image: CGImage) -> Bool {
        (800...1920).contains(image.width) && (450...1440).contains(image.height) && image.width > image.height
    }

    /// 左侧覆盖触屏小地图、缩放和设置按钮。顶部覆盖标题栏和右上角关闭控件。
    /// 保留 JPEG 编码块余量，不缩放原始像素。超宽屏仍走原始的整图归一化。
    nonisolated static func maskStrips(_ image: CGImage) -> (left: CGImage, top: CGImage)? {
        let w = image.width, h = image.height
        guard supportsMaskStrips(image) else { return nil }
        let left = (w + 2) / 3 + 16
        let top = h / 10 + (w + 15) / 16 + 16
        guard let sidebar = image.cropping(to: CGRect(x: 0, y: 0, width: left, height: h)),
              let header = image.cropping(to: CGRect(x: 0, y: 0, width: w, height: top)) else { return nil }
        return (sidebar, header)
    }

    private func encode(_ image: CGImage, command: Command) throws -> Data {
        if command == .mapMaskStrips {
            guard let strips = Self.maskStrips(image) else { throw MapRouteError("无法读取地图分区。") }
            let left = try encode(strips.left, command: .mapMaskEconomy)
            let top = try encode(strips.top, command: .mapMaskEconomy)
            var length = UInt32(left.count).littleEndian
            var data = Data(capacity: 4 + left.count + top.count)
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(left)
            data.append(top)
            return data
        }
        let sample = switch command {
        case .skillCooldownHUD, .skillCooldownTeam, .combatFrame, .combatSkills, .combatParty,
             .combatTeam, .combatDamage, .sandroneOverheat: try normalizedSkillFrame(image)
        default: Self.mapInput(image, command: command)
        }
        let encoded = NSMutableData()
        let lossless: Bool = switch command {
        case .combatTarget, .combatFrame, .combatDamage, .sandroneOverheat, .fishingInterface, .skillCooldownNumber: true
        default: false
        }
        let format = lossless ? UTType.png : UTType.jpeg
        guard let destination = CGImageDestinationCreateWithData(encoded, format.identifier as CFString, 1, nil) else {
            throw MapRouteError("无法创建地图识别帧。")
        }
        let properties = lossless ? nil : [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary
        CGImageDestinationAddImage(destination, sample, properties)
        guard CGImageDestinationFinalize(destination), encoded.length <= 16_000_000 else {
            throw MapRouteError("无法编码地图识别帧。")
        }
        return encoded as Data
    }

    /// 识别与浮层共用的冷却截图尺寸，Retina 截图先限制在原版 HUD 模板的尺度。
    nonisolated static func skillFrameSize(_ image: CGImage) -> CGSize {
        let scale = min(1, 1920 / Double(image.width), 1200 / Double(image.height))
        return CGSize(width: (Double(image.width) * scale).rounded(), height: (Double(image.height) * scale).rounded())
    }

    /// 将原版出战角色战技数字区域映射回当前截图像素。
    nonisolated static func skillNumberImage(_ image: CGImage) -> CGImage? {
        let size = skillFrameSize(image)
        let scale = min(size.width / 1920, 1)
        let transform = CGAffineTransform(scaleX: Double(image.width) / size.width, y: Double(image.height) / size.height)
        let rect = CGRect(x: size.width - 241 * scale, y: size.height - 97 * scale,
                          width: 41 * scale, height: 18 * scale).applying(transform).integral
        return image.cropping(to: rect)
    }

    private func normalizedSkillFrame(_ image: CGImage) throws -> CGImage {
        let size = Self.skillFrameSize(image)
        guard Int(size.width) != image.width || Int(size.height) != image.height else { return image }
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw MapRouteError("无法调整冷却识别画面的尺寸。")
        }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(origin: .zero, size: size))
        guard let sample = context.makeImage() else { throw MapRouteError("无法生成冷却识别画面。") }
        return sample
    }

    /// 关闭两端管道并释放地图和 OpenCV 进程的内存。
    func close() {
        try? input?.close()
        try? output?.close()
        if let process, process.isRunning {
            process.terminate()
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        process = nil
        input = nil
        output = nil
    }

    private func start() throws {
        if let process, process.isRunning { return }
        close()
        guard let resources = Bundle.main.resourceURL else { throw MapRouteError("找不到应用资源目录。") }
        let recognition = resources.appending(path: "Recognition", directoryHint: .isDirectory)
        let worker = Process()
        worker.executableURL = recognition.appending(path: "BetterFI.Mac.Recognition")
        worker.arguments = ["--map-stream", recognition.appending(path: "MapAssets").path,
                            resources.appending(path: "Teleport").path, scene.rawValue, method]
        let request = Pipe()
        let response = Pipe()
        worker.standardInput = request
        worker.standardOutput = response
        worker.standardError = FileHandle.standardError
        try worker.run()
        process = worker
        input = request.fileHandleForWriting
        output = response.fileHandleForReading
        try request.fileHandleForReading.close()
        try response.fileHandleForWriting.close()
        for descriptor in [request.fileHandleForWriting.fileDescriptor, response.fileHandleForReading.fileDescriptor] {
            guard fcntl(descriptor, F_SETFL, O_NONBLOCK) != -1 else { throw MapRouteError("无法配置地图识别管道。") }
        }
        guard fcntl(request.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw MapRouteError("无法配置地图识别管道中断处理。")
        }
    }

    private func check(_ deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw MapRouteError("地图识别超时。") }
    }
}
