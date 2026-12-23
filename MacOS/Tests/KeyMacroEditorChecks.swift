import SwiftUI

/// 直接实例化按键宏编辑器，不启动 BetterFI、不安装事件监听器。
@main
@MainActor
struct KeyMacroEditorChecks {
    /// 查找实际的 AppKit 文本编辑区域，长内容应在各自控件内滚动。
    private static func descendants(of parent: NSView) -> [NSView] {
        parent.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// 校验三个布局的最小尺寸，覆盖空列表、长脚本和错误提示。
    static func main() {
        let domain = "BetterFI.MacroEditorChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = KeyMacroStore(defaults: defaults)
        let shortcuts = AutoStoryShortcuts()
        FluentTheme.registerFonts()
        let page = WindowsViews.document("View/Pages/MacroSettingsPage")!
        let button = page.first("StackPanel")!.content.first { $0.name == "CardControl" }!.first("Button")!
        precondition(XamlElement.binding(button["Command"]) == "GoToKeyMacroPageCommand")
        let modes: [ControllerKeyboardLayout?] = [nil, .keyboardOnly, .keyboardMouse]
        for layout in modes {
            for populated in [false, true] {
                let dark = layout == .keyboardMouse
                let theme = FluentTheme(dark: dark)
                store.items = populated ? [
                    KeyMacro(name: String(repeating: "连续拾取", count: 20),
                             script: String(repeating: "keypress(pad.x)\nwait(0.3)\n", count: 20),
                             mode: .toggle, enabled: true,
                             shortcut: GameShortcut(code: 100, modifiers: 0, mouse: false, label: "F8"))
                ] : []
                let editor = KeyMacroEditor(store: store, shortcuts: shortcuts, layout: layout,
                    inputAllowed: populated, theme: theme)
                    .frame(width: 800, height: 514)
                    .buttonStyle(FluentButtonStyle()).toggleStyle(FluentToggleStyle())
                    .font(fluentFont()).foregroundStyle(theme.text)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let view = NSHostingView(rootView: editor)
                view.frame = CGRect(x: 0, y: 0, width: 800, height: 514)
                view.layoutSubtreeIfNeeded()
                let size = view.fittingSize
                let views = descendants(of: view)
                let fields = views.compactMap { $0 as? NSTextField }
                let editors = views.compactMap { ($0 as? NSTextView)?.enclosingScrollView }
                if populated {
                    guard let name = fields.first, let script = editors.first else {
                        preconditionFailure("未找到名称输入框或脚本滚动区")
                    }
                    let nameBox = name.convert(name.bounds, to: view)
                    let scriptBox = script.convert(script.bounds, to: view)
                    precondition(view.bounds.contains(nameBox) && view.bounds.contains(scriptBox))
                    precondition(nameBox.width > 140 && scriptBox.width > 460 && scriptBox.height > 120)
                    precondition(!nameBox.intersects(scriptBox))
                } else {
                    precondition(editors.isEmpty)
                }
                print("按键宏编辑器", layout?.title ?? "键鼠", populated ? "已导入" : "空列表", size)
                precondition(size.width <= 800 && size.height <= 514 && size.width > 0 && size.height > 0)
            }
        }
        precondition(shortcuts.editing == nil && shortcuts.editingMacro == nil)
    }
}
