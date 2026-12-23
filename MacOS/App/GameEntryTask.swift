import AppKit

/// 将进门识别限制在本次选定的前台原神窗口。中间帧仅供本机识别，不写入调试截图。
@MainActor
enum GameEntryTask {
    /// 连续观察进门、月卡、加载和大世界。需要用户操作时立即结束本次任务。
    static func run(in app: NSRunningApplication, source: PlayCoverGame.WindowSource,
                    progress: (GameEntryState, String) -> Void) async throws -> GameEntryState {
        guard source.target.isGame, source.target.processID == app.processIdentifier,
              PlayCoverGame.gameBundleIDs.contains(app.bundleIdentifier ?? ""),
              let resources = Bundle.main.resourceURL else {
            throw PlayCoverGame.failure("无法确认原神窗口或读取进门识别资源。")
        }

        // 从 Codex 发起时 BetterFI 可能在后台，只在启动时尝试切换一次。
        progress(.waiting, "正在等待原神切到前台，请保持游戏窗口可见。")
        if !NSApp.isActive, !PlayCoverGame.isForeground(app), !app.isTerminated {
            app.unhide()
            app.activate(options: [.activateAllWindows])
        }
        try await PlayCoverGame.waitForForeground(app)
        let session = MapGameSession(app: app, source: source)
        let start = ContinuousClock.now
        var flow = GameEntryFlow()
        progress(.waiting, "正在等待进入游戏提示或大世界画面…")

        while true {
            try Task.checkCancellation()
            let capturedAt = ContinuousClock.now
            do {
                let scene: GameEntryScene
                do {
                    let image = try await session.capture()
                    guard image.width >= 960, image.height >= 540, image.width > image.height else {
                        throw PlayCoverGame.failure("请将游戏窗口调整为至少 960 × 540 像素的横屏后重试。")
                    }
                    // OCR 和模板匹配放在后台。取消和失焦可能发生在等待识别结果期间。
                    scene = try await Task.detached(priority: .userInitiated) {
                        try GameEntryVision.read(image, resources: resources)
                    }.value
                } catch is MapGameSession.WindowMoved {
                    scene = .unknown
                }
                try Task.checkCancellation()
                guard PlayCoverGame.isForeground(app) else { throw PlayCoverGame.CaptureUnavailable() }
                let now = ContinuousClock.now
                // 冷启动的 OCR 结果可能已过期。人工确认立即停止，其余场景等下一帧。
                let fresh = scene == .manual || now - capturedAt <= .seconds(2)
                switch flow.observe(fresh ? scene : .unknown, elapsed: now - start) {
                case .wait: break
                case .manual: return .manual
                case .ready: return .ready
                case .timeout: throw PlayCoverGame.failure("等待游戏画面超过 5 分钟，请检查登录或更新进度后重试。")
                case .exhausted: throw PlayCoverGame.failure("连续三次点击后画面仍未切换，已停止自动进入。")
                case .tap(let point):
                    guard CGPreflightPostEventAccess(), CGPreflightScreenCaptureAccess(),
                          PlayCoverGame.windowBounds(source.target.id, processID: app.processIdentifier,
                                                     requireOnscreen: true) != nil else {
                        throw PlayCoverGame.failure("游戏窗口不可见或授权已失效，已停止自动进入。")
                    }
                    switch scene {
                    case .enter: progress(.entering, "已识别进入游戏提示，正在进门…")
                    case .welkin: progress(.claiming, "正在领取今日空月祝福奖励…")
                    case .reward: progress(.claiming, "已识别原石奖励，正在关闭奖励页…")
                    default: break
                    }
                    try await session.click(point)
                }
            } catch {
                try Task.checkCancellation()
                if !PlayCoverGame.isForeground(app) {
                    throw PlayCoverGame.failure("原神已退出或切到后台，已停止自动进入。")
                }
                throw error
            }
            // 给截图和游戏动画留出响应时间，不在同一帧重复输入。
            try await Task.sleep(for: .milliseconds(700))
        }
    }
}
