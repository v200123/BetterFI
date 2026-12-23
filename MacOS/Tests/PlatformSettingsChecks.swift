import Foundation

/// 与 XamlElement.swift 独立编译，使用可执行文件旁的 WindowsUI 资源，不启动主程序或访问用户配置。
@main
@MainActor
enum PlatformSettingsChecks {
    /// 连同标题、模板和菜单检查整棵控件树，避免只删开关却留下说明或测试按钮。
    private static func nodes(_ element: XamlElement) -> [XamlElement] {
        [element] + element.children.flatMap(nodes)
    }

    /// 验证按平台过滤后的页面，以及真正由 Mac 版提供的同类功能。
    static func main() {
        let pages = ["HomePage", "CommonSettingsPage", "NotificationSettingsPage",
                     "KeyBindingsSettingsPage", "TriggerSettingsPage", "TaskSettingsPage"]
        let controls = pages.flatMap { page in
            nodes(WindowsViews.document("View/Pages/" + page)!)
        }
        let bindings = Set(controls.flatMap { $0.attributes.values.compactMap(XamlElement.binding) })
        let removed: Set<String> = [
            "OpenCloudWebInstanceWindowCommand", "OpenChildSessionWindowCommand", "CloudWebPreviewImageSource",
            "Config.AutoFixWin11BitBlt", "OpenHardwareAccelerationSettingsCommand", "Config.CommonConfig.ExitToTray",
            "Config.GenshinStartConfig.GenshinStartArgs", "Config.GenshinStartConfig.StartGameWithCmd",
            "Config.GenshinStartConfig.AutoDisableGenshinHdrEnabled", "Config.GenshinStartConfig.RecordGameTimeEnabled",
            "Config.OtherConfig.WindowClassDetectPreferred", "Config.OtherConfig.RestoreFocusOnLostEnabled",
            "Config.OtherConfig.SuppressWindowsNotificationsDuringSoloTask", "Config.DisableInputMonitor",
            "Config.WgcMinUpdateIntervalMs", "Config.WgcV2UseCpuConvert", "Config.AutoMusicGameConfig.UseCapturePipeline",
            "Config.NotificationConfig.WindowsUwpNotificationEnabled", "TestWindowsUwpNotificationCommand",
            "FetchFromRegistryCommand", "SelectedRegistrySource", "Config.AutoSkipConfig.RunBackgroundEnabled",
            "Config.AutoSkipConfig.BringGameToFrontAfterBackgroundDialogEnabled", "Config.AutoSkipConfig.PictureInPictureEnabled",
            "Config.ExternalAccessConfig.McpEnabled", "CopyExternalAccessTokenCommand"
        ]
        precondition(bindings.isDisjoint(with: removed), "残留 Windows 设置 \(bindings.intersection(removed))")
        let labels = controls.compactMap { XamlElement.display($0["Text"] ?? $0["Content"]) }
        for text in ["Windows", "WGC", "BitBlt", "注册表", "系统托盘", "桌面分身", "云原神", "失去焦点自动恢复"] {
            precondition(!labels.contains { $0.contains(text) }, "残留 Windows 提示 \(text)")
        }
        let retained: Set<String> = [
            "ChangeBannerImageCommand", "StartTriggerCommand", "Config.TriggerInterval", "StartCaptureTestCommand",
            "ManualPickWindowCommand", "Config.GenshinStartConfig.LinkedStartEnabled", "DetectGenshinInstallPathCommand",
            "Config.GenshinStartConfig.AutoEnterGameEnabled",
            "Config.MaskWindowConfig.MaskEnabled", "Config.MaskWindowConfig.ShowStatus", "Config.MaskWindowConfig.ShowLogBox",
            "Config.CommonConfig.ScreenshotEnabled", "Config.NotificationConfig.WebhookEnabled",
            "Config.AutoSkipConfig.QuicklySkipConversationsEnabled", "Config.OtherConfig.ServerTimeZoneOffset"
        ]
        precondition(retained.isSubset(of: bindings), "意外移除设置 \(retained.subtracting(bindings))")

        // 外部服务保留原卡头与图标，只允许一个原生内容区，其他原生入口也应保留。
        for name in ["ExternalAccessControl", "ControllerSettingsControl", "ControllerModeControl",
                     "StoryAdvanceControl", "TcgOfflineControls"] {
            precondition(controls.filter { $0.qualifiedName == "macOS:" + name }.count == 1, name)
        }
        let card = controls.first { $0.name == "CardExpander" && $0.content.first?.name == "ExternalAccessControl" }!
        precondition(card.content.count == 1 && card["Icon"] != nil && card["ContentPadding"] == "16")
        let title = nodes(card.property("Header")!).compactMap { XamlElement.display($0["Text"]) }
        precondition(title == ["本机外部访问服务", "仅限本机，支持 AI 客户端通过 MCP 连接"])
        print("Mac 设置页检查通过，Windows 专属项已移除，外部访问服务和原生入口均保留。")
    }
}
