import Foundation

/// 普通对白按两次按键的起点计时，识别选项和等待语音仍由剧情触发器处理。
struct StoryAdvanceTiming {
    /// 保持原有的画面检查频率，避免长间隔拖慢选项、邀约和弹窗识别。
    private(set) var nextCheck = ContinuousClock.now
    /// 只记录已成功发出的普通对白按键。
    private var lastPress: ContinuousClock.Instant?

    /// 进入有效帧后安排常规检查。需要推进时可以提前复核下一帧。
    mutating func beginCheck(at now: ContinuousClock.Instant) {
        nextCheck = now + .milliseconds(200)
    }

    /// 运行中修改间隔时根据上次实际按键重新计算，不补发等待期间的输入。
    mutating func canAdvance(at now: ContinuousClock.Instant, interval: Duration) -> Bool {
        guard let lastPress, now < lastPress + interval else { return true }
        nextCheck = min(nextCheck, lastPress + interval)
        return false
    }

    /// 短间隔允许提前取新帧，按住按键所用的时间已经包含在间隔内。
    mutating func didAdvance(at start: ContinuousClock.Instant, interval: Duration) {
        lastPress = start
        nextCheck = min(nextCheck, start + interval)
    }
}
