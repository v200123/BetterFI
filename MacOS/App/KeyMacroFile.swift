import AppKit

/// 只处理 Windows 按键宏的文本格式与快捷键。脚本交给执行器单独解析。
struct KeyMacroFile {
    /// 编辑器使用 LF，保留正文的空行、缩进和注释。
    let script: String
    /// 触发方式使用 Windows 文件中的 once、hold 或 toggle。
    let mode: String
    /// 保留上游快捷键，空字符串表示未绑定。
    let hotkey: String
    /// 单个宏的启用状态。
    let enabled: Bool
    /// 保留文件指定的 Windows 注册方式。Mac 端始终通过事件监听触发。
    private let hotkeyType: String

    /// 本机新建的键盘组合键在 Windows 上需要全局热键，普通按键和侧键使用键鼠监听。
    init(script: String, mode: String, hotkey: String, enabled: Bool) {
        self.script = script
        self.mode = mode
        self.hotkey = hotkey
        self.enabled = enabled
        hotkeyType = hotkey.contains("+") ? "GlobalRegister" : "KeyboardMonitor"
    }

    /// 误读开关或触发方式会改变执行行为，导入时指出有问题的设置行。
    private enum ReadError: LocalizedError {
        case encoding
        case setting(Int, String)

        /// 在界面提示如何修复文件。
        var errorDescription: String? {
            switch self {
            case .encoding: "请使用 UTF-8 编码的按键宏文本文件。"
            case let .setting(line, name): "按键宏第 \(line) 行的 @\(name) 设置无效。"
            }
        }
    }

    /// 与上游格式一致，去除末尾换行，保留首行空行及每行内容。
    private static func lines(_ text: String) -> [Substring] {
        // Swift 的 Character 将 CRLF 视为一个换行。
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        while lines.last == "" { lines.removeLast() }
        return lines
    }

    /// 只有上游定义的四个字段可以作为设置，其他 @ 注释属于脚本。
    private enum Setting: String {
        case mode, enabled, hotkey, hotkeyType = "hotkeytype"

        /// 读写共用匹配规则，避免正文注释覆盖文件头。
        static func parse(_ line: Substring) -> (Setting, String)? {
            guard let match = line.wholeMatch(of: #/\s*//\s*@(\w+)\s*(.*?)\s*/#),
                  let setting = Setting(rawValue: match.1.lowercased()) else { return nil }
            return (setting, String(match.2))
        }
    }

    /// 只读文件开头连续的设置。遇到空行、未知设置或普通注释，后续全部作为脚本。
    init(data: Data) throws {
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else { throw ReadError.encoding }
        let lines = Self.lines(String(text.drop(while: { $0 == "\u{FEFF}" })))
        var mode = "once"
        var hotkey = ""
        var hotkeyType = "KeyboardMonitor"
        var enabled = true
        var body = 0
        while body < lines.count, let (setting, value) = Setting.parse(lines[body]) {
            let invalid = ReadError.setting(body + 1, setting.rawValue)
            switch setting {
            case .mode:
                mode = value.lowercased()
                guard ["once", "hold", "toggle"].contains(mode) else { throw invalid }
            case .enabled:
                guard let flag = Bool(value.lowercased()) else { throw invalid }
                enabled = flag
            case .hotkeyType:
                switch value.lowercased() {
                case "globalregister", "0": hotkeyType = "GlobalRegister"
                case "keyboardmonitor", "1": hotkeyType = "KeyboardMonitor"
                default: throw invalid
                }
            case .hotkey:
                hotkey = value == "< None >" ? "" : value
                guard hotkey.isEmpty || Self.parts(hotkey) != nil else { throw invalid }
            }
            body += 1
        }
        self.script = lines.dropFirst(body).joined(separator: "\n")
        self.mode = mode
        self.hotkey = hotkey
        self.hotkeyType = hotkeyType
        self.enabled = enabled
    }

    /// 输出 Windows 版四行设置及脚本，统一为无 BOM 的 UTF-8、CRLF 换行和一个结尾换行。
    func encoded() -> Data {
        var header = [
            hotkey.isEmpty ? "// @hotkey" : "// @hotkey \(hotkey)",
            "// @hotkeyType \(hotkeyType)",
            "// @mode \(mode)",
            "// @enabled \(enabled)"
        ]
        let body = Self.lines(script)
        // 用户在第一行写了形似设置的注释时，空行让两端的读取器都能确定正文起点。
        if let first = body.first, Setting.parse(first) != nil { header.append("") }
        let lines = header + body.map(String.init)
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }
}

/// Windows 快捷键使用 WPF 键名。物理键码与显示标签由同一份映射生成，和脚本里的指令分开。
extension KeyMacroFile {
    /// 顺序与 Windows HotKey.ToString 一致。
    private static let modifiers: [(name: String, flag: NSEvent.ModifierFlags)] = [
        ("Ctrl", .control), ("Shift", .shift), ("Alt", .option), ("Win", .command)
    ]

    /// 把 WPF 键名翻译成上游脚本键名，复用脚本的物理键码，避免触发键与实际输出不一致。
    private static let keys: [(name: String, code: UInt16, label: String)] = {
        var names = [
            ("Up", "up", "↑"), ("Down", "down", "↓"), ("Left", "left", "←"), ("Right", "right", "→"),
            ("Space", "space", "空格"), ("Return", "return", "回车"), ("Tab", "tab", "Tab"),
            ("Escape", "escape", "Esc"), ("Back", "back", "⌫"), ("Delete", "delete", "⌦"),
            ("Home", "home", "Home"), ("End", "end", "End"),
            ("PageUp", "pageup", "Page Up"), ("PageDown", "pagedown", "Page Down"),
            ("OemSemicolon", "oem_1", ";"), ("OemPlus", "oem_plus", "="), ("OemComma", "oem_comma", ","),
            ("OemMinus", "oem_minus", "-"), ("OemPeriod", "oem_period", "."), ("OemQuestion", "oem_2", "/"),
            ("OemTilde", "oem_3", "`"), ("OemOpenBrackets", "oem_4", "["), ("OemPipe", "oem_5", "\\"),
            ("OemCloseBrackets", "oem_6", "]"), ("OemQuotes", "oem_7", "'"),
            ("Add", "add", "小键盘 +"), ("Subtract", "subtract", "小键盘 -"), ("Multiply", "multiply", "小键盘 *"),
            ("Divide", "divide", "小键盘 /"), ("Decimal", "decimal", "小键盘 .")
        ]
        for letter in "ABCDEFGHIJKLMNOPQRSTUVWXYZ" { names.append((String(letter), letter.lowercased(), String(letter))) }
        for n in 0...9 {
            names.append(("D\(n)", String(n), String(n)))
            names.append(("NumPad\(n)", "numpad\(n)", "小键盘 \(n)"))
        }
        for n in 1...20 { names.append(("F\(n)", "f\(n)", "F\(n)")) }
        return names.compactMap { name, script, label in
            guard let code = KeyMacroScript.keyboardCodes[script] else { return nil }
            return (name, code, label)
        }
    }()

    /// WPF 的同值键名在不同版本中可能有不同写法。
    private static let aliases = [
        "enter": "return", "prior": "pageup", "next": "pagedown",
        "oem1": "oemsemicolon", "oem2": "oemquestion", "oem3": "oemtilde", "oem4": "oemopenbrackets",
        "oem5": "oempipe", "oem6": "oemclosebrackets", "oem7": "oemquotes"
    ]

    /// 先校验组合结构，保留格式正确但 Mac 不支持的 Windows 主键供编辑器提示。
    private static func parts(_ key: String) -> (String, NSEvent.ModifierFlags)? {
        let parts = key.components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let name = parts.last, name.wholeMatch(of: #/[a-z][a-z0-9]*|[0-9]/#) != nil,
              !modifiers.contains(where: { $0.name.lowercased() == name }) else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for part in parts.dropLast() {
            guard let modifier = modifiers.first(where: { $0.name.lowercased() == part }),
                  flags.insert(modifier.flag).inserted else { return nil }
        }
        return (name, flags)
    }

    /// 按现有快捷键页的顺序显示修饰键。侧键组合在 Windows 写回时会丢失修饰键，禁止降级。
    static func normalizedHotkey(_ key: String) -> (code: UInt16, modifiers: UInt, mouse: Bool, label: String)? {
        guard let (name, flags) = parts(key) else { return nil }
        if name == "xbutton1" || name == "xbutton2" {
            guard flags.isEmpty else { return nil }
            let code: UInt16 = name == "xbutton1" ? 3 : 4
            return (code, 0, true, "鼠标键 \(code + 1)")
        }
        let canonical = name.first?.isNumber == true ? "d" + name : aliases[name] ?? name
        guard let key = keys.first(where: { $0.name.lowercased() == canonical }) else { return nil }
        let label = (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
            + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + key.label
        return (key.code, flags.rawValue, false, label)
    }

    /// 只允许完整可逆的按键与修饰键组合，调用方传入与快捷键页一致的四种修饰键掩码。
    static func hotkeyName(code: UInt16, modifiers: UInt, mouse: Bool) -> String? {
        if mouse {
            guard modifiers == 0, code == 3 || code == 4 else { return nil }
            return code == 3 ? "XButton1" : "XButton2"
        }
        guard let key = keys.first(where: { $0.code == code }) else { return nil }
        var flags = NSEvent.ModifierFlags(rawValue: modifiers)
        var parts: [String] = []
        for modifier in Self.modifiers where flags.remove(modifier.flag) != nil { parts.append(modifier.name) }
        guard flags.isEmpty else { return nil }
        return (parts + [key.name]).joined(separator: " + ")
    }
}
