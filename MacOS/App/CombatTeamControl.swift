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
            HStack(spacing: 8) {
                Text("手动指定队伍")
                Spacer(minLength: 0)
                TextField("例如：香菱,行秋,班尼特,砂糖", text: $names)
                    .modifier(FluentFieldStyle())
                    .frame(minWidth: 180, idealWidth: 288, maxWidth: 288)
                    .accessibilityLabel("手动指定队伍")
            }
            // 说明占满整行，窄窗口也能保留输入框的可用宽度。
            Text(controller == nil ? "按槽位顺序填写角色名，用逗号分隔。留空时自动识别。"
                 : "数字槽位策略可留空。使用角色名或按队伍匹配时，建议按槽位顺序填写，用逗号分隔。")
                .font(fluentFont(12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let controller {
                Text(controller.usesMouseLook
                     ? "手柄战斗使用「键盘和鼠标」。鼠标左键释放战技，移动鼠标控制右摇杆。"
                     : "手柄战斗使用「仅键盘」。按 R 释放战技，需手动调整镜头。")
                    .font(fluentFont(12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(fluentFont())
    }
}
