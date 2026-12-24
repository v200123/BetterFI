import AppKit
import UserNotifications

/// 程序坞和 Finder 重新打开 BetterFI 时，把交互交还给实际的主窗口。
@MainActor
final class BetterFIApplicationDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// 应用在前台时也能看到测试通知，不在启动阶段请求系统权限。
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    /// 遵循通知中心的横幅、历史和声音设置。
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    weak var mainWindow: NSWindow?
    /// 由应用模型持有，主窗口关闭后仍可在退出时完成日志写入。
    weak var runtimeLog: RuntimeLog?

    /// 在进程正常退出前排空已经提交的日志，避免丢失最后几条任务记录。
    func applicationWillTerminate(_ notification: Notification) {
        runtimeLog?.flush()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // 主窗口已关闭时，由 SwiftUI 按场景定义重新创建。
        !showMainWindow()
    }

    @discardableResult
    func showMainWindow() -> Bool {
        guard let window = mainWindow, window.isVisible || window.isMiniaturized else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.attachedSheet?.makeKey()
        return true
    }
}
