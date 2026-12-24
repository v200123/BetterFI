/// Windows 原版对特定角色的长按战技和重击安排。
enum CombatAvatarAction {
    /// 长按战技的特殊操作。
    enum Skill: Equatable {
        case sweep
        case holdThreeSeconds
    }

    /// 角色专属的重击镜头行为。
    enum Charge: Equatable {
        case continuousSpin
        case segmentedSpin
        case trackAndCheckOverheat
    }

    /// 普通战技仍按脚本指定时间按住。
    static func skill(for avatar: String?) -> Skill? {
        switch avatar {
        case "纳西妲": .sweep
        case "坎蒂丝": .holdThreeSeconds
        default: nil
        }
    }

    /// 没有特殊规则的角色使用原始按压动作。
    static func charge(for avatar: String?) -> Charge? {
        switch avatar {
        case "那维莱特": .continuousSpin
        case "恰斯卡": .segmentedSpin
        case "桑多涅": .trackAndCheckOverheat
        default: nil
        }
    }

    /// 保留原版每个阶段的相对速度，并换算为 PlayCover 的相对鼠标位移。
    static func segmentedOffset(at tick: Int) -> (x: Int, y: Int) {
        switch tick {
        case ..<3: (250, 58)
        case 3..<40: (2, 0)
        case 40..<43: (250, 100)
        case 43..<70: (3, 0)
        case 70..<73: (250, 250)
        default: (4, 0)
        }
    }
}
