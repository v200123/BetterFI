import Foundation

/// 通知设置的文本表单。字段名与共享的 NotificationConfig 一致。
typealias NotificationFields = [String: String]

/// 设置页和发送前使用同一份通道定义，避免隐藏项影响另一个模式。
struct NotificationChannel: Identifiable, Sendable {
    /// 送往本地进程的固定通道标识。
    let id: String
    /// 在设置中显示的名称。
    let name: String
    /// 是否支持游戏截图。
    let images: Bool
    /// 需要编辑的参数。
    let fields: [Field]

    /// 单项设置及其控件类型。
    struct Field: Identifiable, Sendable {
        /// 对应的配置键。
        let id: String
        /// 字段标题。
        let label: String
        /// 空值是否禁止保存。
        let required: Bool
        /// 默认显示值。
        let initial: String
        /// 保密字段、地址或有限选项。
        let kind: Kind
        /// 可选的控件类型。
        enum Kind: Sendable {
            case text, secret, http, socket, proxy, email, choices([String])
        }

        /// 按照表单的显示顺序声明字段。
        init(_ id: String, _ label: String, _ kind: Kind = .text, optional: Bool = false, initial: String = "") {
            self.id = id
            self.label = label
            self.kind = kind
            required = !optional
            self.initial = initial
        }

        /// 地址可能包含访问密钥，和令牌一样遮挡。
        var concealed: Bool {
            switch kind {
            case .secret, .http, .socket, .proxy: true
            default: false
            }
        }

        /// 模式切换保留草稿，只校验当前显示的参数。
        func visible(in values: NotificationFields) -> Bool {
            let bot = values["DiscordNotificationMode"] == "Bot"
            switch id {
            case "DiscordWebhookUrl", "DiscordWebhookUsername", "DiscordWebhookAvatarUrl": return !bot
            case "DiscordBotToken", "DiscordBotMessageFormat", "DiscordChannels", "DiscordUsers": return bot
            case "TelegramProxyUrl": return values["TelegramProxyEnabled"] == "true"
            default: return true
            }
        }

        /// 仅返回字段名称，不把密钥或收件人写入错误信息。
        func error(_ value: String) -> String? {
            if value.isEmpty { return required ? "请填写\(label)" : nil }
            switch kind {
            case .http, .socket, .proxy:
                let schemes = switch kind {
                case .socket: ["ws", "wss"]
                case .proxy: ["http", "https", "socks5"]
                default: ["http", "https"]
                }
                guard let parts = URLComponents(string: value), let scheme = parts.scheme?.lowercased(),
                      schemes.contains(scheme), let host = parts.host, !host.isEmpty, parts.url != nil,
                      (1...65535).contains(parts.port ?? 1), parts.fragment == nil,
                      !value.contains(where: \.isWhitespace) else {
                    return "\(label)需填写完整的 \(schemes.joined(separator: " / ")) 地址"
                }
            case .choices(let options):
                if !options.contains(value) { return "请重新选择\(label)" }
            case .email:
                let parts = value.split(separator: "@", omittingEmptySubsequences: false)
                if parts.count != 2 || parts.contains(where: \.isEmpty) || value.contains(where: \.isWhitespace) {
                    return "请检查\(label)"
                }
            default: break
            }
            return nil
        }
    }

    /// 初始表单只包含本通道的字段。
    var defaults: NotificationFields { Dictionary(uniqueKeysWithValues: fields.map { ($0.id, $0.initial) }) }

    /// 飞书上传图片需要额外的应用凭据。
    func acceptsImage(_ values: NotificationFields) -> Bool {
        images && (id != "Feishu" || (values["FeishuAppId"]?.isEmpty == false && values["FeishuAppSecret"]?.isEmpty == false))
    }

    /// 清除粘贴时多余的空白，保留密码首尾空格。
    func cleaned(_ values: NotificationFields) -> NotificationFields {
        var result = defaults.merging(values) { _, new in new }
        for (key, value) in result where key != "SmtpPassword" {
            result[key] = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    /// 多项之间的约束和数值范围。首次绑定时还没有接收人。
    func error(_ values: NotificationFields, binding: Bool = false) -> String? {
        func get(_ key: String) -> String { values[key] ?? "" }
        for field in fields where field.visible(in: values) {
            if let error = field.error(get(field.id)) { return error }
        }
        switch id {
        case "OneBot" where get("OneBotUserId").isEmpty && get("OneBotGroupId").isEmpty:
            return "请填写用户 ID 或群 ID"
        case "Feishu" where get("FeishuAppId").isEmpty != get("FeishuAppSecret").isEmpty:
            return "发送图片需要同时填写 App ID 和 App Secret"
        case "Email":
            guard let port = Int(get("SmtpPort")), (1...65535).contains(port) else { return "SMTP 端口应为 1 至 65535" }
            if get("SmtpUsername").isEmpty != get("SmtpPassword").isEmpty { return "请同时填写 SMTP 用户名和密码" }
        case "Gotify" where Int32(get("GotifyNotifyLevel")) == nil: return "消息优先级应为整数"
        case "QQ" where !binding && get("QqOpenId").isEmpty && get("QqGroupOpenId").isEmpty:
            return "请绑定好友或群，或手动填写 OpenID"
        case "WechatClawbot" where !binding && (get("WechatClawbotBotToken").isEmpty || get("WechatClawbotToUserId").isEmpty):
            return "请先扫码绑定微信"
        case "Discord" where get("DiscordNotificationMode") == "Bot":
            let ids = (get("DiscordChannels") + "," + get("DiscordUsers")).split(separator: ",")
            if ids.isEmpty || !ids.allSatisfy({ (UInt64($0.trimmingCharacters(in: .whitespaces)) ?? 0) > 0 }) {
                return "请填写有效的频道 ID 或用户 ID，多个 ID 用英文逗号分隔"
            }
        case "Xxtui":
            let selected = get("XxtuiChannels").split(separator: ",")
            if selected.isEmpty || !selected.allSatisfy({ Self.xxtui.contains(String($0)) }) { return "请至少选择一种推送方式" }
        default: break
        }
        return nil
    }

    /// 消息推支持的多选项。
    static let xxtui = ["WX_MP", "WX_QY_ROBOT", "DING_ROBOT", "BARK", "SMS_VOICE", "EMAIL", "FEI_SHU_ROBOT", "CUSTOM_HTTP"]

    /// 按通道独立保存和测试。可选字段为空时沿用通道默认行为。
    static let all: [Self] = [
        .init(id: "Webhook", name: "Webhook", images: true, fields: [
            .init("WebhookEndpoint", "接收地址", .http), .init("WebhookSendTo", "发送对象", optional: true)
        ]),
        .init(id: "WebSocket", name: "WebSocket", images: true, fields: [.init("WebSocketEndpoint", "接收地址", .socket)]),
        .init(id: "Feishu", name: "飞书", images: true, fields: [
            .init("FeishuWebhookUrl", "Webhook 地址", .http), .init("FeishuAppId", "App ID", optional: true),
            .init("FeishuAppSecret", "App Secret", .secret, optional: true)
        ]),
        .init(id: "Workweixin", name: "企业微信", images: true, fields: [.init("WorkweixinWebhookUrl", "Webhook 地址", .http)]),
        .init(id: "WechatClawbot", name: "微信 ClawBot", images: true, fields: []),
        .init(id: "DingDing", name: "钉钉", images: false, fields: [
            .init("DingdingWebhookUrl", "Webhook 地址", .http), .init("DingDingSecret", "加签密钥", .secret)
        ]),
        .init(id: "QQ", name: "QQ 官方机器人", images: true, fields: [
            .init("QqAppId", "App ID"), .init("QqClientSecret", "App Secret", .secret),
            .init("QqOpenId", "好友 OpenID", .secret, optional: true), .init("QqGroupOpenId", "群 OpenID", .secret, optional: true),
            .init("QqMessageFormat", "消息格式", .choices(["text", "markdown"]), initial: "text")
        ]),
        .init(id: "OneBot", name: "OneBot", images: true, fields: [
            .init("OneBotEndpoint", "HTTP 地址", .http), .init("OneBotUserId", "用户 ID", optional: true),
            .init("OneBotGroupId", "群 ID", optional: true), .init("OneBotToken", "访问令牌", .secret, optional: true)
        ]),
        .init(id: "Email", name: "电子邮件", images: true, fields: [
            .init("SmtpServer", "SMTP 服务器"), .init("SmtpPort", "SMTP 端口", initial: "465"),
            .init("SmtpUsername", "用户名", optional: true), .init("SmtpPassword", "密码或授权码", .secret, optional: true),
            .init("FromEmail", "发件邮箱", .email), .init("FromName", "发件人名称", optional: true, initial: "BetterFI"),
            .init("ToEmail", "收件邮箱", .email)
        ]),
        .init(id: "Bark", name: "Bark", images: false, fields: [
            .init("BarkApiEndpoint", "API 地址", .http, initial: "https://api.day.app"),
            .init("BarkDeviceKeys", "设备密钥", .secret),
            .init("BarkLevel", "提醒级别", .choices(["active", "timeSensitive", "passive", "critical"]), initial: "active"),
            .init("BarkSound", "铃声", optional: true, initial: "minuet"), .init("BarkIcon", "图标地址", .http, optional: true),
            .init("BarkGroup", "分组", optional: true, initial: "default"),
            .init("BarkIsArchive", "保存到历史", .choices(["1", "0"]), initial: "1"),
            .init("BarkCiphertext", "自定义密文", .secret, optional: true)
        ]),
        .init(id: "Telegram", name: "Telegram", images: true, fields: [
            .init("TelegramBotToken", "Bot Token", .secret), .init("TelegramChatId", "Chat ID"),
            .init("TelegramApiBaseUrl", "API 地址", .http, optional: true),
            .init("TelegramProxyEnabled", "使用代理", .choices(["false", "true"]), initial: "false"),
            .init("TelegramProxyUrl", "代理地址", .proxy)
        ]),
        .init(id: "Discord", name: "Discord", images: true, fields: [
            .init("DiscordNotificationMode", "发送方式", .choices(["Webhook", "Bot"]), initial: "Webhook"),
            .init("DiscordWebhookUrl", "Webhook 地址", .http),
            .init("DiscordWebhookUsername", "昵称", optional: true, initial: "BetterFI"),
            .init("DiscordWebhookAvatarUrl", "头像地址", .http, optional: true),
            .init("DiscordBotToken", "Bot Token", .secret),
            .init("DiscordBotMessageFormat", "消息格式", .choices(["Plain", "Embed"]), initial: "Plain"),
            .init("DiscordChannels", "频道 ID", optional: true), .init("DiscordUsers", "私信用户 ID", optional: true),
            .init("DiscordWebhookImageEncoder", "图片格式", .choices(["Jpeg", "Png", "WebP"]), initial: "Jpeg")
        ]),
        .init(id: "Xxtui", name: "消息推", images: false, fields: [
            .init("XxtuiApiKey", "API Key", .secret), .init("XxtuiFrom", "来源", initial: "BetterFI"),
            .init("XxtuiChannels", "推送方式", initial: "WX_MP")
        ]),
        .init(id: "ServerChan", name: "Server 酱", images: false, fields: [.init("ServerChanSendKey", "SendKey", .secret)]),
        .init(id: "Meow", name: "MeoW", images: false, fields: [
            .init("MeowNickname", "昵称"), .init("MeowTitle", "标题", optional: true, initial: "BetterFI")
        ]),
        .init(id: "Gotify", name: "Gotify", images: false, fields: [
            .init("GotifyUrl", "服务地址", .http), .init("GotifyAppToken", "应用令牌", .secret),
            .init("GotifyNotifyLevel", "消息优先级", initial: "3")
        ])
    ]
}
