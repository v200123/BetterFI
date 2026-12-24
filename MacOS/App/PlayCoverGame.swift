import AppKit
import Carbon.HIToolbox
import CoreGraphics
@preconcurrency import ScreenCaptureKit

/// 对应原神 macOS 设置中「游戏控制 → 控制方案」，只影响手柄仿真。
enum ControllerKeyboardLayout: String, CaseIterable, Sendable {
    /// 仅键盘，面键集中在空格和 V、B、N。
    case keyboardOnly
    /// 键盘和鼠标，保留原有的面键和肩键布局。
    case keyboardMouse

    /// 各功能共享同一份 BetterFI 偏好，不改动游戏或系统设置。
    static let storageKey = "ControllerKeyboardLayout"

    /// 右扳机 RT 的实际输入设备。键盘和鼠标布局中的 R 已分配给 RB。
    enum RightTrigger: Equatable, Sendable {
        /// 仅键盘布局的虚拟键码。
        case key(Int)
        /// 键盘和鼠标布局的左键。
        case leftMouse
    }

    /// 战技和配置预览共用映射，避免将鼠标按键作为键码发送。
    var rightTrigger: RightTrigger { self == .keyboardOnly ? .key(kVK_ANSI_R) : .leftMouse }

    /// 按键宏仅接受键盘 RT，继续保留原有的未映射提示。
    var rightTriggerCode: Int? {
        guard case .key(let code) = rightTrigger else { return nil }
        return code
    }

    /// 只有键盘和鼠标布局使用鼠标相对移动模拟右摇杆。
    var usesMouseLook: Bool { self == .keyboardMouse }

    /// 与系统面板一致的方案名称。
    var title: String { self == .keyboardOnly ? "仅键盘" : "键盘和鼠标" }

    /// 新配置优先。旧版只保存了七圣的 Y 键，未设置时保留原先的键鼠方案。
    static func selected(in defaults: UserDefaults = .standard) -> Self {
        if let value = defaults.string(forKey: storageKey), let layout = Self(rawValue: value) {
            return layout
        }
        return defaults.string(forKey: "TcgYKeyboardKey") == "B" ? .keyboardOnly : .keyboardMouse
    }
}

/// 通过系统接口定位游戏、截取独立窗口和投递一次前台按键。
@MainActor
enum PlayCoverGame {
    /// 窗口切换或最小化时，调用方可在下一轮重新尝试截图。
    struct CaptureUnavailable: LocalizedError {
        var errorDescription: String? {
            "暂时找不到可截图的原神窗口。请还原游戏窗口并切到它所在的桌面空间。"
        }
    }

    /// 全屏切换时截图接口可能暂时没有可用的窗口或显示器。
    nonisolated static func isTransientCaptureError(_ error: SCStreamError) -> Bool {
        [.noWindowList, .noDisplayList, .noCaptureSource, .failedApplicationConnectionInterrupted].contains(error.code)
    }

    nonisolated static let syntheticInputTag: Int64 = 0x4246_495F_494E_5054
    static let gameBundleIDs = ["com.miHoYo.Yuanshen", "com.miHoYo.GenshinImpact"]

    /// 窗口列表和截图器共享的精确目标。同一应用的不同窗口各有独立 ID。
    struct WindowTarget: Identifiable {
        let id: CGWindowID
        let processID: pid_t
        let title: String
        let applicationName: String
        let isGame: Bool

        @MainActor fileprivate init(window: SCWindow, owner: SCRunningApplication) {
            id = window.windowID
            processID = owner.processID
            title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            applicationName = owner.applicationName
            isGame = PlayCoverGame.gameBundleIDs.contains(owner.bundleIdentifier)
        }
    }

    /// ScreenCaptureKit 为单个窗口给出的捕获过滤器和实际像素尺寸。
    struct WindowSource {
        let filter: SCContentFilter
        let width: CGFloat
        let height: CGFloat
        let target: WindowTarget
        private let configuration: SCStreamConfiguration
        var windowID: CGWindowID { target.id }

        @MainActor fileprivate init(window: SCWindow, owner: SCRunningApplication) {
            let filter = SCContentFilter(desktopIndependentWindow: window)
            self.filter = filter
            width = filter.contentRect.width * CGFloat(filter.pointPixelScale)
            height = filter.contentRect.height * CGFloat(filter.pointPixelScale)
            target = WindowTarget(window: window, owner: owner)
            let config = SCStreamConfiguration()
            config.width = Int(width.rounded())
            config.height = Int(height.rounded())
            config.ignoreShadowsSingleWindow = true
            config.showsCursor = false
            configuration = config
        }

        /// 复用尺寸与过滤配置捕获原始像素，隐藏鼠标指针与系统窗影。
        @MainActor func screenshot() async throws -> CGImage {
            try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        }
    }

    static var running: NSRunningApplication? {
        for identifier in gameBundleIDs {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first(where: { !$0.isTerminated }) {
                return app
            }
        }
        return nil
    }

    /// 自动检测、手选路径和外部任务使用同一份原神应用白名单。
    static func gameIdentifier(at url: URL) -> String? {
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
              FileManager.default.fileExists(atPath: url.path),
              let identifier = Bundle(url: url)?.bundleIdentifier,
              gameBundleIDs.contains(identifier) else { return nil }
        return identifier
    }

    /// 只跟随 Launch Services 返回的进程，避免另一服同时运行时接错窗口。
    static func launch(at url: URL) async throws -> NSRunningApplication {
        guard let identifier = gameIdentifier(at: url) else {
            throw failure("请在首页选择 PlayCover 安装的原神或 Genshin Impact 应用。")
        }
        try Task.checkCancellation()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        while clock.now < deadline && !app.isTerminated {
            try Task.checkCancellation()
            if app.bundleIdentifier == identifier { return app }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw failure("启动原神失败或等待超时。请确认所选 .app 能够正常启动。")
    }

    /// 在用户发起交互时请求一次前台切换，失焦恢复由用户切回游戏。
    static func requestForeground(_ app: NSRunningApplication) {
        guard NSApp.isActive, !app.isTerminated, !isForeground(app) else { return }
        app.unhide()
        NSApp.yieldActivation(to: app)
        app.activate(from: .current, options: [.activateAllWindows])
    }

    static func waitForForeground(_ app: NSRunningApplication) async throws {
        requestForeground(app)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while clock.now < deadline && !app.isTerminated {
            try Task.checkCancellation()
            if isForeground(app) {
                try await Task.sleep(for: .milliseconds(250))
                if isForeground(app) { return }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw failure("未检测到原神处于前台。请重试，并在 10 秒内点一下游戏窗口。")
    }

    static func isForeground(_ app: NSRunningApplication) -> Bool {
        !app.isTerminated && NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    /// 只读物理方向键状态，避免截图会话切换中断用户正在进行的移动。
    static var movementKeyIsHeld: Bool {
        [kVK_ANSI_W, kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_D].contains {
            CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0))
        }
    }

    /// 同名应用可能使用不同签名，手动添加时给出当前运行的应用路径。
    static func permissionFailure(_ pane: String) -> NSError {
        failure("请在「系统设置 → 隐私与安全 → \(pane)」点「＋」添加并允许当前应用\n\(Bundle.main.bundleURL.path)\n授权后请退出并重新打开 BetterFI。")
    }

    /// 仅在用户主动申请、选窗、启动截图器或执行截图任务时申请录屏权限。
    static func requireScreenAccess() throws {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw permissionFailure("录屏与系统录音")
        }
    }

    /// 只列当前桌面上的应用窗口，原神排在前面。
    static func availableWindows() async throws -> [WindowTarget] {
        try requireScreenAccess()
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return content.windows.compactMap { window -> WindowTarget? in
            guard let owner = window.owningApplication, owner.processID != ProcessInfo.processInfo.processIdentifier,
                  window.windowLayer == 0, window.isOnScreen, !window.frame.isEmpty else { return nil }
            let target = WindowTarget(window: window, owner: owner)
            return target.title.isEmpty && !target.isGame ? nil : target
        }.sorted {
            if $0.isGame != $1.isGame { return $0.isGame }
            return $0.id > $1.id
        }
    }

    static func capture(processID: pid_t, windowID: CGWindowID? = nil) async throws -> CGImage {
        do {
            guard let source = try await findWindow(processID: processID, windowID: windowID) else {
                throw CaptureUnavailable()
            }
            try Task.checkCancellation()
            return try await capture(source: source)
        } catch let error as SCStreamError where isTransientCaptureError(error) {
            throw CaptureUnavailable()
        }
    }

    /// 复用已解析的窗口过滤器，避免自动拾取每帧重新枚举全系统窗口。
    static func capture(source: WindowSource) async throws -> CGImage {
        do {
            return try await source.screenshot()
        } catch let error as SCStreamError where isTransientCaptureError(error) {
            throw CaptureUnavailable()
        }
    }

    /// 严格按 ID 选窗时允许任意尺寸；优先 ID 仅在它符合游戏尺寸时采用。
    static func findWindow(processID: pid_t, windowID: CGWindowID? = nil,
                           preferredGameWindowID: CGWindowID? = nil) async throws -> WindowSource? {
        // 截图器重连和任务重试时权限可能已被撤销，禁止在枚举窗口时隐式申请。
        guard CGPreflightScreenCaptureAccess() else { throw failure("缺少屏幕录制授权，无法截取游戏窗口。") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let sources = content.windows.compactMap { window -> WindowSource? in
            guard let owner = window.owningApplication, owner.processID == processID,
                  window.windowLayer == 0, window.isOnScreen,
                  windowID == nil || window.windowID == windowID else { return nil }
            let source = WindowSource(window: window, owner: owner)
            guard source.width.isFinite, source.height.isFinite, source.width >= 1, source.height >= 1 else { return nil }
            if windowID != nil { return source }
            // Retina 窗口的逻辑尺寸可能很小，按实际捕获像素过滤工具窗口。
            guard source.width >= 800, source.height >= 450,
                  (1.25...3.6).contains(source.width / source.height) else { return nil }
            return source
        }
        if windowID != nil { return sources.first }
        if let preferredGameWindowID, let selected = sources.first(where: { $0.windowID == preferredGameWindowID }) {
            return selected
        }
        return sources.max {
            let lhsTitle = isGameTitle($0.target.title)
            let rhsTitle = isGameTitle($1.target.title)
            if lhsTitle != rhsTitle { return rhsTitle }
            return $0.width * $0.height < $1.width * $1.height
        }
    }

    /// 按捕获窗口 ID 读取实际边界。全屏标题栏等同进程辅助窗口也可能排在游戏画面前面。
    /// 遮罩要求窗口可见，最小化或切换空间时不沿用之前的屏幕坐标。
    static func windowBounds(_ id: CGWindowID, processID: pid_t, requireOnscreen: Bool = false) -> CGRect? {
        guard let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let info = windows.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == id }),
              info[kCGWindowOwnerPID as String] as? pid_t == processID,
              !requireOnscreen || info[kCGWindowIsOnscreen as String] as? Bool == true,
              let raw = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary),
              !bounds.isEmpty else { return nil }
        return bounds
    }

    /// 台前调度缩放时，旧过滤器可能保留先前的尺寸。
    static func windowSize(_ id: CGWindowID, processID: pid_t) -> CGSize? {
        windowBounds(id, processID: processID)?.size
    }

    private static func isGameTitle(_ title: String) -> Bool {
        title == "原神" || title.localizedCaseInsensitiveCompare("Genshin Impact") == .orderedSame
    }

    static func tap(_ key: Int, in app: NSRunningApplication, holdDuration: Duration = .milliseconds(10),
                    onKeyDown: ((ContinuousClock.Instant) -> Void)? = nil) async throws {
        try Task.checkCancellation()
        guard CGPreflightPostEventAccess() else { throw failure("缺少辅助功能授权，已取消发送按键。") }
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false) else {
            throw failure("系统无法创建键盘事件。")
        }

        guard isForeground(app) else { throw failure("游戏已失焦，已取消发送按键。") }
        down.flags = []
        up.flags = []
        down.setIntegerValueField(.eventSourceUserData, value: syntheticInputTag)
        up.setIntegerValueField(.eventSourceUserData, value: syntheticInputTag)
        down.post(tap: .cghidEventTap)
        defer {
            if isForeground(app) { up.post(tap: .cghidEventTap) }
            else if !app.isTerminated { up.postToPid(app.processIdentifier) }
        }
        onKeyDown?(.now)
        try await Task.sleep(for: holdDuration)
    }

    /// iPad 应用的 macOS「手柄模拟」将这些键转发到游戏的手柄输入。
    enum EmulatedControllerButton: String {
        case south = "A"
        case east = "B"
        /// 原神的手柄拾取提示对应左侧的蓝色 X 键。
        case west = "X"
        /// 邀约右下角的跳过提示对应手柄上方的面键。
        case north = "Y"
        /// 七圣召唤的左肩键展开手牌。
        case leftShoulder = "LB"
        /// 七圣召唤的右肩键打开技能栏。
        case rightShoulder = "RB"
        case up = "方向键上"
        case down = "方向键下"
        case left = "方向键左"
        case right = "方向键右"
        case stickUp = "左摇杆上"
        case stickDown = "左摇杆下"
        case stickLeft = "左摇杆左"
        case stickRight = "左摇杆右"

        /// 发送、设置预览和日志共用键码及键名。「仅键盘」下 R 是右扳机，右肩键应发 E。
        func key(for layout: ControllerKeyboardLayout) -> (code: Int, name: String) {
            switch self {
            case .south: return (kVK_Space, "空格")
            case .east: return layout == .keyboardOnly ? (kVK_ANSI_N, "N") : (kVK_ANSI_F, "F")
            case .west: return layout == .keyboardOnly ? (kVK_ANSI_V, "V") : (kVK_ANSI_Q, "Q")
            case .north: return layout == .keyboardOnly ? (kVK_ANSI_B, "B") : (kVK_ANSI_E, "E")
            case .leftShoulder: return layout == .keyboardOnly ? (kVK_ANSI_Q, "Q") : (kVK_Tab, "Tab")
            case .rightShoulder: return layout == .keyboardOnly ? (kVK_ANSI_E, "E") : (kVK_ANSI_R, "R")
            case .up: return (kVK_UpArrow, "↑")
            case .down: return (kVK_DownArrow, "↓")
            case .left: return (kVK_LeftArrow, "←")
            case .right: return (kVK_RightArrow, "→")
            case .stickUp: return (kVK_ANSI_W, "W")
            case .stickDown: return (kVK_ANSI_S, "S")
            case .stickLeft: return (kVK_ANSI_A, "A")
            case .stickRight: return (kVK_ANSI_D, "D")
            }
        }
    }

    /// 在原神仍处于前台时按下一个手柄按钮，保持两帧左右后松开。
    static func tapController(_ button: EmulatedControllerButton, in app: NSRunningApplication,
                              holdDuration: Duration = .milliseconds(65)) async throws {
        try await tap(button.key(for: .selected()).code, in: app, holdDuration: holdDuration)
    }

    /// 拾取重试时延长按压。返回实际投递的键名，让浮层与控制方案一致。
    static func tapControllerPick(in app: NSRunningApplication, layout: ControllerKeyboardLayout,
                                  retry: Bool = false) async throws -> String? {
        let key = EmulatedControllerButton.west.key(for: layout)
        // 避免撞上用户手动拾取或系统组合键。移动时仍可以拾取。
        guard !CGEventSource.keyState(.hidSystemState, key: CGKeyCode(key.code)),
              CGEventSource.flagsState(.hidSystemState).intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        else { return nil }
        try await tap(key.code, in: app, holdDuration: .milliseconds(retry ? 150 : 65))
        return key.name
    }

    /// 在前台游戏窗口发送一次滚轮事件，供拾取列表溢出时翻阅后续物品。
    static func scroll(lines: Int32, in app: NSRunningApplication) async throws {
        try Task.checkCancellation()
        guard CGPreflightPostEventAccess() else { throw failure("缺少辅助功能授权，已取消滚动。") }
        guard isForeground(app), let source = CGEventSource(stateID: .combinedSessionState),
              let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1,
                                  wheel1: lines, wheel2: 0, wheel3: 0) else {
            throw failure("系统无法创建滚动事件。")
        }
        event.setIntegerValueField(.eventSourceUserData, value: syntheticInputTag)
        event.post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(50))
    }

    nonisolated static func failure(_ message: String) -> NSError {
        NSError(domain: "io.bettergi.mac.prototype", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
