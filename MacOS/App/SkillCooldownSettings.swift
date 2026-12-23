import AppKit
import Observation

/// 从原版设置页读取样式绑定，并持久化本机的战技冷却提示选项。
@MainActor
@Observable
final class SkillCooldownSettings {
    enum NumberField: String {
        case x = "PX"
        case y = "PY"
        case gap = "Gap"
        case scale = "Scale"

        init?(binding: String?) {
            guard let binding, binding.hasPrefix(SkillCooldownSettings.bindingPrefix) else { return nil }
            self.init(rawValue: String(binding.dropFirst(SkillCooldownSettings.bindingPrefix.count)))
        }

        var title: String {
            switch self {
            case .x: "横坐标"
            case .y: "纵坐标"
            case .gap: "计时器间隔"
            case .scale: "计时器大小"
            }
        }

        var initial: Double {
            switch self {
            case .x: 1516
            case .y: 250
            case .gap: 96
            case .scale: 1
            }
        }

        var maximum: Double {
            switch self {
            case .x: 1920
            case .y: 1080
            case .gap: 200
            case .scale: 10
            }
        }
    }

    enum ColorField: String {
        case textNormal = "TextNormalColor"
        case backgroundNormal = "BackgroundNormalColor"
        case textReady = "TextReadyColor"
        case backgroundReady = "BackgroundReadyColor"

        init?(binding: String?) {
            guard let binding, binding.hasPrefix(SkillCooldownSettings.bindingPrefix) else { return nil }
            self.init(rawValue: String(binding.dropFirst(SkillCooldownSettings.bindingPrefix.count)))
        }

        var title: String {
            switch self {
            case .textNormal: "CD ≥ 0.8s 时数字颜色"
            case .backgroundNormal: "CD ≥ 0.8s 时背景颜色"
            case .textReady: "CD < 0.8s 时数字颜色"
            case .backgroundReady: "CD < 0.8s 时背景颜色"
            }
        }

        var initial: String {
            switch self {
            case .textNormal: "#F9F6EEFF"
            case .textReady: "#B8E6C8FF"
            case .backgroundNormal, .backgroundReady: "#182027DF"
            }
        }
    }

    struct Rule: Codable, Identifiable {
        let id: UUID
        var name: String
        var seconds: String

        init(name: String = "", seconds: String = "") {
            id = UUID()
            self.name = name
            self.seconds = seconds
        }
    }

    nonisolated private static let bindingPrefix = "Config.SkillCdConfig."
    private static let defaultsPrefix = "SkillCooldown."
    private(set) var enabled = UserDefaults.standard.bool(forKey: defaultsPrefix + "Enabled")
    var triggerOnSkillUse = UserDefaults.standard.bool(forKey: defaultsPrefix + "TriggerOnSkillUse") {
        didSet { Self.save(triggerOnSkillUse, key: "TriggerOnSkillUse") }
    }
    var hideWhenZero = UserDefaults.standard.bool(forKey: defaultsPrefix + "HideWhenZero") {
        didSet { Self.save(hideWhenZero, key: "HideWhenZero") }
    }
    private(set) var rules = UserDefaults.standard.data(forKey: defaultsPrefix + "Rules")
        .flatMap { try? JSONDecoder().decode([Rule].self, from: $0) } ?? []
    private var numbers = UserDefaults.standard.dictionary(forKey: defaultsPrefix + "Numbers") as? [String: Double] ?? [:]
    private var colors = UserDefaults.standard.dictionary(forKey: defaultsPrefix + "Colors") as? [String: String] ?? [:]

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        Self.save(enabled, key: "Enabled")
    }

    func saveRules(_ rules: [Rule]) {
        self.rules = rules
        Self.save(try? JSONEncoder().encode(rules), key: "Rules")
    }

    subscript(field: NumberField) -> Double {
        get {
            guard let number = numbers[field.rawValue], number.isFinite else { return field.initial }
            return min(max(number, 0), field.maximum)
        }
        set {
            guard newValue.isFinite else { return }
            numbers[field.rawValue] = min(max(newValue, 0), field.maximum)
            Self.save(numbers, key: "Numbers")
        }
    }

    /// 默认跟随画面实测间距，仍尊重已手动设置的计时器位置。
    func slotSpacing(measured: Double) -> Double {
        numbers[NumberField.gap.rawValue] == nil ? measured : self[.gap]
    }

    /// 重置布局时恢复自动测量间距，保留角色规则和颜色。
    func restoreAutomaticSpacing() {
        numbers.removeValue(forKey: NumberField.gap.rawValue)
        Self.save(numbers, key: "Numbers")
    }

    subscript(field: ColorField) -> String {
        get { colors[field.rawValue] ?? field.initial }
        set {
            colors[field.rawValue] = newValue
            Self.save(colors, key: "Colors")
        }
    }

    func color(_ field: ColorField) -> NSColor {
        Self.parseColor(self[field]) ?? Self.parseColor(field.initial) ?? .white
    }

    /// 原版接受 RRGGBB 和 RRGGBBAA，正在输入的无效颜色暂用默认值。
    static func parseColor(_ text: String) -> NSColor? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard (hex.count == 6 || hex.count == 8), let value = UInt32(hex, radix: 16) else { return nil }
        let rgba = hex.count == 6 ? value << 8 | 0xff : value
        return NSColor(srgbRed: Double((rgba >> 24) & 0xff) / 255,
                       green: Double((rgba >> 16) & 0xff) / 255,
                       blue: Double((rgba >> 8) & 0xff) / 255, alpha: Double(rgba & 0xff) / 255)
    }

    /// 识别姓名使用模型的类别名，备用规则同时接受原版中文名和别名。
    func fallbackSeconds(for identity: String) -> Double? {
        let avatar = SkillCooldownAvatar.find(identity)
        let keys = [identity, avatar?.name ?? ""] + (avatar?.alias ?? [])
        if let rule = rules.first(where: { rule in
            keys.contains { $0.caseInsensitiveCompare(rule.name) == .orderedSame }
        }), let seconds = Self.parseSeconds(rule.seconds) {
            return seconds
        }
        return avatar?.skillCD
    }

    static func parseSeconds(_ text: String) -> Double? {
        guard let seconds = Double(text), seconds.isFinite, seconds >= 0, seconds < Double(Int64.max) else { return nil }
        return seconds
    }

    private static func save(_ value: Any?, key: String) {
        UserDefaults.standard.set(value, forKey: defaultsPrefix + key)
    }
}
