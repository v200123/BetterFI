import Foundation

/// 战技计时与路线采集共用上游角色表，头像分类器返回的是 nameEn。
struct SkillCooldownAvatar: Decodable, Sendable {
    /// 中文角色名，供规则匹配。
    let name: String
    /// 原版模型类别名。
    let nameEn: String
    /// 角色的其他可用名称。
    let alias: [String]?
    /// 默认战技冷却秒数。
    let skillCD: Double?
    /// 路线采集所需的元素。
    let elementalType: String?
    /// 该角色的普攻能否直接触发对应元素的采集。
    let normalAttack: Bool?
    /// 没有元素普攻时，是否可使用战技触发采集。
    let elementalSkill: Bool?

    /// 仅读取一次应用内随附的角色表；缺失时保留手动槽位动作与自定义冷却规则。
    static let all: [SkillCooldownAvatar] = {
        guard let url = Bundle.main.resourceURL?.appending(path: "SkillCooldown/combat_avatar.json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([SkillCooldownAvatar].self, from: data)) ?? []
    }()

    /// 头像模型名称的大小写随模型版本可能有所变化。
    static func find(_ identity: String) -> Self? {
        all.first { $0.nameEn.caseInsensitiveCompare(identity) == .orderedSame }
    }
}

/// 计时器和路线动作共用的队伍识别结果，序号从零开始。
struct SkillCooldownHUD: Decodable, Sendable {
    /// 联机时没有可靠的单人槽位。
    let coOp: Bool
    /// 当前出战角色序号。
    let activeSlot: Int?
    /// 首个槽位的实测位置偏移。
    let offsetY: Double
    /// 实测队伍编号的平均间距。
    let slotGap: Double
    /// 队伍头像模型返回的角色类别。
    let team: [String?]?
}
