import AppKit

/// 离线验证遮罩开关、单行日志和非激活浮窗，不显示窗口也不接入游戏。
@main
@MainActor
struct MaskWindowChecks {
    /// 从实际通用设置页提取开关，避免误把地图遮罩当成显示总开关。
    private static func bindings(_ item: XamlElement) -> [String] {
        var result = [String]()
        if item.name == "ToggleSwitch", let path = XamlElement.binding(item["IsChecked"]) {
            result.append(path)
        }
        for child in item.children { result += bindings(child) }
        return result
    }

    /// 总开关保留两个子项，空闲时和非游戏捕获都不能显示状态面板。
    private static func checkSettings() {
        let page = WindowsViews.document("View/Pages/CommonSettingsPage")!
        let paths = bindings(page)
        let domain = "BetterFI.MaskTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        var settings = MaskWindowSettings(defaults: defaults)
        for option in MaskWindowSettings.Option.allCases {
            precondition(paths.filter { $0 == option.rawValue }.count == 1 && settings[option])
        }
        precondition(!settings.shouldTrack(gameWindow: false, connected: true, running: true))
        precondition(!settings.shouldTrack(gameWindow: true, connected: false, running: false))
        precondition(settings.shouldTrack(gameWindow: true, connected: true, running: false))
        precondition(settings.shouldTrack(gameWindow: true, connected: false, running: true))
        settings.set(.log, enabled: false, defaults: defaults)
        settings.set(.enabled, enabled: false, defaults: defaults)
        settings = MaskWindowSettings(defaults: defaults)
        precondition(!settings.shouldTrack(gameWindow: true, connected: true, running: true))
        settings.set(.enabled, enabled: true, defaults: defaults)
        precondition(settings[.status] && !settings[.log])
        settings.set(.status, enabled: false, defaults: defaults)
        precondition(!settings.shouldTrack(gameWindow: true, connected: true, running: true))
        settings.set(.log, enabled: true, defaults: defaults)
        precondition(settings.shouldTrack(gameWindow: true, connected: true, running: false))
    }

    /// 检查副屏负坐标、全屏、小窗口和窗口内的手柄提示留白。
    private static func checkFrames() {
        for bounds in [CGRect(x: 0, y: 0, width: 1920, height: 1080),
                       CGRect(x: -1600, y: -400, width: 1440, height: 900),
                       CGRect(x: 2100, y: 80, width: 800, height: 600)] {
            let game = CGRect(x: bounds.minX, y: 1080 - bounds.maxY, width: bounds.width, height: bounds.height)
            for rows in 1...3 {
                let panel = GameStatusOverlay.frame(in: bounds, screenTop: 1080, rows: rows)
                precondition(!panel.isEmpty && game.contains(panel))
                precondition(panel.minY >= game.minY + 40 && panel.maxX < game.midX)
            }
        }
        precondition(GameStatusOverlay.frame(in: .zero, screenTop: 1080, rows: 3) == .zero)
        precondition(GameStatusOverlay.frame(in: .infinite, screenTop: 1080, rows: 1) == .zero)
    }

    /// 实例化面板验证鼠标穿透、全屏策略、窗口复用以及仅显示日志时没有空白标题。
    static func main() {
        _ = NSApplication.shared
        checkSettings()
        checkFrames()
        var log = GameStatusLog()
        for message in ["连接", "剧情", "剧情", "  ", "拾取\n薄荷"] { log.append(message) }
        precondition(log.lines.count == 2 && log.lines[0].hasSuffix("剧情") && log.lines[1].hasSuffix("拾取 薄荷"))
        let overlay = GameStatusOverlay()
        let bounds = CGRect(x: 120, y: 80, width: 1280, height: 800)
        let panel = overlay.preparePanel(status: "BetterFI", logs: log.lines, bounds: bounds, screenTop: 1080)!
        precondition(!panel.isVisible && panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.canBecomeMain)
        precondition(panel.styleMask.contains(.nonactivatingPanel))
        precondition(panel.collectionBehavior.contains([.fullScreenAuxiliary, .canJoinAllSpaces]))
        let labels = panel.contentView!.subviews.compactMap { $0 as? NSTextField }
        precondition(labels.map(\.stringValue) == ["BetterFI"] + log.lines)
        let original = panel.frame
        let compact = overlay.preparePanel(status: nil, logs: log.lines, bounds: bounds, screenTop: 1080)
        precondition(panel === compact && labels[0].isHidden && panel.frame.height < original.height)
        precondition(labels[1].frame.maxY <= panel.contentView!.bounds.height)
        precondition(overlay.preparePanel(status: nil, logs: [], bounds: bounds, screenTop: 1080) == nil)
        print("遮罩绑定、设置恢复、任务状态、最近日志、全屏与多屏定位、鼠标穿透检查通过。")
    }
}
