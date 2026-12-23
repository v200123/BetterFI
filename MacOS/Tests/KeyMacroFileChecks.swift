import AppKit
import Carbon.HIToolbox

/// 仅在内存中核对宏文本和快捷键，不监听或发送输入。
@main
struct KeyMacroFileChecks {
    /// 检查原版文件、新建宏、错误提示和两端按键的可逆性。
    static func main() throws {
        try checkFiles()
        checkInvalidSettings()
        checkHotkeys()
        print("按键宏 UTF-8 文件、设置行、注释、换行、按键与侧键转换检查通过。")
    }

    /// 对照 Windows 格式检查每个字节，包括无快捷键和无脚本的情况。
    private static func checkFiles() throws {
        let body = "// 中文注释\n  keypress(e)\n\nwait(0.3)  "
        let windows = "// @hotkey Ctrl + D1\r\n// @hotkeyType GlobalRegister\r\n// @mode toggle\r\n// @enabled false\r\n"
            + body.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n"
        let parsed = try KeyMacroFile(data: Data(("\u{FEFF}" + windows + "\r\n").utf8))
        precondition(parsed.hotkey == "Ctrl + D1" && parsed.mode == "toggle" && !parsed.enabled)
        precondition(parsed.script == body && parsed.encoded() == Data(windows.utf8))
        let written = KeyMacroFile(script: body + "\n\n", mode: "toggle", hotkey: "Ctrl + D1", enabled: false)
        precondition(written.encoded() == Data(windows.utf8))
        let blank = try KeyMacroFile(data: Data())
        let defaults = "// @hotkey\r\n// @hotkeyType KeyboardMonitor\r\n// @mode once\r\n// @enabled true\r\n"
        precondition(blank.encoded() == Data(defaults.utf8))

        // 第一行正文即使是普通注释、未知设置或空行，后面的 @ 行也必须原样保留。
        for prefix in ["// 用户注释", "// @author 测试", "", "keypress(e)"] {
            let script = prefix + "\n// @enabled false\n// @mode invalid\n" + body
            let plain = try KeyMacroFile(data: Data(script.utf8))
            precondition(plain.script == script && plain.enabled && plain.hotkey.isEmpty && plain.mode == "once")
            let mixed = "  //  @MODE  HoLd \r\n//@ENABLED TRUE\r// @hotkey < None >\n" + script
            let imported = try KeyMacroFile(data: Data(mixed.utf8))
            precondition(imported.script == script && imported.mode == "hold" && imported.enabled && imported.hotkey.isEmpty)
        }

        // 正文第一行也可以是设置示例。导出后仍是注释，不能覆盖用户保存的触发方式或启用状态。
        let sample = "// @mode toggle\n// @enabled true\nkeypress(e)"
        let local = KeyMacroFile(script: sample, mode: "hold", hotkey: "F6", enabled: false)
        let reloaded = try KeyMacroFile(data: local.encoded())
        precondition(reloaded.mode == "hold" && !reloaded.enabled && reloaded.script == "\n" + sample)
        precondition(reloaded.encoded() == local.encoded())

        // Windows 专有按键不误映射为其他键，仍可交由编辑器提示重新绑定。
        let original = "// @hotkey F24\r\n// @hotkeyType GlobalRegister\r\n// @mode once\r\n// @enabled true\r\n"
        let unsupported = try KeyMacroFile(data: Data(original.utf8))
        precondition(unsupported.hotkey == "F24" && unsupported.encoded() == Data(original.utf8))
        precondition(KeyMacroFile.normalizedHotkey(unsupported.hotkey) == nil)
    }

    /// 无效设置需指向实际行号，避免静默启用或切换为另一种模式。
    private static func checkInvalidSettings() {
        for setting in ["mode", "mode loop", "enabled 1", "enabled yes", "hotkeyType local", "hotkeyType 2",
                        "hotkey Ctrl +", "hotkey Ctrl ++ A", "hotkey A + B", "hotkey Ctrl + Ctrl + F6"] {
            do {
                _ = try KeyMacroFile(data: Data("// @mode once\r\n// @\(setting)\r\nkeypress(e)".utf8))
                preconditionFailure("错误设置被接受 \(setting)")
            } catch {
                precondition(error.localizedDescription.contains("第 2 行"))
            }
        }
        for invalid in [Data([0xFF, 0xFE]), Data("a\0b".utf8)] {
            precondition((try? KeyMacroFile(data: invalid)) == nil)
        }
    }

    /// 逐项检查可逆性，并独立对照 Carbon 中键码不连续的代表键。
    private static func checkHotkeys() {
        var names = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
        names += (1...20).map { "F\($0)" }
        names += (0...9).map { "D\($0)" } + (0...9).map { "NumPad\($0)" }
        names += ["Up", "Left", "Down", "Right", "Space", "Return", "Tab", "Escape", "Back", "Delete",
                  "Home", "End", "PageUp", "PageDown", "OemMinus", "OemPlus", "Add", "Decimal"]
        let modifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        for name in names {
            let hotkey = "Ctrl + Shift + Alt + Win + " + name
            let key = KeyMacroFile.normalizedHotkey(hotkey)!
            precondition(!key.mouse && key.modifiers == modifiers.rawValue && key.label.hasPrefix("⌃⌥⇧⌘"))
            precondition(KeyMacroFile.hotkeyName(code: key.code, modifiers: key.modifiers, mouse: false) == hotkey)
        }
        for (name, code) in [("a", kVK_ANSI_A), ("D6", kVK_ANSI_6), ("1", kVK_ANSI_1), ("NumPad1", kVK_ANSI_Keypad1),
                             ("F20", kVK_F20), ("Space", kVK_Space), ("Left", kVK_LeftArrow), ("Enter", kVK_Return)] {
            precondition(KeyMacroFile.normalizedHotkey(name)?.code == UInt16(code))
        }
        precondition(KeyMacroFile.normalizedHotkey(" win + Ctrl+ d1 ")?.label == "⌃⌘1")
        for (name, code) in [("XButton1", UInt16(3)), ("XButton2", UInt16(4))] {
            let key = KeyMacroFile.normalizedHotkey(name)!
            precondition(key.mouse && key.code == code && key.modifiers == 0 && key.label == "鼠标键 \(code + 1)")
            precondition(KeyMacroFile.hotkeyName(code: code, modifiers: 0, mouse: true) == name)
            precondition(KeyMacroFile.hotkeyName(code: code, modifiers: modifiers.rawValue, mouse: true) == nil)
        }
        // 未知修饰键、丢失主键和侧键组合均不能变成普通键。
        for name in ["", "Ctrl", "Shift + Ctrl", "F21", "Caps + K", "A + B", "Ctrl + XButton1", "XButton3"] {
            precondition(KeyMacroFile.normalizedHotkey(name) == nil)
        }
        precondition(KeyMacroFile.hotkeyName(code: 2, modifiers: 0, mouse: true) == nil)
        precondition(KeyMacroFile.hotkeyName(code: .max, modifiers: 0, mouse: false) == nil)
        precondition(KeyMacroFile.hotkeyName(code: 0, modifiers: NSEvent.ModifierFlags.function.rawValue, mouse: false) == nil)
    }
}
