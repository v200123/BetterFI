import AppKit

/// 只在客户端请求时观察牌局，不启动自动策略。识别器在相邻请求之间复用模板，空闲后释放。
@MainActor
final class TcgStepSession {
    /// 一次性编号与相应的合法动作。
    struct Move {
        /// 消费过的编号只用于执行前的本次复核。
        let ticket: TcgStepGate.Ticket
        /// 客户端选定的一个动作。
        let action: TcgStep
    }

    /// 当前可操作画面不跨服务重启、其他任务或用户取消。
    private var gate = TcgStepGate()
    /// 防止服务切换期间正在读取的旧帧重新取得操作资格。
    private(set) var generation: UInt64 = 0
    /// 识别进程接收未遮盖的原始帧，不接收任何按键指令。
    private var observer: AutoStoryProcess?
    /// 对局结束、客户端离开或撤权后无需继续保留识别进程。
    private var idle: Task<Void, Never>?

    /// 断开时旧进程与后续新请求隔离，不能使新的编号失效。
    func reset() {
        generation &+= 1
        gate = TcgStepGate()
        idle?.cancel()
        idle = nil
        if let observer { Task { await observer.close() } }
        observer = nil
    }

    /// 进入独占任务前先拒绝过期、重复和跨阶段操作。
    func consume(id: String?, action: String?) -> Move? {
        guard let id, let action, let step = TcgStep(rawValue: action),
              let ticket = gate.take(id, action: step) else { return nil }
        return Move(ticket: ticket, action: step)
    }

    /// 观察和操作都在同一原神窗口完成。发键前必须重新取帧，发键后必须等游戏响应再给下一步。
    func perform(_ move: Move?, app: NSRunningApplication, windowID: CGWindowID?, revision: UInt64,
                 keyboard: TcgKeyboard, coverUID: Bool, started: ContinuousClock.Instant,
                 isCurrent: () -> Bool) async -> [String: any Sendable] {
        gate = TcgStepGate()
        idle?.cancel()
        let version = generation
        defer {
            if generation == version {
                idle = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                    self?.reset()
                }
            }
        }
        var sent = false
        do {
            guard let assets = Bundle.main.resourceURL?.appending(path: "Tcg"),
                  let source = try await PlayCoverGame.findWindow(processID: app.processIdentifier, windowID: windowID),
                  source.target.isGame, PlayCoverGame.gameBundleIDs.contains(app.bundleIdentifier ?? ""),
                  isCurrent() else { return ["error": "原神窗口或权限已变化，请重新看牌。"] }
            let target = TcgStepGate.Target(process: app.processIdentifier, window: source.windowID, revision: revision)
            let worker = observer ?? AutoStoryProcess(arguments: ["--tcg-observe", assets.path], feature: "七圣看牌")
            observer = worker

            // 仅使用同一前台窗口的实时帧。丢弃本轮等待期间失焦、取消或已撤权的结果。
            func checkWindow() throws {
                try Task.checkCancellation()
                guard version == generation, isCurrent(), PlayCoverGame.isForeground(app),
                      PlayCoverGame.windowBounds(source.windowID, processID: target.process, requireOnscreen: true) != nil
                else { throw PlayCoverGame.CaptureUnavailable() }
            }

            // 只向外部发送经过 UID 设置处理的 JPEG。识别和按键复核不依赖这张缩放图。
            func read() async throws -> (CGImage, TcgBoard) {
                try checkWindow()
                let image = try await PlayCoverGame.capture(source: source)
                try checkWindow()
                let bytes = try await Task.detached(priority: .userInitiated) { try TcgFrame.pack(image) }.value
                try checkWindow()
                let board = try await worker.request(TcgBoard.self, payload: bytes)
                try checkWindow()
                return (image, board)
            }

            if let move {
                let captured = ContinuousClock.now
                let (_, current) = try await read()
                guard move.ticket.matches(current, target: target),
                      ContinuousClock.now - captured < .seconds(2), ContinuousClock.now - started < .seconds(5)
                else { return ["error": "牌局、窗口或焦点已变化，未发键。请重新 get_bgi_tcg_board。"] }
                guard let code = move.action.code(on: keyboard),
                      !PlayCoverGame.movementKeyIsHeld, !CGEventSource.keyState(.hidSystemState, key: CGKeyCode(code)),
                      CGEventSource.flagsState(.combinedSessionState).intersection(
                          [.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
                else { return ["error": "检测到手动输入，未发键。请松开按键后重新看牌。"] }
                try checkWindow()
                try await PlayCoverGame.tap(code, in: app, holdDuration: move.action.hold) { _ in sent = true }
                try await Task.sleep(for: .milliseconds(move.action == .confirm ? 900 : 500))
            }

            let (image, board) = try await read()
            let encoded = try await Task.detached(priority: .userInitiated) {
                try ExternalGameScreenshot.encode(image, coverUID: coverUID).base64EncodedString()
            }.value
            try checkWindow()
            var result = board.metadata
            result["sent"] = sent
            result["mimeType"] = "image/jpeg"
            result["data"] = encoded
            if let back = board.cancelButton, back != keyboard.input(for: "cancel")?.button.rawValue {
                result["actions"] = [String]()
                result["reason"] = "画面中的 A/B 按键与 BetterFI 设置不符，请核对手柄确认键。"
            } else if let id = gate.issue(board, target: target) {
                result["frameId"] = id
            }
            return result
        } catch {
            return ["error": sent
                ? "按键已发送，但未能确认结果。请重新 get_bgi_tcg_board，勿重复提交。"
                : "未发键。请确认原神横屏窗口在前台、录屏及控制授权有效，再重新 get_bgi_tcg_board。"]
        }
    }
}
