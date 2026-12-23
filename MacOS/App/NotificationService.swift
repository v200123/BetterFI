import Foundation
import Observation
import UserNotifications

/// 设置、订阅和异步发送共用的会话。游戏操作不等待本机文件、截图编码或网络请求。
@MainActor @Observable
final class NotificationService {
    /// 支持的事件均有对应的 Mac 任务入口。
    static let events = [
        ("tcg.start", "七圣开始"), ("tcg.end", "七圣结束"),
        ("group.start", "配置组开始"), ("group.end", "配置组结束"),
        ("album.start", "音游开始"), ("album.end", "音游结束"), ("album.error", "音游异常"),
        ("autoeat.start", "自动吃药开启"), ("autoeat.end", "自动吃药关闭"), ("autoeat.info", "使用便携营养袋"),
        ("task.cancel", "任务取消"), ("task.error", "任务异常"),
        ("js.custom", "脚本消息"), ("js.error", "脚本错误")
    ]
    /// 普通设置的存储位置，与 MCP 的授权完全独立。
    private static let preferenceKey = "BetterFI.NotificationPreferences.v1"
    /// 用户偏好域。
    private let defaults: UserDefaults
    /// 凭据仅通过本机文件持久化。
    private let store: any NotificationStorage
    /// 通用选项和各通道开关立即保存。
    var settings: NotificationPreferences {
        didSet { defaults.set(try? JSONEncoder().encode(settings), forKey: Self.preferenceKey) }
    }
    /// 本次启动已加载的通道。
    private(set) var saved: [String: NotificationFields] = [:]
    /// 未保存的编辑不会参与自动发送。
    var drafts: [String: NotificationFields] = [:]
    /// 按通道展示最近的操作结果。
    private(set) var messages: [String: String] = [:]
    /// 需要高亮提示的问题。
    private(set) var failed = Set<String>()
    /// 正在读写本机文件的通道。
    private(set) var busy = Set<String>()
    /// 手动测试和绑定进程，可随时取消。
    private(set) var manual: [String: NotificationDelivery] = [:]
    /// 仅绑定期间持有二维码。
    private(set) var qr: String?
    /// 微信或 QQ 绑定验证码。
    private(set) var codes: [String: String] = [:]
    /// 机器人可访问的服务器、频道和成员不持久化。
    private(set) var discordGuilds: [String: String] = [:]
    /// 当前选择范围内的可用目标。
    private(set) var discordTargets: [String: String] = [:]
    /// 目标将加入频道列表或私信列表。
    private(set) var discordKey = "DiscordChannels"
    /// 系统通知授权被拒绝时提供设置入口。
    private(set) var localDenied = false
    /// 仅在有支持图片的接收方时取一次当前游戏窗口。
    var screenshot: (() async -> String?)?
    /// 脚本每分钟最多发送五次。
    private var scriptTimes: [Date] = []
    /// 逐步识别时状态只在切换牌局阶段时变化。
    private var inDuel = false
    /// 一条排队任务只保存接收方标识，不复制密钥。
    private struct Pending {
        /// 推送通道。
        let channel: NotificationChannel
        /// 固定的消息内容。
        let event: [String: any Sendable]
        /// 同一事件可被多个通道共享的图片。
        let image: Task<String?, Never>?
    }
    /// 有界队列限制堆积的内存和子进程数量。
    private var pending: [Pending] = []
    /// 同一通道按事件顺序发送。
    private var sending: [String: NotificationDelivery] = [:]

    /// 读取开关不触发授权。
    init(defaults: UserDefaults = .standard, store: any NotificationStorage = NotificationStore()) {
        self.store = store
        self.defaults = defaults
        settings = defaults.data(forKey: Self.preferenceKey).flatMap {
            try? JSONDecoder().decode(NotificationPreferences.self, from: $0)
        } ?? NotificationPreferences()
    }

    /// 统一维护每个通道的状态。
    private func report(_ id: String, _ text: String, error: Bool = false) {
        messages[id] = text
        if error { failed.insert(id) } else { failed.remove(id) }
    }

    /// 初次展开或首次发送时加载对应账号，失败时保留现有配置。
    func load(_ channel: NotificationChannel) async {
        let id = channel.id
        guard settings.saved.contains(id), saved[id] == nil, busy.insert(id).inserted else { return }
        defer { busy.remove(id); drain() }
        do {
            let fields = try await store.read(id)
            saved[id] = fields
            drafts[id] = channel.cleaned(fields)
            report(id, "已从本机文件读取")
        } catch {
            report(id, "无法读取本机配置，请检查文件和权限，或清除配置后重新填写。", error: true)
        }
    }

    /// 仅在写入成功后切换自动推送所用的配置，清除时同步关闭通道。
    private func commit(_ values: NotificationFields?, id: String, refreshSession: Bool = false) async -> Bool {
        guard busy.insert(id).inserted else { return false }
        defer { busy.remove(id); drain() }
        do {
            try await store.write(values, id: id)
            // 用户改收件人后，旧队列的消息和图片不能转发到新地址。
            if !refreshSession && values != saved[id] {
                pending.removeAll { $0.channel.id == id }
                sending[id]?.cancel()
            }
            saved[id] = values
            if values != nil { settings.saved.insert(id) }
            else {
                settings.saved.remove(id)
                setEnabled(false, id: id)
            }
            return true
        } catch {
            report(id, "无法写入本机文件，原配置已保留。", error: true)
            return false
        }
    }

    /// 参数不完整或旧凭据未加载时禁止覆盖。
    func save(_ channel: NotificationChannel, clear: Bool = false) async {
        let id = channel.id
        guard clear || !settings.saved.contains(id) || saved[id] != nil else { return }
        let fields = channel.cleaned(drafts[id] ?? [:])
        if !clear, let error = channel.error(fields) { report(id, error, error: true); return }
        if await commit(clear ? nil : fields, id: id) {
            if clear && id == "Discord" { resetDiscord() }
            drafts[id] = clear ? nil : fields
            report(id, clear ? "已清除配置并关闭通知" : "已保存到本机文件")
        }
    }

    /// 停用时撤销尚未发出的消息。
    func setEnabled(_ value: Bool, id: String) {
        if value && settings.saved.contains(id) { settings.enabled.insert(id) }
        else {
            settings.enabled.remove(id)
            pending.removeAll { $0.channel.id == id }
            sending[id]?.cancel()
        }
    }

    /// 系统权限只在用户主动启用或测试时申请。
    func local(test: Bool) async {
        do {
            let center = UNUserNotificationCenter.current()
            localDenied = try await !center.requestAuthorization(options: [.alert, .sound])
            if localDenied {
                settings.local = false
                report("local", "系统已关闭通知，请在系统设置中允许 BetterFI 发送通知。", error: true)
            } else if test {
                await showLocal("BetterFI 测试通知")
            } else {
                settings.local = true
                report("local", "系统通知已启用")
            }
        } catch {
            report("local", "无法申请系统通知权限。", error: true)
        }
    }

    /// 从系统设置返回后重新核对权限，无需再次请求。
    func refreshLocal() async {
        let state = await UNUserNotificationCenter.current().notificationSettings()
        localDenied = state.authorizationStatus == .denied
        if localDenied {
            settings.local = false
            report("local", "系统已关闭 BetterFI 通知。", error: true)
        }
        else if failed.contains("local") { report("local", "") }
    }

    /// 本机仅推送文字，不落盘保存截图。
    private func showLocal(_ message: String) async {
        let content = UNMutableNotificationContent()
        content.title = "BetterFI"
        content.body = message
        content.sound = .default
        do {
            try await UNUserNotificationCenter.current().add(.init(identifier: UUID().uuidString, content: content, trigger: nil))
            report("local", "已提交给通知中心")
        } catch {
            report("local", "系统通知发送失败，请检查权限。", error: true)
        }
    }

    /// 在多个通道之间共享事件发生时间。
    private func payload(_ code: String, _ message: String, _ success: Bool) -> [String: any Sendable] {
        ["action": "send", "event": code, "message": String(message.prefix(1500)),
         "success": success, "timestamp": Int(Date().timeIntervalSince1970)]
    }

    /// 按订阅筛选，不启用任何通道时不截图、不访问本机文件、不启动进程。
    func post(_ code: String, _ message: String, success: Bool = true) {
        guard settings.allows(code) else { return }
        if settings.local { Task { await showLocal(message) } }
        let channels = NotificationChannel.all.filter { settings.enabled.contains($0.id) && settings.saved.contains($0.id) }
        guard !channels.isEmpty else { return }
        let event = payload(code, message, success)
        var image: Task<String?, Never>?
        for channel in channels {
            if pending.count >= 32 {
                report(channel.id, "发送队列已满，已跳过本次通知。", error: true)
                continue
            }
            let attach = settings.images && (saved[channel.id].map(channel.acceptsImage) ?? channel.images)
            if attach && image == nil { image = Task { await screenshot?() } }
            pending.append(Pending(channel: channel, event: event, image: attach ? image : nil))
        }
        drain()
    }

    /// 编辑器可区分排队中的自动推送与可取消的手动测试。
    func isSending(_ id: String) -> Bool {
        sending[id] != nil || pending.contains { $0.channel.id == id }
    }

    /// 不阻塞任务，最多同时向两个接收方推送。
    private func drain() {
        while sending.count < 2, let index = pending.firstIndex(where: {
            sending[$0.channel.id] == nil && !busy.contains($0.channel.id) && manual[$0.channel.id] == nil
        }) {
            let item = pending.remove(at: index)
            let id = item.channel.id
            let delivery = NotificationDelivery()
            sending[id] = delivery
            Task {
                defer { sending[id] = nil; drain() }
                await load(item.channel)
                guard let fields = saved[id] else { return }
                if let error = item.channel.error(fields) {
                    report(id, error, error: true)
                    return
                }
                let image = await item.image?.value
                guard !delivery.cancelled, settings.enabled.contains(id), saved[id] == fields,
                      let code = item.event["event"] as? String, settings.allows(code) else { return }
                var request = item.event
                let attach = settings.images && item.channel.acceptsImage(fields)
                if attach { request["screenshot"] = image }
                await deliver(delivery, item.channel, fields, request, missingImage: attach && item.image != nil && image == nil)
            }
        }
    }

    /// 更换机器人或服务器时清空上一份目录，不动手工录入的目标。
    func resetDiscord(keepGuilds: Bool = false) {
        if !keepGuilds { discordGuilds = [:] }
        discordTargets = [:]
    }

    /// 测试只向当前草稿指定的收件人发送，不改变启用状态。绑定结果留作草稿，保存后生效。
    func perform(_ channel: NotificationChannel, action: String = "send", guild: String = "") async {
        let id = channel.id
        guard manual[id] == nil, !busy.contains(id), !settings.saved.contains(id) || saved[id] != nil else { return }
        guard sending[id] == nil else { report(id, "正在推送任务消息，请稍后再试。"); return }
        let fields = channel.cleaned(drafts[id] ?? [:])
        let lookup = id == "Discord" && action != "send"
        if lookup {
            guard fields["DiscordBotToken"]?.isEmpty == false else { report(id, "请填写 Bot Token", error: true); return }
            resetDiscord(keepGuilds: action != "guilds")
        } else if let error = channel.error(fields, binding: action != "send") {
            report(id, error, error: true)
            return
        }
        let delivery = NotificationDelivery()
        manual[id] = delivery
        defer {
            if id == "WechatClawbot" { qr = nil }
            codes[id] = nil
            manual[id] = nil
            drain()
        }
        report(id, action == "send" ? "正在发送测试通知…" : "正在连接机器人…")
        var request = payload("notify.test", "BetterFI 测试通知", true)
        request["action"] = action
        if lookup { request["guild"] = guild }
        let attach = action == "send" && settings.images && channel.acceptsImage(fields)
        if attach, let image = await screenshot?(), settings.images { request["screenshot"] = image }
        guard !delivery.cancelled else { return }
        await deliver(delivery, channel, fields, request, missingImage: attach && request["screenshot"] == nil)
    }

    /// 取消仅影响当前用户操作，不删除已保存的账号。
    func cancel(_ id: String) {
        manual[id]?.cancel()
        report(id, "已取消")
    }

    /// 回显限定在当前通道。只有自动刷新微信会话允许在账号未变更时更新原凭据。
    private func deliver(_ delivery: NotificationDelivery, _ channel: NotificationChannel, _ fields: NotificationFields,
                         _ event: [String: any Sendable], missingImage: Bool) async {
        let id = channel.id
        var request = event
        request["channel"] = id
        request["values"] = fields
        let reply = await delivery.run(request) { [weak self] value in
            if let qr = value.qr { self?.qr = qr; self?.report(id, "用微信扫码并确认登录") }
            if let code = value.code {
                if id == "WechatClawbot" { self?.qr = nil }
                self?.codes[id] = code
                self?.report(id, event["action"] as? String == "bindGroup" ? "在目标群中 @机器人 并发送验证码" : "请将验证码发送给机器人")
            }
        }
        guard !delivery.cancelled else { return }
        guard let reply, reply.success == true else {
            report(id, reply?.error ?? "通知服务未能完成操作，请检查安装包。", error: true)
            return
        }
        if let targets = reply.targets, let action = event["action"] as? String {
            if action == "guilds" { discordGuilds = targets }
            else {
                discordTargets = targets
                discordKey = action == "members" ? "DiscordUsers" : "DiscordChannels"
            }
            report(id, targets.isEmpty ? "没有可用目标，请检查机器人权限。" : "已读取 \(targets.count) 项")
            return
        }
        if let patch = reply.values {
            let updated = fields.merging(patch) { _, new in new }
            if event["action"] as? String != "send" {
                drafts[id] = updated
                report(id, "绑定成功，点击保存后生效。")
                return
            }
            if updated != fields, saved[id] == fields {
                guard await commit(updated, id: id, refreshSession: true) else { return }
                if drafts[id] == fields { drafts[id] = updated }
            }
        }
        report(id, missingImage ? "已发送文字，未能取得游戏截图。" : "已发送 · \(Date().formatted(date: .omitted, time: .standard))")
    }

    /// 地图脚本只能发送文本，自定义消息和错误共享限额。
    func script(_ text: String, error: Bool) {
        let code = error ? "js.error" : "js.custom"
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard settings.allows(code), !message.isEmpty else { return }
        let now = Date()
        scriptTimes.removeAll { now.timeIntervalSince($0) >= 60 }
        guard scriptTimes.count < 5 else { return }
        scriptTimes.append(now)
        post(code, String(message.prefix(500)), success: !error)
    }

    /// 独立自动任务未必有可确认的胜负，按任务自身的退出状态通知。
    func finishDuel(_ message: String, success: Bool) {
        guard inDuel else { return }
        inDuel = false
        post("tcg.end", message, success: success)
    }

    /// 只对明确的游戏阶段发起通知，动画、重复查询与退出确认均不代表胜负。
    func observeDuel(_ phase: String?) {
        switch phase {
        case "initialHand", "characterPick", "myAction", "roll", "opponentAction":
            guard !inDuel else { return }
            inDuel = true
            post("tcg.start", "七圣召唤对局开始")
        case "victory", "defeat":
            finishDuel(phase == "victory" ? "七圣召唤对局胜利" : "七圣召唤对局失败", success: phase == "victory")
        default: break
        }
    }
}
