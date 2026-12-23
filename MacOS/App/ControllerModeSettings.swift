import Foundation

/// 首页总开关与手柄拾取偏好。关闭总开关不改动单项配置和系统的控制器仿真。
struct ControllerModeSettings {
    /// 和旧版的剧情、拾取偏好分开保存，显式关闭后重启也不再根据旧设置推断。
    private static let modeKey = "ControllerModeEnabled"
    /// 继续使用原来的手柄拾取键名。
    private static let pickKey = "ControllerPickEnabled"
    /// 注入独立偏好域，离线检查不读写正在使用的配置。
    private let defaults: UserDefaults
    /// 首页的当前选择。
    private(set) var enabled: Bool
    /// 记录手柄模式下是否使用 X 拾取。
    private(set) var pickPreferred: Bool
    /// 仅首次主动开启且没有任何旧分项配置时提供默认组合。
    private(set) var needsInitialChoices: Bool

    /// 已配置手柄的用户沿用原选择。全新安装和仅使用原版的用户保持原有输入。
    init(story: String, redeem: Bool?, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.object(forKey: Self.modeKey) as? Bool
        let pick = defaults.object(forKey: Self.pickKey) as? Bool
        let previousLayout = defaults.string(forKey: ControllerKeyboardLayout.storageKey)
        let hadController = story == "true" || pick == true || redeem == true
            || previousLayout.flatMap(ControllerKeyboardLayout.init(rawValue:)) != nil
            || ["B", "E"].contains(defaults.string(forKey: "TcgYKeyboardKey") ?? "")
            || defaults.object(forKey: "TcgSupportCardsEnabled") != nil
        enabled = saved ?? hadController
        pickPreferred = pick ?? false
        needsInitialChoices = saved == nil && !hadController && story.isEmpty && pick == nil && redeem == nil
    }

    /// 仅在手柄模式下应用分项选择。
    var pickEnabled: Bool { enabled && pickPreferred }

    /// 兑换码未单独指定时仍跟随剧情或拾取，明确关闭的分项优先。
    func redeemPreferred(preference: Bool?, story: Bool) -> Bool {
        preference ?? (story || pickPreferred)
    }

    /// 关闭首页总开关时，即使兑换码曾单独启用，也不会投递手柄输入。
    func redeemEnabled(preference: Bool?, story: Bool) -> Bool {
        enabled && redeemPreferred(preference: preference, story: story)
    }

    /// 仅修改总开关。剧情和拾取的初始选择由模型在用户首次打开时设置。
    mutating func setEnabled(_ value: Bool) {
        enabled = value
        needsInitialChoices = false
        defaults.set(value, forKey: Self.modeKey)
    }

    /// 单项选择独立保存，切换总开关时保留。
    mutating func setPickPreferred(_ value: Bool) {
        pickPreferred = value
        defaults.set(value, forKey: Self.pickKey)
    }
}
