import AppKit
import Carbon.HIToolbox

/// 只记录构造的事件，不访问游戏、截图器或系统输入队列。
@main
@MainActor
struct KeyMacroExecutorChecks {
    /// 以带偏移量的副屏窗口模拟鼠标位置、前台状态和组合快捷键。
    @MainActor
    final class Recorder {
        /// 按执行顺序保留原始事件，检查按键、标记和落点。
        var events: [CGEvent] = []
        /// 记录查询次数，确保纯按键宏无须读取窗口或光标。
        var mouseQueries = 0
        /// 虚拟游戏窗口。
        var bounds = CGRect(x: -1500, y: 100, width: 1280, height: 720)
        /// 初始在虚拟窗口内部。
        var pointer = CGPoint(x: -1300, y: 230)
        /// 模拟窗口被遮挡。
        var covered = false
        /// 模拟用户阻止光标移动。
        var acceptsMovement = true
        /// 模拟光标到达目标后窗口发生位移。
        var movesWindow = false
        /// 鼠标移出窗口后，释放事件只能送回原进程。
        var releasedToGame = false
        /// 切换应用后必须停止发键。
        var foreground = true
        /// 模拟物理键盘状态。
        var modifiers: CGEventFlags = []

        /// 只更新内存中的虚拟鼠标，绝不调用 CGEvent.post。
        func run(_ actions: [KeyMacroAction], repeating: Bool = false,
                 current: @escaping @MainActor () -> Bool = { true }) async throws {
            let output = KeyMacroExecutor.Output(check: {
                if !self.foreground { throw CancellationError() }
            }, modifiers: { self.modifiers }, mouse: {
                self.mouseQueries += 1
                return (self.bounds, self.pointer)
            }, hitsGame: { self.bounds.contains($0) && !self.covered }, post: { event, delivery in
                precondition(event.getIntegerValueField(.eventSourceUserData) == PlayCoverGame.syntheticInputTag)
                precondition(self.foreground || delivery != .input)
                if delivery == .releaseToGame { self.releasedToGame = true }
                if self.acceptsMovement, [.mouseMoved, .leftMouseDragged, .rightMouseDragged].contains(event.type) {
                    self.pointer = event.location
                    if self.movesWindow { self.bounds.origin.x += 30 }
                }
                self.events.append(event)
            })
            try await KeyMacroExecutor.run(actions, repeating: repeating, isCurrent: current, output: output)
        }
    }

    /// 宏执行检查入口。
    static func main() async throws {
        try await checkMappedInput()
        try await checkKeys()
        try await checkMouse()
        try await checkStop()
        try await checkLoop()
        print("按键宏离线执行通过，已检查组合键、输入间隔、坐标、拖动、滚轮、按住、循环及终止清理。")
    }

    /// 从导入和键盘触发一直检查到 Quartz 事件。原字母 B 和手柄 B、X、Y 有各自含义。
    private static func checkMappedInput() async throws {
        let suite = "BetterFI.KeyMacroExecution." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = KeyMacroStore(defaults: defaults)
        let file = try KeyMacroFile(data: Data("""
            // @hotkey F8
            // @mode once
            keypress(b), keypress(pad.b), keypress(pad.x), keypress(pad.y)
            """.utf8))
        _ = store.importFile(file, name: "面键", reserved: { _ in false })
        let event = CGEvent(keyboardEventSource: nil, virtualKey: UInt16(kVK_F8), keyDown: true)!
        event.flags = []
        let trigger = GameShortcut(NSEvent(cgEvent: event)!)!
        precondition(store.request(for: trigger) == .ignore)
        store.enabled = true
        store.items[0].enabled = true
        for layout in ControllerKeyboardLayout.allCases {
            guard case let .start(item) = store.request(for: trigger) else { preconditionFailure("F8 没有触发宏") }
            let actions = try item.actions(layout: layout)
            let recorder = Recorder()
            store.active = item
            try await recorder.run(actions, current: { store.canContinue(item) })
            store.active = nil
            let keys = layout == .keyboardOnly ? [kVK_ANSI_B, kVK_ANSI_N, kVK_ANSI_V, kVK_ANSI_B]
                                              : [kVK_ANSI_B, kVK_ANSI_F, kVK_ANSI_Q, kVK_ANSI_E]
            precondition(recorder.events.count == keys.count * 2)
            for (i, event) in recorder.events.enumerated() {
                precondition(event.type == (i.isMultiple(of: 2) ? .keyDown : .keyUp))
                precondition(event.getIntegerValueField(.keyboardEventKeycode) == Int64(keys[i / 2]))
                precondition(GameShortcut(NSEvent(cgEvent: event)!) == nil)
            }
            precondition(recorder.mouseQueries == 0)
        }
    }

    /// 检查 Shift 的按下与释放标记、按键最小间隔，以及不归本次宏持有的键。
    private static func checkKeys() async throws {
        let keyboard = Recorder()
        keyboard.modifiers = .maskCommand
        let release = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(50))
            precondition(keyboard.events.isEmpty)
            keyboard.modifiers = []
        }
        try await keyboard.run([.keyUp(UInt16(kVK_ANSI_Q)), .keyDown(UInt16(kVK_Shift)), .keyPress(UInt16(kVK_Space))])
        try await release.value
        let keys = keyboard.events
        precondition(keys.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged], "\(keys.map { $0.type.rawValue })")
        precondition(keys.map { Int($0.getIntegerValueField(.keyboardEventKeycode)) } == [kVK_Shift, kVK_Space, kVK_Space, kVK_Shift])
        precondition(keys.map { $0.flags.contains(.maskShift) } == [true, true, true, false])
        precondition(keys[1].timestamp - keys[0].timestamp >= 30_000_000)
        precondition(keys[2].timestamp - keys[1].timestamp >= 55_000_000)
        precondition(keyboard.mouseQueries == 0)
        for code in [kVK_Command, kVK_Control, kVK_RightOption, kVK_Function, kVK_CapsLock] {
            do {
                try await keyboard.run([.keyPress(UInt16(code))])
                preconditionFailure("不应允许脚本发送系统组合键")
            } catch { precondition(keyboard.events.count == 4) }
        }
    }

    /// 验证坐标缩放、移动后核对鼠标、窗口边缘及全部鼠标按钮。
    private static func checkMouse() async throws {
        let mouse = Recorder()
        let corner = try KeyMacroExecutor.gamePoint(1920, 1080, in: mouse.bounds)
        precondition(corner == CGPoint(x: -221, y: 819))
        try await mouse.run([.click(0, 960, 540), .mouseDown(1), .moveBy(12, -4), .mouseUp(1),
                             .scroll(-3), .click(2, nil, nil), .click(3, nil, nil), .click(4, nil, nil)])
        let events = mouse.events
        precondition(events.map(\.type) == [.mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseDragged,
                                           .rightMouseUp, .scrollWheel, .otherMouseDown, .otherMouseUp,
                                           .otherMouseDown, .otherMouseUp, .otherMouseDown, .otherMouseUp])
        precondition(events[1].location == CGPoint(x: -860, y: 460))
        precondition(events[5].location == CGPoint(x: -848, y: 456))
        precondition(events[6].getIntegerValueField(.scrollWheelEventDeltaAxis1) == -3)
        precondition(events.suffix(6).map { $0.getIntegerValueField(.mouseEventButtonNumber) } == [2, 2, 3, 3, 4, 4])
        for action in [KeyMacroAction.moveBy(3000, 0), .moveTo(-1, 0), .click(0, 1921, 10)] {
            do { try await mouse.run([action]); preconditionFailure("拒绝窗口外的操作") }
            catch { precondition(mouse.events.count == events.count) }
        }
        mouse.covered = true
        do { try await mouse.run([.scroll(1)]); preconditionFailure("拒绝滚动被遮挡的窗口") }
        catch { precondition(mouse.events.count == events.count) }
        mouse.covered = false
        mouse.acceptsMovement = false
        do { try await mouse.run([.click(0, 960, 540)]); preconditionFailure("光标没有移动，不应点击") }
        catch { precondition(mouse.events.count == events.count + 1 && mouse.events.last?.type == .mouseMoved) }
        mouse.acceptsMovement = true
        mouse.movesWindow = true
        do { try await mouse.run([.click(0, 960, 540)]); preconditionFailure("窗口已经移位，不应点击") }
        catch { precondition(mouse.events.count == events.count + 2 && mouse.events.last?.type == .mouseMoved) }
        // 长屏和宽屏均以游戏左上角为原点，分别受宽度和高度限制。
        for size in [CGSize(width: 1280, height: 800), CGSize(width: 1600, height: 720)] {
            let rect = CGRect(origin: CGPoint(x: -1500, y: 100), size: size)
            let center = try KeyMacroExecutor.gamePoint(960, 540, in: rect)
            precondition(center == CGPoint(x: -860, y: 460))
        }
    }

    /// 长等待中松开快捷键、失焦、取消或退出时必须原路释放全部按键。
    private static func checkStop() async throws {
        for reason in ["快捷键松开", "失焦", "任务取消", "程序退出", "窗口遮挡", "组合键停止"] {
            let recorder = Recorder()
            var held = true
            let task = Task { @MainActor in
                try await recorder.run([.keyDown(2), .mouseDown(0), .wait(2_000), .keyPress(5)], current: { held })
            }
            let deadline = ContinuousClock.now + .seconds(1)
            while recorder.events.count < 2, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            precondition(recorder.events.count == 2)
            switch reason {
            case "快捷键松开": held = false
            case "失焦": recorder.foreground = false
            case "任务取消": task.cancel()
            case "程序退出": NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
            case "窗口遮挡":
                recorder.covered = true
                task.cancel()
            default:
                recorder.modifiers = .maskControl
                try await Task.sleep(for: .milliseconds(80))
                precondition(recorder.events.count == 4)
                task.cancel()
            }
            do { try await task.value; preconditionFailure("未响应\(reason)") }
            catch { precondition(recorder.events.map(\.type) == [.keyDown, .leftMouseDown, .leftMouseUp, .keyUp]) }
            precondition(recorder.releasedToGame == (reason == "窗口遮挡"))
        }
        let recorder = Recorder()
        do {
            try await recorder.run([.keyDown(1), .mouseDown(0), .moveBy(9_000, 0)])
            preconditionFailure("越界没有终止宏")
        } catch { precondition(recorder.events.map(\.type) == [.keyDown, .leftMouseDown, .leftMouseUp, .keyUp]) }
    }

    /// 切换循环重复两次后停止，等待为零时仍须给主线程让出执行机会。
    private static func checkLoop() async throws {
        let recorder = Recorder()
        do {
            try await recorder.run([.keyPress(0)], repeating: true, current: { recorder.events.count < 4 })
            preconditionFailure("切换循环未取消")
        } catch is CancellationError {
            precondition(recorder.events.map(\.type) == [.keyDown, .keyUp, .keyDown, .keyUp])
        }
        let start = ContinuousClock.now
        do {
            try await recorder.run([.wait(0)], repeating: true, current: { ContinuousClock.now - start < .milliseconds(50) })
            preconditionFailure("零等待循环未取消")
        } catch is CancellationError { precondition(recorder.events.count == 4) }
    }
}
