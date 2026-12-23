import Foundation

/// 首页与 MCP 共用的进度。进入大世界后才交还实时触发器。
enum GameEntryState: String {
    case idle, starting, waiting, entering, claiming, ready, manual, stopped, failed

    /// 只有执行中的状态可以接收停止指令。
    var active: Bool {
        switch self {
        case .starting, .waiting, .entering, .claiming: true
        default: false
        }
    }

    /// 未确认进入大世界时，后台轮询也不能恢复自动剧情或拾取。
    var pausesRealtime: Bool { self != .idle && self != .ready }
}

/// 只处理已识别的进门和月卡画面，不依赖游戏进程或真实时钟。
struct GameEntryFlow {
    /// 执行器一次最多投递一个点击，下一步必须重新截图。
    enum Step: Equatable {
        case wait, tap(CGPoint), ready, manual, timeout, exhausted
    }

    /// 上一帧的候选位置。画面中断、移动或过期都要从头确认。
    private var previous = GameEntryScene.unknown
    /// 两次点击至少间隔两秒，给低帧率动画留出响应时间。
    private var nextTap = Duration.zero
    /// 对每个阶段分别限制重试次数，防止相同画面持续点击。
    private var entryTaps = 0
    /// 已经点击过月卡时才允许处理原石奖励。
    private var welkinTaps = 0
    /// 收起奖励后不再接受月卡或登录提示。
    private var rewardTaps = 0
    /// 大世界界面可能先于月卡短暂出现，留出弹窗显示时间。
    private var worldSince: Duration?

    /// 仅连续两帧识别到相同目标时点击。领取奖励后禁止倒退到进门阶段。
    mutating func observe(_ scene: GameEntryScene, elapsed: Duration) -> Step {
        if elapsed >= .seconds(300) { return .timeout }
        if scene == .manual { return .manual }
        defer { previous = scene }
        if scene == .world {
            let since = worldSince ?? elapsed
            worldSince = since
            return elapsed - since >= .seconds(2) ? .ready : .wait
        }
        worldSince = nil
        guard elapsed >= nextTap else { return .wait }

        let point: CGPoint
        let last: CGPoint
        switch (previous, scene) {
        case let (.enter(a), .enter(b)) where welkinTaps == 0:
            (last, point) = (a, b)
        case let (.welkin(a), .welkin(b)) where rewardTaps == 0:
            (last, point) = (a, b)
        case let (.reward(a), .reward(b)) where welkinTaps > 0:
            // 必须在本次任务实际点击月卡后才允许收起原石奖励。
            (last, point) = (a, b)
        default: return .wait
        }
        guard (0...1).contains(point.x), (0...1).contains(point.y),
              abs(last.x - point.x) <= 0.02, abs(last.y - point.y) <= 0.02 else { return .wait }

        switch scene {
        case .enter: entryTaps += 1
        case .welkin: welkinTaps += 1
        case .reward: rewardTaps += 1
        default: return .wait
        }
        guard max(entryTaps, welkinTaps, rewardTaps) <= 3 else { return .exhausted }
        nextTap = elapsed + .seconds(2)
        return .tap(point)
    }
}
