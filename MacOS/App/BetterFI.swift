import AppKit
import SwiftUI

@main
struct BetterFI: App {
    // 避开旧 game-probe 窗口的恢复记录，同时保留应用身份与用户设置。
    private static let mainWindowSceneID = "betterfi-main-window"

    @NSApplicationDelegateAdaptor(BetterFIApplicationDelegate.self) private var appDelegate
    @State private var model = GameProbeModel()
    @State private var capturePreview: (id: UUID, target: PlayCoverGame.WindowTarget)?
    @Environment(\.openWindow) private var openWindow

    init() {
        FluentTheme.registerFonts()
        FluentFocusMonitor.install()
    }

    var body: some Scene {
        let mainWindow = WindowsViews.document("View/MainWindow")
        Window(FluentTitleBar.applicationTitle, id: Self.mainWindowSceneID) {
            BetterFIWindowView(
                model: model,
                openCapturePicker: { purpose in
                    openWindow(id: CaptureWindowPicker.sceneID, value: purpose)
                },
                openPickRules: { mode in
                    let purpose: PickRuleWindow.Purpose = mode == .blacklist ? .blacklist : .whitelist
                    openWindow(id: purpose.sceneID)
                },
                openMapMaskSettings: { openWindow(id: MapMaskSettingsView.sceneID) },
                openSkillCooldownRules: { openWindow(id: SkillCooldownRuleWindow.sceneID) },
                onAttachWindow: {
                    appDelegate.mainWindow = $0
                    appDelegate.runtimeLog = model.runtimeLog
                }
            )
            // 从系统设置返回后只检查当前进程，不触发新的授权请求。
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.refreshPermissions()
                model.runtimeLog.updateDay()
            }
            // 即使今天还没有新的任务消息，午夜后也应切换到新日期。
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                model.runtimeLog.updateDay()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
                model.runtimeLog.updateDay()
            }
            .onDisappear(perform: model.stopCapture)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: CGFloat(Double(mainWindow?["Width"] ?? "") ?? 1050),
                     height: CGFloat(Double(mainWindow?["Height"] ?? "") ?? 700))
        .commands {
            CommandMenu("权限") {
                Text(model.permissionStatus)
                Divider()
                Button("申请录屏权限…", action: model.requestScreenPermission)
                    .disabled(model.screenAccessGranted)
                Button("申请辅助功能权限…", action: model.requestInputPermission)
                    .disabled(model.inputAccessGranted)
                Button("重新检查权限", action: model.refreshPermissions)
                // 方便在系统设置中添加当前这份应用，避免选到同名备份。
                Button("在访达中显示当前应用") {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
            }
            CommandMenu("任务") {
                Button("停止当前任务", action: model.cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(!model.canStopTask)
            }
        }

        WindowGroup("选择捕获窗口", id: CaptureWindowPicker.sceneID, for: CaptureWindowPicker.Purpose.self) { $purpose in
            if let purpose {
                CaptureWindowPicker(purpose: purpose, model: model) { target in
                    capturePreview = (UUID(), target)
                    openWindow(id: CapturePreviewWindow.sceneID)
                }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 620, height: 410)
        .commandsRemoved()

        pickRuleScene(.blacklist)
        pickRuleScene(.whitelist)

        Window(MapMaskSettingsView.title, id: MapMaskSettingsView.sceneID) {
            MapMaskSettingsView(model: model.mapMask)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 620, height: 560)
        .commandsRemoved()

        Window(SkillCooldownRuleWindow.title, id: SkillCooldownRuleWindow.sceneID) {
            SkillCooldownRuleWindow(settings: model.skillCooldownSettings)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 560, height: 420)
        .commandsRemoved()

        Window("测试图像捕获", id: CapturePreviewWindow.sceneID) {
            if let capturePreview {
                CapturePreviewWindow(target: capturePreview.target).id(capturePreview.id)
            } else {
                ContentUnavailableView("尚未选择窗口", systemImage: "macwindow")
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 700, height: 450)
        .commandsRemoved()

        MenuBarExtra("BetterFI", systemImage: model.canStopTask ? "play.circle.fill" : "play.circle") {
            Button("显示 BetterFI") {
                if !appDelegate.showMainWindow() { openWindow(id: Self.mainWindowSceneID) }
                NSApp.activate()
            }
            Divider()
            Text(model.status)
            if model.status != model.permissionStatus { Text(model.permissionStatus) }
            Button("检查权限", action: model.refreshPermissions)
            Button("测试地图键 M", action: model.testMapKey).disabled(model.isBusy)
            Button("识别 \(model.pickPromptLabel) 提示", action: model.inspectPrompt).disabled(model.isBusy)
            Button("尝试拾取一次", action: model.pickOnce).disabled(model.isBusy)
            Divider()
            Button("停止当前任务", action: model.cancel)
                .disabled(!model.canStopTask)
        }
    }

    /// 配置窗口各自记住初次打开的尺寸和调整后的大小。
    private func pickRuleScene(_ purpose: PickRuleWindow.Purpose) -> some Scene {
        Window(purpose.title, id: purpose.sceneID) {
            PickRuleWindow(purpose: purpose, model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: purpose.width, height: purpose.height)
        .commandsRemoved()
    }
}
