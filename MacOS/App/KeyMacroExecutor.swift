import AppKit
import Carbon.HIToolbox

/// 不依赖截图器的前台宏执行器。每次调用独立记录已发送的按下事件。
@MainActor
enum KeyMacroExecutor {
    /// 输入和正常松开只发给前台。鼠标移出窗口时，松开事件只能发给原游戏进程。
    enum Delivery {
        case input, release, releaseToGame
    }

    /// 执行器只通过这些接口查询目标和投递事件，离线检查使用内存记录器。
    struct Output {
        /// 重新确认原神进程仍在前台，且允许发送按键。
        let check: @MainActor () throws -> Void
        /// 只观察物理修饰键，避免把宏自身发出的 Shift 视为快捷键。
        let modifiers: @MainActor () -> CGEventFlags
        /// 仅在需要鼠标操作时读取游戏窗口及当前光标位置。
        let mouse: @MainActor () throws -> (bounds: CGRect, pointer: CGPoint)
        /// 确认该点的鼠标事件会落到原神窗口。
        let hitsGame: @MainActor (CGPoint) -> Bool
        /// 释放事件在失焦后只投递给原进程。
        let post: @MainActor (CGEvent, Delivery) -> Void
    }

    /// 区分键码相同的鼠标按钮和键盘键。
    private enum Button: Equatable {
        case key(UInt16), mouse(Int)
    }

    /// 检查前台与权限，不申请权限、不自动激活窗口。
    static func run(_ actions: [KeyMacroAction], in app: NSRunningApplication, repeating: Bool,
                    isCurrent: @escaping @MainActor () -> Bool) async throws {
        guard PlayCoverGame.gameBundleIDs.contains(app.bundleIdentifier ?? "") else {
            throw PlayCoverGame.failure("按键宏只能在原神前台运行。")
        }
        // 鼠标操作首次使用时绑定窗口 ID。后续不因出现弹窗或窗口切换而更换目标。
        let pid = app.processIdentifier
        var window: CGWindowID?
        let output = Output(check: {
            guard PlayCoverGame.isForeground(app) else { throw CancellationError() }
            guard CGPreflightPostEventAccess() else { throw PlayCoverGame.failure("按键宏需要辅助功能权限。") }
        }, modifiers: {
            CGEventSource.flagsState(.hidSystemState)
        }, mouse: {
            if window == nil { window = gameWindow(for: pid) }
            guard let window, let bounds = PlayCoverGame.windowBounds(window, processID: pid, requireOnscreen: true),
                  let pointer = CGEvent(source: nil)?.location else {
                throw PlayCoverGame.failure("找不到可见的原神窗口，请切回游戏。")
            }
            return (bounds, pointer)
        }, hitsGame: { point in
            guard let window, let top = NSScreen.screens.first?.frame.maxY else { return false }
            let location = CGPoint(x: point.x, y: top - point.y)
            return NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0) == Int(window)
        }, post: { event, delivery in
            if delivery != .releaseToGame, PlayCoverGame.isForeground(app) {
                event.post(tap: .cghidEventTap)
            } else if delivery != .input && !app.isTerminated {
                event.postToPid(pid)
            }
        })
        try await run(actions, repeating: repeating, isCurrent: isCurrent, output: output)
    }

    /// 仅查看窗口元数据，忽略标题栏、浮层和小型辅助窗口。
    private static func gameWindow(for pid: pid_t) -> CGWindowID? {
        guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return windows.compactMap { info -> (id: CGWindowID, area: CGFloat)? in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  info[kCGWindowLayer as String] as? Int == 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let raw = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  bounds.width >= 400, bounds.height >= 225, bounds.width >= bounds.height else { return nil }
            return (id, bounds.width * bounds.height)
        }.max { $0.area < $1.area }?.id
    }

    /// 绝对坐标按 1920×1080 缩放，最右和最下两个边界值仍落在窗口内。
    static func gamePoint(_ x: Int, _ y: Int, in bounds: CGRect) throws -> CGPoint {
        guard (0...1920).contains(x), (0...1080).contains(y) else {
            throw PlayCoverGame.failure("按键宏的坐标超出 1920×1080 游戏画面。")
        }
        guard !bounds.isEmpty else { throw PlayCoverGame.failure("无法确定原神窗口大小。") }
        // 与上游 MoveToGamePosition 一致，按较小缩放比从窗口左上角等比换算。
        let scale = min(bounds.width / 1920, bounds.height / 1080)
        return CGPoint(x: min(bounds.maxX - 1, bounds.minX + CGFloat(x) * scale),
                       y: min(bounds.maxY - 1, bounds.minY + CGFloat(y) * scale))
    }

    /// 将按住、循环、等待和释放统一在同一任务中处理，取消不会留下独立的延时发键任务。
    static func run(_ actions: [KeyMacroAction], repeating: Bool,
                    isCurrent: @escaping @MainActor () -> Bool, output: Output) async throws {
        guard !actions.isEmpty else { return }
        let session = Session(output: output, isCurrent: isCurrent)
        // 应用退出时不能等待异步任务恢复，直接在主线程清理。
        let center = NotificationCenter.default
        let observer = center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { session.stop() }
        }
        defer {
            center.removeObserver(observer)
            session.stop()
        }
        try await session.execute(actions, repeating: repeating)
    }

    /// 一次触发的输入状态，循环的各轮沿用同一组已按键。
    @MainActor
    private final class Session {
        /// 移动时同时保存目标窗口的位置和大小，等待后据此判断原坐标能否使用。
        private typealias Target = (bounds: CGRect, point: CGPoint)
        /// 本次使用的前台事件通道。
        private let output: Output
        /// 调用方负责检查按住状态、模式、快捷键设置及任务归属。
        private let isCurrent: @MainActor () -> Bool
        /// 按下前就准备好对应的松开事件，清理时无需再创建事件。
        private var held: [(button: Button, up: CGEvent)] = []
        /// 退出通知已到达，此后不能再按下新的键。
        private var stopped = false
        /// 为 30 fps 游戏留出至少一帧。
        private let interval = Duration.milliseconds(40)
        /// 这些修饰键与普通按键组合后可能触发系统操作。
        private let systemModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]

        /// 保存当次宏的执行环境。
        init(output: Output, isCurrent: @escaping @MainActor () -> Bool) {
            self.output = output
            self.isCurrent = isCurrent
        }

        /// 每次输入前以及长等待期间都重新检查任务、触发键和前台。
        private func check() throws {
            try Task.checkCancellation()
            guard !stopped, isCurrent() else { throw CancellationError() }
            try output.check()
        }

        /// 组合快捷键会先收到主键的按下事件，稍等修饰键释放，避免与脚本输出组成系统命令。
        private func waitForModifiers() async throws {
            let deadline = ContinuousClock.now + .seconds(1)
            while !output.modifiers().intersection(systemModifiers.union(.maskShift)).isEmpty {
                try check()
                guard ContinuousClock.now < deadline else {
                    throw PlayCoverGame.failure("请在触发按键宏后松开快捷键的修饰键。")
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        /// 使用单调时钟，按住快捷键松开后最多再等一个检查周期。
        private func pause(until deadline: ContinuousClock.Instant) async throws {
            while true {
                try check()
                if !output.modifiers().intersection(systemModifiers).isEmpty {
                    // 再次按组合键停止切换循环时，修饰键先于主键到达。先松开输出，
                    // 并保留当前任务直到收到停止信号或修饰键松开，避免主键重新启动宏。
                    releaseAll()
                    try await waitForModifiers()
                    throw CancellationError()
                }
                guard ContinuousClock.now < deadline else { return }
                try await Task.sleep(until: min(deadline, .now + .milliseconds(25)), clock: .continuous)
            }
        }

        /// 所有事件都带同一来源标记，避免被快捷键监听器重新触发。
        private func post(_ event: CGEvent, delivery: Delivery = .input) {
            event.timestamp = DispatchTime.now().uptimeNanoseconds
            event.flags = held.contains { $0.button == .key(UInt16(kVK_Shift)) || $0.button == .key(UInt16(kVK_RightShift)) }
                ? .maskShift : []
            event.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
            output.post(event, delivery)
        }

        /// 鼠标拖动后在实际落点松开。清理时即使窗口消失也要补发松开。
        private func release(_ button: Button) {
            guard let index = held.firstIndex(where: { $0.button == button }) else { return }
            let up = held.remove(at: index).up
            if case .mouse = button {
                guard let point = try? pointer() else { return post(up, delivery: .releaseToGame) }
                up.location = point
            }
            post(up, delivery: .release)
        }

        /// 按下顺序的逆序释放，先释放普通按键，再释放之前按下的 Shift。
        private func releaseAll() {
            while let last = held.last { release(last.button) }
        }

        /// 正常结束与退出通知都可以安全地重复清理。
        func stop() {
            stopped = true
            releaseAll()
        }

        /// 当前落点必须仍在游戏内。带坐标点击在移动等待后还要核对目标是否改变。
        private func pointer(at expected: Target? = nil) throws -> CGPoint {
            let (bounds, point) = try output.mouse()
            guard bounds.contains(point), output.hitsGame(point) else {
                throw PlayCoverGame.failure("请将鼠标放在未被遮挡的原神窗口内。")
            }
            if let expected, expected.bounds != bounds
                || abs(expected.point.x - point.x) > 1 || abs(expected.point.y - point.y) > 1 {
                throw PlayCoverGame.failure("窗口或光标位置已改变，按键宏已取消点击。")
            }
            return point
        }

        /// 同一按钮不重复按下，只为本轮宏实际按下的按钮发送松开事件。
        private func press(_ button: Button, at expected: Target? = nil) throws {
            guard !held.contains(where: { $0.button == button }) else { return }
            let down, up: CGEvent?
            switch button {
            case .key(let code):
                guard ![kVK_Command, kVK_RightCommand, kVK_Control, kVK_RightControl,
                        kVK_Option, kVK_RightOption, kVK_Function, kVK_CapsLock].contains(Int(code)) else {
                    throw PlayCoverGame.failure("按键宏不支持发送系统修饰键或大写锁定键。")
                }
                down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)
                up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
            case .mouse(let number):
                guard (0...4).contains(number), let mouse = CGMouseButton(rawValue: UInt32(number)) else {
                    throw PlayCoverGame.failure("按键宏的鼠标键无效。")
                }
                let point = try pointer(at: expected)
                let types: (CGEventType, CGEventType) = number == 0 ? (.leftMouseDown, .leftMouseUp)
                    : number == 1 ? (.rightMouseDown, .rightMouseUp) : (.otherMouseDown, .otherMouseUp)
                down = CGEvent(mouseEventSource: nil, mouseType: types.0, mouseCursorPosition: point, mouseButton: mouse)
                up = CGEvent(mouseEventSource: nil, mouseType: types.1, mouseCursorPosition: point, mouseButton: mouse)
            }
            guard let down, let up else { throw PlayCoverGame.failure("无法创建按键宏的输入事件。") }
            try check()
            held.append((button, up))
            post(down)
        }

        /// 拖动和相对移动都从游戏内开始，所有移动只能落在游戏内。
        @discardableResult
        private func move(_ x: Int, _ y: Int, relative: Bool) throws -> Target {
            let (bounds, start) = try output.mouse()
            let drag = held.reversed().compactMap { item -> Int? in
                if case .mouse(let number) = item.button { return number }
                return nil
            }.first
            if relative || drag != nil {
                guard bounds.contains(start), output.hitsGame(start) else {
                    throw PlayCoverGame.failure("拖动或相对移动前请将鼠标放在原神窗口内。")
                }
            }
            let target = relative ? CGPoint(x: start.x + CGFloat(x), y: start.y + CGFloat(y))
                                  : try gamePoint(x, y, in: bounds)
            guard bounds.contains(target), output.hitsGame(target) else {
                throw PlayCoverGame.failure("按键宏移动目标超出原神窗口或被遮挡。")
            }
            let type: CGEventType = drag == nil ? .mouseMoved
                : drag == 0 ? .leftMouseDragged : drag == 1 ? .rightMouseDragged : .otherMouseDragged
            guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: target,
                                      mouseButton: CGMouseButton(rawValue: UInt32(drag ?? 0)) ?? .left) else {
                throw PlayCoverGame.failure("无法创建按键宏的移动事件。")
            }
            event.setIntegerValueField(.mouseEventDeltaX, value: Int64((target.x - start.x).rounded()))
            event.setIntegerValueField(.mouseEventDeltaY, value: Int64((target.y - start.y).rounded()))
            post(event)
            return (bounds, target)
        }

        /// 显式等待计入输入间隔。即使脚本只有 wait(0)，也不会占满主线程。
        func execute(_ actions: [KeyMacroAction], repeating: Bool) async throws {
            try await waitForModifiers()
            var nextInput = ContinuousClock.now
            repeat {
                let roundStart = ContinuousClock.now
                for action in actions {
                    if case .wait(let ms) = action {
                        try await pause(until: .now + .milliseconds(ms))
                        continue
                    }
                    try await pause(until: nextInput)
                    try await send(action)
                    nextInput = .now + interval
                }
                if repeating { try await pause(until: max(roundStart + interval, nextInput)) }
            } while repeating
            if !held.isEmpty { try await pause(until: nextInput) }
        }

        /// 执行一条输入指令，点按需要保持两帧左右。
        private func send(_ action: KeyMacroAction) async throws {
            switch action {
            case .keyDown(let key): try press(.key(key))
            case .keyUp(let key): release(.key(key))
            case .keyPress(let key):
                try press(.key(key))
                try await pause(until: .now + .milliseconds(65))
                release(.key(key))
            case .mouseDown(let number): try press(.mouse(number))
            case .mouseUp(let number): release(.mouse(number))
            case .click(let number, let x, let y):
                var target: Target?
                if let x, let y {
                    target = try move(x, y, relative: false)
                    try await pause(until: .now + interval)
                }
                try press(.mouse(number), at: target)
                try await pause(until: .now + .milliseconds(65))
                release(.mouse(number))
            case .moveBy(let x, let y): try move(x, y, relative: true)
            case .moveTo(let x, let y): try move(x, y, relative: false)
            case .scroll(let lines):
                let point = try pointer()
                guard let amount = Int32(exactly: lines),
                      let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                          wheel1: amount, wheel2: 0, wheel3: 0) else {
                    throw PlayCoverGame.failure("无法创建按键宏的滚轮事件。")
                }
                event.location = point
                post(event)
            case .wait: break // 已在 execute 中与按键间隔合并。
            }
        }
    }
}
