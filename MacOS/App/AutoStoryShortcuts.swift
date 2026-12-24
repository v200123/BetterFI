import AppKit
import Carbon.HIToolbox
import Combine
import Observation

/// 原版快捷键页中的实时触发与游戏截图快捷键。仅观察用户在游戏中实际按下的键。
@MainActor
@Observable
final class AutoStoryShortcuts {
    enum Item: String, CaseIterable, Identifiable {
        case story
        case hangout
        case quickTeleportToggle
        case quickTeleportHold
        case mapMask
        case skillCooldown
        /// 独立自动战斗启停，不占用实时触发的开关。
        case autoFight
        /// 开发者工具按需保存一帧，默认不分配快捷键。
        case gameScreenshot

        var id: String { rawValue }
        var title: String {
            switch self {
            case .story: "自动剧情开关"
            case .hangout: "自动邀约开关"
            case .quickTeleportToggle: "快速传送开关"
            case .quickTeleportHold: "手动触发快速传送（按住起效）"
            case .mapMask: "地图遮罩开关"
            case .skillCooldown: "冷却提示开关"
            case .autoFight: "启动／停止自动战斗"
            case .gameScreenshot: "游戏截图"
            }
        }
    }

    private static let defaultsKey = "AutoStoryShortcuts"
    private static let shortcutEvents: NSEvent.EventTypeMask = [.keyDown, .otherMouseDown]
    private var values = UserDefaults.standard.data(forKey: defaultsKey)
        .flatMap { try? JSONDecoder().decode([String: GameShortcut].self, from: $0) } ?? [:]
    private(set) var editing: Item?
    /// 宏和原快捷键页共用一个录入监听器。
    private(set) var editingMacro: UUID?
    private(set) var message = ""
    @ObservationIgnored private weak var model: GameProbeModel?
    @ObservationIgnored private var activationObserver: AnyCancellable?
    @ObservationIgnored private var localMonitor: Any?
    @ObservationIgnored private var globalMonitor: Any?

    func attach(to model: GameProbeModel) {
        self.model = model
        // 系统事件监听等应用完成启动后再启用，避免影响主窗口接收鼠标事件。
        activationObserver = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didFinishLaunchingNotification))
            .sink { [weak self] _ in
                Task { @MainActor in self?.updateGlobalMonitor() }
            }
        updateGlobalMonitor()
    }

    func label(for item: Item) -> String { values[item.rawValue]?.label ?? "未设置" }
    var isTeleportShortcutHeld: Bool { values[Item.quickTeleportHold.rawValue]?.isHeld == true }

    /// 允许先绑定再开启，关闭保存功能时仍保留用户录入的快捷键。
    var screenshotEnabled: Bool { model?.debugScreenshots.enabled == true }

    /// 已有操作优先占用原快捷键，关闭对应功能时仍保留绑定。
    func isAssigned(_ shortcut: GameShortcut) -> Bool {
        values.values.contains { $0.matches(shortcut) }
    }

    func edit(_ item: Item) {
        editingMacro = nil
        editing = item
        beginRecording()
    }

    /// 只在编辑器主动要求录入时捕获下一次本地按键。
    func editMacro(_ id: UUID) {
        editing = nil
        editingMacro = id
        beginRecording()
    }

    /// 录入时拦截一个本地事件，正常游戏时使用只读监听。
    private func beginRecording() {
        message = "请按下键盘键或鼠标侧键。Esc 取消。"
        guard localMonitor == nil else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.shortcutEvents) { [weak self] event in
            let escape = event.type == .keyDown && Int(event.keyCode) == kVK_Escape
            let shortcut = GameShortcut(event)
            let handled = MainActor.assumeIsolated { self?.record(shortcut, escape: escape) == true }
            return handled ? nil : event
        }
    }

    func endEditing() {
        guard editing != nil || editingMacro != nil else { return }
        editing = nil
        editingMacro = nil
        message = ""
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
    }

    func clear(_ item: Item) {
        values[item.rawValue] = nil
        message = ""
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(values) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
        updateGlobalMonitor()
    }

    private func updateGlobalMonitor() {
        guard NSRunningApplication.current.isFinishedLaunching,
              let identifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              PlayCoverGame.gameBundleIDs.contains(identifier),
              Item.allCases.contains(where: needsMonitor) || model?.keyMacros.needsMonitor == true else {
            model?.stopKeyMacro()
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            globalMonitor = nil
            return
        }
        guard globalMonitor == nil else { return }
        // 松开时只对比物理键，不依赖此时仍按着相同的修饰键。
        let events = Self.shortcutEvents.union([.keyUp, .otherMouseUp])
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
            if event.type == .keyUp || event.type == .otherMouseUp {
                guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != PlayCoverGame.syntheticInputTag else { return }
                let mouse = event.type == .otherMouseUp
                let code = mouse ? UInt16(clamping: event.buttonNumber) : event.keyCode
                Task { @MainActor in self?.model?.releaseKeyMacro(code: code, mouse: mouse) }
                return
            }
            guard let shortcut = GameShortcut(event) else { return }
            Task { @MainActor in self?.handle(shortcut) }
        }
    }

    /// 按住触发由 isTeleportShortcutHeld 读取物理状态。截图关闭或缺少监听权限时不为它安装监听器。
    private func needsMonitor(_ item: Item) -> Bool {
        guard item != .quickTeleportHold, values[item.rawValue] != nil else { return false }
        return item != .gameScreenshot || (screenshotEnabled && AXIsProcessTrusted())
    }

    private func record(_ shortcut: GameShortcut?, escape: Bool) -> Bool {
        guard editing != nil || editingMacro != nil else { return false }
        if escape { endEditing(); return true }
        guard let shortcut else { return false }
        if let editingMacro, let macros = model?.keyMacros {
            if let issue = macros.assign(shortcut, to: editingMacro, reserved: isAssigned) {
                message = issue
            } else {
                macros.message = ""
                endEditing()
            }
            return true
        }
        guard let editing else { return false }
        if values.contains(where: { $0.key != editing.rawValue && $0.value.matches(shortcut) })
            || model?.keyMacros.isAssigned(shortcut) == true {
            message = "该快捷键已用于其他操作，请换一个。"
            return true
        }
        values[editing.rawValue] = shortcut
        save()
        endEditing()
        return true
    }

    private func handle(_ shortcut: GameShortcut) {
        guard let model, editing == nil, editingMacro == nil else { return }
        // 按键宏不需要开启截图器，原有动作继续走各自的前台和权限校验。
        guard let item = Item.allCases.first(where: { values[$0.rawValue]?.matches(shortcut) == true }) else {
            model.triggerKeyMacro(shortcut)
            return
        }
        // 独立战斗运行时实时任务已经暂停，仍须允许玩家用原快捷键停止。
        if item == .autoFight {
            if model.canUseAutoFightShortcut { model.toggleAutoFight() }
            return
        }
        // 独立任务会暂停实时触发。截图可以继续单独使用，由保存入口核对原神前台、截图窗口和权限。
        guard item == .gameScreenshot || model.gameWindowIsForeground else { return }
        let enabled: Bool
        switch item {
        case .story, .hangout:
            let setting: AutoStorySettings.Key = item == .story ? .enabled : .hangout
            enabled = !model.storySettings.enabled(setting)
            model.setStorySetting(setting, value: String(enabled))
        case .quickTeleportToggle:
            enabled = !model.quickTeleportSettings.enabled
            model.setQuickTeleportEnabled(enabled)
        case .quickTeleportHold, .autoFight:
            return
        case .mapMask:
            enabled = !model.mapMask.enabled
            model.setMapMaskEnabled(enabled)
        case .skillCooldown:
            enabled = !model.skillCooldownSettings.enabled
            model.setSkillCooldownEnabled(enabled)
        case .gameScreenshot:
            guard screenshotEnabled, model.captureStarted else { return }
            model.saveDebugScreenshot()
            return
        }
        model.presentMessage("\(item.title)已\(enabled ? "开启" : "关闭")")
    }
}
