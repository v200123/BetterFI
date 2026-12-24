import Foundation

/// 对应 Windows 的脱战探测时机、延时和寻敌选项。
struct AutoFightFinishOptions: Sendable {
    /// 启用轮次中途的快速检测。
    var fast = false
    /// 用分号分隔检测间隔和触发检查的角色。
    var fastConditions = ""
    /// 条件策略切人后再检查战斗状态。
    var afterSwitch = false
    /// 转动镜头确认是否还有目标。
    var turnToFindEnemy = false
    /// 敌方血条仍可见时跳过编队检查。
    var skipWhileEnemyVisible = false
    /// 开战后忽略结束检测的时长。
    var blockAtStart: Duration = .zero
    /// 键鼠编队检测可通过派蒙头像提前退出。
    var paimonCheck = false
    /// 打开编队后检测派蒙的延时。
    var paimonDelay: Duration = .milliseconds(200)
    /// 检测前的通用或按角色设定的延迟秒数。
    var checkDelay = "0.4;钟离,1.4;"
    /// 触发编队操作后等待 UI 响应的秒数。
    var probeDelay = "0.4"
    /// 键鼠模式单次旋转寻敌速度。
    var rotationSpeed = 12
    /// 旋转寻敌时在爆发前复查。
    var beforeBurst = false
    /// 开始第一轮动作前先寻找敌人。
    var initialSearch = false

    /// 过滤无效配置，给编队界面保留响应时间。
    var probe: Duration { .seconds(Self.number(probeDelay, in: 0.05...1.5) ?? 0.45) }

    /// 优先使用刚结束动作的角色设置，否则使用通用延迟。
    func delay(after avatar: String?) -> Duration {
        var general: Double = 1.5
        var specific: Double?
        for component in Self.fields(checkDelay) {
            let parts = component.split(whereSeparator: { $0 == "," || $0 == "，" }).map(Self.clean)
            if parts.count == 1, let value = Self.number(parts[0], in: 0...10) { general = value }
            if parts.count == 2, avatar != nil, Self.name(parts[0]) == avatar, let value = Self.number(parts[1], in: 0...10) {
                specific = value
            }
        }
        return .seconds(specific ?? general)
    }

    /// 满足时间或角色触发条件中的任一项即可快速检查。
    func shouldCheck(since last: Duration, after avatar: String?) -> Bool {
        guard fast else { return false }
        var interval = 5.0
        var byName = false
        for item in Self.fields(fastConditions) {
            if let value = Self.number(item, in: 0...120) {
                interval = value
            } else if let avatar, Self.name(item) == avatar {
                byName = true
            }
        }
        return byName || (interval > 0 && last > .seconds(interval))
    }

    /// 兼容输入法产生的中英文分号。
    static func fields(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == ";" || $0 == "；" }).map(clean)
    }

    /// 去除分隔条目两端的空白。
    static func clean(_ text: Substring) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 按当前游戏角色表统一角色别名。
    static func name(_ value: String) -> String {
        CombatStrategyLibrary.avatar(named: value)?.name ?? value
    }

    /// 拒绝非有限值和超出有效范围的输入。
    static func number(_ value: String, in range: ClosedRange<Double>) -> Double? {
        guard let parsed = Double(value.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsed.isFinite, range.contains(parsed) else { return nil }
        return parsed
    }
}
