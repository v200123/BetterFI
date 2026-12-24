import SwiftUI

/// 通用功能设置中的手柄适配。设置输入方式不会启动或停止对应任务。
struct ControllerSettingsControl: View {
    /// 关闭首页总开关时仍展示已保存的映射与分项偏好。
    let modeEnabled: Bool
    /// 剧情、拾取和七圣共用的 macOS 控制方案。
    @Binding var layout: ControllerKeyboardLayout
    /// 在指定的手柄自动任务启动时，允许同步游戏和 BetterFI 的控制方案。
    @Binding var autoSwitchControllerLayout: Bool
    /// 剧情、邀约和七圣共用的游戏确认键，与键盘方案无关。
    @Binding var confirm: String
    /// 保留原有的剧情和拾取两个独立偏好。
    @Binding var storyEnabled: Bool
    /// 使用蓝色 X 提示和手柄拾取名单。
    @Binding var pickEnabled: Bool
    /// 兑换任务使用游戏给出的面键提示。
    @Binding var redeemEnabled: Bool
    /// 独立任务运行时锁定控制方案。
    let locked: Bool

    /// 即使实时任务关闭，七圣玩家也能查看和修改映射与确认键。
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !modeEnabled {
                Text("首页的「手柄模式」已关闭。这里的设置会保留，开启后生效。")
                    .font(fluentFont(12, .semibold)).fixedSize(horizontal: false, vertical: true)
            }
            label("macOS 控制方案", "在「原神 → 设置 → 游戏控制」中开启控制器仿真。手动切换时，请在两边选择相同的方案。")
            ControllerLayoutPicker(layout: $layout).disabled(locked)
            inputSwitch("自动任务使用键盘和鼠标",
                        "启动手柄自动战斗、一条龙或全自动手柄跑图时，通过辅助功能将原神「游戏控制」和 BetterFI 同步为「键盘和鼠标」。任务结束后保留此方案。关闭后沿用手动选择。",
                        $autoSwitchControllerLayout)
                .disabled(locked)
            Divider()
            HStack(spacing: 16) {
                label("原神手柄确认键", "按游戏里的确认提示选择，适用于剧情、邀约和七圣召唤。")
                Spacer(minLength: 0)
                ForEach(["A", "B"], id: \.self) { button in
                    Toggle(button, isOn: Binding(get: { confirm == button }, set: { if $0 { confirm = button } }))
                        .toggleStyle(FluentToggleStyle(shape: .radio))
                        .accessibilityLabel("手柄确认键 \(button)")
                        .disabled(locked)
                }
            }
            if locked {
                Text("任务结束或停止录制后，可更改控制方案、自动切换和确认键。")
                    .font(fluentFont(12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            inputSwitch("剧情手柄模式", "自动剧情和自动邀约使用手柄提示和按键。", $storyEnabled)
            inputSwitch("手柄拾取", "只识别蓝色 X 提示，拾取名单内的物品。", $pickEnabled)
            inputSwitch("兑换码手柄模式", "在兑换窗口选择派蒙菜单的打开方式。识别到面键提示时按上方方案操作。", $redeemEnabled)
                .disabled(locked)
        }
        .font(fluentFont())
        .disabled(!modeEnabled)
    }

    /// 窄窗口下允许说明文字换行，保留右侧开关的宽度。
    private func label(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            Text(detail).font(fluentFont(12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 各功能独立切换，不修改实时触发页的任务开关。
    private func inputSwitch(_ title: String, _ hint: String, _ enabled: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            label(title, hint)
            Spacer(minLength: 0)
            Toggle(isOn: enabled) { EmptyView() }
                .toggleStyle(FluentToggleStyle())
                .accessibilityLabel(title)
        }
    }
}

extension ControllerKeyboardLayout {
    /// 设置表与路线仓库共用右扳机的显示名称，鼠标左键在窄列中简称左键。
    var rightTriggerLabel: String {
        switch rightTrigger {
        case .key: "R"
        case .leftMouse: "左键"
        }
    }
}

/// 两套方案使用同一组列，预览直接读取手柄发键表。
struct ControllerLayoutPicker: View {
    /// 仅保存 BetterFI 的选择，不修改原神或系统设置。
    @Binding var layout: ControllerKeyboardLayout
    /// 表头和键名始终按相同的手柄按键顺序排列。
    static let buttons: [PlayCoverGame.EmulatedControllerButton] = [.south, .east, .west, .north, .leftShoulder, .rightShoulder]

    /// 同一行的键盘按键和鼠标扳机使用相同的对齐和选择状态。
    private func keyCell(_ key: String, for choice: ControllerKeyboardLayout) -> some View {
        Text(key)
            .font(fluentFont(13, .semibold))
            .frame(minWidth: 26, maxWidth: .infinity, minHeight: 26)
            .background(layout == choice ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 4))
    }

    /// 单选行显示对应的实际按键，切换后立即标出当前方案。
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Grid(horizontalSpacing: 5, verticalSpacing: 4) {
                GridRow {
                    Text("手柄按键").gridColumnAlignment(.leading)
                    ForEach(Self.buttons, id: \.self) { Text($0.rawValue) }
                    Text("RT")
                }
                .font(fluentFont(12, .semibold)).foregroundStyle(.secondary)
                ForEach(ControllerKeyboardLayout.allCases, id: \.self) { choice in
                    GridRow {
                        Toggle(choice.title, isOn: Binding(get: { layout == choice }, set: { if $0 { layout = choice } }))
                            .toggleStyle(FluentToggleStyle(shape: .radio))
                            .fixedSize()
                        ForEach(Self.buttons, id: \.self) { button in
                            let key = button.key(for: choice).name
                            keyCell(key, for: choice)
                                .accessibilityLabel("手柄 \(button.rawValue) 对应键盘 \(key)")
                        }
                        keyCell(choice.rightTriggerLabel, for: choice)
                            .accessibilityLabel(choice.usesMouseLook ? "手柄 RT 对应鼠标左键" : "手柄 RT 对应键盘 R")
                    }
                }
            }
            Text("方向键控制十字键，WASD 控制左摇杆。「键盘和鼠标」方案用鼠标左键触发 RT，移动鼠标控制右摇杆。")
                .font(fluentFont(12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 首页始终可见的输入总开关，沿用截图器卡片的间距、图标和主题色。
struct ControllerModeControl: View {
    /// 与通用设置和实时任务共用主模型中的状态。
    @Binding var enabled: Bool
    /// 已经保存的 macOS 仿真方案，仅在开启时显示。
    let layout: ControllerKeyboardLayout
    /// 独立任务使用启动时的输入配置，结束后才允许切换。
    let locked: Bool
    /// 首页当前使用的明暗主题。
    let theme: FluentTheme

    /// 说明总开关的作用范围，避免把它误认为游戏内的控制方式设置。
    private var detail: String {
        if locked { return "当前任务结束或停止录制后可切换输入方式。" }
        if enabled { return "控制方案为「\(layout.title)」。可在「设置 → 通用功能设置 → 手柄适配」调整。" }
        return "沿用原有的点按和键鼠操作。在原神中选择手柄后再开启。"
    }

    /// 说明在小窗口中可换行，开关保持在卡片右侧。
    var body: some View {
        FluentCard(expanded: nil, hasIcon: true, contentPadding: EdgeInsets(),
                   fill: nil, outline: theme.stroke, lineWidth: 1, cornerRadius: 6,
                   disabledFill: theme.controlDisabled, disabledOutline: theme.controlStroke) {
            FluentIcon(symbol: "XboxController24", size: 24)
        } header: {
            VStack(alignment: .leading, spacing: 4) {
                Text("手柄模式")
                Text(detail).font(fluentFont(12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } contents: {
            Toggle(isOn: $enabled) { EmptyView() }
                .toggleStyle(FluentToggleStyle())
                .accessibilityLabel("手柄模式")
                .disabled(locked)
        }
        .font(fluentFont())
    }
}
