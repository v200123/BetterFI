import Foundation

/// 以合成场景和虚拟时间验证进门决策，不连接桌面或游戏。
@main
enum GameEntryFlowChecks {
    /// 覆盖首次点击、冷却、月卡、人工处理、重复失败、超时和实时任务互斥。
    static func main() {
        let button = CGPoint(x: 0.5, y: 0.82)
        let shifted = CGPoint(x: 0.5, y: 0.71)
        let enter = GameEntryScene.enter(button)
        let moon = GameEntryScene.welkin(button)
        let reward = GameEntryScene.reward(button)

        // 未识别、位置变化或中间有丢帧，均不能沿用上一个识别结果。
        var flow = GameEntryFlow()
        for (second, scene) in [enter, .unknown, enter, .enter(shifted), enter].enumerated() {
            precondition(flow.observe(scene, elapsed: .seconds(second)) == .wait)
        }
        precondition(flow.observe(enter, elapsed: .seconds(5)) == .tap(button))
        precondition(flow.observe(enter, elapsed: .seconds(6)) == .wait)
        precondition(flow.observe(enter, elapsed: .seconds(7)) == .tap(button))

        // 只出现原石时不点击。大世界短暂闪过后仍能领取月卡，收起奖励后不能回点。
        let scenes: [GameEntryScene] = [reward, reward, .world, .world, moon, moon, reward, reward, moon, moon,
                                       enter, enter, .world, .world, .world]
        for (index, scene) in scenes.enumerated() {
            let step = flow.observe(scene, elapsed: .seconds(index + 10))
            switch index {
            case 5, 7: precondition(step == .tap(button))
            case 14: precondition(step == .ready)
            default: precondition(step == .wait)
            }
        }

        // 已在大世界时无须点击。人工确认和超时均优先于下一次点击。
        var existing = GameEntryFlow()
        precondition(existing.observe(.world, elapsed: .zero) == .wait)
        // 派蒙入口在过场中消失，再次出现后重新计时。
        precondition(existing.observe(.unknown, elapsed: .seconds(1)) == .wait)
        precondition(existing.observe(.world, elapsed: .seconds(2)) == .wait)
        precondition(existing.observe(.world, elapsed: .seconds(4)) == .ready)
        var manual = GameEntryFlow()
        precondition(manual.observe(enter, elapsed: .zero) == .wait)
        precondition(manual.observe(.manual, elapsed: .seconds(1)) == .manual)
        var timeout = GameEntryFlow()
        precondition(timeout.observe(enter, elapsed: .seconds(299)) == .wait)
        precondition(timeout.observe(enter, elapsed: .seconds(300)) == .timeout)
        var outside = GameEntryFlow()
        for i in 0...2 {
            precondition(outside.observe(.enter(CGPoint(x: -0.01, y: 0.5)), elapsed: .seconds(i)) == .wait)
        }

        // 持续同一画面只允许三次输入；异常结束后不恢复实时操作。
        for scene in [enter, moon] {
            var stuck = GameEntryFlow()
            precondition(stuck.observe(scene, elapsed: .zero) == .wait)
            for i in 1...3 { precondition(stuck.observe(scene, elapsed: .seconds(i * 2)) == .tap(button)) }
            precondition(stuck.observe(scene, elapsed: .seconds(8)) == .exhausted)
        }
        for state in [GameEntryState.starting, .waiting, .entering, .claiming] {
            precondition(state.active && state.pausesRealtime)
        }
        for state in [GameEntryState.stopped, .manual, .failed] {
            precondition(!state.active && state.pausesRealtime)
        }
        for state in [GameEntryState.ready, .idle] { precondition(!state.active && !state.pausesRealtime) }
        print("自动进门流程通过，已验证画面稳定、月卡顺序、冷却、重试、人工处理和超时。")
    }
}
