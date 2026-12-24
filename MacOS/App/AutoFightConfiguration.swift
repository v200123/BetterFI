import Foundation

/// 原版「Config.AutoFightConfig」卡片中的字段及本机默认值。
enum AutoFightConfiguration {
    /// 原版自动战斗控件的绑定前缀。
    private static let prefix = "Config.AutoFightConfig."

    /// 战斗高级设置与有效值规则。
    struct Advanced: Codable, Equatable, Sendable {
        /// 战斗超时秒数。
        var timeout: Int
        /// 键鼠战斗是否开启持续索敌。
        var targetEnemies: Bool
        /// 布尔选项，键名沿用原版属性路径。
        var toggles: [String: Bool]
        /// 文本和选择器的原始值。
        var fields: [String: String]
        /// 数字输入框与滑块值。
        var numbers: [String: Double]

        /// 旋转寻敌需要再次检查敌人，因此与可见时跳过互斥。
        subscript(_ key: Toggle) -> Bool {
            get { toggles[key.rawValue] ?? key.initial }
            set {
                toggles[key.rawValue] = newValue
                if newValue && key == .rotateSearch { toggles[Toggle.skipWhileVisible.rawValue] = false }
                if newValue && key == .skipWhileVisible { toggles[Toggle.rotateSearch.rawValue] = false }
            }
        }

        /// 未修改的文本字段使用内置默认值。
        subscript(_ key: Text) -> String {
            get { fields[key.rawValue] ?? key.initial }
            set { fields[key.rawValue] = newValue }
        }

        /// 从偏好读取或保存前，排除无效数字并限制范围。
        subscript(_ key: Number) -> Double {
            get {
                let details = key.details
                guard let value = numbers[key.rawValue], value.isFinite else { return details.initial }
                return min(max(value, details.range.lowerBound), details.range.upperBound)
            }
            set {
                guard newValue.isFinite else { return }
                let range = key.details.range
                numbers[key.rawValue] = min(max(newValue, range.lowerBound), range.upperBound)
            }
        }
    }

    /// 脱战、寻敌、盾奶和拾取等开关。
    enum Toggle: String {
        case fastCheck = "FinishDetectConfig.FastCheckEnabled"
        case checkAfterSwitch = "FinishDetectConfig.CheckAfterSwitchAvatar"
        case rotateSearch = "FinishDetectConfig.RotateFindEnemyEnabled"
        case skipWhileVisible = "FinishDetectConfig.SkipFightEndCheckWhenEnemyVisible"
        case paimonCheck = "FinishDetectConfig.PaimonEndCheckEnabled"
        case checkBeforeBurst = "FinishDetectConfig.CheckBeforeBurst"
        case initialSearch = "FinishDetectConfig.IsFirstCheck"
        case guardianHold = "GuardianAvatarHold"
        case guardianSkip = "GuardianCombatSkip"
        case guardianBurst = "BurstEnabled"
        case detectSwimming = "SwimmingEnabled"
        case pickup = "PickDropsAfterFightEnabled"
        case gather = "KazuhaPickupEnabled"
        case doubleGather = "QinDoublePickUp"
        case eliteExperience = "ExpBasedPickupEnabled"
        case drawRecognition = "DrawRecognitionResults"

        /// 只解析本组支持的原版绑定。
        init?(binding: String?) {
            guard let property = AutoFightConfiguration.property(binding) else { return nil }
            self.init(rawValue: property)
        }

        /// 未写入偏好时使用的默认值。
        var initial: Bool {
            switch self {
            case .detectSwimming, .pickup, .gather, .drawRecognition: true
            default: false
            }
        }

    }

    /// 文字和枚举值对应的 Windows 配置路径。
    enum Text: String {
        case fastCheck = "FinishDetectConfig.FastCheckParams"
        case checkDelay = "FinishDetectConfig.CheckEndDelay"
        case probeDelay = "FinishDetectConfig.BeforeDetectDelay"
        case cooldownRules = "ActionSchedulerByCd"
        case guardian = "GuardianAvatar"
        case pickupParty = "KazuhaPartyName"
        case damageMode = "DamageNumberRecognitionMode"
        case eliteDrops = "OnlyPickEliteDropsMode"

        /// 只解析本组支持的原版绑定。
        init?(binding: String?) {
            guard let property = AutoFightConfiguration.property(binding) else { return nil }
            self.init(rawValue: property)
        }

        /// 未写入偏好时使用的默认值。
        var initial: String {
            switch self {
            case .checkDelay: "0.4;钟离,1.4;"
            case .probeDelay: "0.4"
            case .damageMode: "Color"
            case .eliteDrops: "Closed"
            default: ""
            }
        }

    }

    /// 需要校验范围的战斗时间、速度和次数。
    enum Number: String {
        case initialBlock = "FinishDetectConfig.BlockCheckBeforeBattleSeconds"
        case paimonDelay = "FinishDetectConfig.PaimonEndCheckDelay"
        case speed = "FinishDetectConfig.RotaryFactor"
        case lostDelay = "LockLostWaitTime"
        case targetingInterval = "TargetingDetectionInterval"
        case pickupLength = "PickDropsAfterFightSeconds"
        case pickupThreshold = "BattleThresholdForLoot"

        /// 只解析本组支持的原版绑定。
        init?(binding: String?) {
            guard let property = AutoFightConfiguration.property(binding) else { return nil }
            self.init(rawValue: property)
        }

        /// 控件名称、默认值和可接受的取值范围。
        var details: (title: String, initial: Double, range: ClosedRange<Double>) {
            switch self {
            case .initialBlock: ("开战后暂停结束检测（秒）", 0, 0...10)
            case .paimonDelay: ("派蒙检测延时（秒）", 0.2, 0.05...0.4)
            case .speed: ("旋转速度", 12, 1...13)
            case .lostDelay: ("脱锁等待（秒）", 0.5, 0...10)
            case .targetingInterval: ("索敌检测间隔（毫秒）", 50, 30...2000)
            case .pickupLength: ("掉落物扫描时长（秒）", 15, 0...120)
            case .pickupThreshold: ("最低战斗人次", 0, 0...1000)
            }
        }

    }

    /// 剥离自动战斗前缀，忽略其他模块的绑定。
    private static func property(_ binding: String?) -> String? {
        guard let binding, binding.hasPrefix(prefix) else { return nil }
        return String(binding.dropFirst(prefix.count))
    }
}
