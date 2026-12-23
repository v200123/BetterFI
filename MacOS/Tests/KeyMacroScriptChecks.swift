import Carbon.HIToolbox
import Foundation

/// 离线核对按键宏到动作序列的转换，不创建输入事件或连接游戏。
@main
struct KeyMacroScriptChecks {
    /// 同时覆盖 Windows 脚本、两种手柄方案、错误定位和快捷键保护。
    static func main() throws {
        try checkSyntax()
        try checkKeyboard()
        try checkController()
        try checkDiagnostics()
        print("按键宏 10 条指令、键鼠别名、两套手柄映射、行列定位和快捷键保护通过")
    }

    /// 校验换行、注释、全角符号及包含坐标的指令不会破坏执行顺序。
    private static func checkSyntax() throws {
        let source = "\u{FEFF}// @mode hold\r\n   # 示例\r\n\r\n"
            + "  KeyDown（E），wait(.35)； KEYUP(e), keypress(space) // 忽略 click(left)\r\n"
            + "MouseDown; moveby(-120, +50); MouseUp(),, \n"
            + "moveto（0，1080），Click(RIGHT, 1920, 0), scroll(-2);"
        let actions = try KeyMacroScript.parse(source, layout: nil)
        precondition(actions == [
            .keyDown(UInt16(kVK_ANSI_E)), .wait(350), .keyUp(UInt16(kVK_ANSI_E)), .keyPress(UInt16(kVK_Space)),
            .mouseDown(0), .moveBy(-120, 50), .mouseUp(0), .moveTo(0, 1080), .click(1, 1920, 0), .scroll(-2)
        ])
        let mouse = try KeyMacroScript.parse("click,click( ),mousedown(middle),mouseup(middle),"
            + "click(x1),click(XButton2),mousedown(XBUTTON1),mouseup(x2),scroll(1)", layout: nil)
        precondition(mouse == [.click(0, nil, nil), .click(0, nil, nil), .mouseDown(2), .mouseUp(2),
                               .click(3, nil, nil), .click(4, nil, nil), .mouseDown(3), .mouseUp(4), .scroll(1)])
        // 上游 wait 接受十进制科学计数法，换算毫秒时中点取偶。
        let waits = try KeyMacroScript.parse("wait(0);wait(0.0005);wait(1.5E-3);wait(3600)", layout: nil)
        precondition(waits == [.wait(0), .wait(0), .wait(2), .wait(3_600_000)])
    }

    /// 物理键映射不应随控制方案改变，尤其区分键盘 X、方向键和删除键。
    private static func checkKeyboard() throws {
        let examples = [
            "X": kVK_ANSI_X, "a": kVK_ANSI_A, "vk_Z": kVK_ANSI_Z, "0": kVK_ANSI_0, "9": kVK_ANSI_9,
            "f1": kVK_F1, "VK_F20": kVK_F20, "numpad3": kVK_ANSI_Keypad3, "divide": kVK_ANSI_KeypadDivide,
            "oem_1": kVK_ANSI_Semicolon, "VK_OEM_3": kVK_ANSI_Grave, "oem_comma": kVK_ANSI_Comma,
            "esc": kVK_Escape, "return": kVK_Return, "pgup": kVK_PageUp, "next": kVK_PageDown,
            "left": kVK_LeftArrow, "right": kVK_RightArrow, "lshift": kVK_Shift, "rshift": kVK_RightShift,
            "del": kVK_ForwardDelete, "backspace": kVK_Delete
        ]
        for layout: ControllerKeyboardLayout? in [nil, .keyboardOnly, .keyboardMouse] {
            for (key, code) in examples {
                let actions = try KeyMacroScript.parse("keypress (\(key))", layout: layout)
                precondition(actions == [.keyPress(UInt16(code))], key)
            }
        }
    }

    /// 比对现有手柄布局中每个方向、面键、肩键和已确认的扳机。
    private static func checkController() throws {
        let buttons: [(String, PlayCoverGame.EmulatedControllerButton)] = [
            ("a", .south), ("b", .east), ("x", .west), ("y", .north), ("lb", .leftShoulder), ("rb", .rightShoulder),
            ("up", .up), ("down", .down), ("left", .left), ("right", .right),
            ("stickUp", .stickUp), ("stickDown", .stickDown), ("stickLeft", .stickLeft), ("stickRight", .stickRight)
        ]
        for layout in ControllerKeyboardLayout.allCases {
            for (name, button) in buttons {
                let code = UInt16(button.key(for: layout).code)
                let script = "keydown(PAD.\(name)),keyup(pad.\(name)),keypress(pad.\(name))"
                let actions = try KeyMacroScript.parse(script, layout: layout)
                precondition(actions == [.keyDown(code), .keyUp(code), .keyPress(code)], name)
                try reject(script, layout: layout, triggerKey: code, reason: "快捷键")
            }
            try reject("keypress(pad.start)", layout: layout, reason: "无法识别")
        }
        let triggers = try KeyMacroScript.parse("keypress(pad.lt), keypress(pad.rt)", layout: .keyboardOnly)
        precondition(triggers == [.keyPress(UInt16(kVK_Tab)), .keyPress(UInt16(kVK_ANSI_R))])
        try reject("keypress(pad.lt)", layout: .keyboardMouse, reason: "未映射")
        try reject("keypress(pad.rt)", layout: .keyboardMouse, reason: "未映射")
        try reject("keypress(pad.x)", reason: "开启手柄模式")
    }

    /// 不完整语法、非法参数和会触发自身的别名都要在执行前拦截。
    private static func checkDiagnostics() throws {
        for script in [
            "", "// 尚无步骤\n# 注释", "keypress", "keydown()", "keyup(a,b)", "click(left, 10)",
            "click(,10,10)", "click(unknown)", "mouseup(right,0,0)", "mousedown(left,)",
            "moveby(1,2.5)", "moveby(2147483648,0)", "moveto(-1, 0)", "moveto(0,1081)", "moveto(1)",
            "click(left,1921,0)", "scroll(0)", "scroll(-2147483649)", "scroll(1,1)", "scroll(1.5)",
            "wait(-1)", "wait(3600.01)", "wait(inf)", "wait(NaN)", "wait(0x1p0)", "wait(0,5)", "wait()",
            "keypress(w", "keypress)", "wait((1))", "click() wait(1)", "wait(1) # 行尾注释", "skill(e)", "(e)"
        ] {
            try reject(script)
        }
        for key in ["VK_LWIN", "rwin", "cmd", "ctrl", "control", "rcontrol", "alt", "lmenu", "ralt", "option", "fn"] {
            try reject("keydown(\(key))", reason: "系统快捷键")
        }
        try reject("keypress(vk_capital)", reason: "Caps Lock")
        try reject("keyup(capslock)", reason: "Caps Lock")
        try reject("keypress(f24)", reason: "未映射")
        try reject("keypress(vk_lbutton)", reason: "鼠标键")
        try reject("keyup(VK_E)", triggerKey: UInt16(kVK_ANSI_E), reason: "快捷键")
        try reject("mousedown(xbutton1)", triggerMouse: 3, reason: "快捷键")
        try reject("click()", triggerMouse: 0, reason: "快捷键")
        try reject("# 头\r\n\r\n wait(1)；  click(left,-1,1) // 末尾", line: 3, column: 12, reason: "坐标")
    }

    /// 错误必须能显示给编辑者，并定位到首条无效指令的起始位置。
    private static func reject(_ source: String, layout: ControllerKeyboardLayout? = nil,
                               triggerKey: UInt16? = nil, triggerMouse: Int? = nil,
                               line: Int = 1, column: Int = 1, reason: String? = nil) throws {
        do {
            _ = try KeyMacroScript.parse(source, layout: layout, triggerKey: triggerKey, triggerMouse: triggerMouse)
            preconditionFailure("应当拒绝脚本 \(source)")
        } catch let diagnostic as KeyMacroScript.Diagnostic {
            precondition(diagnostic.line == line && diagnostic.column == column, "\(source) \(diagnostic)")
            if let reason { precondition(diagnostic.localizedDescription.contains(reason), diagnostic.localizedDescription) }
        }
    }
}
