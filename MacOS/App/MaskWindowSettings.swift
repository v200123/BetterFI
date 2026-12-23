import Foundation

/// 与 Windows 的遮罩开关同名，Mac 仅保存已接入的选项。
struct MaskWindowSettings {
    /// 设置页和显示层使用同一组绑定。首次运行沿用原版默认值。
    enum Option: String, CaseIterable {
        case enabled = "Config.MaskWindowConfig.MaskEnabled"
        case status = "Config.MaskWindowConfig.ShowStatus"
        case log = "Config.MaskWindowConfig.ShowLogBox"
    }

    /// 状态和日志可独立隐藏，不影响地图、技能和剧情的显示选项。
    private var values: [Option: Bool] = [:]

    /// 测试可以使用隔离的偏好域。
    init(defaults: UserDefaults = .standard) {
        for option in Option.allCases {
            values[option] = defaults.object(forKey: option.rawValue) as? Bool ?? true
        }
    }

    /// 总开关只影响是否绘制，不覆盖子项选择。
    subscript(_ option: Option) -> Bool { values[option] ?? true }

    /// 保存单项开关，其他功能的设置和运行请求均保持不变。
    mutating func set(_ option: Option, enabled: Bool, defaults: UserDefaults = .standard) {
        values[option] = enabled
        defaults.set(enabled, forKey: option.rawValue)
    }

    /// 截图器或自动任务使用原神窗口时才需要跟踪坐标。
    func shouldTrack(gameWindow: Bool, connected: Bool, running: Bool) -> Bool {
        self[.enabled] && (self[.status] || self[.log]) && gameWindow && (connected || running)
    }
}

/// 只在内存保留当前会话最近两条不同的任务消息，不写入系统日志或磁盘。
struct GameStatusLog {
    /// 从旧到新排列的单行消息，避免长文本影响遮罩高度。
    private(set) var lines: [String] = []
    /// 等待同一提示期间只保留一条记录。
    private var lastMessage = ""

    /// 仅在消息变化后生成时间文本，避免连续识别相同画面时反复排版。
    mutating func append(_ message: String, at date: Date = Date()) {
        let text = message.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text != lastMessage else { return }
        lastMessage = text
        let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
        if lines.count == 2 { lines.removeFirst() }
        lines.append("\(time)  \(text)")
    }
}
