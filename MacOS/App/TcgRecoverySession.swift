import Foundation
import Observation

/// 本局求助只保留一张临时画面。本机视觉模型与 MCP 共用同一请求，首个有效回复即消费。
@Observable
@MainActor
final class TcgRecoverySession {
    /// 只有用户启用后才向本机模型发请求，与 MCP 授权相互独立。
    var localEnabled: Bool {
        didSet { defaults.set(localEnabled, forKey: "TcgLocalVisionEnabled") }
    }
    /// 本机 OpenAI 兼容接口的监听端口。
    var localPort: String {
        didSet { defaults.set(localPort, forKey: "TcgLocalVisionPort") }
    }
    /// 用户指定已加载的视觉模型名，不自动下载或启动模型。
    var localModel: String {
        didSet { defaults.set(localModel, forKey: "TcgLocalVisionModel") }
    }
    /// 设置卡片与启动校验共用同一判断。
    var localConfigured: Bool {
        guard let port = Int(localPort), (1024...65535).contains(port) else { return false }
        return !localModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// 不对外暴露图片、接口配置或模型响应原文。
    private(set) var monitoring = false
    /// 客户端离线或结束值守后自动停止为它生成临时截图。
    @ObservationIgnored private var lastPoll = ContinuousClock.now
    /// 只在本局存在 MCP 值守时维护一个过期检查。
    @ObservationIgnored private var lease: Task<Void, Never>?
    /// 没有当前请求时不能回复。
    var pending: Bool { request?.isFresh(at: ProcessInfo.processInfo.systemUptime) == true }
    /// 七圣的独立偏好，图片不会进入用户偏好或日志。
    private let defaults: UserDefaults
    /// 主程序写入七圣任务的短命令。
    @ObservationIgnored private var send: ((Data) throws -> Void)?
    /// 只通过应用原有状态入口发布静态提示。
    @ObservationIgnored private var report: ((String) -> Void)?
    /// 当前待处理的证据与图片，不参与 UI 的观察或历史回放。
    @ObservationIgnored private var request: TcgRecoveryRequest?
    /// 局面变化、任务停止或 MCP 抢先答复时取消本机推理。
    @ObservationIgnored private var inference: Task<Void, Never>?

    /// 默认关闭自动发送。没有显式指定模型时只使用普通本地识别。
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        localEnabled = defaults.bool(forKey: "TcgLocalVisionEnabled")
        localPort = defaults.string(forKey: "TcgLocalVisionPort") ?? "1234"
        localModel = defaults.string(forKey: "TcgLocalVisionModel") ?? ""
    }

    /// 管道建立后再激活自动求助。MCP 需有客户端实际调用等待工具才开始值守。
    func begin(send: @escaping (Data) throws -> Void, report: @escaping (String) -> Void) {
        finish()
        self.send = send
        self.report = report
        if localEnabled && localConfigured { configure() }
    }

    /// 用户停止、失焦或自动对局结束时，丢弃本局所有建议。
    func finish() {
        invalidate()
        lease?.cancel()
        lease = nil
        monitoring = false
        send = nil
        report = nil
    }

    /// 撤销 MCP 访问时清除未完成的请求，并按用户的独立设置保留本机识别。
    func disconnectMcp() {
        guard monitoring else { return }
        lease?.cancel()
        lease = nil
        monitoring = false
        invalidate()
        configure()
    }

    /// 按两种模式的实际使用情况启停任务侧的求助截图。
    private func configure() {
        let enabled = monitoring || (localEnabled && localConfigured)
        try? send?(Data((enabled ? "enableRecovery\n" : "disableRecovery\n").utf8))
    }

    /// 接收任务发出的新局面或失效通知。未获信任的画面不会发送给任何模型。
    func update(_ next: TcgRecoveryRequest?) {
        invalidate()
        guard send != nil, let next, next.isFresh(at: ProcessInfo.processInfo.systemUptime),
              monitoring || (localEnabled && localConfigured) else { return }
        request = next
        // 无安全动作时，模型只能判断局面类型并建议继续观察。
        guard localEnabled, localConfigured, let port = Int(localPort),
              let encoded = try? JSONEncoder().encode(next.context) else {
            if monitoring { report?("等待 AI 判断七圣画面。\(next.reason)") }
            return
        }
        report?("正在请本机视觉模型判断。\(next.reason)")
        let model = localModel
        inference = Task { [weak self] in
            do {
                let answer = try await TcgLocalVision.decide(port: port, model: model, jpegBase64: next.data,
                    context: String(decoding: encoded, as: UTF8.self), actions: next.context.actions)
                try Task.checkCancellation()
                guard let self, self.request?.requestId == next.requestId else { return }
                if answer.action == "wait", monitoring {
                    // 本机模型看不清时，保留本次求助供正在值守的 MCP 客户端进一步判断。
                    report?(answer.hint.map { "本机 AI 判断\($0)，等待值守建议。" } ?? "本机模型未确认操作，等待值守建议。")
                    return
                }
                if !submit(id: next.requestId, action: answer.action, focus: answer.focus) {
                    report?("模型建议与当前局面不符，继续本地识别。")
                } else if let hint = answer.hint, answer.action == "wait" {
                    report?("本机 AI 判断\(hint)，继续观察。")
                }
            } catch {
                guard !Task.isCancelled, self?.request?.requestId == next.requestId else { return }
                self?.report?("本机视觉模型未能给出有效建议，继续本地识别。")
            }
        }
    }

    /// 仅已授权的 MCP 等待工具可读取图片。一次取回原因、画面和白名单，避免跨帧拼接。
    func poll(running: Bool) -> [String: any Sendable] {
        guard running, send != nil else { return ["running": running, "pending": false] }
        lastPoll = .now
        if !monitoring {
            monitoring = true
            if !localEnabled || !localConfigured { configure() }
            lease = Task { [weak self] in
                while let deadline = self?.lastPoll.advanced(by: .seconds(45)) {
                    do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                    guard !Task.isCancelled, let self else { return }
                    if ContinuousClock.now - self.lastPoll >= .seconds(45) {
                        self.disconnectMcp()
                        return
                    }
                }
            }
        }
        guard let request, request.isFresh(at: ProcessInfo.processInfo.systemUptime) else {
            return ["running": true, "pending": false]
        }
        let context = request.context
        var value: [String: any Sendable] = [
            "running": true, "pending": true, "requestId": request.requestId, "reason": request.reason,
            "kind": context.kind, "phase": context.phase, "evidence": context.evidence,
            "actions": context.actions + ["wait", "stop"], "defeated": context.defeated,
            "data": request.data, "mimeType": "image/jpeg"
        ]
        if let focus = context.focus { value["focus"] = focus }
        return value
    }

    /// 所有客户端都必须携带本局有效编号。受理只表示已排队，任务仍需用新帧审核建议。
    func resolve(id: String, action: String, focus: Int?) -> [String: any Sendable] {
        guard monitoring, submit(id: id, action: action, focus: focus) else {
            return ["error": "本次求助已失效、已回复或动作不符合当前局面，请重新等待。"]
        }
        return ["accepted": true, "action": action, "requestId": id]
    }

    /// 发往任务进程的指令不包含图片、路径、策略文本或客户端自定的按键。
    private func submit(id: String, action: String, focus: Int?) -> Bool {
        guard let send, let request, request.requestId == id,
              request.isFresh(at: ProcessInfo.processInfo.systemUptime),
              request.context.permits(action: action, focus: focus) else { return false }
        do {
            var line = try JSONEncoder().encode(TcgRecoveryDecision(requestId: id, action: action, focus: focus))
            line.append(10)
            try send(line)
        } catch { return false }
        invalidate()
        switch action {
        case "wait": report?("AI 建议继续观察，未发键。")
        case "stop": report?("AI 请求停止本局。")
        default: report?("已收到 AI 建议，正在重新核对七圣画面。")
        }
        return true
    }

    /// 及时取消在途请求，晚到的回复不能污染下一局。
    private func invalidate() {
        request = nil
        inference?.cancel()
        inference = nil
    }
}
