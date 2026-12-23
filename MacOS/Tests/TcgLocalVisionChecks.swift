import Darwin
import Foundation

/// 只在本机回环地址模拟 OpenAI 兼容服务。测试数据为固定字节，不读取窗口或模型配置。
@main
enum TcgLocalVisionChecks {
    /// 占位画面，不代表真实账号或游戏内容。
    private static let image = Data([255, 216, 255, 217]).base64EncodedString()
    /// 模拟当前棋盘信息。
    private static let context = #"{"kind":"replacement","defeated":[2]}"#
    /// 模拟无法归类且没有安全候选的画面。
    private static let unknown = #"{"kind":"unknown","actions":[]}"#

    /// 系统分配临时端口，测试中所有请求均发往这一个本机监听器。
    private static func listenLocally() -> (FileHandle, Int) {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        precondition(fd >= 0)
        var address = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, size) == 0 && listen(fd, 1) == 0 && getsockname(fd, $0, &size) == 0
            }
        }
        precondition(bound)
        return (FileHandle(fileDescriptor: fd, closeOnDealloc: true), Int(UInt16(bigEndian: address.sin_port)))
    }

    /// 为测试监听器和请求体读取设置等待上限。
    private static func readable(_ socket: FileHandle, milliseconds: Int32 = 3000) -> Bool {
        var item = pollfd(fd: socket.fileDescriptor, events: Int16(POLLIN), revents: 0)
        return Darwin.poll(&item, 1, milliseconds) == 1 && item.revents & Int16(POLLIN) != 0
    }

    /// 在独立任务中发起待测请求，保留取消句柄以验证超时前退出。
    private static func ask(_ port: Int, model: String = "test-model", observing: Bool = false) -> Task<TcgLocalVision.Decision, Error> {
        Task.detached {
            try await TcgLocalVision.decide(port: port, model: model, jpegBase64: image, context: observing ? unknown : context,
                                            actions: observing ? [] : ["pick1", "pick3", "cancelPreview", "closeHand", "wait", "stop", "Y"])
        }
    }

    /// 核对回环路径、无凭据请求头、模型输入和图像数据的传输方式。
    private static func acceptRequest(_ listener: FileHandle, port: Int, observing: Bool = false,
                                      board: TcgRecoveryContext? = nil) throws -> FileHandle {
        precondition(readable(listener))
        let fd = Darwin.accept(listener.fileDescriptor, nil, nil)
        precondition(fd >= 0)
        let client = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var request = Data()
        while true {
            precondition(readable(client))
            let chunk = client.availableData
            precondition(!chunk.isEmpty && request.count < 64_000)
            request.append(chunk)
            guard let delimiter = request.range(of: Data("\r\n\r\n".utf8)) else { continue }
            let header = String(decoding: request[..<delimiter.lowerBound], as: UTF8.self).lowercased()
            precondition(header.hasPrefix("post /v1/chat/completions http/1.1\r\n"))
            precondition(header.contains("host: 127.0.0.1:\(port)") && header.contains("cache-control: no-store"))
            precondition(!header.contains("authorization:") && !header.contains("cookie:"))
            let length = header.components(separatedBy: "\r\n").first { $0.hasPrefix("content-length: ") }!
            let data = request[delimiter.upperBound...]
            guard data.count >= Int(length.dropFirst("content-length: ".count))! else { continue }
            let body = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            precondition(body["model"] as? String == "test-model" && body["stream"] as? Bool == false)
            let messages = body["messages"] as! [[String: Any]]
            precondition(messages.count == 2 && messages[0]["role"] as? String == "system")
            let prompt = messages[0]["content"] as! String
            precondition(prompt.contains("wait") && !prompt.contains("stop"))
            precondition(prompt.contains("scene") == observing && prompt.contains("pick1") != observing)
            let content = messages[1]["content"] as! [[String: Any]]
            if let board {
                let state = try JSONDecoder().decode(TcgRecoveryContext.self, from: Data((content[0]["text"] as! String).utf8))
                precondition(state == board)
            } else {
                precondition(content[0]["text"] as? String == (observing ? unknown : context))
            }
            let imageURL = content[1]["image_url"] as! [String: String]
            precondition(imageURL["url"] == "data:image/jpeg;base64," + image)
            return client
        }
    }

    /// 组织 chat/completions 响应，同时下发 Cookie，后续请求仍不得携带。
    private static func respond(_ client: FileHandle, content: String) throws {
        let data = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
        let headers = "HTTP/1.1 200 OK\r\nContent-Length: \(data.count)\r\nSet-Cookie: secret=mock\r\nConnection: close\r\n\r\n"
        try client.write(contentsOf: Data(headers.utf8) + data)
        try client.close()
    }

    /// 失败时客户端不能把模型文本或底层连接错误带到日志里。
    private static func expectFailure(_ task: Task<TcgLocalVision.Decision, Error>, containing hint: String) async {
        do {
            _ = try await task.value
            preconditionFailure("不应接受本次模型建议")
        } catch {
            precondition(error.localizedDescription.contains(hint) && !error.localizedDescription.contains("secret"))
        }
    }

    /// 不启动 MCP 客户端，验证本机自动模式收到任务求助后能够自行发起请求，再向七圣进程交回建议。
    @MainActor
    private static func checkSession(_ listener: FileHandle, port: Int) async throws {
        let domain = "BetterFI.TcgLocalCheck.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let session = TcgRecoverySession(defaults: defaults)
        precondition(!session.localEnabled && !session.monitoring)
        session.localEnabled = true
        session.localPort = String(port)
        session.localModel = "test-model"
        var commands: [Data] = []
        var reports: [String] = []
        session.begin(send: { commands.append($0) }, report: { reports.append($0) })
        defer { session.finish() }
        precondition(commands == [Data("enableRecovery\n".utf8)])
        for observing in [false, true] {
            let board = TcgRecoveryContext(kind: observing ? "unknown" : "replacement", phase: "unknown",
                evidence: UUID().uuidString, actions: observing ? [] : ["pick1", "pick3"], focus: nil, defeated: [2])
            let request = TcgRecoveryRequest(requestId: UUID().uuidString, createdAt: ProcessInfo.processInfo.systemUptime,
                                             reason: "等待画面", context: board, data: image)
            let reply = observing ? #"{"action":"wait","scene":"popup"}"# : #"{"action":"pick3","focus":1}"#
            let responder = Task.detached {
                let client = try acceptRequest(listener, port: port, observing: observing, board: board)
                try respond(client, content: reply)
            }
            let count = commands.count
            session.update(request)
            try await responder.value
            let deadline = ContinuousClock.now + .seconds(4)
            while commands.count == count && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            precondition(commands.count == count + 1 && !session.pending)
            let decision = try JSONDecoder().decode(TcgRecoveryDecision.self, from: commands.last!)
            precondition(decision.requestId == request.requestId)
            precondition(decision.action == (observing ? "wait" : "pick3") && decision.focus == (observing ? nil : 1))
            if observing { precondition(reports.last?.contains("异常弹窗") == true) }
        }
        precondition(!reports.contains(where: { $0.contains(image) }))
    }

    /// 完整链路测试，不访问公网或正在运行的其他服务。
    static func main() async throws {
        let (listener, port) = listenLocally()
        defer { try? listener.close() }
        try await checkSession(listener, port: port)
        for invalid in [0, 1023, 65536] { await expectFailure(ask(invalid), containing: "端口") }
        await expectFailure(ask(port, model: "  "), containing: "模型名称")
        precondition(!readable(listener, milliseconds: 50))

        // 目标角色与当前金勾可以不同，禁止把两者混为一谈。
        for (content, action, focus) in [
            (#"{"action":"pick1","focus":3}"#, "pick1", 3 as Int?),
            (#"{"action":"pick3","focus":1}"#, "pick3", 1),
            (#"{"action":"cancelPreview"}"#, "cancelPreview", nil),
            (#"{"action":"closeHand","focus":null}"#, "closeHand", nil),
            (#"{"action":"wait"}"#, "wait", nil)
        ] {
            let task = ask(port)
            try respond(acceptRequest(listener, port: port), content: content)
            let decision = try await task.value
            precondition(decision.action == action && decision.focus == focus && decision.hint == nil)
        }

        // 无安全候选时仅允许 wait。固定提示不透传模型原文，旧版无分类响应仍有效。
        for (scene, hint) in [
            ("popup", "出现了异常弹窗"), ("payment", "正在等待技能支付"), ("replacement", "可能需要选择替补角色"),
            ("opponent", "正在等待对方行动"), ("animation", "正在播放对局动画"), ("finished", "对局可能已结束"),
            ("other", "当前画面类型不明"), ("", "")
        ] {
            let task = ask(port, observing: true)
            let content = scene.isEmpty ? #"{"action":"wait"}"# : #"{"action":"wait","focus":null,"scene":"\#(scene)"}"#
            try respond(acceptRequest(listener, port: port, observing: true), content: content)
            let decision = try await task.value
            precondition(decision.action == "wait" && decision.focus == nil)
            precondition(decision.hint == (hint.isEmpty ? nil : hint))
        }
        for content in [
            #"{"action":"pick1","focus":1,"scene":"replacement"}"#, #"{"action":"stop","scene":"finished"}"#,
            #"{"action":"cancelPreview"}"#, #"{"action":"closeHand"}"#, #"{"action":"wait","focus":1,"scene":"popup"}"#,
            #"{"action":"wait","scene":"secret"}"#, #"{"action":"wait","scene":"popup","hint":"secret"}"#, #"{"scene":"other"}"#
        ] {
            let task = ask(port, observing: true)
            try respond(acceptRequest(listener, port: port, observing: true), content: content)
            await expectFailure(task, containing: "未返回有效")
        }

        // 拒绝阵亡位置、未授权操作、未知字段、非法 JSON、非整数焦点及超限响应。
        for content in [
            #"{"action":"pick2","focus":1}"#, #"{"action":"stop"}"#, #"{"action":"Y"}"#,
            #"{"action":"pick1"}"#, #"{"action":"pick1","focus":null}"#, #"{"action":"pick1","focus":-1}"#,
            #"{"action":"pick1","focus":4}"#, #"{"action":"pick1","focus":1.1}"#, #"{"action":"pick1","focus":true}"#,
            #"{"action":"pick1","focus":"1"}"#, #"{"action":"wait","focus":1}"#, #"{"action":"wait","secret":"Y"}"#,
            #"{"action":"pick1","focus":1,"scene":"replacement"}"#,
            #"{"focus":1}"#, #"[{"action":"wait"}]"#, "不是 JSON", String(repeating: "secret", count: 12_000)
        ] {
            let task = ask(port)
            try respond(acceptRequest(listener, port: port), content: content)
            await expectFailure(task, containing: "未返回有效")
        }

        // 307 会保留请求体，即使跳转目标也在本机仍须拒绝，确保头和图片都没有重发。
        let redirect = ask(port)
        let target = try acceptRequest(listener, port: port)
        let reply = "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:\(port)/secret\r\nContent-Length: 0\r\n\r\n"
        try target.write(contentsOf: Data(reply.utf8))
        try target.close()
        await expectFailure(redirect, containing: "未返回有效")
        precondition(!readable(listener, milliseconds: 150))

        // 模拟收到部分响应时用户停止任务，取消不应等到资源超时。
        let operation = ask(port)
        let slow = try acceptRequest(listener, port: port)
        try slow.write(contentsOf: Data("HTTP/1.1 200 OK\r\nContent-Length: 200\r\n\r\n{".utf8))
        try await Task.sleep(for: .milliseconds(100))
        let cancelledAt = ContinuousClock.now
        operation.cancel()
        do {
            _ = try await operation.value
            preconditionFailure("取消后不得返回动作")
        } catch is CancellationError {}
        precondition(ContinuousClock.now - cancelledAt < .seconds(2))
        try slow.close()

        // 单独传入 --timeout 才等待实际的 12 秒限时，日常自检无需长时间等待。
        if CommandLine.arguments.contains("--timeout") {
            let start = ContinuousClock.now
            let timeout = ask(port)
            let silent = try acceptRequest(listener, port: port)
            await expectFailure(timeout, containing: "超时")
            precondition((.seconds(11)...(.seconds(15))).contains(ContinuousClock.now - start))
            try silent.close()
        }
        print("七圣本机视觉模型回环请求、仅观察分类、动作校验、重定向与取消检查通过。")
    }
}
