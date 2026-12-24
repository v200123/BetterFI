import Foundation

/// 独立战斗沿用跑图的手柄布局。预检和实际发键使用同一张映射表。
extension MapRouteController {
    /// 在第一条指令前检查完整策略（含条件分支），避免只执行到一半才发现不兼容。
    func validateCombat(_ strategies: [CombatStrategyLibrary.Strategy]) throws {
        for strategy in strategies {
            guard !strategy.recording else {
                throw MapRouteError("手柄模式无法回放键鼠录制，请选择 TXT 或条件 JSON 战斗策略。")
            }
            for command in strategy.commands {
                _ = try combatKeys(for: command.action)
            }
            guard let plan = strategy.conditional else { continue }
            guard !plan.actions.contains(where: { $0.ensureCast }),
                  !plan.choices.contains(where: { $0.expression.lowercased().contains("q-ready") }) else {
                throw MapRouteError("手柄界面无法核验爆发就绪或施放成功，请使用不含 q-ready 和 ensureCast 的策略。")
            }
            for commands in plan.preActions + plan.actions.map(\.commands) {
                for command in commands {
                    _ = try combatKeys(for: command.action)
                }
            }
        }
    }

    /// 仅把明确的游戏动作映射到手柄。按住和释放由游戏会话成对处理。
    func combatKeys(for action: CombatCommands.Action) throws -> [Int] {
        switch action {
        case .attack, .charge: return [key(.east)]
        case .skill:
            // RT 在混合布局中由鼠标左键提供，执行器统一调用游戏会话的战技入口。
            switch skillInput {
            case .key(let code): return [code]
            case .leftMouse: return []
            }
        case .burst: return [key(.north)]
        case .jump: return [key(.south)]
        case .dash: return [key(.rightShoulder)]
        case .wait, .ready, .check: return []
        case .movement(let directions, _):
            // 组合移动只允许相邻的两个方向，避免同时按住相反方向。
            let axes = Set(directions)
            guard !axes.isEmpty, axes.count == directions.count,
                  !axes.isSuperset(of: "ws"), !axes.isSuperset(of: "ad") else {
                throw MapRouteError("手柄移动方向重复或冲突：\(directions)")
            }
            return try directions.map { direction in
                switch direction {
                case "w": return key(.stickUp)
                case "a": return key(.stickLeft)
                case "s": return key(.stickDown)
                case "d": return key(.stickRight)
                default: throw MapRouteError("未知的手柄移动方向：\(direction)")
                }
            }
        default:
            throw MapRouteError("手柄模式不支持键鼠指令和录制，请用 e、q、attack、charge、jump、dash 或方向指令。")
        }
    }
}

/// 键盘和鼠标手柄布局的水平镜头调整。单次丢失只各扫一侧，未重新观察到血条前不重复。
struct ControllerCombatAim {
    /// 先看目标最后出现的一侧，再看另一侧，最后抵消搜索产生的相对位移。
    private static let sweep = [20, -40, 20]
    /// 最近一次偏离画面中心的方向。
    private var side = 1
    /// 本轮搜索已提交的位移数。
    private var step = 0
    /// 首次未观察到血条的时间。
    private var missingSince: ContinuousClock.Instant?

    /// 独立战斗和路线共用相同的居中范围，排除固定在屏幕顶部的首领血条。
    static func correction(for target: CGPoint) -> Int? {
        guard (0...1).contains(target.x), (0.095...1).contains(target.y) else { return nil }
        let error = target.x - 0.5
        guard abs(error) > 0.055 else { return 0 }
        return max(-40, min(40, Int((error * 180).rounded())))
    }

    /// 输入来自可操控画面。保留中心死区，忽略屏顶固定首领血条，限制单次转向幅度。
    mutating func horizontalDelta(target: CGPoint?, at now: ContinuousClock.Instant, delay: Duration) -> Int {
        if let target {
            missingSince = nil
            guard let delta = Self.correction(for: target) else {
                step = Self.sweep.count
                return 0
            }
            step = 0
            if delta != 0 { side = delta < 0 ? -1 : 1 }
            return delta
        }
        guard step < Self.sweep.count else { return 0 }
        guard let missingSince else {
            self.missingSince = now
            return 0
        }
        guard now - missingSince >= delay else { return 0 }
        defer { step += 1 }
        return side * Self.sweep[step]
    }
}
