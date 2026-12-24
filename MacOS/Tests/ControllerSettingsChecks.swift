import SwiftUI

/// 从安装包资源加载通用设置，离线检查手柄卡片，不连接原神或发送输入。
@main
@MainActor
struct ControllerSettingsChecks {
    /// 在页面和各级卡片中统计手柄入口，避免刷新或切页后重复插入。
    private static func countControls(in node: XamlElement) -> Int {
        node.children.reduce(node.name == "ControllerSettingsControl" ? 1 : 0) { $0 + countControls(in: $1) }
    }

    /// 用与通用设置相同的卡片和字体，在内存中实际布局单选表、确认键和四个开关。
    private static func measure(width: CGFloat, layout: ControllerKeyboardLayout, locked: Bool) -> CGFloat {
        let theme = FluentTheme(dark: locked)
        let card = FluentCard(expanded: .constant(true), hasIcon: true,
                              contentPadding: EdgeInsets(top: 0, leading: 16, bottom: 16, trailing: 16),
                              fill: nil, outline: theme.stroke, lineWidth: 1, cornerRadius: 6,
                              disabledFill: theme.controlDisabled, disabledOutline: theme.controlStroke) {
            FluentIcon(symbol: "XboxController24", size: 24)
        } header: {
            Text("手柄适配")
        } contents: {
            ControllerSettingsControl(modeEnabled: true, layout: .constant(layout),
                                      autoSwitchControllerLayout: .constant(!locked), confirm: .constant(locked ? "B" : "A"),
                                      storyEnabled: .constant(!locked), pickEnabled: .constant(locked),
                                      redeemEnabled: .constant(true), locked: locked)
        }
        .font(fluentFont()).foregroundStyle(theme.text)
        .frame(width: width).background(theme.mica)
        .environment(\.colorScheme, locked ? .dark : .light)
        let size = NSHostingView(rootView: card).fittingSize
        precondition(size.width == width && size.height.isFinite && size.height > 200)
        return size.height
    }

    /// 检查旧用户升级、显式关闭、重启和恢复输入模式。独立偏好域不修改本机设置。
    private static func checkPreferences() {
        let domain = "BetterFI.ModeChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        func load(story: String = "", redeem: Bool? = nil) -> ControllerModeSettings {
            ControllerModeSettings(story: story, redeem: redeem, defaults: defaults)
        }
        let fresh = load()
        precondition(!fresh.enabled && fresh.needsInitialChoices && !fresh.pickEnabled)
        precondition(!load(story: "false").enabled && !load(story: "false").needsInitialChoices)
        precondition(load(story: "true").enabled && load(redeem: true).enabled)
        defaults.set("B", forKey: "TcgYKeyboardKey")
        precondition(load().enabled)
        defaults.removeObject(forKey: "TcgYKeyboardKey")
        defaults.set(true, forKey: "ControllerPickEnabled")
        precondition(load().pickEnabled)
        defaults.set("keyboardOnly", forKey: ControllerKeyboardLayout.storageKey)
        var saved = load(story: "true")
        precondition(saved.enabled && saved.pickEnabled && !saved.needsInitialChoices)
        precondition(saved.redeemEnabled(preference: nil, story: false))
        precondition(!saved.redeemEnabled(preference: false, story: true))
        saved.setEnabled(false)
        var restored = load(story: "true", redeem: true)
        precondition(!restored.enabled && !restored.pickEnabled && restored.pickPreferred)
        precondition(!restored.redeemEnabled(preference: true, story: true))
        precondition(ControllerKeyboardLayout.selected(in: defaults) == .keyboardOnly)
        restored.setEnabled(true)
        precondition(restored.pickEnabled && load().enabled)
        restored.setPickPreferred(false)
        restored.setEnabled(false)
        restored.setEnabled(true)
        precondition(!load().pickEnabled && !load().pickPreferred)
        precondition(!load().redeemEnabled(preference: nil, story: false))
    }

    /// 检查开关位于首页的两张启动卡片之间，窄窗口和锁定提示都能正常换行。
    private static func checkHome() {
        let page = WindowsViews.document("View/Pages/HomePage")!
        let rows = page.content.first { $0.name == "StackPanel" }!.content
        let controls = rows.indices.filter { rows[$0].name == "ControllerModeControl" }
        precondition(controls.count == 1)
        let index = controls[0]
        precondition(rows[index - 1].name == "CardExpander" && rows[index + 1]["ShowsGameLaunchSettings"] == "True")
        precondition(WindowsViews.document("View/Pages/HomePage") === page)
        precondition(WindowsViews.document("View/Pages/CommonSettingsPage")?.first("ControllerModeControl") == nil)
        for width: CGFloat in [340, 380, 520, 720] {
            for enabled in [true, false] {
                for locked in [true, false] {
                    let theme = FluentTheme(dark: enabled)
                    let control = ControllerModeControl(enabled: .constant(enabled), layout: .keyboardOnly,
                                                        locked: locked, theme: theme)
                        .frame(width: width).environment(\.colorScheme, enabled ? .dark : .light)
                    let size = NSHostingView(rootView: control).fittingSize
                    precondition(size.width == width && (60...160).contains(size.height))
                }
            }
        }
    }

    /// 校验卡片在按键绑定之前，两组预览逐项等于实际发键。
    static func main() {
        FluentTheme.registerFonts()
        checkPreferences()
        checkHome()
        let page = WindowsViews.document("View/Pages/CommonSettingsPage")!
        let rows = page.first("StackPanel")!.content
        let index = rows.firstIndex { $0.first("ControllerSettingsControl") != nil }!
        precondition(rows[index].name == "CardExpander" && rows[index]["IsExpanded"] == "True")
        precondition(XamlElement.display(rows[index]["Header"]) == "手柄适配")
        precondition(XamlElement.display(rows[index - 1]["Text"]) == "通用功能设置")
        precondition(XamlElement.binding(rows[index + 1].first("Button")?["Command"]) == "OpenKeyBindingsWindowCommand")
        precondition(countControls(in: WindowsViews.document("View/Pages/CommonSettingsPage")!) == 1)
        for name in ["TriggerSettingsPage", "TaskSettingsPage"] {
            precondition(countControls(in: WindowsViews.document("View/Pages/" + name)!) == 0)
        }
        // 七圣折叠状态也要跟随首页开关，原 Windows 启动按钮不能绕过对局限制。
        let tasks = WindowsViews.document("View/Pages/TaskSettingsPage")!
        let duel = tasks.first("StackPanel")!.content.first { $0.first("TcgOfflineControls") != nil }!
        let header = duel.property("Header")!.first("Grid")!
        precondition(header.first("SoloTaskButton") == nil)
        precondition(header.content.contains { $0["Text"] == "{Binding TcgModeDescription, Mode=OneWay}" })
        let buttons = ControllerLayoutPicker.buttons
        precondition(buttons.map(\.rawValue) == ["A", "B", "X", "Y", "LB", "RB"])
        precondition(buttons.map { $0.key(for: .keyboardOnly).name } == ["空格", "N", "V", "B", "Q", "E"])
        precondition(buttons.map { $0.key(for: .keyboardMouse).name } == ["空格", "F", "Q", "E", "Tab", "R"])
        precondition(ControllerKeyboardLayout.keyboardOnly.rightTriggerLabel == "R")
        precondition(ControllerKeyboardLayout.keyboardMouse.rightTriggerLabel == "左键")
        for width: CGFloat in [340, 380, 420, 720] {
            let normal = measure(width: width, layout: .keyboardOnly, locked: false)
            let locked = measure(width: width, layout: .keyboardMouse, locked: true)
            precondition(locked > normal, "对局中应显示设置锁定提示")
        }
        print("首页总开关、旧设置迁移、关闭与恢复、四种宽度、通用设置、两套映射、自动切换和任务锁定检查通过。")
    }
}
