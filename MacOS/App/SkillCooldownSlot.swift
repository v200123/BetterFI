import Foundation

/// 以每个槽位本轮的总冷却为基准，避免中途切人时进度条从头开始。
struct SkillCooldownSlot {
    /// 由单调时钟计算出的剩余秒数。
    let remaining: Double
    /// 识别值或配置中本轮的最大冷却时长。
    let total: Double

    /// 新一轮才读取自定义规则和角色数据；小幅 OCR 波动只向上修正总时长。
    static func total(remaining: Double, previous: SkillCooldownSlot?, known: @autoclosure () -> Double?) -> Double {
        guard remaining > 0 else { return 0 }
        if let previous, previous.remaining > 0, remaining <= previous.remaining + 0.5 {
            return max(previous.total, remaining)
        }
        guard let value = known(), value.isFinite else { return remaining }
        return max(value, remaining)
    }

    /// 以显示到一位小数后的结果判断就绪，保持进度条和数字一致。
    var displayed: Double { (remaining * 10).rounded() / 10 }
    /// 原版就绪阈值为 0.8 秒。
    var ready: Bool { displayed < 0.8 }
    /// 就绪时满格，冷却中按已过去的时间填充。
    var progress: Double { ready ? 1 : total > 0 ? min(1, max(0, 1 - remaining / total)) : 0 }
    /// 采用 0.68 的非线性色相变化，从红色经橙黄逐渐过渡到绿色。
    var hue: Double { pow(progress, 1.5) / 3 }
}
