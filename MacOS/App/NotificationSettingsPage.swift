import CoreImage.CIFilterBuiltins
import SwiftUI

/// Mac 通知页复用现有的导航、主题和滚动容器。
struct NotificationSettingsPage: View {
    /// 与所有任务共用的通知服务。
    @Bindable var service: NotificationService
    /// 当前应用主题。
    let theme: FluentTheme
    /// 编辑和预览系统通知权限。
    @Environment(\.scenePhase) private var phase

    /// 先选择接收方式和事件，再按需打开通道。
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            section("通知方式") {
                HStack {
                    Toggle("macOS 通知中心", isOn: Binding(get: { service.settings.local }, set: { enabled in
                        if enabled { Task { await service.local(test: false) } }
                        else { service.settings.local = false }
                    }))
                    .toggleStyle(.switch)
                    Spacer()
                    if service.localDenied {
                        Button("打开系统设置") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    Button("测试系统通知") { Task { await service.local(test: true) } }
                }
                if let message = service.messages["local"], !message.isEmpty {
                    Text(message).font(fluentFont(12)).foregroundStyle(service.failed.contains("local") ? theme.caution : theme.secondary)
                }
                Divider()
                option("附带游戏截图", $service.settings.images, "仅向支持图片的远程通道发送，测试时同样生效。只截取原神窗口并遮挡 UID，聊天内容可能仍可见。取图失败时只发文字。")
                option("允许地图脚本发送通知", $service.settings.scripts, "脚本可自定义文字，每分钟最多 5 条。仅在信任所运行的脚本时开启。")
                option("配置组结束时附带摘要", $service.settings.summary, "在配置组结束通知中附上完成次数和总耗时。")
            }
            section("订阅事件") {
                HStack {
                    Text(service.settings.selected.isEmpty ? "接收全部事件" : "已选 \(service.settings.selected.count) 项")
                        .foregroundStyle(theme.secondary)
                    Spacer()
                    Link("事件文档", destination: URL(string: "https://www.bettergi.com/dev/webhook.html#%E4%BA%8B%E4%BB%B6%E5%88%97%E8%A1%A8")!)
                    Button("全选") { service.settings.selected = Set(NotificationService.events.map { $0.0 }) }
                    Button("清空") { service.settings.selected = [] }.disabled(service.settings.selected.isEmpty)
                }
                LazyVGrid(columns: [.init(.adaptive(minimum: 156), alignment: .leading)], alignment: .leading, spacing: 10) {
                    ForEach(NotificationService.events, id: \.0) { code, label in
                        Toggle(label, isOn: subscription(code)).toggleStyle(.checkbox)
                            .disabled(code.hasPrefix("js.") && !service.settings.scripts)
                            .help(code)
                    }
                }
                Text("不勾选时接收全部事件。关闭脚本通知后，脚本消息和错误均不会发送。")
                    .font(fluentFont(12)).foregroundStyle(theme.secondary)
            }
            HStack {
                Text("远程通知").font(fluentFont(15, .semibold))
                Spacer()
                Text("已启用 \(service.settings.enabled.count) 个通道").foregroundStyle(theme.secondary)
            }.padding(.top, 6)
            Text("展开通道填写参数，保存到本机后再开启。凭据文件未加密，同一账户下有读取权限的程序可以访问。测试将使用当前填写的参数发送一条真实消息，只发给该通道。")
                .font(fluentFont(12)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(NotificationChannel.all) { channel in
                NotificationChannelEditor(service: service, channel: channel, theme: theme)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 32)
        .font(fluentFont()).foregroundStyle(theme.text)
        .buttonStyle(FluentButtonStyle())
        .task { await service.refreshLocal() }
        .onChange(of: phase) { _, value in if value == .active { Task { await service.refreshLocal() } } }
    }

    /// 事件白名单。清空后恢复接收全部事件。
    private func subscription(_ code: String) -> Binding<Bool> {
        Binding(get: { service.settings.selected.contains(code) }, set: {
            if $0 { service.settings.selected.insert(code) }
            else { service.settings.selected.remove(code) }
        })
    }

    /// 为同组通用设置提供一致的间距。
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(fluentFont(15, .semibold))
            content()
        }
        .padding(16).background(theme.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.stroke))
    }

    /// 同时展示开关与适用范围。
    private func option(_ title: String, _ value: Binding<Bool>, _ detail: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(detail).font(fluentFont(12)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch)
        }
    }
}

/// 通道编辑器保留草稿，显示测试结果和待确认的绑定。
private struct NotificationChannelEditor: View {
    /// 通道数据及异步操作。
    let service: NotificationService
    /// 当前通道的参数定义。
    let channel: NotificationChannel
    /// 主窗口配色。
    let theme: FluentTheme
    /// 只在打开编辑器时请求读取本机文件。
    @State private var expanded = false
    /// 删除前要求明确确认。
    @State private var deleting = false
    /// Discord 目录只用于选取目标。
    @State private var guild = ""
    /// 在大服务器中缩小显示范围。
    @State private var search = ""
    /// 当前通道的配置键。
    private var id: String { channel.id }
    /// 草稿优先于已保存值。
    private var values: NotificationFields { service.drafts[id] ?? service.saved[id] ?? channel.defaults }
    /// 未加载时禁止编辑，避免误覆盖。
    private var locked: Bool { service.settings.saved.contains(id) && service.saved[id] == nil }
    /// 测试和保存期间禁用重复提交。
    private var running: Bool { service.manual[id] != nil || service.busy.contains(id) }

    /// 收起后仍显示发送结果和通道开关。
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").frame(width: 12)
                        Text(channel.name).font(fluentFont(14, .semibold))
                        if channel.images { Image(systemName: "photo").help("支持附带截图").foregroundStyle(theme.secondary) }
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if running || service.isSending(id) { ProgressView().controlSize(.small) }
                if channel.cleaned(values) != (service.saved[id] ?? channel.defaults) {
                    Text("未保存").font(fluentFont(12)).foregroundStyle(theme.caution)
                }
                Toggle("启用\(channel.name)", isOn: Binding(get: { service.settings.enabled.contains(id) },
                                                          set: { service.setEnabled($0, id: id) }))
                    .toggleStyle(.switch).labelsHidden()
                    .disabled(!service.settings.saved.contains(id))
                    .help(service.settings.saved.contains(id) ? "使用已保存配置自动推送" : "请先保存配置")
            }
            if let message = service.messages[id] {
                Text(message).font(fluentFont(12)).foregroundStyle(service.failed.contains(id) ? theme.caution : theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if expanded {
                Divider()
                if locked {
                    if !running {
                        HStack {
                            Button("重新读取本机文件") { Task { await service.load(channel) } }
                            Button("清除配置") { deleting = true }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        guide
                        ForEach(channel.fields.filter { $0.visible(in: values) }) { field in
                            LabeledContent {
                                editor(field).frame(maxWidth: .infinity, alignment: .leading)
                            } label: {
                                Text(field.label).frame(width: 120, alignment: .leading)
                            }
                        }
                        bindingControls
                    }.disabled(running)
                    if id == "WechatClawbot", let text = service.qr, let image = qrImage(text) {
                        Image(decorative: image, scale: 1).interpolation(.none).resizable()
                            .frame(width: 170, height: 170).padding(10).background(.white)
                    }
                    if let code = service.codes[id] { Text(code).font(.title2.monospaced()).textSelection(.enabled) }
                    controls
                }
            }
        }
        .padding(14).background(theme.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.stroke))
        .task(id: expanded) { if expanded { await service.load(channel) } }
        .confirmationDialog("清除\(channel.name)的配置并关闭此通道？", isPresented: $deleting) {
            Button("清除配置", role: .destructive) { Task { await service.save(channel, clear: true) } }
            Button("取消", role: .cancel) { }
        }
    }

    /// 通道特有的设置提示。
    @ViewBuilder private var guide: some View {
        let detail = switch id {
        case "Discord" where values["DiscordNotificationMode"] == "Bot": "频道和私信目标可同时填写，多个 ID 用英文逗号分隔。"
        case "Feishu": "纯文字只需 Webhook。附图还需要具备上传图片权限的 App ID 和 App Secret。"
        case "OneBot": "请至少填写一个接收人。填写用户和群 ID 时会分别发送。"
        case "QQ": "输入机器人凭据后可绑定好友或群。更换机器人时需重新绑定。"
        case "Bark": "多个设备密钥可用英文逗号分隔。自定义密文由服务端解释。"
        case "WechatClawbot": values["WechatClawbotToUserId"] == nil ? "用微信扫码后，将验证码发送给机器人。" : "已绑定微信，可测试或重新扫码。"
        case "WebSocket": "每次推送建立一次连接，写入一条 JSON 消息后关闭。"
        default: ""
        }
        if !detail.isEmpty { Text(detail).font(fluentFont(12)).foregroundStyle(theme.secondary) }
    }

    /// 生成扫码图片的过程不向外部网站提交登录链接。
    private func qrImage(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let image = filter.outputImage else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }

    /// 通过用户明确操作启动机器人绑定。
    @ViewBuilder private var bindingControls: some View {
        if id == "Discord", values["DiscordNotificationMode"] == "Bot" {
            discordEditor
        } else if id == "QQ" {
            HStack {
                Button("绑定好友") { Task { await service.perform(channel, action: "bindUser") } }
                Button("绑定群") { Task { await service.perform(channel, action: "bindGroup") } }
            }
        } else if id == "WechatClawbot" {
            Button("扫码绑定微信") { Task { await service.perform(channel, action: "bindWechat") } }
        }
    }

    /// 用户明确点击后才读取服务器或目标清单，保留直接填写 ID 的途径。
    private var discordEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("读取服务器") {
                    guild = ""
                    Task { await service.perform(channel, action: "guilds") }
                }
                if !service.discordGuilds.isEmpty {
                    Picker("服务器", selection: $guild) {
                        Text("选择服务器").tag("")
                        ForEach(service.discordGuilds.keys.sorted(), id: \.self) { key in
                            Text(service.discordGuilds[key] ?? key).tag(key)
                        }
                    }.labelsHidden().onChange(of: guild) { _, _ in service.resetDiscord(keepGuilds: true) }
                }
            }
            if !guild.isEmpty {
                HStack {
                    Button("读取频道") { Task { await service.perform(channel, action: "channels", guild: guild) } }
                    Button("读取成员") { Task { await service.perform(channel, action: "members", guild: guild) } }
                }
            }
            if !service.discordTargets.isEmpty, let field = channel.fields.first(where: { $0.id == service.discordKey }) {
                TextField("按名称或 ID 搜索", text: $search).textFieldStyle(.roundedBorder)
                let target = binding(field)
                let filtered = service.discordTargets.keys.filter {
                    search.isEmpty || $0.contains(search) || service.discordTargets[$0]?.localizedCaseInsensitiveContains(search) == true
                }.sorted()
                ForEach(filtered.prefix(10), id: \.self) { key in
                    Toggle((service.discordTargets[key] ?? "") + " · " + key, isOn: membership(target, key)).toggleStyle(.checkbox)
                }
                if filtered.count > 10 { Text("仅显示前 10 项，输入名称或 ID 可继续筛选。").foregroundStyle(theme.secondary) }
            }
        }
    }

    /// 多选项目与手动填写的英文逗号列表保持同步。
    private func membership(_ value: Binding<String>, _ key: String) -> Binding<Bool> {
        func list() -> [String] { value.wrappedValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        return Binding(get: { list().contains(key) }, set: { checked in
            var selected = list().filter { $0 != key }
            if checked { selected.append(key) }
            value.wrappedValue = selected.joined(separator: ",")
        })
    }

    /// 保存、试发和删除互相独立。
    private var controls: some View {
        HStack {
            if service.manual[id] != nil {
                Button("取消操作") { service.cancel(id) }
            } else {
                Button("保存") { Task { await service.save(channel) } }.buttonStyle(FluentButtonStyle(appearance: .accent))
                Button("发送测试") { Task { await service.perform(channel) } }
                Button("撤销修改") {
                    if id == "Discord" { guild = ""; service.resetDiscord() }
                    service.drafts[id] = service.saved[id]
                }
                Spacer()
                if service.saved[id] != nil { Button("清除配置") { deleting = true } }
            }
        }.disabled(service.busy.contains(id))
    }

    /// 直接编辑通道草稿，更换 QQ 机器人时使旧接收人失效。
    private func binding(_ field: NotificationChannel.Field) -> Binding<String> {
        Binding(get: { values[field.id] ?? field.initial }, set: { text in
            var fields = values
            if ["QqAppId", "QqClientSecret"].contains(field.id), fields[field.id] != text {
                fields["QqOpenId"] = ""
                fields["QqGroupOpenId"] = ""
            }
            if field.id == "DiscordBotToken", fields[field.id] != text {
                guild = ""
                service.resetDiscord()
            }
            fields[field.id] = text
            service.drafts[id] = fields
        })
    }

    /// 对代理、枚举、多目标和敏感值使用对应的原生控件。
    @ViewBuilder private func editor(_ field: NotificationChannel.Field) -> some View {
        let value = binding(field)
        let prompt = field.required ? field.label : "选填"
        if field.id == "XxtuiChannels" {
            LazyVGrid(columns: [.init(.adaptive(minimum: 130), alignment: .leading)], spacing: 8) {
                ForEach(NotificationChannel.xxtui, id: \.self) { name in
                    Toggle(name, isOn: membership(value, name)).toggleStyle(.checkbox).font(fluentFont(11))
                }
            }
        } else if case .choices(let options) = field.kind {
            Picker(field.label, selection: value) {
                ForEach(options, id: \.self) { option in
                    Text(["1": "是", "0": "否", "true": "是", "false": "否"][option] ?? option).tag(option)
                }
            }.labelsHidden().frame(maxWidth: 220)
        } else if field.concealed {
            SecureField(prompt, text: value).textFieldStyle(.roundedBorder)
        } else {
            TextField(prompt, text: value).textFieldStyle(.roundedBorder)
        }
    }
}
