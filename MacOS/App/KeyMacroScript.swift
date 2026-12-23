import Carbon.HIToolbox
import Foundation

/// 解析后只保留 Mac 键码、Quartz 鼠标编号、游戏坐标和毫秒，执行时无需重新解释脚本。
enum KeyMacroAction: Equatable, Sendable {
    /// 键盘和手柄仿真共享物理键码。
    case keyDown(UInt16), keyUp(UInt16), keyPress(UInt16)
    /// 鼠标左、右、中、侧键 1 和侧键 2 依次为 0～4。点击可以指定游戏坐标。
    case mouseDown(Int), mouseUp(Int), click(Int, Int?, Int?)
    /// 相对位移保持原值，绝对坐标基于 1920×1080 游戏画面。
    case moveBy(Int, Int), moveTo(Int, Int)
    /// 滚轮单位为格，正数向上。
    case scroll(Int)
    /// 等待时长由脚本中的秒换算为毫秒。
    case wait(Int)
}

/// 解析 BetterGI 的按键宏。只有显式写出 pad. 的指令才使用手柄控制方案。
enum KeyMacroScript {
    /// 出错时保留原始指令起点，行列均从 1 开始。
    struct Diagnostic: LocalizedError {
        /// 文件中的行号。
        let line: Int
        /// 跳过前导空白后的指令列号。
        let column: Int
        /// 面向编辑者的错误原因。
        let reason: String
        /// 编辑器和执行入口共用的提示。
        var errorDescription: String? { "第 \(line) 行第 \(column) 列　\(reason)" }
    }

    /// 先校验整段脚本，再交给执行器，避免无效指令使一次按下和释放分离。
    static func parse(_ source: String, layout: ControllerKeyboardLayout?, triggerKey: UInt16? = nil,
                      triggerMouse: Int? = nil) throws -> [KeyMacroAction] {
        var actions = [KeyMacroAction]()
        // Character 将 Windows 的 CRLF 视为一个换行，保留空行以便准确定位。
        let lines = source.drop(while: { $0 == "\u{FEFF}" }).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (index, raw) in lines.enumerated() {
            if raw.drop(while: \.isWhitespace).first == "#" { continue }
            let code = raw[..<(raw.range(of: "//")?.lowerBound ?? raw.endIndex)]
                .replacingOccurrences(of: "（", with: "(").replacingOccurrences(of: "）", with: ")")
                .replacingOccurrences(of: "，", with: ",").replacingOccurrences(of: "；", with: ";")

            // 只有括号外的逗号和分号才分隔指令，坐标内的逗号留给参数解析。
            var depth = 0
            let commands = code.split { ch in
                if ch == "(" { depth += 1 }
                if ch == ")", depth > 0 { depth -= 1 }
                return depth == 0 && (ch == "," || ch == ";")
            }
            for command in commands {
                let token = command.drop(while: \.isWhitespace)
                if token.isEmpty { continue }
                let text = token.trimmingCharacters(in: .whitespaces).lowercased()
                let action = try parseCommand(text, layout: layout, triggerKey: triggerKey, triggerMouse: triggerMouse) {
                    let column = code.distance(from: code.startIndex, to: token.startIndex) + 1
                    return Diagnostic(line: index + 1, column: column, reason: $0)
                }
                actions.append(action)
            }
        }
        guard !actions.isEmpty else { throw Diagnostic(line: 1, column: 1, reason: "还没有可执行的指令") }
        return actions
    }

    /// 与上游一致，鼠标按下、松开和点击允许省略参数，其他指令必须提供相应参数。
    private static func parseCommand(_ text: String, layout: ControllerKeyboardLayout?, triggerKey: UInt16?,
                                     triggerMouse: Int?, error: (String) -> Diagnostic) throws -> KeyMacroAction {
        let name: String
        var args = [String]()
        if let open = text.firstIndex(of: "(") {
            name = text[..<open].trimmingCharacters(in: .whitespaces)
            guard let close = text[open...].firstIndex(of: ")") else { throw error("缺少右括号") }
            guard text.index(after: close) == text.endIndex else { throw error("多条指令请用逗号、分号或换行分隔") }
            let contents = text[text.index(after: open)..<close]
            guard !contents.contains("(") else { throw error("括号不能嵌套") }
            if !contents.allSatisfy(\.isWhitespace) {
                args = contents.split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
            }
        } else {
            guard !text.contains(")") else { throw error("缺少左括号") }
            name = text
        }

        /// click 和 moveto 共用绝对坐标范围，两端都包含在内。
        func position(_ xText: String, _ yText: String) throws -> (Int, Int) {
            guard let x = Int(xText), let y = Int(yText), (0...1920).contains(x), (0...1080).contains(y) else {
                throw error("游戏画面坐标需要整数，X 为 0～1920，Y 为 0～1080")
            }
            return (x, y)
        }

        switch name {
        case "keydown", "keyup", "keypress":
            guard args.count == 1, !args[0].isEmpty else { throw error("\(name) 需要一个按键，例如 \(name)(e)") }
            let key = try keyCode(args[0], layout: layout, error: error)
            // 手柄别名也可能映射到触发键，必须在转换后检查。
            guard key != triggerKey else { throw error("宏内不能使用自己的快捷键「\(args[0])」") }
            if name == "keydown" { return .keyDown(key) }
            if name == "keyup" { return .keyUp(key) }
            return .keyPress(key)

        case "mousedown", "mouseup", "click":
            guard args.count <= 1 || (name == "click" && args.count == 3) else {
                throw error(name == "click" ? "请写 click(left) 或 click(left, 960, 540)" : "\(name) 只能指定一个鼠标键")
            }
            let buttonName = args.first ?? "left"
            guard let button = mouseButtons[buttonName] else { throw error("鼠标键可用 left、right、middle、x1 或 x2") }
            guard button != triggerMouse else { throw error("宏内不能使用自己的鼠标快捷键「\(buttonName)」") }
            if name == "mousedown" { return .mouseDown(button) }
            if name == "mouseup" { return .mouseUp(button) }
            if args.count < 3 { return .click(button, nil, nil) }
            let (x, y) = try position(args[1], args[2])
            return .click(button, x, y)

        case "moveto":
            guard args.count == 2 else { throw error("moveto 需要两个整数坐标，例如 moveto(960, 540)") }
            let (x, y) = try position(args[0], args[1])
            return .moveTo(x, y)
        case "moveby":
            guard args.count == 2, let x = Int32(args[0]), let y = Int32(args[1]) else {
                throw error("moveby 需要两个整数，例如 moveby(100, 0)")
            }
            return .moveBy(Int(x), Int(y))
        case "scroll":
            guard args.count == 1, let amount = Int32(args[0]), amount != 0 else {
                throw error("scroll 需要一个非零整数，正数向上")
            }
            return .scroll(Int(amount))
        case "wait":
            // 与 .NET 的十进制浮点语法及 Math.Round 默认的中点取偶规则一致。
            guard args.count == 1, args[0].allSatisfy({ "0123456789e+-.".contains($0) }), let seconds = Double(args[0]),
                  seconds.isFinite, (0...3600).contains(seconds) else {
                throw error("wait 需要 0～3600 之间的秒数，例如 wait(0.35)")
            }
            return .wait(Int((seconds * 1000).rounded(.toNearestOrEven)))
        default:
            throw error(name.isEmpty ? "缺少指令名" : "按键宏不支持指令「\(name)」")
        }
    }

    /// Windows 的侧键名称与简写共用 Quartz 编号。
    private static let mouseButtons = ["left": 0, "right": 1, "middle": 2, "x1": 3, "xbutton1": 3, "x2": 4, "xbutton2": 4]

    /// 只翻译脚本里的手柄名称，物理按键交给项目已有的控制方案决定。
    private static let controllerButtons: [String: PlayCoverGame.EmulatedControllerButton] = [
        "pad.a": .south, "pad.b": .east, "pad.x": .west, "pad.y": .north,
        "pad.lb": .leftShoulder, "pad.rb": .rightShoulder,
        "pad.up": .up, "pad.down": .down, "pad.left": .left, "pad.right": .right,
        "pad.stickup": .stickUp, "pad.stickdown": .stickDown, "pad.stickleft": .stickLeft, "pad.stickright": .stickRight
    ]

    /// 普通键原样映射到键盘，未适配的虚拟键明确报错，避免错误触发其他操作。
    private static func keyCode(_ name: String, layout: ControllerKeyboardLayout?,
                                error: (String) -> Diagnostic) throws -> UInt16 {
        if name.hasPrefix("pad.") {
            guard let layout else { throw error("使用「\(name)」前请先开启手柄模式") }
            if let button = controllerButtons[name] { return UInt16(button.key(for: layout).code) }
            // 用户提供的「仅键盘」示意图中 L2 是 Tab、R2 是 R。键鼠方案这两个键用于肩键。
            if name == "pad.rt" || name == "pad.lt" {
                guard let rt = layout.rightTriggerCode else { throw error("「\(layout.title)」控制方案暂未映射「\(name)」") }
                return UInt16(name == "pad.lt" ? kVK_Tab : rt)
            }
            throw error("无法识别手柄按键「\(name)」")
        }
        let key = name.hasPrefix("vk_") ? String(name.dropFirst(3)) : name
        if ["lbutton", "rbutton", "mbutton", "xbutton1", "xbutton2", "x1", "x2", "middle"].contains(key) {
            throw error("鼠标键请使用 click、mousedown 或 mouseup")
        }
        guard let code = keyboardCodes[key] else { throw error("macOS 未映射按键「\(name)」") }
        guard code != kVK_CapsLock else { throw error("宏不能发送 Caps Lock 键，以免切换系统输入状态") }
        // 快捷键本身可以带修饰键，宏输出则避开可能切换应用或触发系统操作的组合键。
        guard ![kVK_Command, kVK_RightCommand, kVK_Control, kVK_RightControl, kVK_Option,
                kVK_RightOption, kVK_Function].contains(Int(code)) else {
            throw error("为避免触发系统快捷键，宏不能发送 Command、Control、Option 或 Fn 键")
        }
        return code
    }

    /// 脚本和快捷键导入共用的键码。使用小写的按键别名或去掉 vk_ 前缀的名称查找。
    static let keyboardCodes: [String: UInt16] = {
        var codes = [
            "space": kVK_Space, "enter": kVK_Return, "return": kVK_Return, "tab": kVK_Tab,
            "esc": kVK_Escape, "escape": kVK_Escape, "back": kVK_Delete, "backspace": kVK_Delete,
            "delete": kVK_ForwardDelete, "del": kVK_ForwardDelete, "home": kVK_Home, "end": kVK_End,
            "pageup": kVK_PageUp, "pgup": kVK_PageUp, "prior": kVK_PageUp,
            "pagedown": kVK_PageDown, "pgdn": kVK_PageDown, "next": kVK_PageDown,
            "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
            "shift": kVK_Shift, "lshift": kVK_Shift, "rshift": kVK_RightShift,
            "ctrl": kVK_Control, "control": kVK_Control, "lctrl": kVK_Control, "lcontrol": kVK_Control,
            "rctrl": kVK_RightControl, "rcontrol": kVK_RightControl,
            "alt": kVK_Option, "menu": kVK_Option, "lalt": kVK_Option, "lmenu": kVK_Option,
            "ralt": kVK_RightOption, "rmenu": kVK_RightOption, "lwin": kVK_Command, "rwin": kVK_RightCommand,
            "cmd": kVK_Command, "command": kVK_Command, "option": kVK_Option, "fn": kVK_Function,
            "capital": kVK_CapsLock, "capslock": kVK_CapsLock,
            "multiply": kVK_ANSI_KeypadMultiply, "add": kVK_ANSI_KeypadPlus, "subtract": kVK_ANSI_KeypadMinus,
            "decimal": kVK_ANSI_KeypadDecimal, "divide": kVK_ANSI_KeypadDivide,
            "oem_1": kVK_ANSI_Semicolon, "oem_plus": kVK_ANSI_Equal, "oem_comma": kVK_ANSI_Comma,
            "oem_minus": kVK_ANSI_Minus, "oem_period": kVK_ANSI_Period, "oem_2": kVK_ANSI_Slash,
            "oem_3": kVK_ANSI_Grave, "oem_4": kVK_ANSI_LeftBracket, "oem_5": kVK_ANSI_Backslash,
            "oem_6": kVK_ANSI_RightBracket, "oem_7": kVK_ANSI_Quote
        ]
        // Mac 的字母键、数字键、小键盘和功能键的键码均不连续。
        let letters = [kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G,
                       kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N,
                       kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U,
                       kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z]
        let digits = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
                      kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        let keypad = [kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
                      kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9]
        let functions = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                         kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        for (letter, code) in zip("abcdefghijklmnopqrstuvwxyz", letters) { codes[String(letter)] = code }
        for (index, code) in digits.enumerated() { codes[String(index)] = code }
        for (index, code) in keypad.enumerated() { codes["numpad\(index)"] = code }
        for (index, code) in functions.enumerated() { codes["f\(index + 1)"] = code }
        return codes.mapValues { UInt16($0) }
    }()
}
