import AppKit

/// 独立任务持有一个前台游戏窗口，所有输入都基于该窗口最近一帧。
@MainActor
enum RedeemCodeTask {
    /// 检查模式只有一次识别，不访问剪贴板，不执行导航或兑换。
    static func run(in app: NSRunningApplication, windowID: CGWindowID?, codes: [String], controller: Bool,
                    menuEntry: RedeemCodeFlow.MenuEntry, checkOnly: Bool, report: (String) -> Void) async throws {
        guard PlayCoverGame.gameBundleIDs.contains(app.bundleIdentifier ?? ""),
              let source = try await PlayCoverGame.findWindow(processID: app.processIdentifier, windowID: windowID),
              source.target.isGame else { throw PlayCoverGame.failure("找不到指定的原神窗口。") }
        let game = MapGameSession(app: app, source: source)
        // 截图和识别之间可能切换了应用、全屏或分辨率。不要沿用之前的控件位置。
        func bounds() throws -> CGRect {
            try Task.checkCancellation()
            guard !app.isTerminated, PlayCoverGame.isForeground(app),
                  let frame = PlayCoverGame.windowBounds(source.windowID, processID: app.processIdentifier, requireOnscreen: true)
            else { throw PlayCoverGame.failure("原神窗口失焦或不可见，兑换已停止。") }
            return frame
        }

        let clipboard = checkOnly ? nil : RedeemPasteboard()
        defer { clipboard?.restore() }
        var flow = RedeemCodeFlow(codes: codes, menuEntry: controller ? menuEntry : .icon)
        var waiting = 0
        do {
            try await Task.sleep(for: .milliseconds(350))
            while true {
                let frame = try bounds()
                let start = ContinuousClock.now
                let page = try await RedeemCodePage.read(game.capture(), controller: controller,
                                                         allowMenu: flow.allowMenu, returning: flow.returning)
                guard try bounds() == frame else { throw PlayCoverGame.failure("游戏窗口位置发生变化，请重新开始。") }
                if checkOnly {
                    if page.location == .world && flow.menuEntry == .physicalController {
                        report("已识别大世界。开始兑换后请按一次手柄菜单键。")
                    } else {
                        report("界面检查 · " + page.diagnosis)
                    }
                    return
                }
                guard let clipboard, clipboard.unchanged else { throw PlayCoverGame.failure("剪贴板已变化，已停止兑换。") }
                func send(_ action: RedeemCodePage.Control) async throws {
                    guard try bounds() == frame, start.duration(to: .now) < .seconds(2) else {
                        throw PlayCoverGame.failure("画面已变化或识别耗时过长，已取消本次输入。")
                    }
                    switch action {
                    case .click(let point): try await game.click(point)
                    case .menuKey(let key):
                        guard controller, page.location == .world, !flow.returning else {
                            throw PlayCoverGame.failure("当前页面不能发送菜单键。")
                        }
                        try await PlayCoverGame.tap(Int(key), in: app, holdDuration: .milliseconds(85))
                    case .button(let key):
                        guard controller, let button = PlayCoverGame.EmulatedControllerButton(rawValue: key) else {
                            throw PlayCoverGame.failure("无法识别手柄提示。")
                        }
                        try await PlayCoverGame.tapController(button, in: app)
                    }
                }
                // 不在等待期间重发按键。首次加载 Vision 过慢时丢弃过期帧。
                let previous = flow.index
                let step = flow.next(start.duration(to: .now) < .seconds(2) ? page : nil)
                switch step {
                case .finish:
                    report((flow.returning ? "已返回大世界。" : "兑换结束。") + flow.summary)
                    return
                case .stop(let reason): throw PlayCoverGame.failure(reason)
                case .wait:
                    waiting += 1
                    if flow.waitingForMenu && controller && waiting == 2 {
                        report("等待派蒙菜单，若未打开可按一次手柄菜单键。")
                    }
                    guard waiting < (flow.waitingForMenu && controller ? 32 : 9) else {
                        throw PlayCoverGame.failure(flow.timeout)
                    }
                case .paste(let control, let code):
                    report("正在粘贴第 \(flow.index + 1)/\(codes.count) 项。")
                    try clipboard.copy(code)
                    // 等待 PlayCover 读取新的剪贴板版本，并从动画结束后的新截图定位按钮。
                    try await Task.sleep(for: .milliseconds(350))
                    guard try bounds() == frame else { throw PlayCoverGame.failure("游戏窗口位置发生变化，请重新开始。") }
                    let current = try await RedeemCodePage.read(game.capture(), controller: controller, allowMenu: false)
                    guard clipboard.unchanged else { throw PlayCoverGame.failure("剪贴板已变化，未粘贴。") }
                    guard let paste = current.availablePaste, paste.matchesPaste(control),
                          !page.hasEmptyPrompt || current.hasEmptyPrompt else {
                        throw PlayCoverGame.failure("兑换框内容或粘贴按钮已变化，未粘贴。请检查输入框。")
                    }
                    try await send(paste)
                    waiting = 0
                case .retryPaste(let control):
                    // 直接使用当前帧和已经核对过的剪贴板，不再次复制或重发兑换。
                    report("第 \(flow.index + 1) 项输入框仍为空，再点一次「粘贴」。")
                    try await send(control)
                    waiting = 0
                case .input(let control):
                    try await send(control)
                    waiting = 0
                    if flow.pendingResult {
                        report("正在等待第 \(flow.index + 1)/\(codes.count) 项的兑换结果。")
                    } else if previous == flow.index && !flow.returning {
                        switch page.location {
                        case .world: report("正在打开派蒙菜单…")
                        case .menu: report("正在打开设置…")
                        case .settings: report("正在进入账户…")
                        case .account: report("正在打开兑换奖励…")
                        default: break
                        }
                    }
                }
                if previous != flow.index {
                    waiting = 0
                    if flow.returning {
                        report(flow.summary + "正在返回大世界…")
                        try await Task.sleep(for: .milliseconds(450))
                        continue
                    }
                    if !flow.needsCooldown { report("兑换结束。\(flow.summary)"); return }
                    report(flow.summary + "等待游戏冷却…")
                    try await Task.sleep(for: .milliseconds(5100))
                } else {
                    try await Task.sleep(for: .milliseconds(flow.pendingResult ? 220 : 380))
                }
            }
        } catch {
            let message = error is CancellationError ? "兑换已停止。" : error.localizedDescription
            let detail = flow.pendingResult && message != flow.timeout ? "请核对第 \(flow.index + 1) 项的结果。" : ""
            report(message + detail + (flow.index == 0 ? "" : flow.summary))
        }
    }
}
