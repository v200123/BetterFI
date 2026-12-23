import Foundation

/// 从队伍头像和原版角色表选择采集或挖矿动作，显式设置的槽位优先。
struct MapRouteSkillPlan {
    /// 角色槽位沿用路线设置的 1～4 编号。
    let slot: Int
    /// 交给已有战斗指令执行器的动作。
    let script: String
    /// 使用战技采集时，下一次可施放前需等待的秒数。
    let cooldown: Double

    /// 莉奈娅蓄力挖矿前向下转动镜头，结束后复位。
    var aimDown = false

    /// 与原版 MiningHandler 的优先顺序一致；普攻和重击的输入方式不同。
    private static let mining: [(name: String, script: String)] = [
        ("莉奈娅", "wait(0.5),charge(0.6),wait(0.5)"),
        ("爱诺", "attack(1.5)"), ("诺艾尔", "attack(1.3)"),
        ("玛薇卡", "attack(0.2),j,wait(0.5),attack(0.6)"), ("迪希雅", "attack(0.6),charge(2.1),j"),
        ("娜维娅", "attack(1.25)"),
        ("辛焱", combo(3)), ("重云", combo(3)), ("荒泷一斗", "attack(0.1),charge(1.9),j,wait(0.5),attack(0.2)"),
        ("基尼奇", combo(4)), ("菲米尼", combo(4)), ("卡维", combo(4)), ("优菈", combo(4)), ("嘉明", combo(4)),
        ("多莉", "attack(2.0)"), ("北斗", combo(4)), ("早柚", combo(4, seconds: 0.23)),
        ("迪卢克", "charge(3.15),j"), ("坎蒂丝", "e(0.9)"), ("雷泽", "e(0.9)"),
        ("凝光", "attack(4)"), ("钟离", "e(0.9)")
    ]

    /// 使用跳跃取消普攻后摇。
    private static func combo(_ count: Int, seconds: Double = 0.28) -> String {
        Array(repeating: "attack(\(seconds)),jump,wait(0.8)", count: count).joined(separator: ",")
    }

    /// 自动模式尝试匹配队伍。用户指定的槽位识别不到时，保留原来按 E 的行为。
    static func select(action: String, preferred: Int, team: [SkillCooldownAvatar?]) -> Self? {
        guard (0...4).contains(preferred) else { return nil }
        let candidates = team.prefix(4).enumerated().filter { preferred == 0 || preferred == $0.offset + 1 }
        if action == "mining" {
            for strategy in mining {
                if let match = candidates.first(where: { $0.element?.name == strategy.name }) {
                    return Self(slot: match.offset + 1, script: strategy.script, cooldown: 0, aimDown: strategy.name == "莉奈娅")
                }
            }
            return preferred == 0 ? nil : Self(slot: preferred, script: "e(0.9)", cooldown: 0)
        }
        guard ["hydro_collect", "anemo_collect", "electro_collect", "pyro_collect"].contains(action) else { return nil }
        for (index, avatar) in candidates {
            guard let avatar, let element = avatar.elementalType, action == element.lowercased() + "_collect" else { continue }
            if avatar.normalAttack == true {
                return Self(slot: index + 1, script: "attack(0.1)", cooldown: 0)
            }
            if avatar.elementalSkill == true {
                return Self(slot: index + 1, script: "e", cooldown: avatar.skillCD ?? 0)
            }
        }
        return preferred == 0 ? nil : Self(slot: preferred, script: "e", cooldown: 0)
    }
}
