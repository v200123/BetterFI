import SwiftUI

/// 角色名脚本和队伍匹配共用手动队伍。保留空值，允许使用识别结果。
struct CombatTeamControl: View {
    /// 依次填写 1～4 号位，解析由战斗任务负责。
    @Binding var names: String
    /// 首页手柄开关关闭时不展示手柄布局提示。
    let controller: ControllerKeyboardLayout?

    /// 提示不同策略的队伍来源，避免把策略正文填入队伍名称。
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("手动指定队伍")
                    Text("按槽位顺序填写角色名，用逗号分隔。留空时自动识别。")
                        .font(fluentFont(12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                TextField("例如：香菱,行秋,班尼特,砂糖", text: $names)
                    .modifier(FluentFieldStyle())
                    .frame(minWidth: 180, idealWidth: 288, maxWidth: 288)
                    .accessibilityLabel("手动指定队伍")
            }
            if let controller {
                Text("手柄推荐直接选择 1～4 号位策略。使用角色名策略时，建议按实际顺序填写队伍。")
                    .font(fluentFont(12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if controller != .keyboardOnly {
                    Label("使用战技或盾奶位，请在系统控制器仿真和 BetterFI「手柄适配」中都选「仅键盘」。", systemImage: "exclamationmark.triangle")
                        .font(fluentFont(12)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(fluentFont())
    }
}
