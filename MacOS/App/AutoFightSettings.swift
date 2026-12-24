import Foundation
import Observation

/// 将原版自动战斗配置绑定到 macOS 持久化设置。
@MainActor
@Observable
final class AutoFightSettings {
    /// 独立自动战斗专用偏好域，避免影响路线内联策略。
    private static let prefix = "AutoFight."
    /// 当前策略的引用。首次打开时按队伍匹配。
    var strategy = UserDefaults.standard.string(forKey: prefix + "Strategy") ?? CombatStrategyLibrary.automatic {
        didSet { Self.save(strategy, "Strategy") }
    }
    /// 混合布局的右摇杆微调独立于键鼠索敌设置，切换方案不覆盖用户原有偏好。
    var controllerCamera = UserDefaults.standard.object(forKey: prefix + "ControllerCamera") as? Bool ?? true {
        didSet { Self.save(controllerCamera, "ControllerCamera") }
    }
    /// 手动队伍按游戏内槽位顺序保存，留空使用识别结果。
    var teamNames = UserDefaults.standard.string(forKey: prefix + "TeamNames") ?? "" {
        didSet { Self.save(teamNames, "TeamNames") }
    }
    /// 在达到超时前，允许任务根据战斗状态提前停止。
    var detectFinish = UserDefaults.standard.object(forKey: prefix + "DetectFinish") as? Bool ?? true {
        didSet { Self.save(detectFinish, "DetectFinish") }
    }

    /// 读取现有设置，变更时仅更新对应偏好。
    private(set) var advanced = AutoFightConfiguration.Advanced(
        timeout: UserDefaults.standard.object(forKey: prefix + "Timeout") as? Int ?? 120,
        targetEnemies: UserDefaults.standard.bool(forKey: prefix + "TargetEnemies"),
        toggles: UserDefaults.standard.dictionary(forKey: prefix + "Toggles") as? [String: Bool] ?? [:],
        fields: UserDefaults.standard.dictionary(forKey: prefix + "Fields") as? [String: String] ?? [:],
        numbers: UserDefaults.standard.dictionary(forKey: prefix + "Numbers") as? [String: Double] ?? [:]
    ) {
        didSet {
            if advanced.timeout != oldValue.timeout { Self.save(advanced.timeout, "Timeout") }
            if advanced.targetEnemies != oldValue.targetEnemies { Self.save(advanced.targetEnemies, "TargetEnemies") }
            if advanced.toggles != oldValue.toggles { Self.save(advanced.toggles, "Toggles") }
            if advanced.fields != oldValue.fields { Self.save(advanced.fields, "Fields") }
            if advanced.numbers != oldValue.numbers { Self.save(advanced.numbers, "Numbers") }
        }
    }

    /// 自动战斗时限，单位为秒。
    var timeout: Int {
        get { advanced.timeout }
        set { advanced.timeout = newValue }
    }

    /// 键鼠模式下持续转向目标。
    var targetEnemies: Bool {
        get { advanced.targetEnemies }
        set { advanced.targetEnemies = newValue }
    }

    /// 将高级开关绑定到 SwiftUI。
    subscript(_ key: AutoFightConfiguration.Toggle) -> Bool {
        get { advanced[key] }
        set { advanced[key] = newValue }
    }

    /// 保存高级设置中的文字和下拉框值。
    subscript(_ key: AutoFightConfiguration.Text) -> String {
        get { advanced[key] }
        set { advanced[key] = newValue }
    }

    /// 数值输入与滑块共用上下限校验。
    subscript(_ key: AutoFightConfiguration.Number) -> Double {
        get { advanced[key] }
        set { advanced[key] = newValue }
    }

    /// 启动时冻结配置，正在执行的策略不受后续编辑影响。
    var options: AutoFightTask.Options {
        let values = advanced
        let finish = AutoFightFinishOptions(
            fast: values[.fastCheck], fastConditions: values[.fastCheck], afterSwitch: values[.checkAfterSwitch],
            turnToFindEnemy: values[.rotateSearch], skipWhileEnemyVisible: values[.skipWhileVisible],
            blockAtStart: .seconds(values[.initialBlock]), paimonCheck: values[.paimonCheck],
            paimonDelay: .seconds(values[.paimonDelay]), checkDelay: values[.checkDelay], probeDelay: values[.probeDelay],
            rotationSpeed: Int(values[.speed]), beforeBurst: values[.checkBeforeBurst], initialSearch: values[.initialSearch])
        return .init(timeout: .seconds(min(max(values.timeout, 1), 3600)),
                     detectFinish: detectFinish, targetEnemies: values.targetEnemies,
                     teamOverride: teamNames,
                     finish: finish, targetInterval: .milliseconds(values[.targetingInterval]),
                     targetLostDelay: .seconds(values[.lostDelay]), cooldownRules: values[.cooldownRules],
                     guardianSlot: Int(values[.guardian]).flatMap { (1...4).contains($0) ? $0 : nil },
                     guardianHold: values[.guardianHold], guardianSkip: values[.guardianSkip], guardianBurst: values[.guardianBurst],
                     detectSwimming: values[.detectSwimming], loot: .init(
                        scan: values[.pickup], scanLength: .seconds(values[.pickupLength]), gather: values[.gather],
                        secondGather: values[.doubleGather], needEliteExperience: values[.eliteExperience],
                        pickupParty: values[.pickupParty], threshold: Int(values[.pickupThreshold]),
                        eliteOnly: CombatLootTask.EliteOnly(rawValue: values[.eliteDrops]) ?? .closed),
                     damageMode: AutoFightTask.DamageMode(rawValue: values[.damageMode]) ?? .color,
                     drawRecognition: values[.drawRecognition])
    }

    /// 持久化单个选项，选择文件后关闭窗口再打开也保留选择。
    private static func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: prefix + key)
    }
}
