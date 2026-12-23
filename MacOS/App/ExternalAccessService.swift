import AppKit
import Observation

/// 本机外部访问设置。所有入口和敏感操作均需用户明确开启，偏好文件不保存令牌。
struct ExternalAccessSettings: Codable, Equatable {
    /// 常规只读查询和授权后的停止入口。
    var httpEnabled = false
    /// 任务日志订阅。
    var webSocketEnabled = false
    /// 供 AI 客户端使用的 Streamable HTTP 入口。
    var mcpEnabled = false
    /// 允许修改自动功能和控制任务。
    var allowControl = false
    /// 允许 MCP 按需获取一帧游戏画面。
    var allowScreenshot = false
    /// 与原版外部访问服务使用相同的默认端口。
    var port = 30648
    /// 至少有一种协议启用才需要监听端口。
    var enabled: Bool { httpEnabled || webSocketEnabled || mcpEnabled }
}

/// 在主应用生命周期内管理外部访问。切换页面不会中断连接，用户改动权限时重新注册工具。
@MainActor
@Observable
final class ExternalAccessService {
    /// 状态和控制结果只允许包含能够跨队列序列化的值。
    typealias Response = [String: any Sendable]

    /// 本机协议设置的偏好键。
    private static let settingsKey = "BetterFI.ExternalAccess.v1"
    /// 当前已提交的设置。
    private(set) var settings: ExternalAccessSettings
    /// 只有服务报告已成功绑定端口后才标记为运行。
    private(set) var isRunning = false {
        didSet { if oldValue && !isRunning { onDisconnect?() } }
    }
    /// 停用协议、修改权限或轮换令牌时，让任务撤回当前值守请求。
    @ObservationIgnored var onDisconnect: (() -> Void)?
    /// 只在已确认发生故障时显示重试，正常启动或切换权限期间无需干预。
    private(set) var canRetry = false
    /// 供设置卡片展示的状态及失败原因。
    private(set) var status = "外部访问已关闭"
    /// 仅显示令牌末尾，完整值不参与界面观察。
    private(set) var maskedToken = "••••••••"
    /// 主应用启动时间，服务重启时保持不变。
    private let startedAt = Date()
    /// 生产环境使用应用偏好，独立验证可以使用隔离域。
    private let defaults: UserDefaults
    /// 随应用发布的独立可执行文件。
    private let executable: URL
    /// 本机文件模式下不访问登录钥匙串。存储方式独立于协议和端口设置。
    private(set) var usesLocalToken: Bool
    /// 离线检查注入模拟令牌，正常使用时从选定存储读取。
    private let credential: ((Bool) throws -> String)?
    /// 服务需要重启时先等旧进程释放端口。
    @ObservationIgnored private var restarting = false
    /// 同一时间只允许一个监听进程。
    @ObservationIgnored private var worker: ExternalAccessProcess?
    /// 由应用模型响应已校验的请求。
    @ObservationIgnored private var handle: (@MainActor (ExternalAccessRequest) async -> Response)?
    /// 复用主界面的轻提示。
    @ObservationIgnored private var notify: ((String) -> Void)?

    /// 恢复设置时不产生钥匙串请求，等待主应用完成初始化。
    init(defaults: UserDefaults = .standard,
         executable: URL = Bundle.main.bundleURL.appending(path: "Contents/Resources/ExternalAccess/BetterFI.Mac.ExternalAccess"),
         credential: ((Bool) throws -> String)? = nil) {
        self.defaults = defaults
        usesLocalToken = defaults.bool(forKey: ExternalAccessToken.localStorageKey)
        self.executable = executable
        self.credential = credential
        if let data = defaults.data(forKey: Self.settingsKey),
           let saved = try? JSONDecoder().decode(ExternalAccessSettings.self, from: data),
           (1024...65535).contains(saved.port) {
            settings = saved
        } else {
            settings = ExternalAccessSettings()
        }
    }

    /// 注入游戏能力与提示回调，启动上次已经启用的服务。
    func attach(notify: @escaping (String) -> Void,
                handle: @escaping @MainActor (ExternalAccessRequest) async -> Response) {
        self.notify = notify
        self.handle = handle
        if settings.enabled { restart() }
    }

    /// 统一处理协议、端口与授权变化，也允许端口占用解除后手动重试。
    func apply(_ updated: ExternalAccessSettings) {
        guard (1024...65535).contains(updated.port) else {
            notify?("端口应在 1024 到 65535 之间。")
            return
        }
        settings = updated
        defaults.set(try? JSONEncoder().encode(updated), forKey: Self.settingsKey)
        restart()
    }

    /// 改动后立即拒绝来自旧进程的请求。连续改动只按最后一次设置重新启动。
    private func restart() {
        isRunning = false
        canRetry = false
        if let worker {
            if !restarting { worker.stop() }
            restarting = true
            status = settings.enabled ? "正在重启外部访问服务…" : "正在关闭外部访问…"
            return
        }
        guard settings.enabled else {
            status = "外部访问已关闭"
            return
        }
        guard let token = readToken() else {
            canRetry = true
            status = usesLocalToken ? "无法读取本机访问令牌，请检查文件或重置令牌。" : "无法读取访问令牌，请检查登录钥匙串后重试。"
            return
        }
        let process = ExternalAccessProcess()
        process.onMessage = { [weak self] line in self?.receive(line) }
        process.onExit = { [weak self] in
            guard let self else { return }
            worker = nil
            if restarting {
                restarting = false
                restart()
            } else if !canRetry {
                isRunning = false
                canRetry = true
                status = "外部访问服务已退出，请重试。"
            }
        }
        status = "正在启动外部访问服务…"
        do {
            try process.start(executable: executable)
            worker = process
            process.send([
                "port": settings.port, "token": token, "processId": ProcessInfo.processInfo.processIdentifier,
                "startedAtUtc": ISO8601DateFormatter().string(from: startedAt),
                "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0",
                "httpEnabled": settings.httpEnabled, "webSocketEnabled": settings.webSocketEnabled,
                "mcpEnabled": settings.mcpEnabled, "allowControl": settings.allowControl,
                "allowScreenshot": settings.allowScreenshot
            ])
        } catch {
            canRetry = true
            status = "无法启动外部访问服务，请检查应用是否完整。"
        }
    }

    /// 主进程独立检查权限。即使工具目录尚未刷新，也不会通过已撤销的授权执行操作。
    private func permits(_ method: String) -> Bool {
        switch method {
        case "status", "tcg", "map", "triggers": settings.mcpEnabled || settings.httpEnabled
        case "screenshot": settings.mcpEnabled && settings.allowScreenshot
        case "tcgRecovery", "resolveTcgRecovery", "tcgBoard", "tcgStep":
            settings.mcpEnabled && settings.allowScreenshot && settings.allowControl
        case "start", "setTrigger": settings.mcpEnabled && settings.allowControl
        case "stop": (settings.httpEnabled || settings.mcpEnabled) && settings.allowControl
        default: false
        }
    }

    /// 分派启动通知和应用请求。耗时取帧期间若授权发生变化，丢弃结果。
    private func receive(_ line: Data) {
        guard let worker, !restarting else { return }
        if let request = try? JSONDecoder().decode(ExternalAccessRequest.self, from: line) {
            Task { [weak self, weak worker] in
                guard let self, let worker, worker === self.worker, self.isRunning, let handle = self.handle else { return }
                let result = self.permits(request.method) ? await handle(request) : ["error": "未授权的操作。"]
                guard worker === self.worker, self.isRunning else { return }
                worker.send(["id": request.id, "result": result])
            }
        } else if let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
            isRunning = message["ready"] as? Bool == true
            canRetry = !isRunning
            status = isRunning ? "正在监听 127.0.0.1:\(settings.port)" : message["error"] as? String ?? "服务启动失败。"
        }
    }

    /// 只推送有限长度的任务状态文本，服务关闭时不记录历史。
    func log(_ message: String, source: String = "BetterFI") {
        guard isRunning, !message.isEmpty else { return }
        worker?.send(["log": String(message.prefix(512)), "source": source])
    }

    /// 读取或轮换凭据，在设置页更新可供比对的末尾字符。
    private func readToken(rotate: Bool = false) -> String? {
        do {
            let token = try credential?(rotate) ?? ExternalAccessToken().value(local: usesLocalToken, rotate: rotate)
            maskedToken = "••••••••" + token.suffix(4)
            return token
        } catch {
            notify?(error.localizedDescription)
            return nil
        }
    }

    /// 迁移成功后才记住存储位置。令牌不变，运行中的客户端无需重新连接。
    func setLocalToken(_ enabled: Bool) {
        guard enabled != usesLocalToken else { return }
        do {
            let token = try ExternalAccessToken().move(toLocal: enabled)
            defaults.set(enabled, forKey: ExternalAccessToken.localStorageKey)
            usesLocalToken = enabled
            maskedToken = "••••••••" + token.suffix(4)
            if settings.enabled && canRetry { restart() }
            notify?(enabled ? "已改用本机令牌文件。" : "访问令牌已改存到登录钥匙串。")
        } catch {
            notify?(error.localizedDescription)
        }
    }

    /// 用户确认轮换后关闭原有连接，客户端必须更新配置。
    func regenerateToken() {
        guard readToken(rotate: true) != nil else { return }
        restart()
        notify?("令牌已重置，请更新客户端配置。")
    }

    /// MCP 的本机地址不携带凭据。
    private var mcpURL: String { "http://127.0.0.1:\(settings.port)/mcp" }

    /// 复制纯地址。
    func copyMcpURL() { copy(mcpURL, label: "MCP 地址") }

    /// 复制供手动构造请求头使用的令牌。
    func copyToken() {
        if let token = readToken() { copy(token, label: "访问令牌") }
    }

    /// 复制可直接用于 Codex 的 TOML。
    func copyCodexConfig() {
        if let token = readToken() { copy(ExternalAccessToken.codexConfig(url: mcpURL, token: token), label: "Codex 配置") }
    }

    /// 复制使用 mcpServers 与自定义请求头的 JSON。
    func copyJSONConfig() {
        if let token = readToken() { copy(ExternalAccessToken.jsonConfig(url: mcpURL, token: token), label: "JSON 配置") }
    }

    /// 提示中不展示原文，敏感内容仅写入当前设备的剪贴板。
    private func copy(_ text: String, label: String) {
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        if board.setString(text, forType: .string) {
            board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            notify?("\(label)已复制。")
        } else {
            notify?("复制失败，请重试。")
        }
    }
}
