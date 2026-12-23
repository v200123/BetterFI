import AppKit
import ApplicationServices

/// 只在 BetterFI 联动启动原神时读取并应用。所有设置都属于 BetterFI，不改动游戏或系统显示配置。
@MainActor
enum GameLaunchSettings {
    /// 启动卡片与窗口调整共用的本地设置键。
    enum Key {
        /// 只有用户明确开启后才访问游戏的辅助功能窗口。
        static let enabled = "MacGameLaunchEnabled"
        /// 启动时是否切换全屏状态。
        static let mode = "MacGameLaunchMode"
        /// 显示器的稳定标识，空值表示跟随游戏。
        static let screen = "MacGameLaunchScreen"
        /// 预设窗口大小或自定义。
        static let size = "MacGameLaunchSize"
        /// 自定义窗口宽度，单位为逻辑点。
        static let width = "MacGameLaunchWidth"
        /// 自定义窗口高度，单位为逻辑点。
        static let height = "MacGameLaunchHeight"
    }

    /// macOS 的全屏由系统管理，只在窗口模式下调整大小。
    enum Mode: String, CaseIterable {
        case unchanged = "保持原样"
        case windowed = "窗口"
        case fullScreen = "全屏"

        /// 保留原样时，跨屏移动后恢复窗口原先的全屏状态。
        func wantsFullScreen(current: Bool) -> Bool {
            self == .fullScreen || (self == .unchanged && current)
        }
    }

    /// 以窗口外框尺寸提供常用的 16:10 与 16:9 预设，避免混淆 Retina 像素和点。
    enum Size: String, CaseIterable {
        case unchanged = "保持原样"
        case standard = "1280 × 800"
        case large = "1440 × 900"
        case wide = "1280 × 720"
        case hd = "1920 × 1080"
        case custom = "自定义"

        /// 将选择转换为点数。自定义尺寸超出合理范围时跳过调整。
        func points(width: Int, height: Int) -> CGSize? {
            switch self {
            case .unchanged: return nil
            case .standard: return CGSize(width: 1280, height: 800)
            case .large: return CGSize(width: 1440, height: 900)
            case .wide: return CGSize(width: 1280, height: 720)
            case .hd: return CGSize(width: 1920, height: 1080)
            case .custom:
                // 与 PlayCoverGame.findWindow 的窗口筛选条件一致，避免调整为截图器无法连接的比例。
                guard (800...7680).contains(width), (450...4320).contains(height),
                      (1.25...3.6).contains(Double(width) / Double(height)) else { return nil }
                return CGSize(width: width, height: height)
            }
        }
    }

    /// 以主屏幕左上角为原点记录可用区域，兼容位于左侧或上方的外接显示器。
    struct Display {
        /// 显示器 UUID 避免重连后因排列变化选错屏幕。
        let id: String
        /// 序号用于区分型号相同的屏幕。
        let title: String
        /// 已扣除菜单栏和程序坞的可用区域。
        let area: CGRect
    }

    /// 将 AppKit 的左下角坐标转换为辅助功能使用的左上角坐标。
    static func accessibilityFrame(_ visible: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: visible.minX, y: primaryTop - visible.maxY, width: visible.width, height: visible.height)
    }

    /// 启动时重新枚举显示器，保存设置时的显示器可能已经拔掉。
    static var displays: [Display] {
        let screens = NSScreen.screens
        guard let top = screens.first?.frame.maxY else { return [] }
        return screens.enumerated().compactMap { index, screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
            return Display(id: CFUUIDCreateString(nil, uuid) as String, title: "\(index + 1) · \(screen.localizedName)",
                           area: accessibilityFrame(screen.visibleFrame, primaryTop: top))
        }
    }

    /// 未指定屏幕时取窗口覆盖面积最大的显示器。指定的屏幕断开时不改动其他屏幕。
    static func display(for frame: CGRect, id: String, in screens: [Display]) -> Display? {
        if !id.isEmpty { return screens.first { $0.id == id } }
        /// 窗口跨屏时取可见部分的实际面积。
        func overlap(_ screen: Display) -> CGFloat {
            let intersection = screen.area.intersection(frame)
            return intersection.isNull ? 0 : intersection.width * intersection.height
        }
        return screens.max { overlap($0) < overlap($1) }
    }

    /// 指定尺寸超出屏幕时等比例缩小。仅换屏时保持原始大小，确保标题栏仍可见。
    static func placement(current: CGSize, requested: CGSize?, in area: CGRect) -> CGRect {
        var size = current
        if let requested {
            let ratio = min(1, area.width / requested.width, area.height / requested.height)
            size = CGSize(width: floor(requested.width * ratio), height: floor(requested.height * ratio))
        }
        return CGRect(x: max(area.minX, floor(area.midX - size.width / 2)),
                      y: max(area.minY, floor(area.midY - size.height / 2)), width: size.width, height: size.height)
    }

    /// 在启动流程中尽力调整标准游戏窗口。仅返回提示，不影响后续连接截图器。
    @discardableResult
    static func apply(to app: NSRunningApplication) async -> String? {
        let defaults = UserDefaults.standard
        let mode = Mode(rawValue: defaults.string(forKey: Key.mode) ?? "") ?? .unchanged
        let displayID = defaults.string(forKey: Key.screen) ?? ""
        let size = mode == .fullScreen ? .unchanged : Size(rawValue: defaults.string(forKey: Key.size) ?? "") ?? .unchanged
        guard defaults.bool(forKey: Key.enabled), !Task.isCancelled, !app.isTerminated,
              PlayCoverGame.gameBundleIDs.contains(app.bundleIdentifier ?? ""),
              mode != .unchanged || size != .unchanged || !displayID.isEmpty else { return nil }
        guard AXIsProcessTrusted() else { return "辅助功能权限未生效，已跳过游戏窗口调整。" }
        let requested = size.points(width: defaults.object(forKey: Key.width) as? Int ?? 1280,
                                    height: defaults.object(forKey: Key.height) as? Int ?? 800)
        guard size != .custom || requested != nil else { return "自定义尺寸超出范围，已保留原神窗口设置。" }

        // 等待游戏窗口注册。只读取目标进程的标准主窗口，忽略启动弹框。
        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.3)
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            guard !Task.isCancelled, !app.isTerminated, defaults.bool(forKey: Key.enabled) else { return nil }
            if let window = mainWindow(application), let frame = bounds(window) {
                let screens = displays
                guard let target = display(for: frame, id: displayID, in: screens) else {
                    return "所选显示器未连接，已保留原神窗口设置。"
                }
                let move = !displayID.isEmpty && target.id != display(for: frame, id: "", in: screens)?.id
                let full = attribute(window, "AXFullScreen") as? Bool ?? false
                let endFull = mode.wantsFullScreen(current: full)

                // 全屏空间不支持直接移动，跨屏时先退出，移动完成后按原设置恢复。
                if full && (!endFull || move) {
                    guard await setFullScreen(false, window: window) else { return "无法退出原神全屏，已跳过窗口调整。" }
                }
                guard !Task.isCancelled, !app.isTerminated else { return nil }
                var accepted = true
                if move || (!endFull && requested != nil) {
                    let current = bounds(window)?.size ?? frame.size
                    let proposed = placement(current: current, requested: endFull ? nil : requested, in: target.area)
                    accepted = position(window, frame: proposed, resize: !endFull && requested != nil)
                    try? await Task.sleep(for: .milliseconds(250))
                }
                if endFull && (!full || move), !Task.isCancelled, !app.isTerminated {
                    guard await setFullScreen(true, window: window) else { return "原神未接受全屏切换，已保留当前窗口。" }
                }
                return accepted ? nil : "原神未接受指定的窗口位置或尺寸，请检查 PlayCover 的窗口设置。"
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return "联动启动时未找到可调整的原神主窗口。"
    }

    /// 通过目标窗口的辅助功能属性读取状态，不发起授权请求。
    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    /// 仅对标准游戏主窗口操作，不对启动提示、设置页或对话框发送窗口指令。
    private static func mainWindow(_ application: AXUIElement) -> AXUIElement? {
        guard let value = attribute(application, kAXMainWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.3)
        guard attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              let title = attribute(window, kAXTitleAttribute) as? String,
              title == "原神" || title.localizedCaseInsensitiveCompare("Genshin Impact") == .orderedSame else { return nil }
        return window
    }

    /// 读取逻辑点坐标，跳过尚未完成布局的空窗口。
    private static func bounds(_ window: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let position = attribute(window, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let dimensions = attribute(window, kAXSizeAttribute), CFGetTypeID(dimensions) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(dimensions as! AXValue, .cgSize, &size), size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    /// 只写入目标应用声明可修改的属性。失去权限或取消时停止操作。
    private static func write(_ window: AXUIElement, _ name: String, _ value: CFTypeRef) -> Bool {
        var writable: DarwinBoolean = false
        guard !Task.isCancelled, UserDefaults.standard.bool(forKey: Key.enabled), AXIsProcessTrusted(),
              AXUIElementIsAttributeSettable(window, name as CFString, &writable) == .success, writable.boolValue else { return false }
        return AXUIElementSetAttributeValue(window, name as CFString, value) == .success
    }

    /// 用系统全屏属性切换，等待动画完成后再连接截图器。
    private static func setFullScreen(_ enabled: Bool, window: AXUIElement) async -> Bool {
        guard write(window, "AXFullScreen", enabled ? kCFBooleanTrue : kCFBooleanFalse) else { return false }
        try? await Task.sleep(for: .milliseconds(800))
        return !Task.isCancelled && attribute(window, "AXFullScreen") as? Bool == enabled
    }

    /// 优先按尺寸调整，再居中。PlayCover 可能按锁定的宽高比修正请求尺寸。
    private static func position(_ window: AXUIElement, frame: CGRect, resize: Bool) -> Bool {
        var size = frame.size
        var origin = frame.origin
        if resize {
            guard let value = AXValueCreate(.cgSize, &size), write(window, kAXSizeAttribute, value) else { return false }
        }
        guard let point = AXValueCreate(.cgPoint, &origin) else { return false }
        return write(window, kAXPositionAttribute, point)
    }
}
