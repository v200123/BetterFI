import Darwin
import Foundation

/// 运行真实外部访问子进程，应用偏好、令牌和游戏操作均与主程序隔离。
@main
@MainActor
enum ExternalAccessServiceChecks {
    /// 断言失败时保留步骤说明，允许退出前清理偏好和子进程。
    private struct Failure: Error, CustomStringConvertible {
        /// 不含凭据或请求头的诊断信息。
        let description: String
    }

    /// 失败时抛错以执行各阶段的 defer 清理。
    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    /// 模拟独立任务的命令管道，沿用实际局面复核逻辑，不连接游戏或发送按键。
    @MainActor
    private final class Duel {
        /// 供主程序查询的对局状态。
        var running = false
        /// 独立任务持有的单局求助状态。
        var gate = TcgRecoveryGate()
        /// 统计到达独立任务的建议，包括已在任务内被拦截的重复回复。
        private(set) var replies = 0

        /// 只接受开关与短小的单步决策，禁止将画面回传给任务进程。
        func receive(_ line: Data) throws {
            switch String(decoding: line, as: UTF8.self) {
            case "enableRecovery\n": gate.configure(enabled: true)
            case "disableRecovery\n": gate.configure(enabled: false)
            default:
                try check(line.last == 10 && line.count < 1024, "回复异常或带出了图片")
                gate.receive(try JSONDecoder().decode(TcgRecoveryDecision.self, from: line))
                replies += 1
            }
        }
    }

    /// 由系统分配本机端口，保留监听套接字以模拟端口占用。
    private static func reservePort() throws -> (Int, FileHandle) {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        try check(socket >= 0, "无法申请本机套接字")
        let handle = FileHandle(fileDescriptor: socket, closeOnDealloc: true)
        var address = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(socket, $0, size) == 0 && listen(socket, 1) == 0 && getsockname(socket, $0, &size) == 0
            }
        }
        try check(bound, "无法预留本机端口")
        return (Int(UInt16(bigEndian: address.sin_port)), handle)
    }

    /// 等待服务收到子进程的就绪、失败或退出通知，避免固定延迟导致误判。
    private static func wait(_ service: ExternalAccessService, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !ready() {
            try check(ContinuousClock.now < deadline, "等待服务超时，当前状态为 \(service.status)")
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    /// 使用合成的旧令牌验证本机存储、服务重建和轮换，配置中不出现令牌。
    private static func checkLocalToken(_ defaults: UserDefaults) throws {
        let identifier = "test.betterfi." + UUID().uuidString
        let root = FileManager.default.temporaryDirectory
        let store = try ExternalAccessToken(identifier: identifier, support: root)
        defer {
            defaults.removeObject(forKey: ExternalAccessToken.localStorageKey)
            try? FileManager.default.removeItem(at: store.file.directory)
        }
        // 首次使用创建本机文件，后续读取不再依赖存储选项。
        let initial = try store.value(defaults: defaults)
        let repeated = try store.value(defaults: defaults)
        try check(initial.count == 43 && initial == repeated, "首次生成的本机令牌未能复用")
        try store.file.remove()
        let missing = try? store.value(defaults: defaults)
        try check(missing == nil, "本机令牌丢失后静默换新")
        // 旧版已保存的本机令牌必须原样沿用。
        try store.file.write(Data(repeating: 0, count: 32))
        let original = try store.value(defaults: defaults)
        try check(original == String(repeating: "A", count: 43), "迁移后客户端令牌发生变化")
        let rotated = try store.value(rotate: true, defaults: defaults)
        let after = try ExternalAccessToken(identifier: identifier, support: root).value(defaults: defaults)
        try check(original != rotated && rotated == after && after.count == 43, "文件模式重置令牌后未持久化")
        try check(defaults.object(forKey: ExternalAccessToken.localStorageKey) is Bool, "偏好应只记录是否已创建本机令牌")
    }

    /// 以临时偏好模拟首次运行和下次启动，不接触应用自身的钥匙串与配置。
    static func main() async throws {
        try check(CommandLine.arguments.count == 2, "请传入 BetterFI.Mac.ExternalAccess 的可执行文件路径")
        let executable = URL(fileURLWithPath: CommandLine.arguments[1])
        let domain = "BetterFI.ExternalAccessChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        try checkLocalToken(defaults)
        let (port, reservation) = try reservePort()
        var settings = ExternalAccessSettings(httpEnabled: true, mcpEnabled: true, port: port)
        var notices: [String] = []

        // 首次启动默认关闭。非法端口不得提交，凭据不可用时保留用户的有效设置。
        var reads = 0
        let initial = ExternalAccessService(defaults: defaults, executable: executable) { _ in
            reads += 1
            throw Failure(description: "模拟拒绝访问凭据")
        }
        initial.attach(notify: { notices.append($0) }, handle: { _ in [:] })
        initial.apply(ExternalAccessSettings(httpEnabled: true, port: 1023))
        initial.apply(ExternalAccessSettings(httpEnabled: true, port: 65536))
        try check(reads == 0 && !initial.isRunning && initial.settings == ExternalAccessSettings(), "默认设置或端口校验异常")
        initial.apply(settings)
        try check(reads == 1 && !initial.isRunning && initial.settings == settings, "凭据失败时错误启动了服务")

        // 第二次启动恢复偏好，显式注入可轮换的模拟凭据和记录调用的处理函数。
        let original = String(repeating: "A", count: 43)
        let rotated = String(repeating: "B", count: 43)
        var token = original
        var denyRotation = false
        var calls: [String] = []
        // 使用超过管道缓冲区的模拟图像，验证长消息不会阻塞主线程或和日志混在一起。
        let image = Data(repeating: 7, count: 240_000).base64EncodedString()
        let service = ExternalAccessService(defaults: defaults, executable: executable) { rotate in
            if rotate && denyRotation { throw Failure(description: "模拟轮换失败") }
            if rotate { token = rotated }
            reads += 1
            return token
        }
        let disabled = ExternalAccessSettings(port: port)
        defer { if service.settings.enabled { service.apply(disabled) } }
        try check(service.settings == settings && reads == 1, "未恢复偏好或过早读取凭据")
        service.log("停用期间的消息")
        // 与正式游戏模型共用七圣会话，只模拟任务是否运行和任务进程的管道。
        let recovery = TcgRecoverySession(defaults: defaults)
        let duel = Duel()
        // 每次模拟取帧都换一个编号，用于核对真实管道的参数传递与重复操作错误。
        var boardFrame: String?
        // 用可停止的模拟任务验证进入游戏的受理回执和后续进度，避免实际拉起游戏。
        var gameEntryState = "idle"
        service.onDisconnect = { recovery.disconnectMcp() }
        service.attach(notify: { notices.append($0) }) { request in
            calls.append(request.method)
            if request.method == "status" {
                return ["task": gameEntryState == "entering" ? "enterGame" : "idle", "gameEntryState": gameEntryState]
            }
            if request.method == "stop", gameEntryState == "entering" {
                gameEntryState = "stopped"
                return ["accepted": true, "task": "enterGame"]
            }
            if request.method == "tcgBoard" || request.method == "tcgStep" {
                let sent = request.method == "tcgStep"
                if sent {
                    guard let boardFrame, request.arguments?.frameId == boardFrame,
                          request.arguments?.action == "hand" else { return ["error": "模拟画面已失效"] }
                } else if request.arguments != nil {
                    return ["error": "等待时间不应传到 Swift"]
                }
                let next = UUID().uuidString.lowercased()
                boardFrame = next
                return ["phase": "myAction", "actions": ["hand", "skills"], "frameId": next,
                        "sent": sent, "mimeType": "image/jpeg", "data": image]
            }
            if request.method == "tcgRecovery" { return recovery.poll(running: duel.running) }
            if request.method == "resolveTcgRecovery" {
                guard duel.running, let id = request.arguments?.requestId, let action = request.arguments?.action else {
                    return ["error": "请先取得本局有效的七圣求助。"]
                }
                return recovery.resolve(id: id, action: action, focus: request.arguments?.focus)
            }
            if request.method == "screenshot" { return ["mimeType": "image/jpeg", "data": image] }
            if request.method == "start" {
                if request.arguments?.task == "enterGame" {
                    gameEntryState = "entering"
                    return ["accepted": true, "task": "enterGame"]
                }
                return ["error": request.arguments?.task == "tcg" ? "模拟窗口不可用" : "参数异常"]
            }
            if request.method == "setTrigger" {
                return ["enabled": request.arguments?.enabled ?? true, "trigger": request.arguments?.trigger ?? ""]
            }
            return ["probe": request.method]
        }

        // 自动启动遇到占用后可以原样重试，不必切换协议。
        try await wait(service) { service.status.contains("占用") }
        try check(!service.isRunning && service.canRetry, "端口被占用时应允许重试")
        try reservation.close()
        service.apply(service.settings)
        try await wait(service) { service.isRunning }
        try check(!service.canRetry && service.status.contains("127.0.0.1:\(port)"), "未展示实际监听端口")

        // 仅访问测试端口，不共享用户的缓存、Cookie 或客户端配置。
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        /// 对 HTTP API 使用当前或指定的旧令牌，MCP 通过同一监听端口列出实际发布的工具。
        @discardableResult
        func request(_ path: String, expected: Int = 200, bearer: String? = nil, rpc: String? = nil) async throws -> Data {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!, timeoutInterval: 6)
            request.setValue("Bearer \(bearer ?? token)", forHTTPHeaderField: "Authorization")
            if path == "/api/v1/tasks/stop" || path == "/mcp" { request.httpMethod = "POST" }
            if path == "/mcp" {
                request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let message = rpc ?? #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}"#
                request.httpBody = Data(message.utf8)
            }
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            try check(code == expected, "\(path) 返回 \(code)，预期 \(expected)")
            return data
        }

        /// 用真实 MCP 协议查询或控制任务，兼容 JSON 与 SSE 两种响应。
        func callTool(_ name: String, _ arguments: [String: Any] = [:]) async throws -> [String: Any] {
            let body = try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": name, "arguments": arguments]
            ])
            let data = try await request("/mcp", rpc: String(decoding: body, as: UTF8.self))
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let json = line.hasPrefix("data:") ? line.dropFirst(5) : line
                if let reply = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                   let result = reply["result"] as? [String: Any] { return result }
            }
            throw Failure(description: "未收到 \(name) 的 MCP 工具结果")
        }

        // 状态响应与日志通过同一写队列交付，收到响应后日志应已到达子进程。
        let longMessage = String(repeating: "七", count: 600)
        service.log("")
        service.log(longMessage, source: "七圣")
        try await request("/api/v1/tasks/stop", expected: 404)
        let status = try await request("/api/v1/status")
        let state = try JSONDecoder().decode([String: String].self, from: status)
        try check(state["gameEntryState"] == "idle" && calls == ["status"], "状态未转发或未授权停止被执行")
        let logs = try await request("/api/v1/logs")
        let entries = try JSONSerialization.jsonObject(with: logs) as? [[String: Any]]
        try check(entries?.count == 1 && entries?.first?["source"] as? String == "七圣"
                  && entries?.first?["message"] as? String == String(longMessage.prefix(512)), "日志来源、截断或过滤异常")

        // 连续提交不等待重启，仅允许最后的权限组合生效。
        let before = reads
        settings.allowScreenshot = true
        service.apply(settings)
        service.apply(disabled)
        settings.allowScreenshot = false
        settings.allowControl = true
        service.apply(settings)
        try check(!service.isRunning, "旧进程退出前仍显示可用")
        try await wait(service) { service.isRunning }
        try check(reads == before + 1 && service.settings == settings, "连续设置产生了多次重启")
        let controls = String(decoding: try await request("/mcp"), as: UTF8.self)
        try check(controls.contains("start_bgi_task") && !controls.contains("get_bgi_screenshot"), "控制与截图授权未隔离")
        try await request("/api/v1/tasks/stop")
        try check(calls == ["status", "stop"], "未正确传递停止请求")
        let start = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"start_bgi_task","arguments":{"task":"tcg"}}}"#
        let startResult = String(decoding: try await request("/mcp", rpc: start), as: UTF8.self)
        try check(startResult.contains(#""isError":true"#) && calls.last == "start", "业务错误没有反馈给 AI")
        let toggle = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"set_bgi_trigger","arguments":{"trigger":"autoPick","enabled":false}}}"#
        let toggleResult = String(decoding: try await request("/mcp", rpc: toggle), as: UTF8.self)
        try check(toggleResult.contains(#""enabled":false"#) && toggleResult.contains("autoPick"), "开关参数透传失败")

        // 只开启控制权限即可启动。受理后还需查询进度，停止任务后保留停止状态。
        let entry = try await callTool("start_bgi_task", ["task": "enterGame"])["structuredContent"] as? [String: Any]
        try check(entry?["accepted"] as? Bool == true && entry?["task"] as? String == "enterGame", "进入请求未受理")
        let entering = try await callTool("get_bgi_runtime_status")["structuredContent"] as? [String: String]
        try check(entering?["task"] == "enterGame" && entering?["gameEntryState"] == "entering", "未收到进入进度")
        let stop = try await callTool("stop_bgi_task")["structuredContent"] as? [String: Any]
        let stopped = try await callTool("get_bgi_runtime_status")["structuredContent"] as? [String: String]
        try check(stop?["accepted"] as? Bool == true && stopped?["task"] == "idle" &&
                  stopped?["gameEntryState"] == "stopped", "停止进入游戏后任务状态错误")
        try check(calls == ["status", "stop", "start", "setTrigger", "start", "status", "stop", "status"],
                  "进入游戏时调用了额外操作")
        let beforeRevocation = calls
        settings.allowControl = false
        settings.allowScreenshot = true
        service.apply(settings)
        try await wait(service) { service.isRunning }
        let screenshots = String(decoding: try await request("/mcp"), as: UTF8.self)
        try check(screenshots.contains("get_bgi_screenshot") && !screenshots.contains("start_bgi_task"), "撤销控制后工具未刷新")
        try await request("/api/v1/tasks/stop", expected: 404)
        try check(calls == beforeRevocation, "控制权限撤销后仍收到停止请求")
        let shot = #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_bgi_screenshot","arguments":{}}}"#
        let result = String(decoding: try await request("/mcp", rpc: shot), as: UTF8.self)
        try check(result.contains("image/jpeg") && result.contains(image), "图像经过 Swift 管道或 MCP 后内容不完整")

        /// 用真实 MCP 协议查询七圣求助或回复一项建议。
        func recoveryTool(_ id: String? = nil, action: String = "pick3", focus: Int = 2) async throws -> [String: Any] {
            let name = id == nil ? "wait_bgi_tcg_recovery" : "resolve_bgi_tcg_recovery"
            var arguments: [String: Any] = ["timeoutSeconds": 0]
            if let id { arguments = ["requestId": id, "action": action, "focus": focus] }
            return try await callTool(name, arguments)
        }

        // 双授权仅提供入口。无游戏时等待直接返回，开始值守后才向模拟任务进程请求画面。
        try check(!screenshots.contains("wait_bgi_tcg_recovery") && !controls.contains("resolve_bgi_tcg_recovery"),
                  "单独授权时不应该发布求助工具")
        let stepTools = [#""name":"get_bgi_tcg_board""#, #""name":"step_bgi_tcg""#]
        try check(stepTools.allSatisfy { !screenshots.contains($0) && !controls.contains($0) },
                  "单独授予截图或控制权限时不应发布逐步出牌工具")
        settings.allowControl = true
        service.apply(settings)
        try await wait(service) { service.isRunning }

        // 双授权后通过子进程观察牌局并使用上一步的画面编号出牌，无需启动自动策略或值守。
        let combined = String(decoding: try await request("/mcp"), as: UTF8.self)
        try check(stepTools.allSatisfy { combined.contains($0) }, "双授权后未发布逐步出牌工具")
        let beforeStep = calls.count
        let board = try await callTool("get_bgi_tcg_board", ["waitMilliseconds": 10])
        guard let first = board["structuredContent"] as? [String: Any], let frameId = first["frameId"] as? String else {
            throw Failure(description: "未收到七圣画面编号")
        }
        try check(first["sent"] as? Bool == false && frameId == boardFrame, "观察局面时错误发键或帧编号不符")
        let move = ["frameId": frameId, "action": "hand"]
        let step = try await callTool("step_bgi_tcg", move)
        let next = step["structuredContent"] as? [String: Any]
        let pictureBlocks = (step["content"] as? [[String: Any]])?.filter { $0["type"] as? String == "image" }
        try check(next?["sent"] as? Bool == true && next?["frameId"] as? String == boardFrame && boardFrame != frameId &&
                  next?["actions"] as? [String] == ["hand", "skills"] && next?["data"] == nil &&
                  pictureBlocks?.count == 1 && pictureBlocks?.first?["data"] as? String == image,
                  "逐步出牌后未正确返回新编号、动作和完整画面")
        let duplicate = try await callTool("step_bgi_tcg", move)
        try check(duplicate["isError"] as? Bool == true && !recovery.monitoring &&
                  calls.dropFirst(beforeStep).elementsEqual(["tcgBoard", "tcgStep", "tcgStep"]),
                  "重复出牌错误未反馈，或逐步操作触发了其他任务")

        let idle = try await recoveryTool()["structuredContent"] as? [String: Any]
        try check(idle?["running"] as? Bool == false && !recovery.monitoring, "未开局时错误启动值守")
        duel.running = true
        recovery.begin(send: duel.receive, report: { notices.append($0) })
        try check(!recovery.localEnabled && !duel.gate.enabled, "未请求值守就启动了图像处理")
        _ = try await recoveryTool()
        try check(recovery.monitoring && duel.gate.enabled, "等待工具没有通知七圣任务")

        // 用合成的稳定替补场景生成真实编号，先验证过期求助不包含画面，再发布当前帧。
        let context = TcgRecoveryContext(kind: "replacement", phase: "characterTakenOut", evidence: "pick:1:2",
                                         actions: ["pick2", "pick3"], focus: 2, defeated: [1])
        let now = ProcessInfo.processInfo.systemUptime
        let reason = "模拟等待替补"
        recovery.update(TcgRecoveryRequest(requestId: "expired", createdAt: now - TcgRecoveryRequest.lifetime,
                                           reason: reason, context: context, data: image))
        let expired = try await recoveryTool()
        try check(!recovery.pending && (expired["content"] as? [Any])?.count == 1, "过期画面仍可读取")
        _ = duel.gate.observe(context, reason: reason, now: now - 4) { image }
        guard case .open(let current) = duel.gate.observe(context, reason: reason, now: now, image: { image }) else {
            throw Failure(description: "稳定的替补画面未产生求助")
        }
        recovery.update(current)
        let event = try await recoveryTool()
        let details = event["structuredContent"] as? [String: Any]
        let blocks = event["content"] as? [[String: Any]]
        let picture = blocks?.first { $0["type"] as? String == "image" }
        try check(details?["requestId"] as? String == current.requestId && details?["data"] == nil &&
                  details?["actions"] as? [String] == ["pick2", "pick3", "wait", "stop"] &&
                  picture?["mimeType"] as? String == "image/jpeg" && picture?["data"] as? String == image,
                  "求助编号、动作或图像未正确传递")

        // 旧编号、阵亡目标和错误金勾都不能消费当前请求。合法建议只能抵达任务进程一次。
        for (id, action, focus) in [("expired", "pick3", 2), (current.requestId, "pick1", 2), (current.requestId, "pick3", 3)] {
            let denied = try await recoveryTool(id, action: action, focus: focus)
            try check(denied["isError"] as? Bool == true && duel.replies == 0 && recovery.pending, "非法建议影响当前局面")
        }
        let accepted = try await recoveryTool(current.requestId)["structuredContent"] as? [String: Any]
        let replay = try await recoveryTool(current.requestId)
        let decision = duel.gate.take(now: ProcessInfo.processInfo.systemUptime)?.0
        try check(accepted?["accepted"] as? Bool == true && replay["isError"] as? Bool == true &&
                  duel.replies == 1 && !recovery.pending && decision?.requestId == current.requestId &&
                  decision?.action == "pick3" && decision?.focus == 2, "建议回执、重复拦截或任务接收错误")

        // 撤销截图授权时清除待处理的画面，重新授权并值守后也无法再使用旧编号。
        recovery.update(TcgRecoveryRequest(requestId: "revoked", createdAt: now, reason: reason, context: context, data: image))
        try check(recovery.pending, "撤权前未建立求助")
        settings.allowScreenshot = false
        service.apply(settings)
        try check(!duel.gate.enabled && !recovery.pending && !recovery.monitoring, "撤权后未清除画面或停止求助")
        try await wait(service) { service.isRunning }
        let revoked = String(decoding: try await request("/mcp"), as: UTF8.self)
        try check(!revoked.contains("bgi_tcg_recovery"), "撤权后仍能发现七圣求助工具")
        try check(stepTools.allSatisfy { !revoked.contains($0) }, "撤权后仍能发现逐步出牌工具")
        settings.allowScreenshot = true
        service.apply(settings)
        try await wait(service) { service.isRunning }
        _ = try await recoveryTool()
        let stale = try await recoveryTool("revoked")
        try check(stale["isError"] as? Bool == true && duel.replies == 1, "重新授权后旧编号仍能生效")
        recovery.finish()
        duel.running = false

        // 轮换失败不影响已有连接，成功后旧令牌必须同时失去 HTTP 和 MCP 权限。
        denyRotation = true
        service.regenerateToken()
        try check(service.isRunning && token == original, "轮换失败中断了原有服务")
        try await request("/api/v1/health", bearer: original)
        denyRotation = false
        service.regenerateToken()
        try await wait(service) { service.isRunning }
        try await request("/api/v1/health", expected: 401, bearer: original)
        try await request("/mcp", expected: 401, bearer: original)
        try await request("/api/v1/health", bearer: rotated)
        try await request("/mcp", bearer: rotated)
        let messages = notices + [service.maskedToken, service.status]
        try check(service.maskedToken.hasSuffix(rotated.suffix(4)) &&
                  !messages.contains { $0.contains(original) || $0.contains(rotated) }, "界面提示泄露令牌或掩码未更新")

        // 关闭后验证套接字已经释放，且下次启动不会恢复先前启用的服务。
        service.apply(disabled)
        try await wait(service) { service.status == "外部访问已关闭" }
        do {
            try await request("/api/v1/health")
            throw Failure(description: "所有协议关闭后仍可访问")
        } catch let error as URLError where error.code == .cannotConnectToHost {}
        try check(!service.isRunning, "已关闭但状态未更新")
        let restored = ExternalAccessService(defaults: defaults, executable: executable) { _ in original }
        try check(restored.settings == disabled, "关闭状态未保存")
        print("外部服务偏好、启动与重试、日志转发、自动进入游戏控制、七圣求助与逐步出牌、权限切换、令牌轮换和关闭检查通过。")
    }
}
