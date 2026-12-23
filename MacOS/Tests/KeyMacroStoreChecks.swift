import AppKit
import Carbon.HIToolbox

/// 在独立偏好域和内存事件中检查按键宏，不安装监听器、投递按键或读取真实的按住状态。
@main
@MainActor
struct KeyMacroStoreChecks {
    /// 旧版快捷键使用 [String: Shortcut] 存储，字段名和修饰键掩码必须继续兼容。
    static func main() throws {
        let suite = "BetterFI.KeyMacroStoreChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = Data("""
            {
              "story": {"code":7,"modifiers":262144,"mouse":false,"label":"⌃X"},
              "quickTeleportHold": {"code":4,"modifiers":0,"mouse":true,"label":"鼠标键 5"}
            }
            """.utf8)
        defaults.set(legacy, forKey: "AutoStoryShortcuts")
        let existing = try JSONDecoder().decode([String: GameShortcut].self, from: legacy)
        precondition(existing["story"] == key(kVK_ANSI_X, "⌃X", flags: .control))
        precondition(existing["quickTeleportHold"] == GameShortcut(code: 4, modifiers: 0, mouse: true, label: "鼠标键 5"))

        checkEvents()
        try checkImportAndPersistence(defaults, existing: existing)
        try checkLayouts()
        checkRequests(KeyMacroStore(defaults: defaults))
        precondition(defaults.data(forKey: "AutoStoryShortcuts") == legacy)
        print("按键宏导入、持久化、快捷键兼容与冲突、手柄布局、三种触发方式和事件过滤通过")
    }

    /// 生成与录入时相同的物理键绑定，标签可模拟不同输入法。
    private static func key(_ code: Int, _ label: String, flags: NSEvent.ModifierFlags = []) -> GameShortcut {
        GameShortcut(code: UInt16(code), modifiers: flags.rawValue, mouse: false, label: label)
    }

    /// 仅构造 NSEvent 和 CGEvent。键盘重复、松开及带本应用标记的键鼠事件不能当作新的触发。
    private static func checkEvents() {
        func keyboard(_ type: NSEvent.EventType, repeated: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.control, .capsLock], timestamp: 1,
                             windowNumber: 0, context: nil, characters: "x", charactersIgnoringModifiers: "x",
                             isARepeat: repeated, keyCode: UInt16(kVK_ANSI_X))!
        }
        precondition(GameShortcut(keyboard(.keyDown)) == key(kVK_ANSI_X, "⌃X", flags: .control))
        precondition(GameShortcut(keyboard(.keyDown, repeated: true)) == nil)
        precondition(GameShortcut(keyboard(.keyUp)) == nil)

        let space = CGEvent(keyboardEventSource: nil, virtualKey: UInt16(kVK_Space), keyDown: true)!
        let side = CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown, mouseCursorPosition: .zero, mouseButton: .center)!
        side.setIntegerValueField(.mouseEventButtonNumber, value: 3)
        // 先用相同内容的未标记事件作对照，排除因键码、窗口或事件类型不合法而被忽略的情况。
        for (event, expected) in [(space, key(kVK_Space, "空格")),
                                  (side, GameShortcut(code: 3, modifiers: 0, mouse: true, label: "鼠标键 4"))] {
            event.flags = []
            precondition(GameShortcut(NSEvent(cgEvent: event)!) == expected)
            event.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
            precondition(GameShortcut(NSEvent(cgEvent: event)!) == nil)
        }
    }

    /// 外部宏只作为草稿导入。原快捷键、停用宏和鼠标侧键均参与冲突检查。
    private static func checkImportAndPersistence(_ defaults: UserDefaults, existing: [String: GameShortcut]) throws {
        let store = KeyMacroStore(defaults: defaults)
        precondition(store.items.isEmpty && !store.enabled && !store.needsMonitor)
        func reserved(_ shortcut: GameShortcut) -> Bool { existing.values.contains { $0.matches(shortcut) } }
        let file = try KeyMacroFile(data: Data("""
            // @hotkey XButton1
            // @hotkeyType KeyboardMonitor
            // @mode hold
            // @enabled true
            keypress(pad.x)
            wait(0.1)
            """.utf8))
        let first = store.importFile(file, name: "  拾取  ", reserved: reserved)
        let draft = store.items[0]
        let side = GameShortcut(code: 3, modifiers: 0, mouse: true, label: "侧键 1")
        precondition(draft.id == first && draft.title == "拾取" && draft.mode == .hold && draft.script == file.script)
        precondition(draft.shortcut?.matches(side) == true && !draft.enabled && !draft.file.enabled)
        precondition(store.isAssigned(side) && !store.isAssigned(side, except: first))
        store.enabled = true
        precondition(!store.needsMonitor && store.request(for: side) == .ignore)

        // 重复导入、快捷键页已有操作、未适配主键和按住模式的组合键均保留脚本并清空绑定。
        for name in ["XButton1", "XButton2", "Ctrl + X", "F24", "Shift + F6"] {
            let mode = name == "Shift + F6" ? "hold" : "once"
            let incoming = KeyMacroFile(script: "keypress(e)", mode: mode, hotkey: name, enabled: true)
            let id = store.importFile(incoming, name: name, reserved: reserved)
            let last = store.items.last!
            precondition(last.id == id && !last.enabled && last.shortcut == nil && last.script == incoming.script, name)
        }
        let second = store.items[1].id
        let original = key(kVK_F6, "F6")
        precondition(store.assign(original, to: second, reserved: reserved) == nil)
        precondition(store.assign(key(kVK_F6, "功能键 6"), to: first, reserved: reserved) != nil)
        precondition(store.assign(key(kVK_F7, "⇧F7", flags: .shift), to: first, reserved: reserved) != nil)
        precondition(store.assign(key(kVK_ANSI_X, "旧标签", flags: .control), to: second, reserved: reserved) != nil)
        precondition(store.assign(side, to: second, reserved: reserved) != nil)
        precondition(store.items[0] == draft && store.items[1].shortcut == original)

        // 重建 store 后，配置、ID 及编辑过的正文应保留，运行快照和提示不应恢复。
        store.items[0].enabled = true
        store.items[1].name = "改名"
        store.items[1].script = "keypress(q)"
        store.items[1].mode = .toggle
        store.active = store.items[0]
        let restored = KeyMacroStore(defaults: defaults)
        precondition(restored.enabled && restored.needsMonitor && restored.items == store.items)
        precondition(restored.active == nil && restored.message.isEmpty)
        let exported = try KeyMacroFile(data: restored.items[0].file.encoded())
        precondition(exported.enabled && exported.mode == "hold" && exported.hotkey == "XButton1" && exported.script == file.script)
        restored.enabled = false
        let disabled = KeyMacroStore(defaults: defaults)
        precondition(!disabled.enabled && !disabled.needsMonitor && disabled.items[0].enabled)
    }

    /// 同一脚本按当前布局解析。布局切换可能导致输出与触发键相同，必须重新校验。
    private static func checkLayouts() throws {
        var item = KeyMacro(name: "混合", script: "keypress(x),keypress(pad.x)", shortcut: key(kVK_F6, "F6"))
        let keyboard = try item.actions(layout: .keyboardOnly)
        let mouse = try item.actions(layout: .keyboardMouse)
        precondition(keyboard == [.keyPress(UInt16(kVK_ANSI_X)), .keyPress(UInt16(kVK_ANSI_V))])
        precondition(mouse == [.keyPress(UInt16(kVK_ANSI_X)), .keyPress(UInt16(kVK_ANSI_Q))])
        reject(item, layout: nil, reason: "手柄模式")
        item.shortcut = key(kVK_ANSI_Q, "Q")
        let unchanged = try item.actions(layout: .keyboardOnly)
        precondition(unchanged == keyboard)
        reject(item, layout: .keyboardMouse, reason: "快捷键")
        item.script = "keypress(x)"
        let plain = try item.actions(layout: nil)
        precondition(plain == [.keyPress(UInt16(kVK_ANSI_X))])
        item.shortcut = nil
        reject(item, layout: nil, reason: "快捷键")
        item.shortcut = key(kVK_F6, "⌃F6", flags: .control)
        item.mode = .hold
        reject(item, layout: nil, reason: "按住循环")
        item.shortcut = GameShortcut(code: 3, modifiers: 0, mouse: true, label: "侧键 1")
        item.script = "click(x1)"
        reject(item, layout: nil, reason: "快捷键")
    }

    /// 预期的错误必须明确提示具体原因。
    private static func reject(_ item: KeyMacro, layout: ControllerKeyboardLayout?, reason: String) {
        do {
            _ = try item.actions(layout: layout)
            preconditionFailure("不应执行 \(item.script)")
        } catch { precondition(error.localizedDescription.contains(reason), error.localizedDescription) }
    }

    /// 用内存中的运行快照模拟任务开始和结束，松键路径只检查事件携带的键码及设备。
    private static func checkRequests(_ store: KeyMacroStore) {
        let keyboard = key(kVK_ANSI_F, "F")
        let side = GameShortcut(code: 3, modifiers: 0, mouse: true, label: "侧键 1")
        // F 和鼠标侧键 1 的编号同为 3，不能跨设备误触发或误停止。
        precondition(keyboard.code == side.code && !keyboard.matches(side))
        let other = KeyMacro(name: "其他", script: "keypress(w)", enabled: true, shortcut: key(kVK_F7, "F7"))
        for mode in KeyMacro.Mode.allCases {
            for shortcut in [keyboard, side] {
                let item = KeyMacro(name: mode.title, script: "keypress(e)", mode: mode, enabled: true, shortcut: shortcut)
                store.items = [item, other]
                store.enabled = false
                precondition(store.request(for: shortcut) == .ignore && !store.needsMonitor)
                store.enabled = true
                precondition(store.request(for: shortcut) == .start(item) && store.needsMonitor)
                store.active = item
                precondition(store.request(for: shortcut) == (mode == .toggle ? .stop : .ignore))
                precondition(store.request(for: other.shortcut!) == .ignore)
                precondition(store.stopsOnRelease(code: shortcut.code, mouse: shortcut.mouse) == (mode == .hold))
                precondition(!store.stopsOnRelease(code: shortcut.code, mouse: !shortcut.mouse))
                precondition(!store.stopsOnRelease(code: 4, mouse: shortcut.mouse))
                if mode != .hold { precondition(store.canContinue(item)) }
                store.items[0].script = "keypress(w)"
                precondition(!store.canContinue(item))
                store.items[0] = item
                store.enabled = false
                precondition(!store.canContinue(item))
                store.active = nil
                precondition(!store.stopsOnRelease(code: shortcut.code, mouse: shortcut.mouse))
            }
        }
    }
}
