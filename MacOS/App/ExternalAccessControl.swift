import SwiftUI

/// 通用设置中的本机外部访问卡片。服务统一管理监听状态、访问令牌与客户端配置。
struct ExternalAccessControl: View {
    /// 所有开关和连接信息均以服务已应用的设置为准。
    let service: ExternalAccessService
    /// 与所在设置页共用的明暗主题。
    let theme: FluentTheme
    /// 编辑中的端口不影响当前连接，提交时才交给服务。
    @State private var portDraft: String?
    /// 先提示旧令牌失效的影响，再由用户确认重置。
    @State private var confirmingReset = false

    /// 三种协议共用本机地址和端口。使用普通字符串避免端口出现数字分组符。
    private var host: String { "127.0.0.1:\(service.settings.port)" }

    /// 先配置 AI 客户端，再展示其他协议、权限和共享的连接设置。
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusRow
            switchRow("MCP · AI 客户端", \.mcpEnabled) {
                hint("AI 可查询游戏状态、当前任务、七圣召唤进度和近期日志。")
            }
            if service.settings.mcpEnabled {
                mcpConnection
            }
            Divider()
            switchRow("HTTP API", \.httpEnabled) {
                endpoint("http://\(host)/api/v1/health")
            }
            switchRow("WebSocket 实时日志", \.webSocketEnabled) {
                endpoint("ws://\(host)/ws/v1/logs")
            }
            Divider()
            switchRow("允许 MCP 获取游戏截图", \.allowScreenshot) {
                hint("仅在 AI 请求时截取游戏窗口，画面可能包含 UID 和聊天内容。")
            }
            switchRow("允许控制 BetterFI", \.allowControl) {
                hint("MCP 可启动原神并自动进入游戏、启动七圣召唤或实时识别，修改并保存自动功能开关。同时允许截图后，AI 可在前台七圣牌局中逐步出牌。MCP 和 HTTP API 均可停止当前任务。")
            }
            Divider()
            portEditor
            tokenEditor
        }
        .font(fluentFont())
        .buttonStyle(FluentButtonStyle())
        .foregroundStyle(theme.text)
    }

    /// 启动失败后保留用户的协议选择，可以修改端口或直接重试。
    private var statusRow: some View {
        let retry = service.canRetry
        return HStack(spacing: 8) {
            Circle().fill(service.isRunning ? theme.accent : retry ? theme.caution : theme.disabledText)
                .frame(width: 8, height: 8).accessibilityHidden(true)
            Text(service.status).font(fluentFont(12, .semibold))
                .foregroundStyle(retry ? theme.caution : theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if retry {
                Button("重试") { service.apply(service.settings) }.fixedSize()
            }
        }
    }

    /// 直接复制可用的客户端配置，也可只复制不含令牌的地址进行手动配置。
    private var mcpConnection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Streamable HTTP").font(fluentFont(12, .semibold))
            endpoint("http://\(host)/mcp")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { copyButtons }
                VStack(alignment: .leading, spacing: 8) { copyButtons }
            }
            hint("将 Codex 配置粘贴到 config.toml，或为其他客户端复制 JSON。两种配置都含访问令牌，请勿分享。")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.hover, in: RoundedRectangle(cornerRadius: 6))
    }

    /// 宽窗口中并排排列，窄窗口中改为纵向排列。
    @ViewBuilder private var copyButtons: some View {
        Button("复制 Codex 配置") { service.copyCodexConfig() }
            .buttonStyle(FluentButtonStyle(appearance: .accent))
        Button("复制 JSON 配置") { service.copyJSONConfig() }
        Button("复制地址") { service.copyMcpURL() }
    }

    /// 只接受非特权端口，防止清空输入框时意外重启服务。
    private var validPort: Int? {
        guard let portDraft else { return service.settings.port }
        guard let port = Int(portDraft), (1024...65535).contains(port) else { return nil }
        return port
    }

    /// 端口编辑和协议开关互相独立，按回车和点应用执行同一校验。
    private var portEditor: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("本机端口")
                Spacer(minLength: 0)
                TextField("端口", text: Binding(
                    get: { portDraft ?? String(service.settings.port) },
                    set: { portDraft = $0 }
                ))
                .modifier(FluentFieldStyle())
                .frame(width: 92)
                .onSubmit(applyPort)
                Button("应用", action: applyPort)
                    .disabled(validPort == nil || validPort == service.settings.port)
            }
            if validPort == nil {
                Text("请输入 1024～65535 之间的整数。")
                    .font(fluentFont(12)).foregroundStyle(theme.caution)
            } else {
                hint("所有协议共用此端口。修改后请更新客户端的连接地址。")
            }
        }
    }

    /// 提交时合并最新的开关状态，避免覆盖编辑期间发生的权限变更。
    private func applyPort() {
        guard let port = validPort else { return }
        var settings = service.settings
        portDraft = nil
        guard port != settings.port else { return }
        settings.port = port
        service.apply(settings)
    }

    /// 令牌只显示掩码，完整内容由服务按需写入剪贴板。
    private var tokenEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("访问令牌")
            hint("所有连接都需要 Bearer 令牌，包括 WebSocket。")
            Toggle("使用本机文件保存令牌，启动时免钥匙串确认", isOn: Binding(
                get: { service.usesLocalToken },
                set: { service.setLocalToken($0) }
            ))
            .toggleStyle(FluentToggleStyle())
            hint("切换时沿用现有令牌，系统可能要求授权一次。同一账户下有文件读取权限的程序也能读取该令牌。")
            if confirmingReset {
                Text("重置后旧令牌立即失效，所有客户端都需要更新配置。")
                    .font(fluentFont(12)).foregroundStyle(theme.caution)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("取消") { confirmingReset = false }
                    Button("确认重置") {
                        confirmingReset = false
                        service.regenerateToken()
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        maskedToken
                        Spacer(minLength: 8)
                        tokenButtons
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        maskedToken
                        tokenButtons
                    }
                }
            }
        }
    }

    /// 使用等宽字体，便于对照令牌末尾。
    private var maskedToken: some View {
        Text(verbatim: service.maskedToken).font(.system(size: 12, design: .monospaced))
    }

    /// 点击重置仅切换到确认提示。
    private var tokenButtons: some View {
        HStack(spacing: 8) {
            Button("复制令牌") { service.copyToken() }
            Button("重置令牌") { confirmingReset = true }
        }
    }

    /// 开关只提交对应字段，说明文字在窄窗口中可换行。
    private func switchRow<Detail: View>(_ title: String, _ key: WritableKeyPath<ExternalAccessSettings, Bool>,
                                         @ViewBuilder detail: () -> Detail) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                detail()
            }
            Spacer(minLength: 0)
            Toggle(isOn: Binding(get: { service.settings[keyPath: key] }, set: { enabled in
                var settings = service.settings
                settings[keyPath: key] = enabled
                service.apply(settings)
            })) { EmptyView() }
            .toggleStyle(FluentToggleStyle())
            .accessibilityLabel(title)
        }
    }

    /// 连接地址以纯文本展示，便于选中复制，不会误触打开浏览器。
    private func endpoint(_ url: String) -> some View {
        Text(verbatim: url).font(.system(size: 12, design: .monospaced))
            .foregroundStyle(theme.secondary).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 与其他通用设置保持相同的说明文字字号及间距。
    private func hint(_ text: String) -> some View {
        Text(text).font(fluentFont(12)).foregroundStyle(theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
