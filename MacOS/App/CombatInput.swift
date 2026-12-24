import Carbon.HIToolbox

/// 将 Windows 文本策略中的虚拟键名称转换为 PlayCover 使用的实体键或鼠标按钮。
enum CombatInput: Hashable, Sendable {
    case key(Int)
    case mouse(Int)

    /// 将按键名或带 VK 前缀的名称转换为本机键码。
    init?(named name: String) {
        let lower = name.lowercased()
        let key = lower.hasPrefix("vk_") ? String(lower.dropFirst(3)) : lower
        switch key {
        case "lbutton": self = .mouse(0)
        case "rbutton": self = .mouse(1)
        case "mbutton": self = .mouse(2)
        default:
            guard let code = Self.keys[key] else { return nil }
            self = .key(code)
        }
    }

    /// 鼠标按钮索引与游戏会话的按下、释放事件一致。
    static func mouse(named name: String) -> Self? {
        switch name.lowercased() {
        case "left": .mouse(0)
        case "right": .mouse(1)
        case "middle": .mouse(2)
        default: nil
        }
    }

    /// 只允许脚本使用已知实体按键。
    private static let keys: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E,
        "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J,
        "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O,
        "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
        "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y,
        "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6,
        "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
        "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
        "shift": kVK_Shift, "lshift": kVK_Shift, "rshift": kVK_RightShift,
        "control": kVK_Control, "lcontrol": kVK_Control, "rcontrol": kVK_RightControl, "ctrl": kVK_Control,
        "menu": kVK_Option, "lmenu": kVK_Option, "rmenu": kVK_RightOption, "alt": kVK_Option,
        "esc": kVK_Escape, "escape": kVK_Escape, "space": kVK_Space, "return": kVK_Return, "enter": kVK_Return,
        "tab": kVK_Tab, "back": kVK_Delete, "delete": kVK_ForwardDelete, "home": kVK_Home, "end": kVK_End,
        "prior": kVK_PageUp, "next": kVK_PageDown, "oem_plus": kVK_ANSI_Equal, "oem_minus": kVK_ANSI_Minus,
        "oem_comma": kVK_ANSI_Comma, "oem_period": kVK_ANSI_Period, "oem_1": kVK_ANSI_Semicolon,
        "oem_2": kVK_ANSI_Slash, "oem_3": kVK_ANSI_Grave, "oem_4": kVK_ANSI_LeftBracket,
        "oem_5": kVK_ANSI_Backslash, "oem_6": kVK_ANSI_RightBracket, "oem_7": kVK_ANSI_Quote
    ]
}
