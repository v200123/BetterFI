import Foundation

/// 经过手柄图标识别、同一行 OCR 和拾取名单核对的候选物品。
struct ControllerPickCandidate: Sendable {
    /// 原图中的交互提示位置。
    let prompt: PickPrompt
    /// 只用于相邻画面的精确复核。
    let name: String

    /// 滚动后即使相邻两行同名，也需要按新的位置复核。
    func matches(_ other: Self) -> Bool {
        let tolerance = max(2, prompt.textHeight / 6)
        return name == other.name && abs(prompt.x - other.prompt.x) <= tolerance
            && abs(prompt.y - other.prompt.y) <= tolerance
    }
}

/// 手柄交互只依据两张不同的新帧，重复显示的旧帧不能用于确认。
struct ControllerPickTracker {
    /// 只有两张新画面都确认同一物品时，才允许首次操作或重试。
    enum Action: Equatable {
        case wait, press, retry, unchanged
    }

    /// 上次实际按键的目标。持续同名也可能是下一件同名物品。
    private var sent: (target: ControllerPickCandidate, released: ContinuousClock.Instant, retried: Bool)?
    /// 单帧识别波动不能清除重试间隔。
    private var missingFrames = 0
    /// 复核期间保留最近一次发键提示。
    var awaitingResponse: Bool { sent != nil }
    /// 记录上次检测的原始采集时间，限制持续取帧下的识别开销。
    private var lastCheck: ContinuousClock.Instant?
    /// 等待复核的物品名和位置。
    private var pending: (candidate: ControllerPickCandidate, time: ContinuousClock.Instant)?

    /// 松开手柄后留出游戏处理时间。闲置帧复播沿用原采集时间，不能触发按键。
    mutating func shouldCheck(at captured: ContinuousClock.Instant, lastInput: ContinuousClock.Instant?) -> Bool {
        if let lastInput, captured - lastInput < .milliseconds(120) { return false }
        if let lastCheck, captured - lastCheck < .milliseconds(55) { return false }
        lastCheck = captured
        return true
    }

    /// 对话、物品切换、列表移动和长时间停顿都会使上一次候选失效。
    mutating func confirmed(_ candidate: ControllerPickCandidate?, at captured: ContinuousClock.Instant) -> Bool {
        let previous = pending
        pending = nil
        guard let candidate else { return false }
        guard let previous, captured - previous.time >= .milliseconds(45),
              captured - previous.time <= .milliseconds(400), candidate.matches(previous.candidate) else {
            pending = (candidate, captured)
            return false
        }
        return true
    }

    /// 过期帧不参与复核。相同提示先延长一次按压，随后降低频率，仍可逐个拾取同名物品。
    mutating func action(for candidate: ControllerPickCandidate?, at captured: ContinuousClock.Instant,
                         fresh: Bool = true) -> Action {
        guard fresh else { pending = nil; return .wait }
        guard let candidate else {
            pending = nil
            if sent != nil {
                missingFrames += 1
                if missingFrames >= 2 { sent = nil }
            }
            return .wait
        }
        missingFrames = 0
        let stable = confirmed(candidate, at: captured)
        guard let sent, candidate.matches(sent.target) else { return stable ? .press : .wait }
        let sinceRelease = captured - sent.released
        let interval: Duration = sent.retried ? .milliseconds(1200) : .milliseconds(320)
        if stable && sinceRelease >= interval { return .retry }
        return sent.retried && sinceRelease >= .milliseconds(320) ? .unchanged : .wait
    }

    /// 只有真正发键后才开始计时，避免把被用户手动输入阻止的操作当成成功投递。
    mutating func didSend(_ target: ControllerPickCandidate, retry: Bool, released: ContinuousClock.Instant) {
        pending = nil
        missingFrames = 0
        sent = (target, released, retry)
    }
}
