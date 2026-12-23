import SwiftUI

/// 首页的单次进门操作和联动窗口设置。修改偏好时不会直接操作游戏。
struct GameLaunchControls: View {
    /// 和首页截图器、外部任务共用进门状态及停止入口。
    let model: GameProbeModel
    /// 使用现有的辅助功能权限，在启动后设置游戏窗口。
    @AppStorage(GameLaunchSettings.Key.enabled) private var enabled = false
    /// 保持原样、窗口或全屏。
    @AppStorage(GameLaunchSettings.Key.mode) private var mode = GameLaunchSettings.Mode.unchanged
    /// 空值跟随原神窗口所在的显示器。
    @AppStorage(GameLaunchSettings.Key.screen) private var displayID = ""
    /// 固定尺寸或自定义逻辑点。
    @AppStorage(GameLaunchSettings.Key.size) private var size = GameLaunchSettings.Size.unchanged
    /// 自定义宽度，单位为点。
    @AppStorage(GameLaunchSettings.Key.width) private var width = 1280
    /// 自定义高度，单位为点。
    @AppStorage(GameLaunchSettings.Key.height) private var height = 800
    /// 在显示器配置变化时刷新下拉选项。
    @State private var displays: [GameLaunchSettings.Display] = []
    /// 跟随 BetterFI 的浅色和深色主题。
    @Environment(\.colorScheme) private var colorScheme

    /// 安装路径和启动开关所在卡片中的独立设置组。
    var body: some View {
        let theme = FluentTheme(dark: colorScheme == .dark)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                let running = model.gameEntryState.active
                Text(entryMessage)
                    .font(fluentFont(12))
                    .foregroundStyle(theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(running ? "停止进入" : "立即进入游戏") {
                    if running { model.stopGameEntry() }
                    else { model.enterGameNow() }
                }
                .buttonStyle(FluentButtonStyle())
                .disabled(!running && model.musicStartBlockReason != nil)
            }
            Divider()
            HStack {
                Text("联动启动时调整游戏窗口")
                Spacer()
                Toggle(isOn: $enabled) { EmptyView() }
                    .toggleStyle(FluentToggleStyle()).accessibilityLabel("联动启动时调整游戏窗口")
            }
            Text("仅在 BetterFI 启动原神时生效，需已授权辅助功能。")
                .font(fluentFont(12))
                .foregroundStyle(theme.secondary)
            if enabled {
                choice("显示模式", GameLaunchSettings.Mode.allCases.map(\.rawValue), mode.rawValue) {
                    mode = GameLaunchSettings.Mode(rawValue: $0) ?? .unchanged
                }
                let current = displays.first(where: { $0.id == displayID })?.title
                choice("显示器", ["保持原样"] + displays.map(\.title),
                       displayID.isEmpty ? "保持原样" : (current ?? "所选显示器已断开")) { title in
                    displayID = displays.first(where: { $0.title == title })?.id ?? ""
                }
                if mode != .fullScreen {
                    choice("窗口尺寸（点）", GameLaunchSettings.Size.allCases.map(\.rawValue), size.rawValue) {
                        size = GameLaunchSettings.Size(rawValue: $0) ?? .unchanged
                    }
                    if size == .custom {
                        HStack(spacing: 8) {
                            Text("宽 × 高（点）")
                            Spacer()
                            dimension("窗口宽度", $width)
                            Text("×")
                            dimension("窗口高度", $height)
                        }
                    }
                    if size == .custom && size.points(width: width, height: height) == nil {
                        Text("请将宽度设为 800–7680，高度设为 450–4320，宽高比设为 1.25–3.6。")
                            .foregroundStyle(theme.caution)
                            .font(fluentFont(12))
                            .fixedSize(horizontal: false, vertical: true)
                    } else if size != .unchanged {
                        Text("尺寸包括标题栏，超出屏幕时等比例缩小。全屏时由 macOS 决定尺寸。")
                            .foregroundStyle(theme.secondary)
                            .font(fluentFont(12))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .font(fluentFont())
        .padding(16)
        .onAppear { displays = GameLaunchSettings.displays }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displays = GameLaunchSettings.displays
        }
    }

    /// 只有进门任务运行时跟随全局状态，避免其他任务覆盖上次结果。
    private var entryMessage: String {
        if model.gameEntryState == .idle { return "单次进入会按需启动原神，遇到登录或验证时请手动处理。" }
        return model.gameEntryState.active ? model.status : model.gameEntryResult
    }

    /// 下拉框与原版设置页共用 Fluent 外观和弹出层。
    private func choice(_ title: String, _ options: [String], _ value: String,
                        select: @escaping (String) -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            FluentComboBox(title: title, options: options, selection: value,
                           style: FluentButtonStyle(width: 210), select: select)
        }
    }

    /// 只接收整数，避免千位分隔符干扰编辑。
    private func dimension(_ title: String, _ value: Binding<Int>) -> some View {
        TextField(title, value: value, format: .number.grouping(.never))
            .multilineTextAlignment(.center)
            .modifier(FluentFieldStyle())
            .frame(width: 86)
            .accessibilityLabel(title)
    }
}
