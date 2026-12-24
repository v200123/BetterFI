import AppKit
import ApplicationServices

/// 只操作当前原神进程的 macOS「设置 → 游戏控制」，不写游戏容器或全局系统偏好。
@MainActor
enum GameControllerScheme {
    /// 系统面板按输入设备显示鼠标或触控板，两者都能提供右摇杆。
    private static let mouseTitles = ["键盘和鼠标", "键盘和触控板", "鍵盤和滑鼠", "鍵盤和觸控板",
                                      "鍵盤和觸控式軌跡板", "Keyboard and Mouse", "Keyboard and Trackpad",
                                      "キーボードとマウス", "キーボードとトラックパッド"]
    /// 仅在明确识别到控制方案的弹出按钮后操作。
    private static let keyboardTitles = ["仅键盘", "只限鍵盤", "Keyboard Only", "キーボードのみ"]
    /// 系统设置窗口工具栏的游戏控制页。
    private static let tabTitles = ["游戏控制", "遊戲控制", "遊戲控制項目", "Game Control", "Game Controls", "ゲームコントロール"]

    /// 锁定进程，切换期间一旦失焦、退出或收到停止请求就中止。
    static func selectKeyboardMouse(in app: NSRunningApplication, confirmed: () -> Void) async throws {
        guard PlayCoverGame.gameBundleIDs.contains(app.bundleIdentifier ?? ""), AXIsProcessTrusted() else {
            throw MapRouteError("请为 BetterFI 开启辅助功能权限，并在原神窗口启动任务。")
        }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.35)
        try await select(in: application, confirmed: confirmed) {
            !app.isTerminated && PlayCoverGame.isForeground(app)
        }
    }

    /// 仅关闭本次打开的设置窗口。确认游戏窗口重新处于前台后才允许创建截图会话。
    static func select(in application: AXUIElement, confirmed: () -> Void, isActive: () -> Bool) async throws {
        /// 每次操作前都检查前台，避免焦点改变时干扰用户。
        func ensureActive() throws {
            try Task.checkCancellation()
            guard isActive() else { throw MapRouteError("切换控制方案时原神已失焦，已停止任务。") }
        }

        /// 等待系统菜单和窗口完成异步布局，不用固定屏幕坐标点击。
        func waitFor(_ read: () -> AXUIElement?) async throws -> AXUIElement? {
            let deadline = ContinuousClock.now + .seconds(2)
            repeat {
                try ensureActive()
                if let result = read() { return result }
                try await Task.sleep(for: .milliseconds(80))
            } while .now < deadline
            return nil
        }

        try ensureActive()
        guard let original = element(application, kAXFocusedWindowAttribute) else {
            throw MapRouteError("未找到原神前台窗口，请先切回游戏。")
        }
        let previous = children(application, kAXWindowsAttribute)
        guard let menuBar = element(application, kAXMenuBarAttribute),
              let preferences = settingsItem(in: menuBar), press(preferences) else {
            throw MapRouteError("无法打开原神的 macOS 设置。可手动选「键盘和鼠标」，在手柄适配中关闭自动切换并选相同方案。")
        }
        guard let window = try await waitFor({
            guard let focused = element(application, kAXFocusedWindowAttribute),
                  !previous.contains(where: { CFEqual($0, focused) }) else { return nil }
            return focused
        }) else {
            throw MapRouteError("未找到新打开的原神设置窗口，请关闭已有设置窗口后重试。")
        }

        // 系统可能记住了上次的面板。只允许操作含「游戏控制」或已知方案的窗口。
        var owned = false
        defer {
            if owned, isActive(), let close = element(window, kAXCloseButtonAttribute) { _ = press(close) }
        }
        guard let tab = try await waitFor({
            find(in: window) { isButton($0) && matches($0, titles: tabTitles) } ?? scheme(in: window)
        }) else {
            throw MapRouteError("无法定位「游戏控制」标签页，请检查原神设置。")
        }
        owned = true
        if scheme(in: window) == nil {
            try ensureActive()
            guard press(tab) else { throw MapRouteError("无法打开原神的「游戏控制」。") }
        }
        guard let popup = try await waitFor({ scheme(in: window) }),
              (attribute(popup, kAXEnabledAttribute) as? Bool) == true else {
            throw MapRouteError("请先在「原神 → 设置 → 游戏控制」打开控制器仿真。")
        }

        if !matches(popup, titles: mouseTitles) {
            try ensureActive()
            guard press(popup) else { throw MapRouteError("无法展开原神控制方案。") }
            // 菜单打开后只选择准确匹配的选项，失败时收起菜单。
            var open = true
            defer {
                if open, isActive() { AXUIElementPerformAction(popup, kAXCancelAction as CFString) }
            }
            guard let item = try await waitFor({
                find(in: popup) { role($0) == kAXMenuItemRole && matches($0, titles: mouseTitles) }
            }), press(item) else {
                throw MapRouteError("原神控制方案中未找到「键盘和鼠标」。")
            }
            open = false
        }
        guard try await waitFor({
            guard let current = scheme(in: window), matches(current, titles: mouseTitles) else { return nil }
            return current
        }) != nil else { throw MapRouteError("未确认原神已切到「键盘和鼠标」，已停止任务。") }

        // 弹出菜单在触发应用回调前可能先显示新值，等回调处理后再复核。
        try await Task.sleep(for: .milliseconds(180))
        try ensureActive()
        guard let current = scheme(in: window), matches(current, titles: mouseTitles),
              (attribute(current, kAXEnabledAttribute) as? Bool) == true else {
            throw MapRouteError("原神未保留「键盘和鼠标」控制方案，已停止任务。")
        }

        // 控制方案已经生效，即使随后取消或关闭窗口失败，实时任务也应使用新映射。
        confirmed()
        try ensureActive()
        guard let close = element(window, kAXCloseButtonAttribute), press(close) else {
            throw MapRouteError("控制方案已切换，请关闭原神设置窗口后重试。")
        }
        owned = false
        guard try await waitFor({
            guard let focused = element(application, kAXFocusedWindowAttribute),
                  CFEqual(original, focused) else { return nil }
            return focused
        }) != nil else { throw MapRouteError("请切回原神游戏窗口再启动任务。") }
        try await Task.sleep(for: .milliseconds(180))
        try ensureActive()
    }

    /// 只查应用菜单下的设置项，兼容旧版「偏好设置」和本地化的 Command + 逗号。
    private static func settingsItem(in bar: AXUIElement) -> AXUIElement? {
        let titles = ["设置", "偏好设置", "設定", "偏好設定", "Settings", "Preferences", "環境設定"]
        for item in children(bar).prefix(2) {
            for menu in children(item) {
                if let result = children(menu).first(where: { element in
                    guard role(element) == kAXMenuItemRole else { return false }
                    let title = (attribute(element, kAXTitleAttribute) as? String ?? "")
                        .trimmingCharacters(in: CharacterSet(charactersIn: "…. "))
                    return titles.contains(title) || attribute(element, kAXMenuItemCmdCharAttribute) as? String == ","
                }) { return result }
            }
        }
        return nil
    }

    /// 读取「控制方案」当前显示的值，不触碰仿真开关和指针灵敏度。
    private static func scheme(in window: AXUIElement) -> AXUIElement? {
        find(in: window) { role($0) == kAXPopUpButtonRole && matches($0, titles: mouseTitles + keyboardTitles) }
    }

    /// 工具栏以及分段标签在不同系统上可能使用不同的辅助功能角色。
    private static func isButton(_ view: AXUIElement) -> Bool {
        [kAXButtonRole, kAXRadioButtonRole, kAXCheckBoxRole].contains(role(view))
    }

    /// 部分系统使用描述字段作为无文字按钮的名称。
    private static func matches(_ view: AXUIElement, titles: [String]) -> Bool {
        [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].contains {
            guard let text = attribute(view, $0) as? String else { return false }
            return titles.contains { $0.caseInsensitiveCompare(text) == .orderedSame }
        }
    }

    /// 有限深度、仅在设置窗口和方案菜单内查找控件。
    private static func find(in root: AXUIElement, depth: Int = 10, matching: (AXUIElement) -> Bool) -> AXUIElement? {
        guard depth > 0 else { return nil }
        for child in children(root) {
            if matching(child) { return child }
            if let found = find(in: child, depth: depth - 1, matching: matching) { return found }
        }
        return nil
    }

    /// 获取控件的辅助功能角色。
    private static func role(_ view: AXUIElement) -> String {
        attribute(view, kAXRoleAttribute) as? String ?? ""
    }

    /// 执行目标控件提供的点击操作。
    private static func press(_ view: AXUIElement) -> Bool {
        AXUIElementPerformAction(view, kAXPressAction as CFString) == .success
    }

    /// 读取指定元素的子级或窗口列表。
    private static func children(_ view: AXUIElement, _ key: String = kAXChildrenAttribute) -> [AXUIElement] {
        attribute(view, key) as? [AXUIElement] ?? []
    }

    /// 确认 AX 属性类型后才将它作为窗口或按钮使用。
    private static func element(_ view: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = attribute(view, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// 未提供的属性按不可用处理。
    private static func attribute(_ view: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(view, key as CFString, &value) == .success else { return nil }
        return value
    }
}
