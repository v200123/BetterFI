import AppKit
import Carbon.HIToolbox

/// 按物理键码保存，标签保留录入时的键盘布局。支持键盘与鼠标侧键。
struct GameShortcut: Codable, Sendable, Equatable {
    private static let modifierMask: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
    /// 键盘虚拟键码或鼠标键编号。
    let code: UInt16
    /// 仅保留组合键修饰标记。
    let modifiers: UInt
    /// 区分同编号的键盘和鼠标事件。
    let mouse: Bool
    /// 录入时使用的显示名。
    let label: String

    /// 忽略显示名，输入法切换后仍按物理键触发。
    func matches(_ other: GameShortcut) -> Bool {
        code == other.code && modifiers == other.modifiers && mouse == other.mouse
    }

    /// 按住循环与快速传送读取相同的物理状态。
    var isHeld: Bool {
        let flags = CGEventSource.flagsState(.hidSystemState).rawValue
        guard flags & UInt64(Self.modifierMask.rawValue) == UInt64(modifiers) else { return false }
        if mouse, let button = CGMouseButton(rawValue: UInt32(code)) {
            return CGEventSource.buttonState(.hidSystemState, button: button)
        }
        return !mouse && CGEventSource.keyState(.hidSystemState, key: code)
    }

    /// 从上游脚本的快捷键元数据恢复。
    init(code: UInt16, modifiers: UInt, mouse: Bool, label: String) {
        self.code = code
        self.modifiers = modifiers
        self.mouse = mouse
        self.label = label
    }

    /// 过滤系统自动重复和 BetterFI 自己发出的按键。
    nonisolated init?(_ event: NSEvent) {
        let isMouse = event.type == .otherMouseDown
        guard isMouse || (event.type == .keyDown && !event.isARepeat) else { return nil }
        if let source = event.cgEvent,
           source.getIntegerValueField(.eventSourceUserData) == PlayCoverGame.syntheticInputTag { return nil }
        mouse = isMouse
        code = isMouse ? UInt16(clamping: event.buttonNumber) : event.keyCode
        let flags = event.modifierFlags.intersection(Self.modifierMask)
        modifiers = flags.rawValue
        let key: String
        if isMouse {
            key = "鼠标键 \(event.buttonNumber + 1)"
        } else if Int(code) == kVK_Escape {
            key = "Esc"
        } else if let special = event.specialKey {
            let specialLabels: [NSEvent.SpecialKey: String] = [
                .upArrow: "↑", .downArrow: "↓", .leftArrow: "←", .rightArrow: "→",
                .delete: "⌫", .deleteForward: "⌦", .home: "Home", .end: "End",
                .pageUp: "Page Up", .pageDown: "Page Down"
            ]
            let number = Int(special.rawValue) - Int(NSEvent.SpecialKey.f1.rawValue) + 1
            if let label = specialLabels[special] { key = label }
            else if (1...20).contains(number) { key = "F\(number)" }
            else { return nil }
        } else {
            switch Int(event.keyCode) {
            case kVK_Space: key = "空格"
            case kVK_Return, kVK_ANSI_KeypadEnter: key = "回车"
            case kVK_Tab: key = "Tab"
            case kVK_Delete: key = "⌫"
            default:
                guard let value = event.charactersIgnoringModifiers,
                      !value.isEmpty, value.allSatisfy({ !$0.isWhitespace && !$0.isNewline && !$0.isASCIIControl }) else { return nil }
                key = value.uppercased()
            }
        }
        label = (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
            + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + key
    }
}

private extension Character {
    var isASCIIControl: Bool { asciiValue.map { $0 < 32 || $0 == 127 } ?? false }
}
