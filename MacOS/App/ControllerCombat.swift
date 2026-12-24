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
        case .skill: return [try skillKey()]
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
