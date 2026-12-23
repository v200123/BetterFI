import Foundation

/// 识别器提供的当前局面。可选操作只在该局面持续成立时有效。
struct TcgRecoveryContext: Codable, Equatable, Sendable {
    /// 替补、技能预览、手牌或暂时无法分类的局面。
    let kind: String
    /// 本地识别的游戏阶段。
    let phase: String
    /// 本局状态和画面证据的组合，交给识别器在新帧复查。
    let evidence: String
    /// 本地允许模型建议的动作，永远不含键码。
    let actions: [String]
    /// 我方从左到右编号 1…3，未读清当前金勾时为空。
    let focus: Int?
    /// 已确认阵亡的角色位置。
    let defeated: [Int]

    /// 当前金勾和目标都要存活。不能由 AI 覆盖本地已确认的金勾位置。
    func permits(action: String, focus observed: Int?) -> Bool {
        switch action {
        case "wait", "stop": return observed == nil
        case "cancelPreview", "closeHand": return observed == nil && actions.contains(action)
        case "pick1", "pick2", "pick3":
            guard kind == "replacement", actions.contains(action), let target = action.last?.wholeNumberValue,
                  let observed, (1...3).contains(observed), focus == nil || focus == observed else { return false }
            return !defeated.contains(observed) && !defeated.contains(target)
        default: return false
        }
    }
}

/// 七圣进程与主应用通过匿名管道交换的一次性求助，只有当前请求携带一帧 JPEG。
struct TcgRecoveryRequest: Codable, Sendable {
    /// 调用方最多有 30 秒回复，局面变化时提前失效。
    static let lifetime: TimeInterval = 30
    /// 每次重新求助均使用新编号，禁止跨局和重复消费。
    let requestId: String
    /// 父子进程共用的系统启动后秒数，不受校时影响。
    let createdAt: TimeInterval
    /// 当前等待原因，只包含本地识别器的说明。
    let reason: String
    /// 生成本帧时的识别结果。
    let context: TcgRecoveryContext
    /// 已遮盖 UID 区域的游戏窗口 JPEG。
    let data: String

    /// 在发布、回复和取走操作时都校验时效。
    func isFresh(at now: TimeInterval) -> Bool {
        now >= createdAt && now - createdAt < Self.lifetime
    }
}

/// AI 每次仅可提交一个候选动作，绝不接受客户端指定局面证据。
struct TcgRecoveryDecision: Codable, Sendable {
    /// 主应用及独立任务均核对当前请求编号。
    let requestId: String
    /// 待本地复查的单步动作。
    let action: String
    /// 金勾位置与目标角色独立。
    let focus: Int?

    /// 普通识别仍使用原 BGRA 帧。仅本次建议在新帧前附带短的、有长度的 JSON。
    func prefix(context: TcgRecoveryContext) throws -> Data {
        guard context.permits(action: action, focus: focus), action != "wait", action != "stop" else { return Data() }
        var fields: [String: Any] = ["action": action, "evidence": context.evidence]
        if let focus { fields["focus"] = focus }
        let json = try JSONSerialization.data(withJSONObject: fields)
        guard json.count <= 1024 else { return Data() }
        var result = Data(count: 4)
        withUnsafeBytes(of: UInt32(json.count).littleEndian) { result.append(contentsOf: $0) }
        result.append(json)
        return result
    }
}

/// 七圣任务本地持续观察画面。即使没有 AI 或等待回答超时，也不暂停正常识别。
struct TcgRecoveryGate {
    /// 更新主程序内存中的单次求助，失效事件不含图片。
    enum Event {
        case open(TcgRecoveryRequest)
        case clear
    }

    /// 主应用未明确启用时，完全跳过图片编码。
    private(set) var enabled = false
    /// 当前稳定局面及开始时间。
    private var stable: (context: TcgRecoveryContext, since: TimeInterval)?
    /// 只保留本局当前请求的编号和时间，不在任务进程保留图片。
    private var pending: (id: String, created: TimeInterval)?
    /// 已收到但还未与下一张新帧一同提交的建议。
    private var decision: TcgRecoveryDecision?
    /// 同一局面反复求助会造成不必要的模型开销。
    private var lastRequest: (evidence: String, time: TimeInterval)?
    /// 全局面都要遵守单局上限，防止识别抖动引起请求风暴。
    private var count = 0

    /// 切换权限或重置服务时撤销仍在等待的旧建议。
    mutating func configure(enabled: Bool) {
        self.enabled = enabled
        stable = nil
        pending = nil
        decision = nil
    }

    /// 先确认等待持续存在。局面变化、正常动作和过期都会主动清掉旧图。
    mutating func observe(_ context: TcgRecoveryContext?, reason: String, now: TimeInterval,
                          image: () throws -> String) rethrows -> Event? {
        guard enabled else { return nil }
        if context != stable?.context {
            stable = context.map { ($0, now) }
            decision = nil
            let opened = pending != nil
            pending = nil
            return opened ? .clear : nil
        }
        guard let stable else { return nil }
        if let current = pending {
            if now - current.created < TcgRecoveryRequest.lifetime { return nil }
            pending = nil
            decision = nil
            return .clear
        }
        // 阵亡判定已由本地连续复核，可较快求助。普通过场与暂时识别不清多等几秒。
        let delay: TimeInterval = switch stable.context.kind {
        case "replacement": 3
        case "unknown": 12
        default: 7
        }
        guard now - stable.since >= delay, count < 12 else { return nil }
        if let lastRequest, lastRequest.evidence == stable.context.evidence, now - lastRequest.time < 15 { return nil }
        lastRequest = (stable.context.evidence, now)
        count += 1
        let request = TcgRecoveryRequest(requestId: UUID().uuidString, createdAt: now, reason: reason,
                                         context: stable.context, data: try image())
        pending = (request.requestId, now)
        return .open(request)
    }

    /// 同一个编号最多接受一次，排队期间的旧回复不得覆盖已接受的建议。
    mutating func receive(_ answer: TcgRecoveryDecision) {
        guard decision == nil, pending?.id == answer.requestId,
              stable?.context.permits(action: answer.action, focus: answer.focus) == true else { return }
        decision = answer
    }

    /// 只在下一次取帧前消费。等待或停止不通过识别器生成按键。
    mutating func take(now: TimeInterval) -> (TcgRecoveryDecision, TcgRecoveryContext)? {
        guard let answer = decision, let current = pending, let stable,
              now >= current.created, now - current.created < TcgRecoveryRequest.lifetime else { return nil }
        decision = nil
        pending = nil
        return (answer, stable.context)
    }
}
