import SwiftUI

/// 快速跳过开关下方的普通对白间隔。关闭快速跳过时仍可预设数值。
struct StoryAdvanceControl: View {
    /// 与剧情触发器共用配置，修改有效数值后立即保存。
    let settings: AutoStorySettings
    /// 编辑中的半截数字不回写，避免输入 500 时第一个 5 立即变为 100。
    @State private var draft: String?
    /// 回车或离开输入框时恢复规范的数字显示。
    @FocusState private var editing: Bool

    /// 关闭快速跳过后默认让玩家手动回答，也可以单独恢复自动回复。
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !settings.enabled(.quick) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("关闭快速跳过时仍自动选择回复")
                        Text(settings.allowsDialogueReplies
                             ? "对白由你推进，回复按下方的选项规则处理。"
                             : "对白和回复由你操作，保留当前选项设置。剧情简介可继续显示。")
                            .font(fluentFont(12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Toggle(isOn: Binding(get: { settings.enabled(.replyWithoutQuick) },
                                         set: { settings[.replyWithoutQuick] = String($0) })) { EmptyView() }
                        .toggleStyle(FluentToggleStyle())
                        .accessibilityLabel("关闭快速跳过时仍自动选择回复")
                }
            }
            intervalControl
        }
        .font(fluentFont())
    }

    /// 数值旁明确单位，暂停时允许预设下次开启后的推进间隔。
    private var intervalControl: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("对白推进间隔")
                Text(settings.enabled(.quick)
                     ? "手柄和键鼠共用，范围 100～60000 毫秒。语音等待和选项延迟单独生效。"
                     : "已暂停推进，间隔在重新开启快速跳过后生效。")
                    .font(fluentFont(12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            TextField("200", text: Binding(get: { draft ?? String(settings.advanceIntervalMilliseconds) },
                                           set: { text in
                draft = text
                if let value = Int(text), AutoStorySettings.advanceIntervalRange.contains(value) {
                    settings.advanceIntervalMilliseconds = value
                }
            }))
            .multilineTextAlignment(.center)
            .modifier(FluentFieldStyle(focus: $editing))
            .frame(width: 86)
            .accessibilityLabel("对白推进间隔（毫秒）")
            .onSubmit { commit() }
            .onChange(of: editing) { _, focused in if !focused { commit() } }
            Text("毫秒")
            Button("恢复默认") {
                draft = nil
                settings.advanceIntervalMilliseconds = AutoStorySettings.defaultAdvanceInterval
            }
            .buttonStyle(FluentButtonStyle())
            .help("恢复为 200 毫秒")
        }
    }

    /// 越界数字按可用范围修正，空值或非数字保留最近一次有效值。
    private func commit() {
        if let draft, let value = Int(draft) { settings.advanceIntervalMilliseconds = value }
        draft = nil
    }
}
