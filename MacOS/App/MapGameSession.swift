import AppKit
import Carbon.HIToolbox
import CoreGraphics
@preconcurrency import ScreenCaptureKit

/// 只对本次用户启动的原神前台窗口截图并发送路线操作。
@MainActor
final class MapGameSession {
    /// 截图跨越窗口移动或全屏动画时，丢弃这帧及其点击位置。
    struct WindowMoved: LocalizedError {
        var errorDescription: String? { "游戏窗口在截图时发生了移动。" }
    }

    private let app: NSRunningApplication
    private let filter: SCContentFilter
    private let configuration: SCStreamConfiguration
    private let windowID: CGWindowID
    private var lastWindowBounds: CGRect?
    private var contentBounds = CGRect(x: 0, y: 0, width: 1, height: 1)

    convenience init(app: NSRunningApplication, windowID: CGWindowID? = nil) async throws {
        guard let window = try await PlayCoverGame.findWindow(processID: app.processIdentifier, windowID: windowID) else {
            throw PlayCoverGame.CaptureUnavailable()
        }
        self.init(app: app, source: window)
    }

    /// 使用调用方已验证的窗口，避免全屏过场中按旧 ID 再查一次。
    init(app: NSRunningApplication, source window: PlayCoverGame.WindowSource) {
        self.app = app
        filter = window.filter
        self.windowID = window.windowID
        let scale = min(1920 / window.width, 1)
        let config = SCStreamConfiguration()
        config.width = Int((window.width * scale).rounded())
        config.height = Int((window.height * scale).rounded())
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        configuration = config
    }

    /// 捕获已选择的窗口。识别和点击共用这次捕获的坐标基准。
    func capture() async throws -> CGImage {
        try checkForeground()
        lastWindowBounds = nil
        let bounds = try windowBounds()
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch let error as SCStreamError where PlayCoverGame.isTransientCaptureError(error) {
            throw PlayCoverGame.CaptureUnavailable()
        }
        try checkForeground()
        guard try windowBounds() == bounds else { throw WindowMoved() }
        let content = MapCaptureContent.crop(image)
        lastWindowBounds = bounds
        contentBounds = content.rectangle
        return content.image
    }

    /// 保持游戏按键一段时间，取消、失焦、异常时也立即释放。
    func key(_ code: Int, _ duration: Duration = .milliseconds(90)) async throws {
        try await keys([code], duration)
    }

    /// 手柄仿真只面向原神，避免对截图器所选的其他应用发键。
    func requireControllerGame() throws {
        try checkForeground()
        guard PlayCoverGame.gameBundleIDs.contains(app.bundleIdentifier ?? "") else {
            throw MapRouteError("手柄操作仅支持原神窗口。")
        }
    }

    /// 路线、生存位与独立战斗共用 RT。仅键盘发 R，混合布局按住鼠标左键。
    func controllerSkill(_ controller: MapRouteController, hold: Duration) async throws {
        try requireControllerGame()
        switch controller.skillInput {
        case .key(let code):
            try await key(code, hold)
        case .leftMouse:
            // 手柄捕获鼠标时系统光标可能停在窗口外。只向这一帧的游戏内容中心发送 RT。
            let point = try screenLocation(CGPoint(x: 0.5, y: 0.5))
            guard let top = NSScreen.screens.first?.frame.maxY else { throw PlayCoverGame.CaptureUnavailable() }
            let hit = CGPoint(x: point.x, y: top - point.y)
            var number = NSWindow.windowNumber(at: hit, belowWindowWithWindowNumber: 0)
            // 本应用的识别框等穿透浮层不会接收鼠标事件，其他遮挡窗口必须阻止点击。
            while number > 0, let panel = NSApp.window(withWindowNumber: number), panel.ignoresMouseEvents {
                number = NSWindow.windowNumber(at: hit, belowWindowWithWindowNumber: number)
            }
            guard number == Int(windowID) else {
                throw MapRouteError("原神画面中心被遮挡，请移开遮挡窗口后再使用手柄战技。")
            }
            try await pressMouse(at: point, button: .left, down: .leftMouseDown, up: .leftMouseUp, hold: hold)
        }
    }

    /// 路线上的自动拾取与实时拾取共用手柄按键，不改变路线的其他输入。
    func pickWithController(layout: ControllerKeyboardLayout = .selected()) async throws -> Bool {
        try requireControllerGame()
        return try await PlayCoverGame.tapControllerPick(in: app, layout: layout) != nil
    }

    /// 按住纳西妲战技并转动一周，最后释放键盘事件。
    func holdSkillAndSweep() async throws {
        try await withKeys([kVK_ANSI_E]) {
            try await Task.sleep(for: .milliseconds(370))
            for _ in 0..<24 {
                try rotate(dx: 46)
                try await Task.sleep(for: .milliseconds(32))
            }
        }
    }

    /// 按顺序按下组合键，按相反顺序释放。
    func keys(_ codes: [Int], _ duration: Duration) async throws {
        try await withKeys(codes) {
            let deadline = ContinuousClock.now + duration
            while ContinuousClock.now < deadline {
                try checkForeground()
                try await Task.sleep(for: min(.milliseconds(50), max(.zero, deadline - ContinuousClock.now)))
            }
        }
    }

    private func withKeys(_ codes: [Int], _ perform: @MainActor () async throws -> Void) async throws {
        try checkForeground()
        let events = try codes.map { try keyEvents($0) }
        for (down, _) in events { down.post(tap: .cghidEventTap) }
        defer { for (_, up) in events.reversed() { release(up) } }

        try await perform()
    }

    /// 统一标记模拟按键，避免战斗动作触发用户绑定的快捷键。
    private func keyEvents(_ code: Int) throws -> (CGEvent, CGEvent) {
        guard CGPreflightPostEventAccess(), let source = CGEventSource(stateID: .combinedSessionState) else {
            throw MapRouteError("缺少辅助功能授权，无法发送路线操作。")
        }
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false) else {
            throw MapRouteError("系统无法创建游戏按键。")
        }
        down.flags = []
        up.flags = []
        down.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
        up.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
        return (down, up)
    }

    /// 通过相对鼠标事件水平转动游戏镜头。
    func rotate(dx: Int, dy: Int = 0) throws {
        try checkForeground()
        guard CGPreflightPostEventAccess(), let pointer = CGEvent(source: nil)?.location,
              let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pointer, mouseButton: .left) else {
            throw MapRouteError("无法发送相对鼠标移动。")
        }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
        event.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
        event.post(tap: .cghidEventTap)
    }

    /// 确认识别帧所属的原神窗口仍有效，再依据该帧执行战斗输入。
    func checkCombatInput() throws {
        try checkForeground()
        guard PlayCoverGame.gameBundleIDs.contains(app.bundleIdentifier ?? "") else {
            throw MapRouteError("自动战斗仅支持原神窗口。")
        }
        let bounds = try windowBounds()
        guard lastWindowBounds == bounds else { throw WindowMoved() }
    }

    /// 将捕获有效画面映射到系统坐标，供战斗识别框绘制使用。
    func combatDrawingBounds() throws -> CGRect {
        try checkCombatInput()
        guard let window = lastWindowBounds else { throw WindowMoved() }
        return CGRect(x: window.minX + contentBounds.minX * window.width,
                      y: window.minY + contentBounds.minY * window.height,
                      width: contentBounds.width * window.width, height: contentBounds.height * window.height)
    }

    /// 只为这一轮策略创建按下和释放事件，调用者负责在退出时倒序释放。
    func beginCombatInput(_ input: CombatInput, at recordedCursor: CGPoint? = nil) throws -> CGEvent {
        try checkCombatInput()
        return try postCombatInput(input, at: recordedCursor)
    }

    /// 生成对应的按下和释放事件，确保取消时能够成对释放。
    private func postCombatInput(_ input: CombatInput, at recordedCursor: CGPoint?) throws -> CGEvent {
        let events: (CGEvent, CGEvent)
        switch input {
        case .key(let code):
            events = try keyEvents(code)
        case .mouse(let number):
            let position = try recordedCursor ?? combatPointer()
            let button = [CGMouseButton.left, .right, .center][number]
            let down = [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown][number]
            let up = [CGEventType.leftMouseUp, .rightMouseUp, .otherMouseUp][number]
            events = try (mouse(down, at: position, button: button), mouse(up, at: position, button: button))
        }
        events.0.post(tap: .cghidEventTap)
        return events.1
    }

    /// 将录制中的绝对坐标限定在捕获画面，对按住鼠标的录制发送对应拖动事件。
    func moveCombatPointer(to point: CGPoint, held: [CombatInput]) throws -> CGPoint {
        let location = try screenLocation(point)
        let button = held.compactMap { input -> Int? in
            guard case .mouse(let button) = input else { return nil }
            return button
        }.first
        let combinations: [(CGEventType, CGMouseButton)] = [
            (.leftMouseDragged, .left), (.rightMouseDragged, .right), (.otherMouseDragged, .center)
        ]
        let (type, mouseButton) = button.map { combinations[$0] } ?? (.mouseMoved, .left)
        let event = try mouse(type, at: location, button: mouseButton)
        event.post(tap: .cghidEventTap)
        return location
    }

    /// 录制的相对移动按游戏所在屏幕的像素缩放，比照原版录制 DPI。
    var combatWindowScale: Double {
        guard let bounds = lastWindowBounds,
              let screen = NSScreen.screens.first(where: { screen in
                  guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else { return false }
                  return CGDisplayBounds(displayID).contains(CGPoint(x: bounds.midX, y: bounds.midY))
              }) else { return 1 }
        return screen.backingScaleFactor
    }

    /// 战斗镜头滚轮使用鼠标当前位置，避免地图操作使用的中央定位影响摇杆锁定。
    func combatScroll(_ count: Int32) throws {
        try checkCombatInput()
        let position = try combatPointer()
        guard CGPreflightPostEventAccess(),
              let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                  wheel1: count, wheel2: 0, wheel3: 0) else {
            throw MapRouteError("无法发送战斗滚轮事件。")
        }
        event.location = position
        event.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
        event.post(tap: .cghidEventTap)
    }

    /// 鼠标同步动作不能越过已确认的游戏窗口。
    private func combatPointer() throws -> CGPoint {
        guard let point = CGEvent(source: nil)?.location, try windowBounds().contains(point) else {
            throw MapRouteError("请将鼠标放在原神窗口内，再执行战斗鼠标操作。")
        }
        return point
    }

    /// 点击识别到的游戏窗口内位置，并等待游戏界面响应。
    func click(_ point: CGPoint) async throws {
        let location = try screenLocation(point)
        try await pressMouse(at: location, button: .left, down: .leftMouseDown, up: .leftMouseUp, hold: .milliseconds(60))
    }

    /// 发送战斗鼠标键，按住和松开均受当前路线任务取消控制。
    func attack(hold: Duration = .milliseconds(85)) async throws {
        try checkForeground()
        guard let point = CGEvent(source: nil)?.location, try windowBounds().contains(point) else {
            throw MapRouteError("请将鼠标放在原神窗口内，再执行含攻击的路线。")
        }
        try await pressMouse(at: point, button: .left, down: .leftMouseDown, up: .leftMouseUp, hold: hold)
    }

    /// 莉奈娅向下蓄力挖矿后，按鼠标中键复位镜头。
    func resetMiningView() async throws {
        try checkForeground()
        guard let point = CGEvent(source: nil)?.location, try windowBounds().contains(point) else {
            throw MapRouteError("请将鼠标放在原神窗口内，再复位挖矿镜头。")
        }
        try await pressMouse(at: point, button: .center, down: .otherMouseDown, up: .otherMouseUp, hold: .milliseconds(75))
    }

    /// 鱼饵菜单由右键打开，按键释放仍绑定当前游戏进程。
    func rightClick(_ point: CGPoint) async throws {
        let location = try screenLocation(point)
        try await pressMouse(at: location, button: .right, down: .rightMouseDown, up: .rightMouseUp, hold: .milliseconds(65))
    }

    /// 抛竿和拉条在一个受取消保护的鼠标会话中调整按键状态。
    func withFishingMouse(_ operation: @MainActor (@MainActor (Bool) throws -> Void) async throws -> Void) async throws {
        try checkForeground()
        let location = try screenLocation(CGPoint(x: 0.5, y: 0.5))
        let down = try mouse(.leftMouseDown, at: location, button: .left)
        let up = try mouse(.leftMouseUp, at: location, button: .left)
        var held = false
        defer { if held { release(up) } }
        try await operation { shouldHold in
            try checkForeground()
            if held == shouldHold { return }
            (shouldHold ? down : up).post(tap: .cghidEventTap)
            held = shouldHold
        }
    }

    /// 从一个地图位置拖到另一个位置，始终限制在捕获窗口内。
    func drag(from start: CGPoint, to end: CGPoint) async throws {
        let first = try screenLocation(start)
        let last = try screenLocation(end)
        let down = try mouse(.leftMouseDown, at: first, button: .left)
        let up = try mouse(.leftMouseUp, at: last, button: .left)
        down.post(tap: .cghidEventTap)
        defer { release(up) }
        for step in 1...8 {
            try checkForeground()
            try Task.checkCancellation()
            let fraction = CGFloat(step) / 8
            let point = CGPoint(x: first.x + (last.x - first.x) * fraction, y: first.y + (last.y - first.y) * fraction)
            let drag = try mouse(.leftMouseDragged, at: point, button: .left)
            drag.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(24))
        }
    }

    /// 滚动地图缩放，在地图中央发出滚轮事件。
    func zoom(_ amount: Int32) throws {
        try scroll(amount, at: CGPoint(x: 0.5, y: 0.5))
    }

    /// 在当前确认过的窗口位置发送滚轮事件。
    func scroll(_ amount: Int32, at point: CGPoint) throws {
        let location = try screenLocation(point)
        guard CGPreflightPostEventAccess(),
              let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                  wheel1: amount, wheel2: 0, wheel3: 0) else {
            throw MapRouteError("系统无法创建地图缩放事件。")
        }
        event.location = location
        event.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
        event.post(tap: .cghidEventTap)
    }

    private func pressMouse(at point: CGPoint, button: CGMouseButton, down: CGEventType, up: CGEventType, hold: Duration) async throws {
        try checkForeground()
        let press = try mouse(down, at: point, button: button)
        let releaseEvent = try mouse(up, at: point, button: button)
        press.post(tap: .cghidEventTap)
        defer { release(releaseEvent) }
        let deadline = ContinuousClock.now + hold
        while ContinuousClock.now < deadline {
            try checkForeground()
            try await Task.sleep(for: min(.milliseconds(40), max(.zero, deadline - ContinuousClock.now)))
        }
    }

    /// 失焦后只给原游戏进程发送抬起事件。
    func release(_ event: CGEvent) {
        if PlayCoverGame.isForeground(app) { event.post(tap: .cghidEventTap) }
        else if !app.isTerminated { event.postToPid(app.processIdentifier) }
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton) throws -> CGEvent {
        guard CGPreflightPostEventAccess(),
              let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            throw MapRouteError("无法发送游戏鼠标事件。")
        }
        event.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
        return event
    }

    private func screenLocation(_ point: CGPoint) throws -> CGPoint {
        try checkForeground()
        let bounds = try windowBounds()
        guard let lastWindowBounds, lastWindowBounds == bounds else {
            throw MapRouteError("游戏窗口的位置已改变，无法使用上一帧的点击坐标。")
        }
        guard (0...1).contains(point.x), (0...1).contains(point.y) else {
            throw MapRouteError("识别到的位置超出游戏窗口。")
        }
        let location = CGPoint(x: bounds.minX + bounds.width * (contentBounds.minX + contentBounds.width * point.x),
                               y: bounds.minY + bounds.height * (contentBounds.minY + contentBounds.height * point.y))
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(location, 1, &display, &count) == .success, count > 0 else {
            throw MapRouteError("游戏窗口的操作位置超出了屏幕。")
        }
        return location
    }

    private func checkForeground() throws {
        try Task.checkCancellation()
        guard PlayCoverGame.isForeground(app) else { throw MapRouteError("原神已失焦，已停止游戏输入。") }
    }

    private func windowBounds() throws -> CGRect {
        guard let bounds = PlayCoverGame.windowBounds(windowID, processID: app.processIdentifier) else {
            throw PlayCoverGame.CaptureUnavailable()
        }
        return bounds
    }
}
