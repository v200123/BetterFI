import SwiftUI

/// 手柄使用视野内的敌人血条判断战斗结束，无需键鼠的转向、编队和复苏控制。
struct ControllerFightOptions: View {
    /// 与键鼠模式共用可执行的开关，不改写其他键鼠设置。
    @Bindable var settings: AutoFightSettings

    /// 手柄拾取开关由全局手柄设置统一管理。
    let pickEnabled: Bool

    /// 自动战斗卡片的手柄专用选项。
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Divider()
            option("自动检测战斗结束", isOn: $settings.detectFinish)
            if settings.detectFinish {
                Text("看到敌人后，血条连续消失时将结束战斗。敌人离开视野也可能触发，请保持镜头朝向目标。")
                    .foregroundStyle(.secondary).font(fluentFont(12)).fixedSize(horizontal: false, vertical: true)
                number(.initialBlock)
                option("更快触发战斗结束检查", isOn: $settings[AutoFightConfiguration.Toggle.fastCheck])
                if settings[AutoFightConfiguration.Toggle.fastCheck] {
                    TextField("检查间隔（秒）或角色名，多项用分号分隔", text: $settings[AutoFightConfiguration.Text.fastCheck])
                        .modifier(FluentFieldStyle())
                        .accessibilityLabel("更快触发战斗结束检查参数")
                }
            }
            Divider()
            HStack {
                Text("优先释放盾奶位战技")
                Spacer(minLength: 8)
                let slot: AutoFightConfiguration.Text = .guardian
                FluentComboBox(title: "盾奶位角色", options: ["关闭", "1", "2", "3", "4"],
                               selection: settings[slot], placeholder: "关闭", style: FluentButtonStyle()) {
                    settings[slot] = $0 == "关闭" ? "" : $0
                }
                .frame(width: 120)
            }
            if !settings[AutoFightConfiguration.Text.guardian].isEmpty {
                option("长按盾奶位战技", isOn: $settings[.guardianHold])
                option("跳过盾奶位的策略动作", isOn: $settings[.guardianSkip])
            }
            option("显示识别到的敌人血条位置", isOn: $settings[.drawRecognition])
            option("战斗结束后拾取身边物品", isOn: $settings[.pickup])
                .disabled(!pickEnabled)
            if !pickEnabled {
                Text("请在「手柄适配」中开启「手柄拾取」。")
                    .font(fluentFont(12)).foregroundStyle(.secondary)
            }
            HStack {
                Text("自动战斗超时（秒）")
                Spacer(minLength: 8)
                TextField("自动战斗超时（秒）", value: $settings.timeout, format: .number.grouping(.never))
                    .multilineTextAlignment(.center)
                    .modifier(FluentFieldStyle())
                    .frame(width: 120)
            }
        }
        .font(fluentFont())
        .padding(.leading, 16).padding(.trailing, 52).padding(.bottom, 16)
    }

    /// 开关沿用原版左侧标题、右侧控件的排列。
    private func option(_ title: String, isOn binding: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            Toggle(isOn: binding) { EmptyView() }
                .toggleStyle(FluentToggleStyle())
                .accessibilityLabel(title)
        }
    }

    /// 数值单位和范围沿用键鼠的战斗设置。
    private func number(_ key: AutoFightConfiguration.Number) -> some View {
        HStack {
            Text(key.details.title)
            Spacer(minLength: 8)
            TextField(key.details.title, value: $settings[key], format: .number.grouping(.never))
                .multilineTextAlignment(.center)
                .modifier(FluentFieldStyle())
                .frame(width: 120)
        }
    }
}
