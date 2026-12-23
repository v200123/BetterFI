import Carbon.HIToolbox
import Foundation

/// 路线点动作和原版 JSON 动作编号之间的映射。
enum MapRouteActions {
    /// 这些动作可以在 macOS 路线运行器内直接执行。
    static let supported: [(code: String, title: String)] = [
        ("", "无"), ("force_tp", "当前点传送"), ("stop_flying", "下落攻击"),
        ("pick_around", "周围拾取"), ("use_gadget", "使用小道具"), ("log_output", "输出日志"),
        ("nahida_collect", "纳西妲长按 E 采集"), ("hydro_collect", "水元素采集"),
        ("electro_collect", "雷元素采集"), ("anemo_collect", "风元素采集"),
        ("pyro_collect", "火元素采集"), ("up_down_grab_leaf", "四叶印"),
        ("mining", "挖矿"), ("linnea_mining", "莉奈娅挖矿"), ("pick_up_collect", "聚集材料"),
        ("combat_script", "战斗策略脚本"), ("set_time", "设置时间"),
        ("exit_and_relogin", "退出重登"), ("wonderland_cycle", "进出千星奇域"), ("fishing", "钓鱼"),
        ("fight", "自动战斗")
    ]

    static func title(_ action: String) -> String {
        supported.first(where: { $0.code == action })?.title ?? action
    }

    @MainActor static func validate(_ route: MapRoute, options: MapRouteOptions, controller: MapRouteController?) throws {
        guard !route.points.isEmpty else { throw MapRouteError("路线没有路径点。") }
        let types = ["path", "target", "teleport", "orientation"]
        let modes = ["walk", "run", "dash", "climb", "fly", "jump", "swim"]
        for (index, point) in route.points.enumerated() {
            let prefix = "第 \(index + 1) 个路线点"
            guard types.contains(point.type) else { throw MapRouteError("\(prefix)使用未知类型「\(point.type)」。") }
            guard modes.contains(point.moveMode) else { throw MapRouteError("\(prefix)使用未知移动方式「\(point.moveMode)」。") }
            guard supported.contains(where: { $0.code == point.action }) else {
                throw MapRouteError("\(prefix)的动作「\(point.action)」尚未接入 macOS。")
            }
            if point.action == "force_tp", point.type != "teleport" {
                throw MapRouteError("\(prefix)必须是传送点，才能执行当前点传送。")
            }
            if point.type == "teleport", !["", "force_tp", "log_output"].contains(point.action) {
                throw MapRouteError("\(prefix)的传送动作与点位类型不匹配。")
            }
            let previous = index > 0 ? route.points[index - 1] : nil
            try controller?.validate(point, previous: previous, options: options, prefix: prefix)
            if point.action == "set_time" { _ = try MapGameActions.parseClock(point.actionParameters) }
            if controller == nil && (point.action == "combat_script" || point.action == "fight") {
                let script = point.action == "fight" && point.actionParameters.isEmpty ? options.fightStrategy : point.actionParameters
                _ = try MapCombatCommands.parse(script)
            }
            if options.actionSlot(for: point.action) == 0,
               ["nahida_collect", "linnea_mining", "pick_up_collect"].contains(point.action) {
                throw MapRouteError("\(prefix)使用「\(title(point.action))」。请先在运行设置中指定对应角色槽位。")
            }
        }
    }
}
