import AppKit
import CoreGraphics
import Darwin
import os

/// BetterFI 的单局七圣任务。与主应用共用 PlayCover 的选窗、失焦保护和按键释放逻辑。
@main
@MainActor
struct TcgTask {
    /// 记录对局状态和实际提交的手柄键，便于区分画面识别、输入和游戏响应。不要记录图片或账户信息。
    private static let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "TcgDuel")

    /// 只接受本局识别进程的单步结果。
    private struct Reply: Decodable, Sendable {
        /// 允许的手柄键或等待、停止。
        let key: String
        /// 任务栏显示的操作原因。
        let message: String
        /// 长按仅允许用于明确的结束回合控件。
        let hold: Int
        /// 画面明确显示确认和返回键时，必须与本局配置一致。
        let expectedButton: String?
        /// 仅本地无法继续且存在可辨别的稳定局面时，允许主应用求助。
        let recovery: TcgRecoveryContext?
    }

    /// 独立任务每次只运行一局，使用本局自己的请求和计时状态。
    private static var recovery = TcgRecoveryGate()
    /// 管道一次读取可能只有半条 JSON，也可能包含多条指令。
    private static var commands = Data()

    /// 主程序的停止命令独立于 AI 建议，不能因收到一条过期的 stop 建议误停任务。
    private static func readCommands(_ data: Data, operation: Task<Void, Error>) {
        commands.append(data)
        while let end = commands.firstIndex(of: 10) {
            let line = commands.subdata(in: commands.startIndex..<end)
            commands.removeSubrange(...end)
            switch String(decoding: line, as: UTF8.self) {
            case "stop": operation.cancel()
            case "enableRecovery": recovery.configure(enabled: true)
            case "disableRecovery": recovery.configure(enabled: false)
            default:
                if let decision = try? JSONDecoder().decode(TcgRecoveryDecision.self, from: line) {
                    recovery.receive(decision)
                }
            }
        }
        if commands.count > 4096 { operation.cancel() }
    }

    /// 用独立前缀区分状态与临时图片。求助数据只能进入父进程管道，禁止写入日志。
    private static func updateRecovery(_ reply: Reply, image: CGImage) {
        do {
            let event = try recovery.observe(reply.key == "wait" ? reply.recovery : nil, reason: reply.message,
                                             now: ProcessInfo.processInfo.systemUptime) {
                try ExternalGameScreenshot.encode(image, coverUID: true).base64EncodedString()
            }
            guard let event else { return }
            var line = Data("@tcg ".utf8)
            if case .open(let request) = event {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .withoutEscapingSlashes
                line.append(try encoder.encode(request))
            }
            line.append(10)
            try FileHandle.standardOutput.write(contentsOf: line)
        } catch {
            status("未能生成七圣求助画面，继续本地识别。")
        }
    }

    /// 输出一行状态，便于主应用即时显示。
    private static func status(_ text: String) {
        logger.notice("七圣任务：\(text, privacy: .public)")
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    /// 任务进程与调用它的应用共用生命周期，用户停止时取消正在等待的截图或按键。
    static func main() async {
        // 初始化独立任务的窗口服务连接，不创建窗口或夺取输入焦点。
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard let arguments = TcgTaskArguments(CommandLine.arguments) else {
            status("七圣任务参数错误")
            exit(2)
        }
        let operation = Task { try await run(arguments: arguments) }
        let input = FileHandle.standardInput
        input.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                operation.cancel()
            } else {
                DispatchQueue.main.async { readCommands(data, operation: operation) }
            }
        }
        defer { input.readabilityHandler = nil }
        do { try await operation.value }
        catch is CancellationError { status("已停止七圣任务") }
        catch {
            status("七圣任务已停止，" + error.localizedDescription)
            exit(1)
        }
    }

    /// 使用应用包中的策略和识别器。没有权限、指定窗口不可见或失焦时退出。
    private static func run(arguments: TcgTaskArguments) async throws {
        let resources = Bundle.main.executableURL!.deletingLastPathComponent().deletingLastPathComponent()
        let assets = resources.appending(path: "Tcg")
        let script = arguments.script
        guard script == "-" || (URL(fileURLWithPath: script).deletingLastPathComponent().standardizedFileURL.path ==
            assets.appending(path: "Strategies").standardizedFileURL.path && FileManager.default.fileExists(atPath: script))
        else { throw PlayCoverGame.failure("未找到所选七圣策略。") }
        guard CGPreflightPostEventAccess(), CGPreflightScreenCaptureAccess() else {
            throw PlayCoverGame.failure("请检查 BetterFI 的录屏与辅助功能权限。")
        }
        guard let app = PlayCoverGame.running else { throw PlayCoverGame.failure("请先打开原神。") }
        status("正在等待原神前台窗口")
        if !PlayCoverGame.isForeground(app) { app.activate(options: [.activateAllWindows]) }
        // 独立任务不拥有主应用窗口，前台切换后只检查原神是否已获得焦点。
        let deadline = ContinuousClock.now + .seconds(10)
        while !PlayCoverGame.isForeground(app), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(250))
        guard PlayCoverGame.isForeground(app) else { throw PlayCoverGame.failure("原神不在前台。") }
        guard let source = try await PlayCoverGame.findWindow(processID: app.processIdentifier), source.target.isGame else {
            throw PlayCoverGame.CaptureUnavailable()
        }
        let worker = AutoStoryProcess(arguments: arguments.recognitionArguments(assets: assets.path),
                                      feature: "七圣召唤", resourceRoot: resources)
        defer { Task { await worker.close() } }
        let start = ContinuousClock.now
        var lastInput = start
        var lastStatus = ""
        var presses = 0

        // 每次只执行一步，画面稳定性和操作结果由本局识别进程核对。
        while TcgTaskTiming.canContinue(elapsed: ContinuousClock.now - start, presses: presses) {
            try Task.checkCancellation()
            guard PlayCoverGame.isForeground(app) else { status("原神已失焦，停止七圣任务"); return }
            // 收到回复后必须重新截图，禁止直接对求助时的旧画面操作。
            var prefix = Data()
            if let (decision, context) = recovery.take(now: ProcessInfo.processInfo.systemUptime) {
                if decision.action == "stop" { status("按 AI 值守请求停止七圣任务"); return }
                prefix = try decision.prefix(context: context)
            }
            let captured = ContinuousClock.now
            let image = try await PlayCoverGame.capture(source: source)
            var payload = try TcgFrame.pack(image)
            if !prefix.isEmpty { payload.insert(contentsOf: prefix, at: 0) }
            let reply = try await worker.request(Reply.self, payload: payload)
            try Task.checkCancellation()
            guard PlayCoverGame.isForeground(app) else { status("原神已失焦，停止七圣任务"); return }
            // 主窗口保留最后一个等待原因，切回应用后也能知道任务卡在哪一步。
            let wait = reply.key == "wait"
                ? TcgTaskTiming.wait(reason: reply.message, sinceInput: ContinuousClock.now - lastInput) : nil
            let message = wait?.message ?? reply.message
            if !prefix.isEmpty && reply.key == "wait" {
                status("新画面未通过 AI 建议复核，未发键。\(message)")
                lastStatus = message
            } else if message != lastStatus {
                status(message)
                lastStatus = message
            }
            if reply.key == "stop" { return }
            if recovery.enabled {
                updateRecovery(reply, image: image)
            }
            if let wait {
                try await Task.sleep(for: wait.interval)
                continue
            }
            // 不在同应用切换窗口、用户手动移动、画面过期或按住修饰键时发键。
            let flags = CGEventSource.flagsState(.combinedSessionState)
            guard PlayCoverGame.isForeground(app), !PlayCoverGame.movementKeyIsHeld,
                  flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty,
                  PlayCoverGame.windowBounds(source.windowID, processID: app.processIdentifier, requireOnscreen: true) != nil,
                  ContinuousClock.now - captured < .seconds(2) else {
                status("游戏窗口或输入状态已变化，停止七圣任务")
                return
            }
            // 输入层只使用当前局确定的实体键，不能因为等待画面响应再盲发其他键。
            guard let input = arguments.keyboard.input(for: reply.key) else { throw PlayCoverGame.failure("不支持的七圣操作。") }
            if let expected = reply.expectedButton, input.button.rawValue != expected {
                status("当前画面提示与 A/B 确认键设置不一致，已停止。请在手柄适配中核对原神确认键。")
                return
            }
            let hold = min(max(reply.hold, 65), 1500)
            try await PlayCoverGame.tap(input.code, in: app, holdDuration: .milliseconds(hold))
            logger.notice("七圣已发送 \(input.button.rawValue, privacy: .public)（键盘 \(input.name, privacy: .public)），按下 \(hold) 毫秒。")
            presses += 1
            lastInput = .now
            try await Task.sleep(for: .milliseconds(400))
        }
        status("本局任务达到时间或操作上限，已停止")
    }
}
