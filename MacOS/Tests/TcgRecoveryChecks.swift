import Foundation

/// 在隔离的管道和模拟时钟下验证七圣进程的求助时序、过期保护与帧协议。
@main
@MainActor
enum TcgRecoveryChecks {
    /// 当前只剩两名角色，金勾暂时不能由识别器直接确认。
    private static let replacement = TcgRecoveryContext(kind: "replacement", phase: "characterTakenOut",
        evidence: "replacement-1", actions: ["pick2", "pick3"], focus: nil, defeated: [1])
    /// 不明弹窗永远没有可直接发键的候选。
    private static let unknown = TcgRecoveryContext(kind: "unknown", phase: "unknown",
        evidence: "unknown-2", actions: [], focus: nil, defeated: [])

    /// 等待和普通本地操作不应触发编码。切换局面后先撤回旧请求，再重新累计时间。
    static func main() async throws {
        var gate = TcgRecoveryGate()
        var encoded = 0
        func observe(_ context: TcgRecoveryContext?, _ now: TimeInterval) -> TcgRecoveryGate.Event? {
            gate.observe(context, reason: "等待金勾", now: now) {
                encoded += 1
                return "YXNk"
            }
        }

        precondition(observe(replacement, 0) == nil && observe(replacement, 5) == nil && encoded == 0)
        gate.configure(enabled: true)
        precondition(observe(replacement, 6) == nil && observe(replacement, 8.99) == nil)
        guard case .open(let first) = observe(replacement, 9) else { fatalError("持续阵亡界面没有触发求助") }
        precondition(observe(replacement, 10) == nil && encoded == 1)
        for (action, focus) in [("pick1", 2), ("pick2", 1), ("pick2", 0), ("pick2", 4), ("Y", 3), ("cancelPreview", 3)] {
            gate.receive(.init(requestId: first.requestId, action: action, focus: focus))
            precondition(gate.take(now: 11) == nil)
        }
        let valid = TcgRecoveryDecision(requestId: first.requestId, action: "pick3", focus: 2)
        gate.receive(valid)
        guard case .clear = observe(unknown, 12) else { fatalError("未撤销已变化的局面") }
        precondition(gate.take(now: 12) == nil)
        precondition(observe(unknown, 23) == nil)
        guard case .open(let second) = observe(unknown, 24) else { fatalError("稳定未知画面没有报告") }
        gate.receive(valid)
        precondition(gate.take(now: 25) == nil)
        gate.receive(.init(requestId: second.requestId, action: "wait", focus: nil))
        guard let (wait, _) = gate.take(now: 26) else { fatalError("无法处理观察建议") }
        let empty = try wait.prefix(context: unknown)
        precondition(empty.isEmpty && observe(unknown, 27) == nil)

        // 同一画面不得立即再次求助。新的替补页面不用等待上一场景的冷却。
        precondition(observe(replacement, 28) == nil)
        guard case .open(let current) = observe(replacement, 31) else { fatalError("未识别新一轮替补") }
        gate.receive(.init(requestId: current.requestId, action: "pick3", focus: 2))
        gate.receive(.init(requestId: current.requestId, action: "stop", focus: nil))
        guard let (decision, context) = gate.take(now: 31.1) else { fatalError("未接收有效建议") }
        precondition(decision.action == "pick3" && gate.take(now: 31.2) == nil)
        let packet = try decision.prefix(context: context)
        let size = packet.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian }
        precondition(packet.prefix(4) == Data(count: 4) && Int(size) == packet.count - 8 && size <= 1024)
        let body = try JSONSerialization.jsonObject(with: packet.dropFirst(8)) as! [String: Any]
        precondition(body.count == 3 && body["action"] as? String == "pick3" && body["focus"] as? Int == 2)
        precondition(body["evidence"] as? String == replacement.evidence)

        // 到期、失焦后清空、关闭权限三种路径都不允许旧回复产生输入。
        guard case .open(let expired) = observe(replacement, 49) else { fatalError("没有二次观察") }
        gate.receive(.init(requestId: expired.requestId, action: "pick2", focus: 2))
        precondition(gate.take(now: 79) == nil)
        guard case .clear = observe(replacement, 79) else { fatalError("没有撤回超时请求") }
        guard case .open = observe(replacement, 80), case .clear = observe(nil, 81) else { fatalError("棋盘恢复时未取消请求") }
        gate.configure(enabled: false)
        gate.receive(valid)
        precondition(gate.take(now: 82) == nil && observe(replacement, 150) == nil)

        // 同局异常抖动也只能产生有限次请求。
        gate.configure(enabled: true)
        for n in 0..<30 {
            _ = observe(replacement, 200 + Double(n) * 40)
            _ = observe(replacement, 205 + Double(n) * 40)
        }
        precondition(encoded == 12)
        try await checkPipe()
        print("七圣求助延迟、截屏上限、过期与重放保护、建议前缀、管道拆包和日志隔离检查通过。")
    }

    /// 将超过管道容量的图片拆分写入，混入普通状态、撤销及损坏的求助，确认日志里不会出现 Base64。
    private static func checkPipe() async throws {
        let request = TcgRecoveryRequest(requestId: "mock", createdAt: 0, reason: "等待金勾",
                                         context: replacement, data: Data(repeating: 15, count: 300_000).base64EncodedString())
        let fixture = try JSONEncoder().encode(request)
        let pipe = Pipe()
        let producer = Task.detached {
            let file = pipe.fileHandleForWriting
            try file.write(contentsOf: Data("已开始\n@tcg ".utf8) + fixture.prefix(30))
            try file.write(contentsOf: fixture.dropFirst(30))
            try file.write(contentsOf: Data("\n@tcg \n@tcg 损坏内容\n已结束\n@tcg ".utf8))
            try file.close()
        }
        var statuses: [String] = []
        var data: [String?] = []
        let last = await TcgRecoveryStream.read(pipe.fileHandleForReading, onRequest: { data.append($0?.data) },
                                                report: { statuses.append($0) })
        try await producer.value
        precondition(last == "已结束" && statuses == ["已开始", "已结束"])
        precondition(data == [request.data, nil, nil])
    }
}
