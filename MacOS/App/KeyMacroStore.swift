import Foundation
import Observation

/// 每个宏独立保存。脚本保持原文，在真正触发时才确定手柄使用的键码。
struct KeyMacro: Identifiable, Codable, Equatable {
    /// 与上游文本文件的 @mode 一致。
    enum Mode: String, Codable, CaseIterable {
        case once, hold, toggle

        /// 编辑器和列表共用的触发方式。
        var title: String {
            switch self {
            case .once: "单次"
            case .hold: "按住循环"
            case .toggle: "切换循环"
            }
        }
    }

    /// 改名不改变选中项和快捷键归属。
    var id = UUID()
    /// 仅用于列表显示和导出文件名。
    var name: String
    /// 编辑中的正文也保留，校验通过才执行。
    var script: String
    /// 默认只执行一次。
    var mode: Mode = .once
    /// 单个宏需用户明确启用。
    var enabled = false
    /// 触发按键始终为物理键盘或鼠标侧键。
    var shortcut: GameShortcut?

    /// 空名称也能在列表中选中。
    var title: String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "未命名宏" : clean
    }

    /// 编辑器与触发入口都校验当前实际映射，防止切换布局后输出自己的触发键。
    func actions(layout: ControllerKeyboardLayout?) throws -> [KeyMacroAction] {
        let mouse = shortcut?.mouse == true
        let actions = try KeyMacroScript.parse(script, layout: layout,
            triggerKey: mouse ? nil : shortcut?.code, triggerMouse: mouse ? shortcut.map { Int($0.code) } : nil)
        guard let shortcut else { throw PlayCoverGame.failure("请先录入快捷键。") }
        if mode == .hold && shortcut.modifiers != 0 {
            throw PlayCoverGame.failure("按住循环需要单个按键，请重新录入。")
        }
        return actions
    }

    /// Windows 版读取快捷键与触发方式，pad. 指令保留供 Mac 端再次导入。
    var file: KeyMacroFile {
        let key = shortcut.flatMap { KeyMacroFile.hotkeyName(code: $0.code, modifiers: $0.modifiers, mouse: $0.mouse) }
        return KeyMacroFile(script: script, mode: mode.rawValue, hotkey: key ?? "", enabled: enabled)
    }
}

/// 管理宏、独占触发键和正在执行的配置快照。只持久化用户设置。
@MainActor
@Observable
final class KeyMacroStore {
    /// 用于隔离用户设置和离线测试。
    private let defaults: UserDefaults
    /// 用户可在界面中关闭全部按键宏，不改动各宏的开关。
    var enabled: Bool {
        didSet { defaults.set(enabled, forKey: "KeyMacros.enabled") }
    }
    /// 与原快捷键和手柄偏好分别存储。
    var items: [KeyMacro] {
        didSet {
            if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: "KeyMacros.items") }
        }
    }
    /// 任务结束后由共用任务槽清除，停止期间不启动第二个宏。
    var active: KeyMacro?
    /// 最近一次导入或执行的提示，离开游戏后仍能查看。
    var message = ""

    /// 首次使用保留所有原有操作，用户开启前不注册宏监听。
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: "KeyMacros.enabled")
        items = defaults.data(forKey: "KeyMacros.items").flatMap { try? JSONDecoder().decode([KeyMacro].self, from: $0) } ?? []
    }

    /// 只有已启用且已绑定的宏需要观察游戏内的按键。
    var needsMonitor: Bool { enabled && items.contains { $0.enabled && $0.shortcut != nil } }

    /// 停用的宏也保留绑定，避免用户开启后同键执行两个操作。
    func isAssigned(_ shortcut: GameShortcut, except id: UUID? = nil) -> Bool {
        items.contains { $0.id != id && $0.shortcut?.matches(shortcut) == true }
    }

    /// 录入和导入共用冲突校验，失败保留原绑定。
    func assign(_ shortcut: GameShortcut, to id: UUID, reserved: (GameShortcut) -> Bool) -> String? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return "该宏已删除。" }
        guard !reserved(shortcut), !isAssigned(shortcut, except: id) else { return "快捷键已被占用，请换一个。" }
        guard items[index].mode != .hold || shortcut.modifiers == 0 else { return "按住循环请使用单键。" }
        guard KeyMacroFile.hotkeyName(code: shortcut.code, modifiers: shortcut.modifiers, mouse: shortcut.mouse) != nil
        else { return "请使用常用键盘按键或鼠标侧键。" }
        items[index].shortcut = shortcut
        return nil
    }

    /// 外部脚本只导入为关闭的草稿，快捷键冲突时保留原有操作。
    func importFile(_ file: KeyMacroFile, name: String, reserved: (GameShortcut) -> Bool) -> UUID {
        let item = KeyMacro(name: name, script: file.script, mode: .init(rawValue: file.mode) ?? .once)
        items.append(item)
        message = "已导入「\(item.title)」，检查脚本后再启用。"
        if !file.hotkey.isEmpty {
            if let key = KeyMacroFile.normalizedHotkey(file.hotkey) {
                let shortcut = GameShortcut(code: key.code, modifiers: key.modifiers, mouse: key.mouse, label: key.label)
                if let issue = assign(shortcut, to: item.id, reserved: reserved) { message = "已导入，\(issue)" }
            } else {
                message = "已导入，原快捷键「\(file.hotkey)」不适用，请重新录入。"
            }
        }
        return item.id
    }

    /// 只允许同一个切换宏再次按下时停止。按住和单次模式忽略额外的按下事件。
    enum Request: Equatable {
        case start(KeyMacro), stop, ignore
    }

    /// 按物理键匹配，不拦截传给游戏的原始按键。
    func request(for shortcut: GameShortcut) -> Request {
        guard enabled else { return .ignore }
        if let active {
            return active.mode == .toggle && active.shortcut?.matches(shortcut) == true ? .stop : .ignore
        }
        guard let item = items.first(where: { $0.enabled && $0.shortcut?.matches(shortcut) == true }) else { return .ignore }
        return .start(item)
    }

    /// 编辑配置、关闭总开关或松开按住键后结束当前序列。
    func canContinue(_ item: KeyMacro) -> Bool {
        enabled && active == item && items.contains(item) && (item.mode != .hold || item.shortcut?.isHeld == true)
    }

    /// 松键事件与轮询物理状态相互补充，快速松开再按下也能结束前一轮。
    func stopsOnRelease(code: UInt16, mouse: Bool) -> Bool {
        active?.mode == .hold && active?.shortcut?.code == code && active?.shortcut?.mouse == mouse
    }
}
