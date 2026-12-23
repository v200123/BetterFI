import SwiftUI

/// 七圣卡片中的两种 AI 求助方式。本机模型独立运行，不要求用户另开外部访问服务。
struct TcgRecoveryControl: View {
    /// 任务退出后仍保留本机端口和模型名称。
    @Bindable var session: TcgRecoverySession
    /// 已开始的对局锁定本机模型设置。
    let running: Bool
    /// 只在 MCP 与两项授权都生效时提示客户端可以值守。
    let mcpReady: Bool

    /// 普通对局无需展开设置。状态摘要指出当前是否有客户端或本机模型参与。
    private var summary: String {
        if session.monitoring { return "MCP 值守中" }
        if session.localEnabled { return session.localConfigured ? "本机模型已启用" : "请补全模型设置" }
        return mcpReady ? "等待 MCP 客户端" : "未启用"
    }

    /// 明示图片范围、可触发的操作及值守条件。
    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                hint("持续卡在阵亡替补、技能详情或手牌界面时，AI 可协助选人或返回棋盘。每次只取一帧，遮盖右下角 UID 区域。画面仍可能包含聊天内容。")
                Text("通过 MCP 逐步出牌")
                hint("开启 MCP、截图和控制权限，在原神中进入牌局。让 AI 调用 get_bgi_tcg_board 看牌、step_bgi_tcg 逐步操作。保持原神在前台，无需启动自动对局。")
                Text("通过 MCP 值守自动对局")
                if mcpReady {
                    hint("让连接的 AI 在本局循环调用 wait_bgi_tcg_recovery，收到求助后用 resolve_bgi_tcg_recovery 回复。")
                } else {
                    hint("请在「设置 → 本机外部访问服务」开启 MCP、游戏截图和控制权限，再让 AI 值守本局。")
                }
                Divider()
                Toggle("自动请求本机视觉模型", isOn: $session.localEnabled)
                    .toggleStyle(FluentToggleStyle())
                    .disabled(running)
                if session.localEnabled {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { fields }
                        VStack(alignment: .leading, spacing: 8) { fields }
                    }
                    .disabled(running)
                    if !session.localConfigured {
                        hint("请输入 1024 到 65535 之间的端口和模型名称。配置完成前只使用原有识别。")
                    }
                    hint("仅连接本机 127.0.0.1 的 /v1/chat/completions。请先启动受信任、支持图片且无需密钥的模型服务。无回复时继续本地识别。")
                }
            }
            .padding(.top, 8)
        } label: {
            HStack {
                Text("AI 逐步出牌与辅助脱困")
                Spacer(minLength: 8)
                Text(summary).font(fluentFont(12)).foregroundStyle(.secondary)
            }
        }
    }

    /// 允许输入服务显示的完整模型名，端口不会随系统区域设置添加分隔符。
    @ViewBuilder private var fields: some View {
        TextField("端口", text: $session.localPort)
            .modifier(FluentFieldStyle()).frame(width: 88)
        TextField("模型名称", text: $session.localModel)
            .modifier(FluentFieldStyle()).frame(minWidth: 130)
    }

    /// 与七圣已有说明文字保持相同字号及换行方式。
    private func hint(_ text: String) -> some View {
        Text(text).font(fluentFont(12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
