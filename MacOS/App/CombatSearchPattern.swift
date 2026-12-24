import Foundation

/// Windows 旋转寻敌使用的档位、扫描次数和仰俯顺序。
struct CombatSearchPattern {
    /// 原版扫描速度档位对应的步数偏移。
    private static let adjustments = [100, 90, 80, 70, 60, 45, 30, 15, 6, 1, -10, -50, -60]
    /// 连续未找到目标时的终止次数。
    static let consecutiveMissLimit = 6

    /// 本次扫描步数。
    let steps: Int
    /// 转动镜头后留给游戏刷新的时间。
    let interval: Duration
    /// 已连续完成的无目标扫描次数。
    let consecutiveMisses: Int

    /// 将用户档位限制在原版的有效范围内。
    init(speed: Int, consecutiveMisses: Int) {
        let speed = min(max(speed, 1), Self.adjustments.count)
        let adjustment = Self.adjustments[speed - 1]
        steps = 25 + adjustment / 5
        interval = .milliseconds(50 + Int(Double(adjustment) / (speed == 13 ? 1.3 : 2)))
        self.consecutiveMisses = consecutiveMisses
    }

    /// 第四次扫描前复位镜头。
    var shouldRecenter: Bool { consecutiveMisses == 3 }

    /// 横向以游戏窗口宽度的六分之一为步长。连续漏检后扫描平视和俯视方向。
    func offset(at step: Int, width: Double, height: Double) -> (x: Int, y: Int) {
        let pitch = step > 2 || consecutiveMisses == 2 ? 0 : consecutiveMisses < 2 ? height / 7 : -height / 5
        return (Int((width / 6).rounded()), Int(pitch.rounded()))
    }

    /// 只对位置合理且尺寸接近普通小血条的敌人向前移动。
    static func approachDuration(x: Double, y: Double, barHeight: Double) -> Duration? {
        guard (0.26...0.685).contains(x), (0.095...0.74).contains(y) else { return nil }
        if (3..<7).contains(barHeight) { return .milliseconds(1000) }
        if (7..<25).contains(barHeight) { return .milliseconds(100) }
        return nil
    }
}
