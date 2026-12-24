import AppKit
import ApplicationServices

/// 隔离的辅助功能检查。子进程仅显示测试控件，不访问游戏进程、游戏偏好或主程序。
@main @MainActor
enum ControllerSchemeChecks {
    /// 启动模拟窗口，或者只对自动创建的测试进程操作。
    static func main() async throws {
        if CommandLine.arguments.count == 2 {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let panel = SettingsPanel(mode: CommandLine.arguments[1])
            app.delegate = panel
            withExtendedLifetime(panel) { app.run() }
            return
        }
        guard AXIsProcessTrusted() else {
            throw MapRouteError("离线面板检查需要在有辅助功能权限的终端运行。")
        }
        for mode in ["仅键盘", "已启用", "触控板", "已禁用", "切换失败", "失焦", "取消"] {
            try await check(mode)
        }
        print("控制方案自动选择、重复启动、触控板别名、禁用、读回失败、失焦与取消检查通过。")
    }

    /// 每个场景单独启动一个进程，避免复用旧窗口或上次操作的菜单状态。
    private static func check(_ mode: String) async throws {
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = [mode]
        let pipe = Pipe()
        child.standardOutput = pipe
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let app = AXUIElementCreateApplication(child.processIdentifier)
        for _ in 0..<50 {
            var window: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        var confirmed = 0
        let task = Task {
            try await GameControllerScheme.select(in: app, confirmed: { confirmed += 1 }, isActive: { mode != "失焦" })
        }
        if mode == "取消" { task.cancel() }
        let expected = ["仅键盘", "已启用", "触控板"].contains(mode)
        do {
            try await task.value
            guard expected && confirmed == 1 else { throw MapRouteError("意外确认了场景「\(mode)」。") }
        } catch {
            guard !expected, confirmed == 0 else { throw error }
            if mode == "取消" { precondition(error is CancellationError) }
        }
        child.terminate()
        child.waitUntilExit()
        let log = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        precondition(log.contains("selected") == ["仅键盘", "触控板", "切换失败"].contains(mode))
    }
}

/// 模拟应用菜单、游戏控制页签和系统弹出按钮。所有选择只保存在内存。
@MainActor private final class SettingsPanel: NSObject, NSApplicationDelegate {
    /// 本次检查的场景。
    private let mode: String
    /// 关闭设置后恢复到原窗口。
    private let game = NSWindow(contentRect: .init(x: -5000, y: -5000, width: 640, height: 390),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
    /// 新打开的设置窗口，用于验证窗口归属与关闭动作。
    private let settings = NSWindow(contentRect: .init(x: -5000, y: -5000, width: 480, height: 220),
                                    styleMask: [.titled, .closable], backing: .buffered, defer: false)
    /// 控制方案只在点击「游戏控制」后挂载。
    private let popup = NSPopUpButton(frame: .init(x: 10, y: 65, width: 200, height: 30))

    /// 保存本次场景，不读写系统偏好。
    init(mode: String) { self.mode = mode }

    /// 窗口不激活其他程序，不发送全局快捷键。
    func applicationDidFinishLaunching(_ notification: Notification) {
        let button = NSButton(title: "游戏控制", target: self, action: #selector(showControls))
        button.frame = CGRect(x: 10, y: 130, width: 160, height: 34)
        settings.contentView?.addSubview(button)
        settings.isReleasedWhenClosed = false
        let bar = NSMenu()
        let item = NSMenuItem()
        bar.addItem(item)
        let menu = NSMenu(title: "测试窗口")
        let open = NSMenuItem(title: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        open.target = self
        menu.addItem(open)
        item.submenu = menu
        NSApp.mainMenu = bar
        game.makeKeyAndOrderFront(nil)
    }

    /// 模拟应用响应设置菜单项。
    @objc private func showSettings() { settings.makeKeyAndOrderFront(nil) }

    /// 模拟不同的控制器仿真状态。
    @objc private func showControls() {
        popup.addItems(withTitles: ["仅键盘", mode == "触控板" ? "Keyboard and Trackpad" : "键盘和鼠标"])
        popup.selectItem(at: mode == "已启用" ? 1 : 0)
        popup.isEnabled = mode != "已禁用"
        popup.target = self
        popup.action = #selector(changed)
        settings.contentView?.addSubview(popup)
    }

    /// 模拟系统未采纳更改，验证不能只凭点击成功就开始任务。
    @objc private func changed() {
        FileHandle.standardOutput.write(Data("selected".utf8))
        if mode == "切换失败" { popup.selectItem(at: 0) }
    }
}
