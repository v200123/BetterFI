import AppKit
import Carbon.HIToolbox
import Observation
import os
import UniformTypeIdentifiers

/// 管理截图、独立任务和共用取帧的前台实时触发器。
@MainActor
@Observable
final class GameProbeModel {
    private static let pickLogger = Logger(subsystem: "io.bettergi.mac.prototype", category: "AutoPick")

    private struct PickFrameRecognition {
        let prompt: PickPrompt
        let started: ContinuousClock.Instant
        let finished: ContinuousClock.Instant
        let transitionAge: Duration?
    }

    private struct PickNameObservation {
        let key: ItemNameRecognizer.CacheKey
        let result: ItemNameResult
        let finishedAt: ContinuousClock.Instant
    }
    /// 截图器后台检测到的游戏运行状态。
    enum GameAvailability: String {
        case notRunning
        /// 当前构建尚未得到系统的录屏授权。
        case screenAccessRequired
        case windowUnavailable
        case ready
    }

    /// 主窗口右下角显示的可关闭提示。
    struct Toast: Identifiable {
        let id = UUID()
        let message: String
    }

    let maps = MapWorkspace()
    /// 任务列表与执行状态由主模型持有，切换页面不会重新启动或中断。
    let oneDragon = OneDragonFlow()
    /// 由应用模型而非设置页持有，切换窗口后 AI 客户端仍能查询任务进度。
    let externalAccess = ExternalAccessService()
    /// 所有任务共用订阅设置，不依赖本机访问服务是否启用。
    let notifications = NotificationService()
    /// 七圣本机识别与 MCP 值守共用同一条有时限的求助通道。
    let tcgRecovery = TcgRecoverySession()
    /// MCP 逐步出牌独立于自动策略和求助通道，每个请求最多发一次键。
    @ObservationIgnored private let tcgSteps = TcgStepSession()
    /// 只有发键和随后的取帧占用独立任务槽，AI 思考期间不持有任务。
    private var tcgStepRunning = false
    /// 单独保护外部请求，同一时间只允许获取一张游戏画面。
    @ObservationIgnored private var externalScreenshotPending = false
    /// 在状态产生时过滤兑换码、其他应用标题等内容，任务结束后也不恢复原文。
    @ObservationIgnored private var externalStatus: String?
    let storySettings = AutoStorySettings()
    /// 礼物按钮、独立任务卡片和剪贴板提示共用同一份兑换状态。
    let redemption = RedeemCodeSession()
    let storyAudio = AutoStoryAudio()
    let musicAlbumSettings = MusicAlbumSettings()
    /// 独立自动战斗使用文件策略，配置与路线内联脚本分开保存。
    let autoFightSettings = AutoFightSettings()
    let storyShortcuts = AutoStoryShortcuts()
    /// 按键宏与截图器、自动剧情开关相互独立。
    let keyMacros = KeyMacroStore()
    /// 开发者截图开关、保存目录和当前会话的后台保存任务。
    private(set) var debugScreenshots = DebugScreenshotSettings()
    /// 关闭截图或切换捕获目标时丢弃未完成的识别结果。
    @ObservationIgnored private let debugCapture = DebugScreenshotCapture()
    /// 停止任务后不根据持久化开关自行重启，等待重新连接。
    private var rewardCaptureRequested = false
    let quickTeleportSettings = QuickTeleportSettings()
    let mapMask = MapMaskModel()
    let skillCooldownSettings = SkillCooldownSettings()
    let autoEatSettings = AutoEatSettings()
    @ObservationIgnored private lazy var skillCooldownOverlay = SkillCooldownOverlay(settings: skillCooldownSettings)
    @ObservationIgnored private var skillCooldownTrigger: SkillCooldownTrigger?
    @ObservationIgnored private lazy var mapMaskOverlay = MapMaskOverlay(model: mapMask)
    /// 遮罩显示使用现有截图会话的窗口标识，不创建捕获流或申请额外权限。
    private(set) var maskWindow = MaskWindowSettings()
    /// 只管理剧情简介的显示，不影响自动剧情输入。
    @ObservationIgnored private lazy var storySynopsis = StorySynopsisController(settings: storySettings)
    /// 游戏左下角的状态和最近消息。
    @ObservationIgnored private let statusOverlay = GameStatusOverlay()
    /// 设置页跨任务保留会话消息，切换页面或停止截图器不会清空。
    let runtimeLog = RuntimeLog()
    /// 只保留本次连接中的短日志。
    @ObservationIgnored private var statusLog = GameStatusLog()
    /// 仅在存在合适的捕获目标时跟随窗口，不增加识别频率。
    @ObservationIgnored private var statusOverlayTask: Task<Void, Never>?
    @ObservationIgnored private var realtimeTask: Task<Void, Never>?
    private var storyRunRequested = false
    private var quickTeleportRunRequested = false
    private var mapMaskRunRequested = false
    private var skillCooldownRunRequested = false
    private var autoEatRunRequested = false {
        didSet {
            guard oldValue != autoEatRunRequested else { return }
            notifications.post(autoEatRunRequested ? "autoeat.start" : "autoeat.end",
                               autoEatRunRequested ? "自动吃药已开启" : "自动吃药已关闭")
        }
    }
    /// 当前进程实际可用的两项权限，独立于游戏连接和任务状态。
    private(set) var screenAccessGranted = false
    /// 前台按键和鼠标事件需要的输入权限。
    private(set) var inputAccessGranted = false
    /// 主窗口与权限菜单共用的授权摘要。
    var permissionStatus: String {
        "屏幕录制\(screenAccessGranted ? "已授权" : "待授权") · 辅助功能\(inputAccessGranted ? "已授权" : "待授权")"
    }
    /// 尚无任务消息时显示授权摘要，切回应用刷新权限时保留原任务进度。
    private var taskStatus: String?
    /// 已有任务共用的状态读写入口。
    private(set) var status: String {
        get { taskStatus ?? permissionStatus }
        set {
            if taskStatus != newValue {
                let message = RuntimeLog.safeStatus(newValue, redeeming: redemption.running,
                                                    otherWindow: captureConnection?.window.isGame == false)
                runtimeLog.append(message, source: logSource)
                externalStatus = Self.externalMessage(message)
                if let externalStatus { externalAccess.log(externalStatus, source: tcgRunning ? "TCG" : "BetterFI") }
            }
            if taskStatus != newValue, maskWindow[.enabled], maskWindow[.log],
               captureConnection?.window.isGame != false, captureStarted || realtimeTask != nil || operation != nil {
                statusLog.append(newValue)
            }
            taskStatus = newValue
        }
    }
    /// 按当前任务槽标注来源，避免根据状态文案推断任务。
    private var logSource: String {
        switch externalTask {
        case "oneDragon": "一条龙"
        case "enterGame": "进入游戏"
        case "tcg", "tcgStep": "七圣召唤"
        case "music": "自动演奏"
        case "autoFight": "自动战斗"
        case "redemption": "兑换码"
        case "recording": "路线录制"
        case "operation": "任务"
        case "realtime": "实时触发"
        default: "BetterFI"
        }
    }

    private(set) var frame: CGImage?
    private(set) var hasGame = false
    private static let captureStartWarningText = "请先启动原神或指定原神窗口！"
    private static let genshinDetectionWarningText = "未检测到原神.app！"
    private(set) var toast: Toast?
    private var captureConnection: (window: PlayCoverGame.WindowTarget, app: NSRunningApplication)?
    /// 按用户的选窗偏好缓存拾取源，包括自动回退到主窗口的情况。
    private var gameCaptureSource: (window: PlayCoverGame.WindowSource, preferredID: CGWindowID?)?
    var captureStarted: Bool { captureConnection != nil }
    /// 持续取帧不可用时的截图复查间隔，单位为毫秒。
    private(set) var triggerInterval = 50
    private static let triggerIntervalKey = "RealtimeTriggerIntervalMilliseconds"
    /// 自动拾取开启时使用的持续取帧上限。识别链路忙时会丢弃中间帧，只保留最新画面。
    private(set) var pickFrameRate = 60
    @ObservationIgnored private var pickFrameRateRevision = 0
    private static let pickFrameRateKey = "AutoPickCaptureFrameRate"
    static let supportedPickFrameRates = [60, 120]
    private(set) var pickOCREngine = PickOCREngine.automatic
    private static let pickOCREngineKey = "AutoPickOCREngine"
    private static let linkedStartEnabledKey = "LinkedStartGenshinEnabled"
    /// 只在首页启动截图器时读取，单次进入和外部请求不写入此项。
    private static let autoEnterGameKey = "AutoEnterGameEnabled"
    private static let autoPickEnabledKey = "AutoPickEnabled"
    private static let autoPickKeyKey = "AutoPickKey"
    static let autoPickKeys = ["F", "E", "G"]
    private static let genshinInstallModeKey = "GenshinInstallMode"
    private static let genshinCustomInstallPathKey = "GenshinCustomInstallationPath"
    private static let legacyGenshinInstallPathKey = "GenshinInstallationPath"
    private enum GenshinInstallMode: String {
        case automatic
        case custom
    }
    private var genshinInstallMode = GenshinInstallMode.automatic
    /// 自动检测到的原神应用路径，空字符串表示没有检测到。
    private(set) var detectedGenshinInstallPath = ""
    /// 用户通过浏览按钮自定义的原神应用路径。
    private(set) var customGenshinInstallPath = ""
    /// 启动截图器时是否在原神未运行时自动启动所选应用。
    var linkedStartEnabled = false {
        didSet { UserDefaults.standard.set(linkedStartEnabled, forKey: Self.linkedStartEnabledKey) }
    }
    /// 首页“自动进入游戏”开关，首次使用默认关闭。
    var autoEnterGameEnabled = false {
        didSet { UserDefaults.standard.set(autoEnterGameEnabled, forKey: Self.autoEnterGameKey) }
    }
    /// 保留本次进门结果，方便外部客户端在独立任务结束后查询。
    private(set) var gameEntryState = GameEntryState.idle
    /// 任务结束后实时识别会更新全局状态，进门卡片仍显示最后一次的结果。
    private(set) var gameEntryResult = ""
    /// 自动拾取开关持久化状态。与当前是否已取得前台运行槽分开保存。
    private(set) var autoPickEnabled = false
    /// 当前用于键鼠提示识别和投递输入的拾取键。
    private(set) var autoPickKey = "F"
    /// 首页总开关独立于各任务的启停。旧版键位和单项偏好保留在原位置。
    private(set) var controllerMode: ControllerModeSettings
    /// 独立任务和录制期间保持输入方案不变，实时触发允许切换并丢弃旧帧。
    var controllerModeLocked: Bool { operation != nil || maps.isRecording || tcgRunning || redemption.running }
    /// 所有拾取入口共用实际生效的输入方式，包含单次识别与路线采集。
    var controllerPickEnabled: Bool { controllerMode.pickEnabled }
    /// 共用「仅键盘」或「键盘和鼠标」映射，启动时兼容旧版的七圣 Y 键偏好。
    private(set) var controllerLayout = ControllerKeyboardLayout.selected()
    /// 仅在开始手柄自动任务时同步方案。手动导航和实时任务始终使用已确认的布局。
    var autoSwitchControllerLayout = UserDefaults.standard.object(forKey: "AutoSwitchControllerLayout") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoSwitchControllerLayout, forKey: "AutoSwitchControllerLayout") }
    }
    /// 让策略预检、脚本仓库预览和下一次任务使用同一套映射。
    var automationLayout: ControllerKeyboardLayout {
        controllerMode.enabled && autoSwitchControllerLayout ? .keyboardMouse : controllerLayout
    }
    /// 配置变化后，识别中的旧帧不能按另一套映射提交。
    @ObservationIgnored private var controllerRevision: UInt64 = 0
    /// 菜单栏和识别状态显示当前输入模式。
    var pickPromptLabel: String {
        controllerPickEnabled ? "手柄 X（键盘 \(PlayCoverGame.EmulatedControllerButton.west.key(for: controllerLayout).name)）" : autoPickKey
    }
    private(set) var gameAvailability = GameAvailability.notRunning
    private(set) var isAutoPicking = false
    /// 千音雅集占用当前任务槽时，页面可以直接停止演奏。
    private(set) var musicMode: MusicAlbumTask.Mode?
    /// 包括等待前台和回收识别进程期间，防止用户重复启动。
    private(set) var autoFightRunning = false
    /// 对局设置保存在本次应用会话中，切换页面或收起卡片后仍能停止同一场对局。
    var tcgStrategy = TcgDuelTask.scripts.first { $0.lastPathComponent == "10.迪卢克凯亚砂糖.txt" }
    /// 从等待游戏切入前台起，直到任务进程退出，七圣一直占用独立任务槽。
    private(set) var tcgRunning = false
    /// 单独保存七圣的最后一条状态，避免被恢复后的实时触发消息覆盖。
    private(set) var tcgStatus = ""
    private(set) var interactionCount = 0
    private(set) var recognitionMilliseconds = 0
    /// 最近一次名称 OCR 耗时，命中同画面缓存时接近 0。
    private(set) var itemNameMilliseconds = 0
    private(set) var lastItemName = ""
    private(set) var lastPickDecision = ""
    var nameFilterEnabled = true {
        didSet { scheduleFilterSave() }
    }
    var pickFilterMode: PickNameFilter.Mode = .blacklist {
        didSet { scheduleFilterSave() }
    }
    var ignoredKeywords = "" {
        didSet { scheduleFilterSave() }
    }
    var blacklistExcludedNames = "" {
        didSet { scheduleFilterSave() }
    }
    /// 黑名单模式的模糊不拾取关键词，命中包含关系即跳过。
    var blacklistFuzzyNames = "" {
        didSet { scheduleFilterSave() }
    }
    var blacklistAllowedNames = "" {
        didSet { scheduleFilterSave() }
    }
    /// 是否启用黑名单模式的精确允许列表。
    var blacklistAllowedEnabled = false {
        didSet { scheduleFilterSave() }
    }
    var whitelistExcludedNames = "" {
        didSet { scheduleFilterSave() }
    }
    /// 是否启用白名单模式的不拾取列表。
    var whitelistExcludedEnabled = true {
        didSet { scheduleFilterSave() }
    }
    var whitelistAllowedNames = "" {
        didSet { scheduleFilterSave() }
    }
    var skipNonPickIcons = true {
        didSet { scheduleFilterSave() }
    }
    private var operation: Task<Void, Never>?
    @ObservationIgnored private var gameAvailabilityTask: Task<Void, Never>?
    @ObservationIgnored private var autoPickRestorePending = false
    /// 输入停止 300 ms 后落盘，避免连续按键触发大量磁盘写入。
    @ObservationIgnored private var filterSaveTask: Task<Void, Never>?
    @ObservationIgnored private var cachedNameFilter: PickNameFilter?
    /// 当前连续过渡的起始时间，限制动态背景造成的长时间暂停。
    @ObservationIgnored private var pickTransitionSince: ContinuousClock.Instant?
    @ObservationIgnored private var pickNameFallback = PickFrameRunner.NameFallback()
    @ObservationIgnored private var pickNameBackgroundTask: Task<Void, Never>?
    @ObservationIgnored private var pickNameObservation: PickNameObservation?
    /// 列表没有提示但出现滚动图标时的节流时间。
    @ObservationIgnored private var lastPickScroll: ContinuousClock.Instant?
    private let recognizer = PickPromptRecognizer()
    private let itemNameRecognizer = ItemNameRecognizer()
    private let pickNameRules = Bundle.main.resourceURL.flatMap { try? PickNameRules(resources: $0) }
    /// 独占任务不可并发。实时拾取在启动路线时由 runExclusive 暂停并等待退出。
    var hasExclusiveTask: Bool { operation != nil }
    /// 录制期间只允许定位和追加点位。路线、配置组和脚本共用这个入口条件。
    var canStartMapTask: Bool { !hasExclusiveTask && !maps.isRecording }
    var isBusy: Bool { hasExclusiveTask || isAutoPicking }
    var canStartCapture: Bool { !captureStarted && operation == nil }
    var canStopTask: Bool { isBusy || maps.isRecording || hasRealtimeTriggers }
    /// 实时触发可以暂停，其他独立任务或路线录制会阻止演奏、七圣或自动进门。
    var musicStartBlockReason: String? { soloTaskStartBlockReason }

    /// 独立任务共享互斥条件，实时触发会在任务运行期间自动暂停。
    var soloTaskStartBlockReason: String? {
        if maps.isRecording { return "请先停止路线录制。" }
        if operation != nil { return "请等待当前任务结束。" }
        return nil
    }
    var gameWindowIsForeground: Bool {
        guard !gameEntryState.pausesRealtime, operation == nil, !maps.isRecording, realtimeTask != nil || captureStarted,
              captureConnection?.window.isGame != false,
              let app = realtimeApplication else { return false }
        return PlayCoverGame.isForeground(app)
    }

    private var storyActive: Bool {
        guard storySettings.enabled(.enabled) else { return false }
        if let target = captureConnection { return storyRunRequested && target.window.isGame }
        return storyRunRequested || isAutoPicking
    }

    private var quickTeleportActive: Bool {
        quickTeleportRunRequested && quickTeleportSettings.enabled && captureConnection?.window.isGame != false
    }

    private var quickTeleportCanInput: Bool {
        quickTeleportActive && (!quickTeleportSettings.requiresHeldShortcut || storyShortcuts.isTeleportShortcutHeld)
    }

    private var mapMaskActive: Bool {
        maskWindow[.enabled] && mapMask.hasMapContent && (mapMaskRunRequested || mapMask.navigation != nil)
            && captureConnection?.window.isGame != false
    }

    private var skillCooldownActive: Bool {
        skillCooldownRunRequested && skillCooldownSettings.enabled && captureConnection?.window.isGame != false
    }

    private var autoEatActive: Bool {
        autoEatRunRequested && autoEatSettings.enabled && captureConnection?.window.isGame != false
    }

    /// 奖励采样只对主动连接的游戏生效，测试预览与手动连接的其他窗口不可用。
    private var rewardCaptureActive: Bool {
        rewardCaptureRequested && debugScreenshots.savesRewards && captureConnection?.window.isGame == true
    }

    private var hasRealtimeTriggers: Bool {
        isAutoPicking || storyActive || quickTeleportActive || mapMaskActive || skillCooldownActive || autoEatActive || rewardCaptureActive
    }

    /// 启动时在后台预热 Vision 中文模型，避免第一次识别等待模型加载。
    init() {
        controllerMode = ControllerModeSettings(story: storySettings[.controllerInput], redeem: redemption.controller)
        let savedInterval = UserDefaults.standard.integer(forKey: Self.triggerIntervalKey)
        if (1...Int(Int32.max)).contains(savedInterval) { triggerInterval = savedInterval }
        let savedPickFrameRate = UserDefaults.standard.integer(forKey: Self.pickFrameRateKey)
        if Self.supportedPickFrameRates.contains(savedPickFrameRate) { pickFrameRate = savedPickFrameRate }
        if let savedEngine = UserDefaults.standard.string(forKey: Self.pickOCREngineKey),
           let engine = PickOCREngine(rawValue: savedEngine) { pickOCREngine = engine }
        linkedStartEnabled = UserDefaults.standard.bool(forKey: Self.linkedStartEnabledKey)
        autoEnterGameEnabled = UserDefaults.standard.bool(forKey: Self.autoEnterGameKey)
        // 原位更新只恢复本次仍在运行的原神会话。普通启动不带进程号，也不持久化启动请求。
        if let pid = ProcessInfo.processInfo.environment["BETTERFI_RESUME_STORY_PID"],
           let game = PlayCoverGame.running, pid == String(game.processIdentifier),
           storySettings.enabled(.enabled), CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess() {
            storyRunRequested = true
        }
        quickTeleportRunRequested = quickTeleportSettings.enabled
        mapMaskRunRequested = mapMask.enabled
        skillCooldownRunRequested = skillCooldownSettings.enabled
        autoEatRunRequested = autoEatSettings.enabled
        if mapMaskRunRequested { mapMask.loadIfNeeded() }
        let storedAutoPickEnabled = UserDefaults.standard.bool(forKey: Self.autoPickEnabledKey)
        autoPickEnabled = storedAutoPickEnabled
        autoPickRestorePending = storedAutoPickEnabled
        let storedPickKey = UserDefaults.standard.string(forKey: Self.autoPickKeyKey) ?? "F"
        autoPickKey = Self.autoPickKeys.contains(storedPickKey) ? storedPickKey : "F"
        if storedAutoPickEnabled {
            let pickKey = autoPickKey
            Task { await recognizer.warmUp(pickKey: pickKey) }
        }
        runtimeLog.append("BetterFI 已启动。", source: "BetterFI")
        loadGenshinInstallSettings()
        refreshDetectedGenshinInstallPath()
        if let settings = PickFilterSettings.load() {
            nameFilterEnabled = settings.nameFilterEnabled
            pickFilterMode = settings.mode
            skipNonPickIcons = settings.skipNonPickIcons
            blacklistAllowedEnabled = settings.blacklistAllowedEnabled
            whitelistExcludedEnabled = settings.whitelistExcludedEnabled
            ignoredKeywords = settings.ignoredKeywords
            blacklistExcludedNames = settings.blacklistExcludedNames
            blacklistFuzzyNames = settings.blacklistFuzzyNames
            blacklistAllowedNames = settings.blacklistAllowedNames
            whitelistExcludedNames = settings.whitelistExcludedNames
            whitelistAllowedNames = settings.whitelistAllowedNames
        }
        Task { await itemNameRecognizer.warmUp() }
        applyMaskVisibility()
        storyShortcuts.attach(to: self)
        notifications.screenshot = { [weak self] in await self?.notificationScreenshot() }
        startGameAvailabilityMonitor()
        externalAccess.onDisconnect = { [weak self] in
            guard let self else { return }
            tcgRecovery.disconnectMcp()
            tcgSteps.reset()
            if tcgStepRunning { operation?.cancel() }
        }
        externalAccess.attach(notify: { [weak self] in self?.showToast($0) }) { [weak self] request in
            guard let self else { return ["error": "应用正在退出。"] }
            return await self.handleExternalRequest(request)
        }
    }

    /// 只静默核对本进程权限，切回前台时不弹窗、不操作游戏。
    func refreshPermissions() {
        screenAccessGranted = CGPreflightScreenCaptureAccess()
        inputAccessGranted = CGPreflightPostEventAccess()
    }

    /// 用户可从权限菜单直接申请录屏，不需要先选择游戏窗口。
    func requestScreenPermission() {
        do { try requireScreenAccess() }
        catch { toast = Toast(message: error.localizedDescription) }
    }

    /// 只申请输入权限，不发送测试按键或改写任务状态。
    func requestInputPermission() {
        do { try requireInputAccess() }
        catch { toast = Toast(message: error.localizedDescription) }
    }

    func cancel() {
        tcgSteps.reset()
        debugCapture.cancel()
        rewardCaptureRequested = false
        operation?.cancel()
        realtimeTask?.cancel()
        storyRunRequested = false
        quickTeleportRunRequested = false
        mapMaskRunRequested = false
        mapMask.navigation = nil
        skillCooldownRunRequested = false
        autoEatRunRequested = false
        skillCooldownTrigger?.reset(discardCooldowns: true)
        mapMaskOverlay.hide()
        autoPickRestorePending = false
        pickTransitionSince = nil
        pickNameFallback = .init()
        pickNameBackgroundTask?.cancel()
        pickNameObservation = nil
        lastPickScroll = nil
        maps.stopRecording()
        updateStoryAudio()
        saveFilterSettings()
    }

    var gameAvailabilityText: String {
        switch gameAvailability {
        case .notRunning: return "原神未启动"
        case .screenAccessRequired: return "录屏权限未生效"
        case .windowUnavailable: return "等待可捕获窗口"
        case .ready: return "原神窗口正常"
        }
    }

    /// 更新用户选择的自动拾取运行状态。
    func setAutoPickEnabled(_ enabled: Bool) {
        autoPickEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.autoPickEnabledKey)
        guard enabled else {
            autoPickRestorePending = false
            isAutoPicking = false
            pickTransitionSince = nil
            pickNameFallback = .init()
            pickNameBackgroundTask?.cancel()
            pickNameObservation = nil
            lastPickScroll = nil
            if !hasRealtimeTriggers { realtimeTask?.cancel() }
            return
        }
        autoPickRestorePending = true
        Task { await recognizer.warmUp(pickKey: autoPickKey) }
        resumeRealtimeIfReady()
    }

    /// 设置页和快捷键共用同一配置与触发入口。
    func setStorySetting(_ key: AutoStorySettings.Key, value: String) {
        if key == .controllerConfirm {
            guard !tcgRunning, value == "A" || value == "B" else { return }
        }
        if (key == .controllerInput || key == .controllerConfirm), storySettings[key] != value {
            controllerRevision &+= 1
        }
        storySettings[key] = value
        if key == .enabled {
            storyRunRequested = value == "true"
            if !hasRealtimeTriggers { realtimeTask?.cancel() }
            resumeRealtimeIfReady()
        }
        if [.enabled, .diagnostics, .waitForVoice, .voiceTimeout].contains(key) { updateStoryAudio() }
    }

    func setQuickTeleportEnabled(_ enabled: Bool) {
        quickTeleportSettings.setEnabled(enabled)
        quickTeleportRunRequested = enabled
        if !hasRealtimeTriggers { realtimeTask?.cancel() }
        resumeRealtimeIfReady()
    }

    func setQuickTeleportRequiresHeldShortcut(_ enabled: Bool) {
        quickTeleportSettings.requiresHeldShortcut = enabled
        if enabled, storyShortcuts.label(for: .quickTeleportHold) == "未设置" {
            presentMessage("请在「快捷键」设置快速传送的按住键。")
        }
    }

    /// 仅切换对应的调试功能，保留其他自动化和原有的快捷键绑定。
    func setDebugScreenshot(_ option: DebugScreenshotSettings.Option, enabled: Bool) {
        guard debugScreenshots[option] != enabled else { return }
        debugScreenshots.set(option, enabled: enabled)
        debugCapture.cancel()
        guard option != .coverUID else { return }
        rewardCaptureRequested = debugScreenshots.savesRewards && captureConnection?.window.isGame == true
        if !hasRealtimeTriggers { realtimeTask?.cancel() }
        if rewardCaptureRequested { resumeRealtimeIfReady() }
    }

    /// 快捷键使用原始窗口帧，不经过缩放的自动任务识别画面。
    func saveDebugScreenshot() {
        guard debugScreenshots.enabled, let connection = captureConnection else { return }
        debugCapture.capture(window: connection.window, app: connection.app, settings: debugScreenshots) {
            [weak self] message in self?.status = message
        }
    }

    /// 选择实际存放 PNG 的目录，允许在面板内新建。取消不改变任何偏好。
    func chooseDebugFolder(_ folder: DebugScreenshotFolder) {
        let panel = NSOpenPanel()
        panel.title = "选择\(folder.title)保存目录"
        panel.message = "之后的\(folder.title)将直接保存在所选文件夹中，已有图片保留在原处。"
        panel.prompt = "选择文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let current = debugScreenshots.location(for: folder)
        if FileManager.default.fileExists(atPath: current.path) { panel.directoryURL = current }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setDebugFolder(folder, directory: url)
    }

    /// 从下一次截图开始生效，不重启截图器，也不重置奖励页去重状态。
    func setDebugFolder(_ folder: DebugScreenshotFolder, directory: URL?) {
        do {
            try debugScreenshots.setDirectory(directory, for: folder)
            showToast(directory == nil ? "\(folder.title)已恢复默认目录。" : "\(folder.title)保存目录已更改。")
        } catch {
            showToast("无法设置\(folder.title)目录。\(error.localizedDescription)")
        }
    }

    /// 打开与实际写入相同的目录，默认目录尚不存在时按需创建。
    func openDebugFolder(_ folder: DebugScreenshotFolder) {
        do {
            let location = try folder.directory(custom: debugScreenshots.customDirectories[folder])
            if !NSWorkspace.shared.open(location) { showToast("无法打开截图目录。") }
        } catch { showToast(error.localizedDescription) }
    }

    /// 通用设置中的遮罩开关立即生效。独立任务及实时触发的配置不变。
    func setMaskWindow(_ option: MaskWindowSettings.Option, enabled: Bool) {
        guard maskWindow[option] != enabled else { return }
        maskWindow.set(option, enabled: enabled)
        if option == .enabled {
            applyMaskVisibility()
            resumeRealtimeIfReady()
        }
        if !maskWindow[.enabled] || !maskWindow[.log] {
            statusLog = GameStatusLog()
        } else if statusLog.lines.isEmpty, let taskStatus, captureStarted, captureConnection?.window.isGame == true {
            statusLog.append(taskStatus)
        }
        syncStatusOverlay()
    }

    /// 显示许可在各浮层的绘制入口复核，避免关闭后被后台识别结果重新唤起。
    private func applyMaskVisibility() {
        mapMaskOverlay.allowsDisplay = maskWindow[.enabled]
        skillCooldownOverlay.allowsDisplay = maskWindow[.enabled]
        storySynopsis.allowsDisplay = maskWindow[.enabled]
    }

    /// 启动只读导航。仅借用实时取帧与地图遮罩，不更改持久化开关或启动自动操作。
    func startNavigation(_ route: MapRoute) throws {
        guard canStartMapTask else { throw MapRouteError("请先结束当前独立任务或录制。") }
        guard maskWindow[.enabled] else { throw MapRouteError("请在「设置 → 软件设置」开启「启用遮罩窗口」。") }
        guard captureConnection?.window.isGame != false else { throw MapRouteError("请先停止其他应用的截图器，再选择原神窗口。") }
        try requireScreenAccess()
        let catalog = try? MapTeleportCatalog.load()
        let navigation = try MapRouteNavigation(route: route) { point in
            MapRouteTeleporter.landingPoint(for: point, anchor: catalog?.nearest(to: point, on: .teyvat)?.1)
        }
        mapMaskOverlay.hide()
        mapMask.lastRecognitionStatus = nil
        maps.executionMessage = nil
        mapMask.navigation = navigation
        resumeRealtimeIfReady()
    }

    /// 已导入配置组中的路线沿用调度器的相对路径校验。
    func navigateFile(_ file: String) {
        do {
            let url = try MapRouteLibrary.resolve(file, under: MapRouteLibrary.routes)
            try startNavigation(MapRouteLibrary.read(url))
        } catch { showMapError(error) }
    }

    /// 清除路线后立刻撤下旧画面，保留用户已打开的实时功能。
    func stopNavigation() {
        mapMask.navigation = nil
        mapMaskOverlay.hide()
        if !hasRealtimeTriggers { realtimeTask?.cancel() }
    }

    func setMapMaskEnabled(_ enabled: Bool) {
        mapMask.enabled = enabled
        mapMaskRunRequested = enabled
        if enabled {
            mapMask.loadIfNeeded()
        } else {
            mapMaskOverlay.hide()
            if !hasRealtimeTriggers { realtimeTask?.cancel() }
        }
        resumeRealtimeIfReady()
    }

    func setSkillCooldownEnabled(_ enabled: Bool) {
        skillCooldownSettings.setEnabled(enabled)
        skillCooldownRunRequested = enabled
        if !enabled {
            skillCooldownTrigger?.reset(discardCooldowns: true)
            if !hasRealtimeTriggers { realtimeTask?.cancel() }
        }
        resumeRealtimeIfReady()
    }

    /// 自动吃药与其他实时触发共用截图流，关闭后立即停止其按键。
    func setAutoEatEnabled(_ enabled: Bool) {
        autoEatSettings.setEnabled(enabled)
        autoEatRunRequested = enabled
        if !hasRealtimeTriggers { realtimeTask?.cancel() }
        resumeRealtimeIfReady()
    }

    /// 只接受自带模板支持的 F、E、G，并持久化到下次启动。
    func setAutoPickKey(_ key: String) {
        let normalized = key.uppercased()
        guard Self.autoPickKeys.contains(normalized) else { return }
        autoPickKey = normalized
        UserDefaults.standard.set(normalized, forKey: Self.autoPickKeyKey)
        if autoPickEnabled {
            Task { await recognizer.warmUp(pickKey: normalized) }
        }
    }

    /// 预览和实际发键使用原有的同一项偏好，七圣运行期间保持开局映射。
    func setControllerLayout(_ layout: ControllerKeyboardLayout) {
        guard !controllerModeLocked else { return }
        saveControllerLayout(layout)
    }

    /// 允许任务在系统确认切换后同步本机偏好，同时使之前的实时帧失效。
    private func saveControllerLayout(_ layout: ControllerKeyboardLayout) {
        guard layout != controllerLayout else { return }
        UserDefaults.standard.set(layout.rawValue, forKey: ControllerKeyboardLayout.storageKey)
        controllerLayout = layout
        controllerRevision &+= 1
    }

    /// 首次开启时只给全新用户选中手柄输入，不开启任何原本关闭的自动任务。
    func setControllerModeEnabled(_ enabled: Bool) {
        guard !controllerModeLocked, enabled != controllerMode.enabled else { return }
        if enabled && controllerMode.needsInitialChoices {
            storySettings[.controllerInput] = "true"
            controllerMode.setPickPreferred(true)
        }
        controllerMode.setEnabled(enabled)
        invalidateControllerFrames()
    }

    /// 设置页修改的是手柄模式下的偏好，首页切换不会覆盖它。
    func setControllerPickEnabled(_ enabled: Bool) {
        guard controllerMode.pickPreferred != enabled else { return }
        controllerMode.setPickPreferred(enabled)
        invalidateControllerFrames()
    }

    /// 切换时使正在等待的旧模式画面和名称失效，防止错发交互键。
    private func invalidateControllerFrames() {
        controllerRevision &+= 1
        pickFrameRateRevision &+= 1
        pickNameBackgroundTask?.cancel()
        pickNameObservation = nil
        pickNameFallback = .init()
        pickTransitionSince = nil
        lastPickScroll = nil
    }

    /// 保存可用的轮询间隔，保留自动拾取成功后的专用延时。
    func setTriggerInterval(_ milliseconds: Int) {
        triggerInterval = min(max(1, milliseconds), Int(Int32.max))
        UserDefaults.standard.set(triggerInterval, forKey: Self.triggerIntervalKey)
    }

    /// 保存取帧上限，并让运行中的捕获流重新读取设置。
    func setPickFrameRate(_ framesPerSecond: Int) {
        guard framesPerSecond != pickFrameRate,
              Self.supportedPickFrameRates.contains(framesPerSecond) else { return }
        pickFrameRate = framesPerSecond
        pickFrameRateRevision &+= 1
        UserDefaults.standard.set(framesPerSecond, forKey: Self.pickFrameRateKey)
    }

    /// 新画面使用所选引擎，结束上一种方式的 Vision 补判。
    func setPickOCREngine(_ engine: PickOCREngine) {
        guard pickOCREngine != engine else { return }
        pickOCREngine = engine
        UserDefaults.standard.set(engine.rawValue, forKey: Self.pickOCREngineKey)
        pickNameFallback = .init()
        pickNameBackgroundTask?.cancel()
        pickNameObservation = nil
    }

    /// 使用系统模态文件选择器限定选择应用包，并保留到下次启动。
    func selectGenshinInstallPath() {
        let panel = NSOpenPanel()
        panel.title = "选择原神应用"
        panel.message = "请选择原神 .app 文件"
        panel.prompt = "选择"
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        if !genshinInstallPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: genshinInstallPath).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.pathExtension.lowercased() == "app" else {
            status = "请选择原神 .app 文件。"
            return
        }
        customGenshinInstallPath = url.path
        genshinInstallMode = .custom
        saveGenshinInstallMode()
        status = "已选择原神应用：\(url.lastPathComponent)"
    }

    /// 当前用于显示和启动的应用路径，自动模式下始终采用最新检测结果。
    var genshinInstallPath: String {
        genshinInstallMode == .custom ? customGenshinInstallPath : detectedGenshinInstallPath
    }

    var genshinInstallStatusText: String {
        switch genshinInstallMode {
        case .automatic where !detectedGenshinInstallPath.isEmpty:
            return "已检测到原神 \(detectedGenshinInstallPath)"
        case .automatic:
            return "尚未检测到原神.app"
        case .custom where !customGenshinInstallPath.isEmpty:
            return "已选择 \(customGenshinInstallPath)"
        case .custom:
            return "尚未检测到原神.app"
        }
    }

    /// 自动模式检测成功时隐藏检测按钮，自定义或未检测到状态显示检测按钮。
    var showsGenshinDetectButton: Bool {
        genshinInstallMode == .custom || detectedGenshinInstallPath.isEmpty
    }

    /// 重新检测原神，并在失败时保留当前自定义路径。
    func detectGenshinInstallPath() {
        if let path = findGenshinApplication() {
            detectedGenshinInstallPath = path
            genshinInstallMode = .automatic
            saveGenshinInstallMode()
            dismissToast()
            status = "已检测到原神应用：\(URL(fileURLWithPath: path).lastPathComponent)"
            return
        }
        detectedGenshinInstallPath = ""
        showToast(Self.genshinDetectionWarningText)
    }

    /// 旧版曾直接保存自定义路径，升级时迁移为自定义模式以保留用户选择。
    private func loadGenshinInstallSettings() {
        let defaults = UserDefaults.standard
        if let rawMode = defaults.string(forKey: Self.genshinInstallModeKey),
           let mode = GenshinInstallMode(rawValue: rawMode) {
            genshinInstallMode = mode
            customGenshinInstallPath = defaults.string(forKey: Self.genshinCustomInstallPathKey) ?? ""
        } else if let legacyPath = defaults.string(forKey: Self.legacyGenshinInstallPathKey), !legacyPath.isEmpty {
            customGenshinInstallPath = legacyPath
            genshinInstallMode = .custom
            saveGenshinInstallMode()
        }
    }

    private func saveGenshinInstallMode() {
        let defaults = UserDefaults.standard
        defaults.set(genshinInstallMode.rawValue, forKey: Self.genshinInstallModeKey)
        defaults.set(customGenshinInstallPath, forKey: Self.genshinCustomInstallPathKey)
    }

    private func refreshDetectedGenshinInstallPath() {
        detectedGenshinInstallPath = findGenshinApplication() ?? ""
    }

    /// 优先扫描 PlayCover 的应用目录，再检查用户应用目录和系统应用目录。
    private func findGenshinApplication() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let directories = [
            home.appendingPathComponent("Applications/PlayCover", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/Applications", isDirectory: true)
        ]
        for directory in directories {
            guard let applications = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for application in applications.sorted(by: {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }) where application.pathExtension.lowercased() == "app" {
                guard PlayCoverGame.gameIdentifier(at: application) != nil else { continue }
                return application.path
            }
        }
        return nil
    }

    /// 首页手柄模式关闭时只接受原有键鼠指令。
    var keyMacroLayout: ControllerKeyboardLayout? { controllerMode.enabled ? controllerLayout : nil }

    /// 原有快捷键未匹配时才检查按键宏。与七圣等独立任务共用任务槽，先等待实时发键结束。
    func triggerKeyMacro(_ shortcut: GameShortcut) {
        let macro: KeyMacro
        switch keyMacros.request(for: shortcut) {
        case .ignore: return
        case .stop: stopKeyMacro(); return
        case let .start(item): macro = item
        }
        guard let app = NSWorkspace.shared.frontmostApplication,
              PlayCoverGame.gameBundleIDs.contains(app.bundleIdentifier ?? "") else { return }
        guard operation == nil, !maps.isRecording else {
            keyMacros.message = "其他任务或路线录制正在运行，未启动「\(macro.title)」。"
            return
        }
        if let captureConnection, captureConnection.app.processIdentifier != app.processIdentifier {
            keyMacros.message = "已连接其他窗口，请先停止截图器或连接当前原神。"
            return
        }
        let layout = keyMacroLayout
        let actions: [KeyMacroAction]
        do { actions = try macro.actions(layout: layout) }
        catch {
            keyMacros.message = "\(macro.title)　\(error.localizedDescription)"
            return
        }
        keyMacros.active = macro
        keyMacros.message = "正在执行「\(macro.title)」"
        run(in: app, allowWhilePicking: true, onFinish: {
            if Task.isCancelled { self.keyMacros.message = "已停止「\(macro.title)」。" }
            self.keyMacros.active = nil
        }) { app in
            self.status = self.keyMacros.message
            do {
                try await KeyMacroExecutor.run(actions, in: app, repeating: macro.mode != .once) {
                    self.keyMacroLayout == layout && self.keyMacros.canContinue(macro)
                }
                self.keyMacros.message = "已完成「\(macro.title)」。"
                self.status = self.keyMacros.message
            } catch is CancellationError {
                self.keyMacros.message = "已停止「\(macro.title)」。"
                throw CancellationError()
            } catch {
                self.keyMacros.message = "\(macro.title)　\(error.localizedDescription)"
                throw error
            }
        }
    }

    /// 只取消宏占用的槽位，保留已经开启的实时任务及其设置。
    func stopKeyMacro() {
        guard keyMacros.active != nil else { return }
        operation?.cancel()
    }

    /// 物理松键立即结束按住循环，单次和切换模式不受影响。
    func releaseKeyMacro(code: UInt16, mouse: Bool) {
        if keyMacros.stopsOnRelease(code: code, mouse: mouse) { stopKeyMacro() }
    }

    /// 前台热键可以直接启动战斗，不要求实时任务或截图器正在运行。
    var canUseAutoFightShortcut: Bool {
        guard autoFightRunning || soloTaskStartBlockReason == nil,
              captureConnection?.window.isGame != false, let app = gameApplication else { return false }
        return PlayCoverGame.isForeground(app)
    }

    /// 每次启动固定策略、队伍和手柄布局，终止时由任务槽恢复实时触发。
    func toggleAutoFight() {
        if autoFightRunning {
            operation?.cancel()
            return
        }
        guard soloTaskStartBlockReason == nil else { return }
        guard captureConnection?.window.isGame != false, let app = gameApplication,
              PlayCoverGame.gameBundleIDs.contains(app.bundleIdentifier ?? "") else {
            showToast("请先启动原神，使用截图器时请选择原神窗口。")
            return
        }

        let reference = autoFightSettings.strategy
        let automatic = CombatStrategyLibrary.isAutomatic(reference)
        let controller = controllerMode.enabled ? MapRouteController(layout: automationLayout, pickEnabled: controllerPickEnabled) : nil
        var options = autoFightSettings.options
        options.pickDuringCombat = autoPickEnabled && (controller?.pickEnabled ?? true)
        if controller != nil { options.targetEnemies = autoFightSettings.controllerCamera }
        dismissToast()
        autoFightRunning = true
        run(in: app, allowWhilePicking: true, onFinish: { self.autoFightRunning = false }) { app in
            // 先检查文件与固定策略的按键支持，再把焦点交给原神。
            self.status = "正在读取战斗策略…"
            let strategies = try await Task.detached(priority: .userInitiated) {
                try CombatStrategyLibrary.candidates(for: reference)
            }.value
            try Task.checkCancellation()
            if !automatic { try controller?.validateCombat(strategies) }
            let game = try await self.prepareMapGame(app, useController: controller != nil)
            if controller != nil { try game.requireControllerGame() }
            let worker = MapRecognitionWorker(scene: .teyvat, method: "SIFT")
            let task = AutoFightTask(game: game, worker: worker, status: { self.status = $0 }, pick: { image in
                try await self.pickDuringTask(image, game: game, controller: controller)
            }, controller: controller)
            do {
                do {
                    try await task.run(strategies, autoMatch: automatic, options: options)
                } catch {
                    // 手柄模式没有菜单传送映射，无法复苏时交给玩家处理。
                    guard controller == nil, !Task.isCancelled else { throw error }
                    try await task.recoverWithoutWaypoint(from: error, scene: .teyvat)
                }
                await worker.close()
            } catch {
                await worker.close()
                throw error
            }
        }
    }

    /// 单曲与专辑临时接管实时触发的窗口，演奏结束后恢复实时触发。
    func startMusicGame(_ mode: MusicAlbumTask.Mode) {
        guard musicStartBlockReason == nil else { return }
        guard captureConnection?.window.isGame != false else {
            showToast("请在截图器中选择原神窗口，再启动自动千音雅集。")
            return
        }
        guard let app = gameApplication else {
            hasGame = false
            showToast(captureStarted ? "所选原神窗口已退出，请重新连接截图器。" : "请先启动原神，再开始自动演奏。")
            return
        }
        let windowID = captureConnection?.window.id
        let difficulty = musicAlbumSettings.difficulty
        let mustCanorus = musicAlbumSettings.mustCanorus
        dismissToast()
        run(in: app, allowWhilePicking: true, music: mode) { app in
            try self.requireScreenAccess()
            try self.requireInputAccess()
            try await self.prepareInput(in: app)
            try await MusicAlbumTask.run(mode, in: app, windowID: windowID, difficulty: difficulty, mustCanorus: mustCanorus) {
                self.status = $0
            }
        }
    }

    /// 仅停止对应的演奏，保留其他实时触发的运行请求。
    func stopMusicGame(_ mode: MusicAlbumTask.Mode) {
        guard musicMode == mode else { return }
        operation?.cancel()
    }

    /// 七圣和演奏复用同一个任务槽，先暂停实时触发，等子进程退出后再恢复。
    func startTcg(supportCards: Bool) {
        guard controllerMode.enabled else {
            showToast("七圣自动对局需要在首页开启手柄模式。")
            return
        }
        guard musicStartBlockReason == nil else { return }
        guard captureConnection?.window.isGame != false else {
            showToast("请在截图器中选择原神窗口，再启动七圣召唤。")
            return
        }
        guard let app = gameApplication else {
            showToast("请先在 PlayCover 中打开原神并进入七圣召唤对局。")
            return
        }
        let strategy = tcgStrategy
        dismissToast()
        // 等待实时任务释放前台时也属于本局，让刚启动任务的 AI 能立即开始等待。
        tcgRunning = true
        run(in: app, allowWhilePicking: true, onFinish: {
            self.tcgRecovery.finish()
            self.tcgRunning = false
        }) { app in
            guard self.controllerMode.enabled else { return }
            // 等待实时任务结束后再锁定手柄配置，避免等待期间的修改与本局使用的映射不同。
            let confirm = self.storySettings.controllerConfirm.rawValue
            let layout = self.controllerLayout
            do {
                // 手动启动时由 BetterFI 依次申请权限，不为子进程请求新的授权。
                try self.requireScreenAccess()
                try self.requireInputAccess()
                self.tcgStatus = "正在切换到原神。若未自动切换，请在 10 秒内切回游戏。"
                try await self.prepareInput(in: app)
                try Task.checkCancellation()
                guard PlayCoverGame.isForeground(app) else { throw PlayCoverGame.failure("原神已失焦。") }
                self.notifications.observeDuel("initialHand")
                try await TcgDuelTask.run(strategy: strategy, confirm: confirm, layout: layout,
                                          supportCards: supportCards, recovery: self.tcgRecovery) { message in
                    self.tcgStatus = message
                    self.status = message
                }
                let victory = self.tcgStatus.contains("对局胜利")
                self.notifications.finishDuel(victory ? "七圣召唤对局胜利" : "七圣召唤自动任务已停止，未确认胜负", success: victory)
            } catch is CancellationError {
                self.notifications.finishDuel("七圣召唤自动任务已取消", success: false)
                self.tcgStatus = "七圣召唤已停止。"
                self.status = self.tcgStatus
            } catch {
                self.notifications.finishDuel("七圣召唤自动任务异常结束", success: false)
                self.notifications.post("task.error", "七圣召唤任务出错，请查看 BetterFI。", success: false)
                self.tcgStatus = error.localizedDescription
                self.showToast(self.tcgStatus)
            }
        }
    }

    /// 旧版用户无需再次配置控制器，手动调整后与原开关独立。
    var redeemUsesController: Bool {
        controllerMode.redeemEnabled(preference: redemption.controller, story: storySettings.enabled(.controllerInput))
    }

    /// 与其他独立任务串行，等待实时触发停止后再捕获原神窗口。
    func startRedemption(checkOnly: Bool) {
        let state = redemption
        if let reason = musicStartBlockReason { state.progress = reason; return }
        let codes = RedeemCodeParser.parse(state.text)
        guard checkOnly || !codes.isEmpty else { state.progress = "请先输入兑换码。"; return }
        guard captureConnection?.window.isGame != false, let app = gameApplication else {
            state.progress = "请在 PlayCover 打开原神并确认截图器选中原神窗口。"
            return
        }
        let windowID = preferredGameWindowID
        if !checkOnly { state.text = codes.joined(separator: "\n") }
        // 等待实时任务退出期间也允许关闭窗口取消兑换。
        state.running = true
        state.progress = "正在准备兑换任务…"
        run(in: app, allowWhilePicking: true, onFinish: { state.running = false }) { app in
            do {
                try self.requireScreenAccess()
                if !checkOnly { try self.requireInputAccess() }
                state.progress = "正在切换到原神，若未自动切换，请在 10 秒内切回游戏。"
                try await self.prepareInput(in: app)
                try Task.checkCancellation()
                try await RedeemCodeTask.run(in: app, windowID: windowID, codes: codes,
                                             controller: self.redeemUsesController,
                                             menuEntry: state.menuEntry,
                                             checkOnly: checkOnly) { message in
                    state.progress = message
                    self.status = message
                }
            } catch {
                state.progress = error is CancellationError ? "已停止兑换任务。" : error.localizedDescription
                self.status = state.progress
            }
        }
    }

    /// 只停止当前的兑换任务，保留自动剧情和拾取的配置。
    func stopRedemption() {
        guard redemption.running else { return }
        redemption.progress = "已停止兑换任务。"
        operation?.cancel()
    }

    /// 只取消七圣任务，不清除用户已开启的剧情、拾取等实时触发请求。
    func stopTcg() {
        guard tcgRunning else { return }
        tcgRecovery.finish()
        tcgStatus = "正在停止七圣召唤…"
        operation?.cancel()
    }

    /// 实时触发共用一条窗口流，地图传送和剧情可以独占当前画面。
    private func startRealtime(in app: NSRunningApplication) {
        // 启动时恢复的任务和手动切换的触发器都可能走到这里。未授权时保留运行请求，等待截图器授权。
        guard CGPreflightScreenCaptureAccess() else { return }
        let story = AutoStoryTrigger(settings: storySettings, audio: storyAudio, synopsis: storySynopsis)
        let quickTeleport = QuickTeleportTrigger(settings: quickTeleportSettings)
        let mapMaskTrigger = MapMaskTrigger(model: mapMask, overlay: mapMaskOverlay)
        let skillCooldown = SkillCooldownTrigger(settings: skillCooldownSettings, overlay: skillCooldownOverlay)
        let autoEat = AutoEatTrigger()
        skillCooldownTrigger = skillCooldown
        isAutoPicking = autoPickEnabled && autoPickRestorePending
        autoPickRestorePending = false
        interactionCount = 0
        realtimeTask = Task {
            do {
                if isAutoPicking || storyActive || quickTeleportActive || autoEatActive { try requireInputAccess() }
                try await runRealtime(in: app, story: story, quickTeleport: quickTeleport,
                                      mapMask: mapMaskTrigger, skillCooldown: skillCooldown, autoEat: autoEat)
            } catch is CancellationError {
                // 停止截图或进入独立任务时保留调用方设置的状态。
            } catch {
                if !app.isTerminated {
                    status = error.localizedDescription
                    storyRunRequested = false
                    quickTeleportRunRequested = false
                    mapMaskRunRequested = false
                    mapMask.navigation = nil
                    skillCooldownRunRequested = false
                    autoEatRunRequested = false
                    rewardCaptureRequested = false
                }
            }
            await story.close()
            await quickTeleport.close()
            await mapMaskTrigger.close()
            await skillCooldown.close()
            skillCooldownTrigger = nil
            await recognizer.close()
            if app.isTerminated, !Task.isCancelled {
                // PlayCover 应用分辨率设置时会重启游戏。保留用户开关，待监视器连接新进程。
                autoPickRestorePending = autoPickRestorePending || (autoPickEnabled && isAutoPicking)
                if gameCaptureSource?.window.target.processID == app.processIdentifier { gameCaptureSource = nil }
                status = "正在等待原神重新启动，实时触发会自动恢复。"
            }
            isAutoPicking = false
            realtimeTask = nil
            updateStoryAudio()
            resumeRealtimeIfReady()
        }
    }

    private func runRealtime(in app: NSRunningApplication, story: AutoStoryTrigger,
                             quickTeleport: QuickTeleportTrigger, mapMask: MapMaskTrigger,
                             skillCooldown: SkillCooldownTrigger, autoEat: AutoEatTrigger) async throws {
        let storyLogger = Logger(subsystem: "io.bettergi.mac.prototype", category: "AutoStory")
        pickTransitionSince = nil
        pickNameFallback = .init()
        lastPickScroll = nil
        let teleportLogger = Logger(subsystem: "io.bettergi.mac.prototype", category: "QuickTeleport")
        var lastInput: ContinuousClock.Instant?
        var lastPickedCapture: ContinuousClock.Instant?
        var storyCaptureIssue: String?
        var teleportIssue: String?

        func showStoryCaptureIssue(_ message: String) {
            if storyCaptureIssue != message {
                storyCaptureIssue = message
                storyLogger.notice("\(message, privacy: .public)")
            }
            if status != message { status = message }
        }

        // 临时切窗保留索引，长时间离开或关闭地图时独立释放地图进程。
        var backgroundSince: ContinuousClock.Instant?
        while !app.isTerminated, !maps.isRecording, hasRealtimeTriggers {
            try Task.checkCancellation()
            if !mapMaskActive { await mapMask.releaseIfNeeded() }
            if storyActive { await story.prepare() }
            guard PlayCoverGame.isForeground(app) else {
                story.reset()
                quickTeleport.reset()
                mapMask.reset()
                if let backgroundSince {
                    if ContinuousClock.now - backgroundSince >= .seconds(15) { await mapMask.releaseIfNeeded() }
                } else { backgroundSince = .now }
                skillCooldown.reset()
                autoEat.reset()
                let message = storyActive || quickTeleportActive || mapMaskActive || skillCooldownActive
                    || autoEatActive
                    ? (storyCaptureIssue ?? "实时触发已暂停，切回原神后继续。") : "自动拾取已暂停，切回原神后继续。"
                if status != message { status = message }
                try await Task.sleep(for: .milliseconds(50))
                continue
            }

            backgroundSince = nil
            let preferredID = preferredGameWindowID
            let runStory = storyActive
            let runTeleport = quickTeleportActive
            let runMapMask = mapMaskActive
            let runSkillCooldown = skillCooldownActive
            let runAutoEat = autoEatActive
            let runRewards = rewardCaptureActive
            let picking = isAutoPicking
            let pickKey = autoPickKey
            let controllerPick = controllerPickEnabled
            // 与当前截图流使用同一个输入版本。切换后 isCurrent 会丢弃旧帧并重置剧情状态。
            story.controllerModeEnabled = controllerMode.enabled
            let inputRevision = controllerRevision
            if (picking || runStory || runTeleport || runAutoEat), !CGPreflightPostEventAccess() { try requireInputAccess() }
            let isCurrent: @MainActor () -> Bool = {
                !Task.isCancelled && PlayCoverGame.isForeground(app) && self.preferredGameWindowID == preferredID
                    && self.autoPickKey == pickKey && self.controllerRevision == inputRevision
                    && self.storyActive == runStory
                    && self.isAutoPicking == picking && self.quickTeleportActive == runTeleport
                    && self.mapMaskActive == runMapMask && self.skillCooldownActive == runSkillCooldown
                    && self.autoEatActive == runAutoEat && self.rewardCaptureActive == runRewards
                    && self.hasRealtimeTriggers && self.operation == nil && !self.maps.isRecording
            }
            do {
                let cached = cachedGameCaptureSource(in: app)
                let previousID = preferredID ?? cached?.windowID
                // 手柄拾取依赖 X 与同行名称的相对位置，切换全屏或缩放时也要重新取帧。
                let trackController = picking && controllerPick
                let trackSize = runStory || runTeleport || runMapMask || runSkillCooldown || runAutoEat || runRewards || trackController
                let sizeBeforeLookup = trackSize ? previousID.flatMap {
                    PlayCoverGame.windowSize($0, processID: app.processIdentifier)
                } : nil
                let source: PlayCoverGame.WindowSource?
                if runStory || runRewards {
                    // 台前调度的缩略窗会沿用同一个窗口 ID。每次回到前台都重新读取尺寸。
                    source = try await PlayCoverGame.findWindow(processID: app.processIdentifier, windowID: preferredID)
                } else if runTeleport || runMapMask || runSkillCooldown || trackController {
                    source = try await refreshGameCaptureSource(in: app)
                } else if let cached {
                    source = cached
                } else {
                    source = try await refreshGameCaptureSource(in: app)
                }
                try Task.checkCancellation()
                guard isCurrent() else { continue }
                guard let source else { throw PlayCoverGame.CaptureUnavailable() }

                let captureWindowSize: CGSize?
                if runStory {
                    _ = try AutoStoryVision.recognitionSize(width: Int(source.width.rounded()), height: Int(source.height.rounded()))
                }
                if trackSize {
                    guard let size = PlayCoverGame.windowSize(source.windowID, processID: app.processIdentifier),
                          previousID != source.windowID || sizeBeforeLookup == size else {
                        throw PlayCoverGame.CaptureUnavailable()
                    }
                    captureWindowSize = size
                } else {
                    captureWindowSize = nil
                }
                if runStory {
                    status = "自动剧情已就绪，等待识别对话。"
                    storyLogger.notice("自动剧情已接入实时取帧，窗口 \(source.windowID)，与拾取共用 \(picking)。")
                } else if runTeleport, !picking {
                    status = "快速传送已就绪，等待大地图中的传送点。"
                } else if runMapMask, !picking {
                    status = "地图遮罩已就绪，等待识别地图。"
                } else if runSkillCooldown, !picking {
                    status = "冷却提示已就绪，等待识别单人四角色队伍。"
                } else if runAutoEat, !picking {
                    status = "自动吃药已就绪，等待检测红血或复活图标。"
                }
                let teleportGame = runTeleport ? MapGameSession(app: app, source: source) : nil
                gameCaptureSource = (source, preferredID)
                updateStoryAudio()

                // 这里只在取帧监视和单帧回退时检查，拾取的每帧处理仍走原有热路径。
                let sourceIsCurrent: @MainActor () -> Bool = {
                    guard let size = PlayCoverGame.windowSize(source.windowID, processID: app.processIdentifier) else { return false }
                    return captureWindowSize.map { $0 == size } ?? true
                }

                func submitOverlays(_ image: CGImage, surfaceContent: CGRect?, displayedAt: ContinuousClock.Instant,
                                    repeated: Bool, streamGeneration: UInt64?, canObserve: @escaping @MainActor () -> Bool) {
                    let isValid: @MainActor () -> Bool = { canObserve() && sourceIsCurrent() }
                    if runSkillCooldown {
                        skillCooldown.submit(image, surfaceContent: surfaceContent, at: displayedAt,
                                             repeated: repeated, app: app, windowID: source.windowID,
                                             isCurrent: isValid, onCoOp: {
                            self.setSkillCooldownEnabled(false)
                            self.presentMessage("检测到联机状态，已关闭冷却提示。")
                        })
                    }
                    if runMapMask, let captureWindowSize {
                        mapMask.submit(image, surfaceContent: surfaceContent, at: displayedAt,
                                       repeated: repeated, streamGeneration: streamGeneration,
                                       app: app, windowID: source.windowID, windowSize: captureWindowSize, isCurrent: isValid)
                    }
                }

                // 每次重新获取游戏窗口都重新确认物品，防止复用失焦前的提示。
                var controllerTracker = ControllerPickTracker()
                func consume(_ image: CGImage, capturedAt: ContinuousClock.Instant,
                             at displayedAt: ContinuousClock.Instant, maxAge: Duration,
                             pixels: PickFramePixels? = nil,
                             canConsume: @escaping @MainActor () -> Bool) async throws {
                    // 只在用户明确启用时观察当前游戏。奖励识别不延迟本帧的按键决策。
                    if runRewards, source.target.isGame, source.windowID == preferredID {
                        debugCapture.inspect(image, directory: debugScreenshots.customDirectories[.reward],
                                             valid: { isCurrent() && sourceIsCurrent() }) {
                            [weak self] message in self?.status = message
                        }
                    }
                    if let teleportGame {
                        do {
                            let inMap = try await quickTeleport.process(image, displayedAt: displayedAt, maxAge: maxAge,
                                                                        game: teleportGame, app: app, isCurrent: {
                                canConsume() && self.quickTeleportCanInput
                            }, windowSizeIsCurrent: sourceIsCurrent, report: {
                                if canConsume() { self.status = $0 }
                            })
                            if inMap { return }
                        } catch {
                            try Task.checkCancellation()
                            quickTeleport.reset(retryAfter: .seconds(1))
                            if canConsume(), self.quickTeleportCanInput, teleportIssue != error.localizedDescription {
                                teleportIssue = error.localizedDescription
                                self.status = "快速传送暂时无法运行：\(error.localizedDescription)"
                                teleportLogger.error("\(error.localizedDescription, privacy: .public)")
                            }
                        }
                    }
                    func storyOwnsFrame() async throws -> Bool {
                        do {
                            return try await story.process(image, displayedAt: displayedAt, maxAge: maxAge, source: source,
                                                           app: app, windowSize: captureWindowSize,
                                                           key: pickKey, keyCode: autoPickKeyCode,
                                                           isCurrent: canConsume, report: { message in
                                                               if self.status != message { self.status = message }
                                                           }, receivedFrame: {
                                                               if storyCaptureIssue != nil {
                                                                   storyCaptureIssue = nil
                                                                   self.status = "自动剧情已就绪，等待识别对话。"
                                                               }
                                                           })
                        } catch {
                            try Task.checkCancellation()
                            if canConsume() { showStoryCaptureIssue(error.localizedDescription) }
                            return true
                        }
                    }

                    // 静止样本可补判一次过期或未就绪的识别，但同一个采集样本最多发送一次交互。
                    let shouldReadPick = isAutoPicking && capturedAt != lastPickedCapture
                    let pickMaxAge = runTeleport && !runStory ? min(maxAge, .milliseconds(150)) : maxAge
                    let previousInput = lastInput
                    let ocrEngine = pickOCREngine
                    let canPick: @MainActor () -> Bool = {
                        canConsume() && self.isAutoPicking && self.pickOCREngine == ocrEngine
                    }
                    let prepared: PickFrameRecognition?
                    if !controllerPick && runStory && shouldReadPick && teleportGame == nil && story.canPreparePickConcurrently {
                        // 同帧只并行做识别。名单判断和输入必须等剧情确认让出画面。
                        async let earlyPick = prepareAutoPickFrame(image, pixels: pixels, displayedAt: displayedAt,
                                                                   maxAge: pickMaxAge, lastInput: previousInput,
                                                                   pickKey: pickKey, ocrEngine: ocrEngine, isCurrent: canPick)
                        if try await storyOwnsFrame() {
                            _ = try? await earlyPick
                            pickNameFallback = .init()
                            return
                        }
                        prepared = try await earlyPick
                    } else {
                        if runStory, try await storyOwnsFrame() {
                            pickNameFallback = .init()
                            controllerTracker = ControllerPickTracker()
                            return
                        }
                        // 手柄图标走彩色识别。没有目标时不回退 F 键，也不对游戏发送鼠标滚轮。
                        if controllerPick, shouldReadPick, PlayCoverGame.gameBundleIDs.contains(app.bundleIdentifier ?? ""),
                           controllerTracker.shouldCheck(at: capturedAt, lastInput: previousInput) {
                            let candidate = try await controllerCandidate(in: image)
                            guard canPick() else { return }
                            let fresh = ContinuousClock.now - displayedAt <= min(pickMaxAge, .milliseconds(200))
                            let action = controllerTracker.action(for: candidate, at: capturedAt, fresh: fresh)
                            if let candidate, action == .press || action == .retry {
                                guard sourceIsCurrent() else { return }
                                let retry = action == .retry
                                guard let key = try await PlayCoverGame.tapControllerPick(in: app, layout: controllerLayout, retry: retry) else {
                                    status = "手柄拾取：等待松开拾取键或组合键。"
                                    return
                                }
                                let released = ContinuousClock.now
                                controllerTracker.didSend(candidate, retry: retry, released: released)
                                lastInput = released
                                lastPickedCapture = capturedAt
                                interactionCount += 1
                                status = "「\(candidate.name)」\(retry ? "重试" : "已发")键盘 \(key)（手柄 X）"
                                Self.pickLogger.notice("手柄 X 已发键盘 \(key, privacy: .public)，重试 \(retry)，帧到松键 \(Self.milliseconds(released - displayedAt)) ms")
                                return
                            }
                            if !fresh {
                                status = "手柄拾取：画面已过期，等待新帧。"
                            } else if action == .unchanged {
                                status = "\(pickPromptLabel) 提示仍在，已放慢重试。"
                            } else if candidate == nil {
                                status = lastPickDecision
                            } else if !controllerTracker.awaitingResponse {
                                status = "手柄拾取：等待新画面复核。"
                            }
                        }
                        prepared = shouldReadPick && !controllerPick ? try await prepareAutoPickFrame(image, pixels: pixels, displayedAt: displayedAt,
                            maxAge: pickMaxAge, lastInput: previousInput, pickKey: pickKey,
                            ocrEngine: ocrEngine, isCurrent: canPick) : nil
                    }
                    if let prepared {
                        lastInput = try await processAutoPickFrame(image, prepared: prepared, displayedAt: displayedAt,
                                                                   maxAge: pickMaxAge, lastInput: previousInput,
                                                                   pickKey: pickKey, ocrEngine: ocrEngine, in: app, isCurrent: canPick)
                        if lastInput != previousInput {
                            lastPickedCapture = capturedAt
                            return
                        }
                    }
                    if runAutoEat {
                        do {
                            try await autoEat.process(image, displayedAt: displayedAt, maxAge: maxAge,
                                                      checkInterval: .milliseconds(self.autoEatSettings[.check]),
                                                      eatInterval: .milliseconds(self.autoEatSettings[.eat]),
                                                      isCurrent: { canConsume() && self.autoEatActive && sourceIsCurrent() }) {
                                try await PlayCoverGame.tap(kVK_ANSI_Z, in: app, holdDuration: .milliseconds(30))
                                self.notifications.post("autoeat.info", "自动吃药已发送便携营养袋按键")
                            }
                        } catch {
                            try Task.checkCancellation()
                            if canConsume() { self.status = "自动吃药暂时无法运行：\(error.localizedDescription)" }
                        }
                    }
                }

                func observeOverlays(_ frame: PickFrameStream.Frame, _ canObserve: @escaping @MainActor () -> Bool) {
                    submitOverlays(frame.windowImage, surfaceContent: frame.surfaceContent, displayedAt: frame.displayedAt,
                                   repeated: frame.repeated, streamGeneration: frame.generation, canObserve: canObserve)
                }

                while isCurrent(), sourceIsCurrent() {
                    defer {
                        if runMapMask { mapMask.reset(captureChanged: true) }
                    }
                    let frameRateRevision = pickFrameRateRevision
                    let rewardsOnly = runRewards && !picking && !runStory && !runTeleport && !runMapMask && !runSkillCooldown && !runAutoEat
                    // 只在地图独占截图流时降低采集帧率，不改变拾取、剧情和冷却的响应速度。
                    let mapOnly = runMapMask && !picking && !runStory && !runTeleport && !runSkillCooldown && !runAutoEat && !runRewards
                    let lightCapture = mapOnly && self.mapMask.lowLoad
                    let framesPerSecond = Int32(rewardsOnly ? 2 : picking ? pickFrameRate : (runSkillCooldown ? 30 : lightCapture ? 12 : 20))
                    // 单独结束旧捕获流，让窗口、识别进程和各触发器的状态留在本轮。
                    let isCaptureCurrent: @MainActor () -> Bool = {
                        isCurrent() && (!picking || self.pickFrameRateRevision == frameRateRevision)
                            && (!mapOnly || self.mapMask.lowLoad == lightCapture)
                    }
                    do {
                        try await PickFrameStream.run(source: source, isCurrent: isCaptureCurrent, sourceIsCurrent: sourceIsCurrent,
                                                      framesPerSecond: framesPerSecond,
                                                      maximumSize: CGSize(width: picking ? 3888 : 1920, height: 1080),
                                                      capturesFullWindow: runMapMask || runSkillCooldown,
                                                      observe: runSkillCooldown || runMapMask ? observeOverlays : nil) { frame, canConsume in
                            try await consume(frame.image, capturedAt: frame.capturedAt, at: frame.displayedAt,
                                              maxAge: .milliseconds(runStory || runTeleport ? 200 : 150),
                                              pixels: frame.pixels,
                                              canConsume: canConsume)
                        }
                        if isCaptureCurrent() { break }
                    } catch is PickFrameStream.Unavailable {
                        // 回退期间保留触发器状态；移动中也必须继续复查，不能把拾取绑定到松键。
                        if runMapMask { mapMask.reset(captureChanged: true) }
                        let deadline = ContinuousClock.now + .seconds(2)
                        while isCaptureCurrent(), sourceIsCurrent(), ContinuousClock.now < deadline {
                            let started = ContinuousClock.now
                            let image = try await PlayCoverGame.capture(source: source)
                            let canUseScreenshot: @MainActor () -> Bool = { isCaptureCurrent() && sourceIsCurrent() }
                            guard canUseScreenshot() else { break }
                            submitOverlays(image, surfaceContent: nil, displayedAt: started, repeated: false,
                                           streamGeneration: nil, canObserve: canUseScreenshot)
                            let previous = lastInput
                            try await consume(image, capturedAt: started, at: started, maxAge: .milliseconds(750),
                                              canConsume: canUseScreenshot)
                            let remaining = previous == lastInput ? .milliseconds(rewardsOnly ? 800 : triggerInterval) - (ContinuousClock.now - started)
                                : .milliseconds(10)
                            let wait = min(remaining, deadline - ContinuousClock.now)
                            if wait > .zero { try await Task.sleep(for: wait) }
                        }
                    }
                }
            } catch let error as AutoStoryVision.UnsupportedFrameSize {
                showStoryCaptureIssue(error.localizedDescription)
                gameCaptureSource = nil
                try await Task.sleep(for: .milliseconds(250))
            } catch let error as PickPromptRecognizer.UnsupportedFrameSize {
                status = "\(error.localizedDescription) 正在重新查找原神窗口。"
                try await Task.sleep(for: .milliseconds(100))
            } catch is PlayCoverGame.CaptureUnavailable {
                status = "正在等待游戏画面。请还原原神窗口。"
                try await Task.sleep(for: .milliseconds(250))
            }
            story.reset()
            quickTeleport.reset()
            mapMask.reset()
            skillCooldown.reset()
            autoEat.reset()
            gameCaptureSource = nil
        }
    }

    /// 读取本帧的提示和必要的名称，剧情与拾取互斥的决定由调用方做出。
    private func prepareAutoPickFrame(_ image: CGImage, pixels: PickFramePixels?,
                                      displayedAt: ContinuousClock.Instant, maxAge: Duration,
                                      lastInput: ContinuousClock.Instant?, pickKey: String, ocrEngine: PickOCREngine,
                                      isCurrent: @MainActor () -> Bool) async throws -> PickFrameRecognition? {
        try Task.checkCancellation()
        let sinceLastInput = lastInput.map { displayedAt - $0 }
        // 流可能在按键期间收到帧，松开后的 10 ms 内仍跳过这些画面。
        if let sinceLastInput, sinceLastInput < .milliseconds(10) { return nil }
        guard isCurrent(), ContinuousClock.now - displayedAt <= maxAge else { return nil }
        let started = ContinuousClock.now
        let filter = nameFilter
        let transitionAge = pickTransitionSince.map { displayedAt - $0 }
        let transitionWaitExpired = PickFrameRunner.transitionWaitExpired(transitionAge)
        let match = try await detectPrompt(in: image, pixels: pixels, pickKey: pickKey, started: displayedAt,
                                           needsName: filter.decisionWithoutName(isExcludedIcon: false) == nil,
                                           needsExcludedName: filter.decisionWithoutName(isExcludedIcon: true) == nil,
                                           transitionWaitExpired: transitionWaitExpired, ocrEngine: ocrEngine)
        return PickFrameRecognition(prompt: match, started: started, finished: .now, transitionAge: transitionAge)
    }

    /// 剧情放行后，按名单和当前帧有效期检查，再投递一次输入。
    private func processAutoPickFrame(_ image: CGImage, prepared: PickFrameRecognition,
                                      displayedAt: ContinuousClock.Instant, maxAge: Duration,
                                      lastInput: ContinuousClock.Instant?, pickKey: String, ocrEngine: PickOCREngine,
                                      in app: NSRunningApplication,
                                      isCurrent: @MainActor () -> Bool) async throws -> ContinuousClock.Instant? {
        guard isCurrent(), ContinuousClock.now - displayedAt <= maxAge else { return lastInput }
        let match = prepared.prompt
        let transitionAge = prepared.transitionAge

        if match.isTransitioning {
            if pickTransitionSince == nil { pickTransitionSince = displayedAt }
        } else {
            pickTransitionSince = nil
        }
        guard match.detected else {
            pickNameFallback = .init()
            if match.requiresScroll, canScrollPickList() {
                lastPickScroll = .now
                do {
                    try await PlayCoverGame.scroll(lines: -2, in: app)
                    status = "拾取列表较长，正在向下滚动。"
                } catch {
                    try Task.checkCancellation()
                    if isCurrent() { status = "滚动拾取列表失败：\(error.localizedDescription)" }
                }
            } else {
                status = "自动拾取运行中，等待 \(pickKey) 提示。"
            }
            return lastInput
        }

        if match.isLKeyPresent {
            pickNameFallback = .init()
            status = "检测到 L 键提示，跳过本次交互。"
            return lastInput
        }

        if match.isTransitioning && !PickFrameRunner.transitionWaitExpired(transitionAge) {
            pickNameFallback = .init()
            status = "拾取列表正在变化，等待下一帧。"
            return lastInput
        }

        let prefetchedName: ItemNameResult?
        if ocrEngine == .automatic, match.text.isEmpty,
           nameFilter.decisionWithoutName(isExcludedIcon: match.isExcludedIcon) == nil {
            if match.nameAttempted == true, let sample = ItemNameRecognizer.prepare(in: image, prompt: match) {
                if let observation = pickNameObservation, observation.key == sample.key,
                   ContinuousClock.now - observation.finishedAt <= .milliseconds(200) {
                    prefetchedName = observation.result
                } else {
                    let waitForCurrentResult = pickNameFallback.shouldWaitForCurrentResult(match, at: displayedAt)
                    guard pickNameBackgroundTask == nil, pickNameFallback.shouldRecognize(match, at: displayedAt) else {
                        return lastInput
                    }
                    if !waitForCurrentResult {
                        recognizePickNameInBackground(sample, pickKey: pickKey)
                        return lastInput
                    }
                    prefetchedName = nil
                }
            } else {
                guard pickNameFallback.shouldRecognize(match, at: displayedAt) else { return lastInput }
                prefetchedName = nil
            }
        } else {
            pickNameFallback = .init()
            prefetchedName = nil
        }

        let decision = try await evaluatePick(match: match, in: image, pickKey: pickKey, ocrEngine: ocrEngine,
                                              retryPaddle: match.nameAttempted != true, prefetchedName: prefetchedName)
        guard isCurrent() else { return lastInput }
        guard decision.shouldPick else {
            status = decision.reason
            return lastInput
        }

        do {
            let sent = try await PickFrameRunner.run(prompt: match,
                                                     transitionAge: transitionAge, isForeground: {
                isCurrent() && ContinuousClock.now - displayedAt <= maxAge
            }) {
                try await PlayCoverGame.tap(autoPickKeyCode, in: app, holdDuration: .milliseconds(10)) { downAt in
                    Self.pickLogger.debug("\(pickKey, privacy: .public) 已发送 · 帧到键 \(Self.milliseconds(downAt - displayedAt)) ms · 请求 \(Self.milliseconds(prepared.finished - prepared.started)) ms · 返回到键 \(Self.milliseconds(downAt - prepared.finished)) ms · 名称引擎 \(match.nameEngine ?? "", privacy: .public)")
                }
            }
            if sent {
                pickTransitionSince = nil
                pickNameFallback = .init()
                interactionCount += 1
                status = "自动拾取运行中，已发送 \(interactionCount) 次交互。"
                return .now
            }
            if isCurrent() { status = "本帧识别耗时较长，等待新画面。" }
        } catch {
            try Task.checkCancellation()
            if isCurrent() { throw error }
        }
        return lastInput
    }

    /// Vision 可以比几帧画面更慢，后台任务只交回识别结果，下一帧复核像素后再按名单处理。
    private func recognizePickNameInBackground(_ sample: ItemNameRecognizer.Sample, pickKey: String) {
        pickNameBackgroundTask = Task { [weak self, itemNameRecognizer] in
            defer { self?.pickNameBackgroundTask = nil }
            let started = ContinuousClock.now
            guard let result = try? await itemNameRecognizer.recognize(sample), !Task.isCancelled else { return }
            let finished = ContinuousClock.now
            self?.pickNameObservation = PickNameObservation(key: sample.key, result: result, finishedAt: finished)
            let elapsed = Self.milliseconds(finished - started)
            if elapsed >= 25 {
                Self.pickLogger.debug("\(pickKey, privacy: .public) 后台 Vision 名称识别 \(elapsed) ms")
            }
        }
    }

    /// 滚动图标只在本帧没有提示时生效，并限制为每 250 ms 最多一次。
    private func canScrollPickList() -> Bool {
        guard let lastPickScroll else { return true }
        return ContinuousClock.now - lastPickScroll >= .milliseconds(250)
    }

    private var autoPickKeyCode: Int {
        switch autoPickKey {
        case "E": return kVK_ANSI_E
        case "G": return kVK_ANSI_G
        default: return kVK_ANSI_F
        }
    }

    /// 后台检测原神进程与窗口，避免任务启动后才迟到发现游戏不可用。
    private func startGameAvailabilityMonitor() {
        gameAvailabilityTask?.cancel()
        gameAvailabilityTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshGameAvailability()
                try? await Task.sleep(for: .milliseconds(750))
            }
        }
    }

    /// 只允许挂接原神，手动选择其他程序做截图测试时绝不覆盖其窗口。
    private var statusOverlayTarget: PlayCoverGame.WindowTarget? {
        guard gameAvailability == .ready, let source = gameCaptureSource?.window,
              maskWindow.shouldTrack(gameWindow: source.target.isGame && captureConnection?.window.isGame != false,
                                     connected: captureStarted,
                                     running: (realtimeTask?.isCancelled == false && hasRealtimeTriggers)
                                         || operation != nil || maps.isRecording) else { return nil }
        return source.target
    }

    /// 根据实际运行中的任务生成一行摘要，避免把已设置但尚未启动的功能标为运行中。
    private var maskStatusTitle: String {
        var items: [String] = []
        if tcgRunning { items.append("七圣召唤") }
        else if redemption.running { items.append("兑换码") }
        else if musicMode != nil { items.append("千音雅集") }
        else if autoFightRunning { items.append("自动战斗") }
        else if let macro = keyMacros.active { items.append("按键宏 · \(macro.title)") }
        else if maps.isRecording { items.append("路线录制") }
        else if oneDragon.running { items.append("一条龙 · " + oneDragon.message) }
        else if operation != nil { items.append("任务执行中") }
        else if realtimeTask?.isCancelled == false {
            if isAutoPicking { items.append("拾取发键 \(interactionCount) 次") }
            if storyActive { items.append(storySettings.enabled(.hangout) ? "剧情与邀约" : "剧情") }
            if quickTeleportActive { items.append("传送") }
            if mapMaskActive { items.append("地图") }
            if skillCooldownActive { items.append("冷却") }
            if autoEatActive { items.append("吃药") }
            if rewardCaptureActive { items.append("奖励截图") }
        }
        return "BetterFI  ·  " + (items.isEmpty ? "截图器已连接" : items.joined(separator: "  ·  "))
    }

    /// 无实时触发时也显示截图器状态。切出游戏、最小化或切换空间时及时收起。
    private func syncStatusOverlay() {
        guard statusOverlayTarget != nil else {
            statusOverlayTask?.cancel()
            statusOverlayTask = nil
            statusOverlay.hide()
            return
        }
        refreshStatusOverlay()
        guard statusOverlayTask == nil else { return }
        statusOverlayTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                guard let self else { return }
                self.refreshStatusOverlay()
            }
        }
    }

    /// 使用最新的屏幕坐标，核对窗口所有者与前台进程，禁止沿用旧窗口的位置。
    private func refreshStatusOverlay() {
        guard let target = statusOverlayTarget,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processID,
              let bounds = PlayCoverGame.windowBounds(target.id, processID: target.processID, requireOnscreen: true) else {
            statusOverlay.hide()
            return
        }
        statusOverlay.render(status: maskWindow[.status] ? maskStatusTitle : nil,
                             logs: maskWindow[.log] ? statusLog.lines : [], bounds: bounds)
    }

    private func refreshGameAvailability() async {
        defer { syncStatusOverlay() }
        guard let app = realtimeApplication else {
            statusLog = GameStatusLog()
            hasGame = false
            gameAvailability = .notRunning
            gameCaptureSource = nil
            updateStoryAudio()
            return
        }
        hasGame = true
        updateStoryAudio()
        // ScreenCaptureKit 枚举窗口也会请求录屏权限。后台轮询只做静默预检，避免每 750 ms 再次弹窗。
        guard CGPreflightScreenCaptureAccess() else {
            gameAvailability = .screenAccessRequired
            gameCaptureSource = nil
            if isAutoPicking { autoPickRestorePending = true }
            realtimeTask?.cancel()
            return
        }
        if realtimeTask != nil, cachedGameCaptureSource(in: app) != nil {
            gameAvailability = .ready
        } else {
            do {
                let source = try await refreshGameCaptureSource(in: app)
                gameAvailability = source == nil ? .windowUnavailable : .ready
            } catch {
                gameCaptureSource = nil
                gameAvailability = .windowUnavailable
            }
        }
        resumeRealtimeIfReady()
    }

    private func resumeRealtimeIfReady() {
        guard !gameEntryState.pausesRealtime, operation == nil, !maps.isRecording, let app = realtimeApplication else { return }
        let wantsPick = autoPickEnabled && autoPickRestorePending && gameAvailability == .ready
        let wantsTeleport = quickTeleportActive && gameAvailability == .ready
        let wantsMapMask = mapMaskActive && gameAvailability == .ready
        let wantsSkillCooldown = skillCooldownActive && gameAvailability == .ready
        let wantsAutoEat = autoEatActive && gameAvailability == .ready
        guard storyActive || wantsPick || wantsTeleport || wantsMapMask || wantsSkillCooldown
                || wantsAutoEat || (rewardCaptureActive && gameAvailability == .ready) else { return }
        if let realtimeTask {
            if wantsPick, !realtimeTask.isCancelled {
                isAutoPicking = true
                autoPickRestorePending = false
            }
            return
        }
        startRealtime(in: app)
    }

    /// 诊断独立取音。正常语音等待只在剧情触发已启用时采样。
    private func updateStoryAudio() {
        // macOS 14.0–14.1 的取音回退路径也需要通过 ScreenCaptureKit 枚举应用。
        if #unavailable(macOS 14.2) {
            guard CGPreflightScreenCaptureAccess() else {
                storyAudio.stop()
                return
            }
        }
        let diagnostics = storySettings.enabled(.diagnostics)
        let waiting = storyActive && !gameEntryState.pausesRealtime && operation == nil && storySettings.enabled(.waitForVoice)
            && storySettings.duration(.voiceTimeout) > .zero
        let processID = diagnostics || waiting ? realtimeApplication?.processIdentifier : nil
        storyAudio.reconcile(processID: processID, diagnostics: diagnostics)
    }

    /// 自动查找并连接原神主窗口。
    func startCapture() {
        guard canStartCapture else { return }
        if autoEnterGameEnabled {
            if let reason = startGameEntry(fromCapture: true) { showToast(reason) }
            return
        }
        dismissToast()
        if let app = PlayCoverGame.running {
            connectCapture(in: app)
            return
        }
        guard linkedStartEnabled,
              let applicationURL = selectedGenshinApplicationURL else {
            hasGame = false
            showCaptureStartWarning()
            return
        }
        launchGenshinAndStartCapture(at: applicationURL)
    }

    private func connectCapture(in app: NSRunningApplication) {
        run(in: app, allowWhilePicking: true) { app in
            try self.requireScreenAccess()
            let source = try await PlayCoverGame.findWindow(processID: app.processIdentifier)
            try Task.checkCancellation()
            guard let source, !app.isTerminated else {
                self.hasGame = !app.isTerminated
                self.showCaptureStartWarning()
                return
            }
            try await self.connectCapture(to: source, app: app)
        }
    }

    /// 启动所选应用后等待进程和可捕获窗口，再完成截图器连接。
    private func launchGenshinAndStartCapture(at applicationURL: URL) {
        runExclusive {
            let app = try await self.launchGenshin(at: applicationURL)
            try self.requireScreenAccess()
            let source = try await self.waitForCaptureWindow(processID: app.processIdentifier)
            try await self.connectCapture(to: source, app: app)
        }
    }

    /// 只对本次联动启动的新进程应用窗口偏好，已有游戏会话保持原样。
    private func launchGenshin(at applicationURL: URL) async throws -> NSRunningApplication {
        hasGame = false
        status = "正在启动原神…"
        let app = try await PlayCoverGame.launch(at: applicationURL)
        let notice = await GameLaunchSettings.apply(to: app)
        try Task.checkCancellation()
        if let notice { showToast(notice) }
        hasGame = true
        status = "原神已启动，正在等待游戏窗口…"
        return app
    }

    /// 首页的单次执行按钮不改变“同时启动原神”和“自动进入游戏”偏好。
    func enterGameNow() {
        if let reason = startGameEntry() { showToast(reason) }
    }

    /// 只取消进门任务，不退出原神或改变用户的实时功能偏好。
    func stopGameEntry() {
        if gameEntryState.active { operation?.cancel() }
    }

    /// 截图器按联动开关决定是否启动原神，单次请求则可以直接启动本机已选游戏。
    private func startGameEntry(fromCapture: Bool = false, external: Bool = false) -> String? {
        if let reason = musicStartBlockReason { return reason }
        guard captureConnection?.window.isGame != false else { return "请先断开非原神窗口的截图器。" }
        let running = realtimeApplication
        let url = selectedGenshinApplicationURL
        if running == nil {
            if fromCapture && !linkedStartEnabled { return "请先打开原神，或勾选“同时启动原神”。" }
            guard let url, let identifier = PlayCoverGame.gameIdentifier(at: url) else {
                return "请先在首页检测或选择 PlayCover 安装的原神应用。"
            }
            if let connection = captureConnection, connection.app.bundleIdentifier != identifier {
                return "所选应用与原截图器连接的游戏版本不同，请先停止截图器。"
            }
        }
        // 外部请求不代替用户申请系统权限，也不使用客户端提供的路径。
        if external, let reason = externalPermissionError { return reason }
        // 在开始连接前清理上一次错误，保留本次窗口布局调整给出的提示。
        dismissToast()
        gameEntryState = .starting
        runExclusive(onFinish: {
            if self.gameEntryState.active {
                self.gameEntryState = Task.isCancelled ? .stopped : .failed
                if !Task.isCancelled { self.showToast(self.status) }
            }
            self.gameEntryResult = self.status
        }) {
            if external {
                if let reason = self.externalPermissionError { throw PlayCoverGame.failure(reason) }
            } else {
                try self.requireScreenAccess()
                try self.requireInputAccess()
            }
            let app: NSRunningApplication
            if let running { app = running }
            else if let url { app = try await self.launchGenshin(at: url) }
            else { throw PlayCoverGame.failure(Self.genshinDetectionWarningText) }

            self.gameEntryState = .waiting
            self.status = "正在等待原神窗口…"
            let source = try await self.waitForCaptureWindow(processID: app.processIdentifier,
                                                             windowID: self.preferredGameWindowID)
            try Task.checkCancellation()
            let result = try await GameEntryTask.run(in: app, source: source) { state, message in
                self.gameEntryState = state
                self.status = message
            }
            try Task.checkCancellation()
            guard result == .ready else {
                self.gameEntryState = .manual
                self.showToast("请手动处理登录、验证或确认提示，再点“立即进入游戏”。")
                return
            }
            // 单次进入只复原原有触发器，首页启动截图器才启用配置中的全部触发器。
            try await self.connectCapture(to: source, app: app, startTriggers: fromCapture)
            self.gameEntryState = .ready
            self.status = "已进入原神大世界，截图器已连接。如需手柄，请在原神「设置 → 控制」中手动开启。"
        }
        return nil
    }

    private var selectedGenshinApplicationURL: URL? {
        guard !genshinInstallPath.isEmpty else { return nil }
        let url = URL(fileURLWithPath: genshinInstallPath)
        guard url.pathExtension.lowercased() == "app",
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// 启动后游戏窗口可能比进程更晚出现，最多等待 30 秒。
    private func waitForCaptureWindow(processID: pid_t, windowID: CGWindowID? = nil) async throws -> PlayCoverGame.WindowSource {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        var lastError: (any Error)?
        while clock.now < deadline {
            try Task.checkCancellation()
            do {
                if let source = try await PlayCoverGame.findWindow(processID: processID, windowID: windowID) { return source }
            } catch {
                lastError = error
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        if let lastError { throw lastError }
        throw PlayCoverGame.failure("已启动原神，但未检测到可捕获的游戏窗口。请还原游戏窗口后重试。")
    }

    /// 每次启动失败都重新开始 Toast 的显示时间。
    private func showCaptureStartWarning() {
        showToast(Self.captureStartWarningText)
    }

    private func showToast(_ message: String) {
        status = message
        toast = Toast(message: message)
    }

    func dismissToast() { toast = nil }

    /// 向主窗口展示简短提示，供仅完成界面、尚未接入后端能力的入口反馈状态。
    func presentMessage(_ message: String) {
        showToast(message)
    }

    /// 手动选窗按窗口 ID 验证并连接，即使自动找窗未通过尺寸或应用匹配也可使用。
    func startCapture(in target: PlayCoverGame.WindowTarget) async throws {
        try requireScreenAccess()
        guard let app = NSRunningApplication(processIdentifier: target.processID),
              let source = try await PlayCoverGame.findWindow(processID: target.processID, windowID: target.id) else {
            throw PlayCoverGame.failure("所选窗口已不可用，请还原窗口或重新选择。")
        }
        try await connectCapture(to: source, app: app, manual: true)
    }

    /// 先验证目标能输出画面，再更新运行状态和后续任务共用的目标。
    private func connectCapture(to source: PlayCoverGame.WindowSource, app: NSRunningApplication,
                                manual: Bool = false, startTriggers: Bool = true) async throws {
        try Task.checkCancellation()
        let image = try await source.screenshot()
        try Task.checkCancellation()
        guard !app.isTerminated else { throw PlayCoverGame.failure("所选窗口的应用已退出。") }
        if manual, !canStartCapture {
            throw PlayCoverGame.failure("请先停止当前截图器或任务，再连接所选窗口。")
        }
        debugCapture.cancel()
        captureConnection = (source.target, app)
        gameCaptureSource = (source, preferredGameWindowID)
        statusLog = GameStatusLog()
        gameAvailability = .ready
        if !gameEntryState.active { gameEntryState = .idle }
        if startTriggers {
            rewardCaptureRequested = source.target.isGame && debugScreenshots.savesRewards
            storyRunRequested = source.target.isGame
            quickTeleportRunRequested = source.target.isGame && quickTeleportSettings.enabled
            mapMaskRunRequested = source.target.isGame && mapMask.enabled
            skillCooldownRunRequested = source.target.isGame && skillCooldownSettings.enabled
            autoEatRunRequested = source.target.isGame && autoEatSettings.enabled
        }
        if manual { dismissToast() }
        hasGame = true
        frame = image
        let name = source.target.title.isEmpty ? source.target.applicationName : source.target.title
        status = "已连接「\(name)」，捕获尺寸 \(image.width) × \(image.height)。"
        syncStatusOverlay()
        updateStoryAudio()
        resumeRealtimeIfReady()
    }

    /// 停止当前任务并解除截图器绑定。
    func stopCapture() {
        cancel()
        if !gameEntryState.active { gameEntryState = .idle }
        dismissToast()
        captureConnection = nil
        gameCaptureSource = nil
        updateStoryAudio()
        hasGame = PlayCoverGame.running != nil
        status = "截图器已停止。"
        statusLog = GameStatusLog()
        syncStatusOverlay()
    }

    func testMapKey() {
        run { app in
            try self.requireInputAccess()
            try await self.prepareInput(in: app)
            try await PlayCoverGame.tap(kVK_ANSI_M, in: app)
            self.status = "已向游戏发送 M。请确认地图是否打开或关闭。"
        }
    }

    func inspectPrompt() {
        run { app in
            try self.requireScreenAccess()
            if self.controllerPickEnabled {
                let image = try await self.captureGameFrame(in: app)
                self.frame = image
                _ = try await self.controllerCandidate(in: image)
                self.status = self.lastPickDecision
                return
            }
            let ocrEngine = self.pickOCREngine
            let match = try await self.capturePrompt(in: app, ocrEngine: ocrEngine)
            let score = match.score.formatted(.percent.precision(.fractionLength(0)))
            guard match.detected else {
                self.status = "未识别到 \(self.autoPickKey) 提示（最高匹配度 \(score)）。"
                return
            }
            if let decision = self.nameFilter.decisionWithoutName(isExcludedIcon: match.isExcludedIcon), !decision.shouldPick {
                self.lastItemName = ""
                self.lastPickDecision = decision.reason
                self.status = "识别到 \(self.autoPickKey)（匹配度 \(score)）。\(decision.reason)"
                return
            }
            let name = try await self.readItemName(match: match, in: self.frame, pickKey: self.autoPickKey,
                                                   ocrEngine: ocrEngine)
            let decision = self.nameFilter.decide(name, isExcludedIcon: match.isExcludedIcon)
            self.lastPickDecision = decision.reason
            self.status = "识别到 \(self.autoPickKey)（匹配度 \(score)），物品名称：\(name ?? "未识别")。\(decision.reason)"
        }
    }

    func pickOnce() {
        run { app in
            try self.requireScreenAccess()
            try self.requireInputAccess()
            let controller = self.controllerPickEnabled
            try await self.prepareInput(in: app)
            guard controller == self.controllerPickEnabled else { return }
            if controller {
                guard PlayCoverGame.gameBundleIDs.contains(app.bundleIdentifier ?? "") else {
                    self.status = "手柄拾取仅支持原神窗口。"
                    return
                }
                let first = try await self.captureGameFrame(in: app)
                guard let target = try await self.confirmedControllerPick(first, recapture: {
                    try await self.captureGameFrame(in: app)
                }) else {
                    self.status = self.lastPickDecision
                    return
                }
                guard let key = try await PlayCoverGame.tapControllerPick(in: app, layout: self.controllerLayout) else {
                    self.status = "请松开拾取键或组合键后再试。"
                    return
                }
                self.status = "「\(target.name)」已发键盘 \(key)（手柄 X）"
                return
            }
            let ocrEngine = self.pickOCREngine
            let match = try await self.capturePrompt(in: app, ocrEngine: ocrEngine)
            guard match.detected else {
                self.status = "未发现 \(self.autoPickKey) 提示（最高匹配度 \(match.score.formatted(.percent.precision(.fractionLength(0))))）。"
                return
            }
            let decision = try await self.evaluatePick(match: match, in: self.frame, pickKey: self.autoPickKey,
                                                       ocrEngine: ocrEngine)
            guard ocrEngine == self.pickOCREngine, !self.controllerPickEnabled else {
                self.status = "拾取设置已切换，请重新尝试拾取。"
                return
            }
            guard decision.shouldPick else {
                self.status = decision.reason
                return
            }

            try await PlayCoverGame.tap(self.autoPickKeyCode, in: app)
            self.status = "已发送 \(self.autoPickKey)，正在复查提示…"
            try await Task.sleep(for: .milliseconds(250))
            let remaining = try await self.capturePrompt(in: app, ocrEngine: self.pickOCREngine)
            self.status = remaining.detected
                ? "已发送 \(self.autoPickKey)，画面仍有 \(self.autoPickKey) 提示。"
                : "已发送 \(self.autoPickKey)，当前画面未再识别到 \(self.autoPickKey) 提示。"
        }
    }

    /// 地图页、调度器和脚本共用原有的单任务槽和取消入口。
    func startRoute(_ route: MapRoute) {
        guard canStartMapTask else { return }
        maps.executionMessage = nil
        let options = maps.options
        do {
            let controller = try routeController(for: route, options: options)
            try MapRouteActions.validate(route, options: options, controller: controller)
        } catch {
            showMapError(error)
            return
        }
        run(allowWhilePicking: true) { app in
            self.maps.executionMessage = "正在准备「\(route.name)」，请切回原神。"
            do {
                let game = try await self.prepareMapGame(app, useController: options.useController == true)
                try await self.executeRoute(route, options: options, game: game)
                self.maps.executionMessage = self.status
            } catch is CancellationError {
                self.maps.executionMessage = "已取消「\(route.name)」。"
                throw CancellationError()
            } catch {
                self.showMapError(error)
                throw error
            }
        }
    }

    /// 在一次任务内按调度器顺序执行路线和调用路线的 JavaScript。
    func startMapGroup(_ group: MapDispatchGroup, from entryID: UUID? = nil) {
        guard canStartMapTask else { return }
        let offset = entryID.flatMap { id in group.entries.firstIndex { $0.id == id } } ?? 0
        let entries = group.entries.dropFirst(offset).filter(\.enabled)
        guard !entries.isEmpty else {
            status = "配置组没有启用的任务。"
            return
        }
        let options = maps.options
        run(allowWhilePicking: true) { app in
            let game = try await self.prepareMapGame(app, useController: options.useController == true)
            try await self.executeMapGroup(group, entries: entries, options: options, game: game)
        }
    }

    /// 由调度器或一条龙调用，等待组内所有启用项完成，沿用重试、重复次数和通知逻辑。
    private func executeMapGroup(_ group: MapDispatchGroup, entries: [MapDispatchGroup.Entry],
                                 options: MapRouteOptions, game: MapGameSession) async throws {
        maps.executionMessage = "正在准备「\(group.name)」，请保持原神在前台。"
        // 在配置组层汇总，避免每个子任务结束都推送一份摘要。
        let started = ContinuousClock.now
        var completed = 0
        var finished = false
        notifications.post("group.start", "配置组「\(group.name)」开始执行")
        defer {
            var message = "配置组「\(group.name)」" + (finished ? "已完成" : "已中止")
            if notifications.settings.summary {
                message += "，已完成 \(completed) 次，耗时 \(started.duration(to: .now).components.seconds) 秒"
            }
            if !finished { maps.executionMessage = message + " · " + (maps.executionMessage ?? "") }
            notifications.post("group.end", message, success: finished)
        }
        for entry in entries {
            try Task.checkCancellation()
            let url = entry.kind == .script
                ? URL(fileURLWithPath: entry.file)
                : try MapRouteLibrary.resolve(entry.file, under: MapRouteLibrary.routes)
            for iteration in 1...min(max(entry.repeats, 1), 99) {
                try Task.checkCancellation()
                status = "\(group.name) · \(url.lastPathComponent) · 第 \(iteration) 次"
                do {
                    switch entry.kind {
                    case .route:
                        try await executeRoute(MapRouteLibrary.read(url), options: options, game: game)
                    case .script:
                        try await executeMapScript(url, options: options, game: game)
                    }
                } catch {
                    maps.executionMessage = error is CancellationError ? "已取消" : error.localizedDescription
                    throw error
                }
                completed += 1
            }
        }
        finished = true
        maps.executionMessage = "配置组「\(group.name)」已完成。 " + (maps.executionMessage ?? "")
        status = "配置组「\(group.name)」已完成。"
    }

    /// 一整轮共用独占任务，组间不重启拾取、剧情等实时触发。
    func startOneDragon(from id: UUID? = nil) {
        guard canStartMapTask else { return }
        /// 启动前的错误只显示在一条龙页，单独记入本机日志以便切页后排查。
        func reportStartFailure(_ message: String) {
            oneDragon.message = message
            runtimeLog.append(message, source: "一条龙")
        }
        guard captureConnection?.window.isGame != false else {
            reportStartFailure("请先停止非原神窗口的截图器。")
            return
        }
        guard let app = gameApplication, PlayCoverGame.gameBundleIDs.contains(app.bundleIdentifier ?? "") else {
            reportStartFailure("请先启动原神并进入大世界。")
            return
        }
        let options = maps.options
        let steps: [OneDragonFlow.RunItem]
        do { steps = try oneDragon.prepare(groups: maps.groups, from: id) }
        catch { reportStartFailure(error.localizedDescription); return }
        run(in: app, allowWhilePicking: true, onFinish: {
            self.oneDragon.finish(cancelled: Task.isCancelled)
        }) { app in
            // 开始前统一确认布局和窗口，避免每个组重复打开游戏设置。
            let game: MapGameSession
            do {
                game = try await self.prepareMapGame(app, useController: options.useController == true)
            } catch {
                self.oneDragon.message = error.localizedDescription
                throw error
            }
            try await self.oneDragon.execute(steps) { group in
                try Task.checkCancellation()
                guard !app.isTerminated else { throw MapRouteError("原神已退出。") }
                // 允许失败后继续时，组内错误不会到达最外层的任务提示。
                do {
                    try await self.executeMapGroup(group, entries: group.entries, options: options, game: game)
                } catch {
                    if !(error is CancellationError), self.oneDragon.current.continueOnError {
                        self.runtimeLog.append("配置组「\(group.name)」失败，\(error.localizedDescription)", source: "一条龙")
                    }
                    throw error
                }
            }
            self.status = self.oneDragon.message
        }
    }

    /// 只取消当前一条龙，不改变其他实时功能的偏好。
    func stopOneDragon() {
        guard oneDragon.running else { return }
        operation?.cancel()
    }

    func startMapScript(_ url: URL) {
        guard canStartMapTask else { return }
        let options = maps.options
        run(allowWhilePicking: true) { app in
            let game = try await self.prepareMapGame(app, useController: options.useController == true)
            try await self.executeMapScript(url, options: options, game: game)
            self.status = "地图脚本「\(url.lastPathComponent)」已完成。"
        }
    }

    private func executeMapScript(_ url: URL, options: MapRouteOptions, game: MapGameSession) async throws {
        let gameAPI = MapScriptGameAPI(game: game)
        maps.executionMessage = "正在运行「\(url.lastPathComponent)」，初次定位可能需要数秒，请保持原神在前台。"
        status = maps.executionMessage ?? ""
        var lastLog: String?
        do {
            try await MapScriptProcess.run(url, gameAPI: gameAPI, notify: { text, error in
                self.notifications.script(text, error: error)
            }) { route in
                try await self.executeRoute(route, options: options, game: game, scriptWorker: gameAPI.routeWorker(for: route))
            } status: { message in
                lastLog = message
                self.maps.executionMessage = message
                self.status = message
            }
            maps.executionMessage = "脚本已完成。" + (lastLog ?? "")
            await gameAPI.close()
        } catch {
            maps.executionMessage = error is CancellationError ? "脚本已取消。" : error.localizedDescription
            if !(error is CancellationError) { notifications.script("地图脚本执行失败，请查看 BetterFI。", error: true) }
            await gameAPI.close()
            throw error
        }
    }

    /// 定位或录制路径点。只读取游戏截图，由用户决定何时采点。
    func locateRoutePoint(append: Bool) {
        guard let scene = MapRouteScene(rawValue: maps.route.mapName) else {
            status = "当前路线使用未知的地图。"
            return
        }
        let method = maps.route.matchingMethod
        run(allowWhilePicking: true) { app in
            let windowID = self.captureConnection?.window.id
            try self.requireScreenAccess()
            try await self.prepareInput(in: app)
            let game = try await MapGameSession(app: app, windowID: windowID)
            let worker = MapRecognitionWorker(scene: scene, method: method)
            do {
                self.status = "正在定位小地图…"
                let image = try await game.capture()
                let position = try await worker.recognize(MapPlayerPosition?.self, command: .locate, image: image)
                await worker.close()
                guard let position else { throw MapRouteError("未识别到位置。请确认地图场景与小地图方向设置。") }
                self.maps.record(position, append: append)
                let coordinates = "\(position.x.formatted(.number.precision(.fractionLength(1)))), \(position.y.formatted(.number.precision(.fractionLength(1))))"
                self.status = append ? "已记录路径点 \(coordinates)。" : "当前位置 \(coordinates)。"
            } catch {
                await worker.close()
                throw error
            }
        }
    }

    func beginRouteRecording() {
        guard canStartMapTask else { return }
        maps.beginRecording { [weak self] in
            guard let self, self.maps.isRecording,
                  let app = self.gameApplication, PlayCoverGame.isForeground(app) else { return }
            self.locateRoutePoint(append: true)
        }
        locateRoutePoint(append: true)
    }

    func stopRouteRecording() {
        guard maps.isRecording else { return }
        maps.stopRecording()
        operation?.cancel()
        resumeRealtimeIfReady()
    }

    /// 右键执行时主窗口显示提示，编辑器内保留具体错误以便核对设置。
    func showMapError(_ error: any Error) {
        maps.executionMessage = error.localizedDescription
        showToast(error.localizedDescription)
    }

    /// 所有会发键的手柄路线和独立战斗统一走这里。设置窗口关闭后再创建游戏截图会话。
    private func prepareMapGame(_ app: NSRunningApplication, useController: Bool) async throws -> MapGameSession {
        let windowID = captureConnection?.window.id
        try requireScreenAccess()
        try requireInputAccess()
        try await prepareInput(in: app)
        if useController && controllerMode.enabled && autoSwitchControllerLayout {
            status = "正在确认原神的「键盘和鼠标」控制方案…"
            do {
                try await GameControllerScheme.selectKeyboardMouse(in: app) {
                    self.saveControllerLayout(.keyboardMouse)
                }
                runtimeLog.append("已确认原神和 BetterFI 均使用「键盘和鼠标」。", source: "手柄")
            } catch {
                if !Task.isCancelled { showToast(error.localizedDescription) }
                throw error
            }
        }
        try Task.checkCancellation()
        return try await MapGameSession(app: app, windowID: windowID)
    }

    /// 仓库导入前复用执行器的本机配置检查，不启动游戏任务。
    func validateControllerRoute(_ route: MapRoute, options: MapRouteOptions) throws {
        guard let controller = try routeController(for: route, options: options) else {
            throw MapRouteError("请先在地图追踪运行设置中开启手柄跑图。")
        }
        guard MapRouteScene(rawValue: route.mapName) != nil else { throw MapRouteError("未适配地图「\(route.mapName)」。") }
        guard ["TemplateMatch", "SIFT"].contains(route.matchingMethod) else {
            throw MapRouteError("未适配匹配方式「\(route.matchingMethod)」。")
        }
        try MapRouteActions.validate(route, options: options, controller: controller)
    }

    /// 直接运行、调度器和 JS 路线均需检查本机手柄偏好。
    private func routeController(for route: MapRoute, options: MapRouteOptions) throws -> MapRouteController? {
        let needsPickup = route.autoPickEnabled(options.autoPick) || route.points.contains { $0.action == "pick_around" }
        return try MapRouteController.resolve(options: options, enabled: controllerMode.enabled, layout: automationLayout,
                                              needsPickup: needsPickup, pickEnabled: controllerPickEnabled)
    }

    private func executeRoute(_ route: MapRoute, options: MapRouteOptions, game: MapGameSession,
                              scriptWorker: MapRecognitionWorker? = nil) async throws {
        guard let scene = MapRouteScene(rawValue: route.mapName) else {
            throw MapRouteError("未知地图：\(route.mapName)。")
        }
        guard ["TemplateMatch", "SIFT"].contains(route.matchingMethod) else {
            throw MapRouteError("未知地图匹配方式：\(route.matchingMethod)。")
        }
        if try maps.coolingDown(route, options: options) {
            status = "已跳过冷却中的路线「\(route.name)」。"
            maps.executionMessage = status
            return
        }
        let controller = try routeController(for: route, options: options)
        if controller != nil { try game.requireControllerGame() }
        let retries = min(max(options.retryCount, 0), 5)
        var attempt = 0
        var recovered = false
        while true {
            // 只有第一次尝试沿用脚本的局部搜索提示，重试和回血后重新全图定位。
            let executor = MapRouteExecutor(game: game, scene: scene, method: route.matchingMethod, options: options,
                                            controller: controller, scriptWorker: attempt == 0 && !recovered ? scriptWorker : nil) {
                self.status = $0
                self.maps.executionMessage = $0
            } pick: { image in
                try await self.pickDuringTask(image, game: game, controller: controller)
            }
            do {
                try await executor.run(route)
            } catch is CancellationError {
                throw CancellationError()
            } catch is MapRouteRecovered where !recovered && route.points.first?.type == "teleport" {
                recovered = true
                status = "回血后从首个传送点重试「\(route.name)」。"
                continue
            } catch {
                if attempt == retries || (error as? MapRouteError)?.retryable == false {
                    try maps.appendRun(route, account: options.account, succeeded: false, detail: error.localizedDescription)
                    throw error
                }
                runtimeLog.append("路线「\(route.name)」执行失败，\(error.localizedDescription)", source: logSource)
                attempt += 1
                status = "正在重试路线「\(route.name)」，第 \(attempt) 次。"
                try await Task.sleep(for: .milliseconds(700))
                continue
            }
            try maps.appendRun(route, account: options.account, succeeded: true, detail: "路线已完成。")
            status = "路线「\(route.name)」已完成。"
            return
        }
    }

    /// 仅在画面确认拾取提示后交互。独立战斗与路线复用过滤和手柄二次确认。
    private func pickDuringTask(_ image: CGImage, game: MapGameSession, controller: MapRouteController?) async throws -> Bool {
        try Task.checkCancellation()
        self.frame = image
        // 手柄任务运行中关闭拾取后禁止回退到键鼠交互键。
        if controller != nil && !self.controllerPickEnabled { return false }
        if self.controllerPickEnabled {
            guard try await self.confirmedControllerPick(image, recapture: { try await game.capture() }) != nil else {
                return false
            }
            return try await game.pickWithController(layout: controller?.layout ?? self.controllerLayout)
        }
        let prompt = try await self.recognizer.detect(in: image, pickKey: self.autoPickKey)
        guard prompt.detected, !prompt.isTransitioning else { return false }
        let decision = try await self.evaluatePick(match: prompt, in: image, pickKey: self.autoPickKey,
                                                   ocrEngine: .automatic)
        guard !self.controllerPickEnabled else { return false }
        if decision.shouldPick { try await game.key(kVK_ANSI_F, .milliseconds(10)) }
        return decision.shouldPick
    }

    private func prepareInput(in app: NSRunningApplication) async throws {
        status = "等待原神切到前台。如果没有自动切换，请在 10 秒内点一下游戏窗口。"
        try await PlayCoverGame.waitForForeground(app)
    }

    private var nameFilter: PickNameFilter {
        if let cachedNameFilter { return cachedNameFilter }
        let isBlacklist = pickFilterMode == .blacklist
        let filter = PickNameFilter(enabled: nameFilterEnabled, mode: pickFilterMode, rules: pickNameRules,
                              skipNonPickIcons: skipNonPickIcons, ignoredKeywords: isBlacklist ? ignoredKeywords : "",
                              excludedNames: isBlacklist
                                  ? blacklistExcludedNames
                                  : (whitelistExcludedEnabled ? whitelistExcludedNames : ""),
                              fuzzyExcludedNames: isBlacklist ? blacklistFuzzyNames : "",
                              allowedNames: isBlacklist
                                  ? (blacklistAllowedEnabled ? blacklistAllowedNames : "")
                                  : whitelistAllowedNames)
        cachedNameFilter = filter
        return filter
    }

    /// 将当前过滤设置写入 JSON；窗口关闭或停止任务时也会立即落盘。
    private func saveFilterSettings() {
        PickFilterSettings(nameFilterEnabled: nameFilterEnabled, mode: pickFilterMode,
                           skipNonPickIcons: skipNonPickIcons,
                           blacklistAllowedEnabled: blacklistAllowedEnabled,
                           whitelistExcludedEnabled: whitelistExcludedEnabled,
                           ignoredKeywords: ignoredKeywords,
                           blacklistExcludedNames: blacklistExcludedNames,
                           blacklistFuzzyNames: blacklistFuzzyNames,
                           blacklistAllowedNames: blacklistAllowedNames,
                           whitelistExcludedNames: whitelistExcludedNames,
                           whitelistAllowedNames: whitelistAllowedNames).save()
    }

    /// 输入过程中延迟保存，避免每敲一个字都写磁盘。
    private func scheduleFilterSave() {
        cachedNameFilter = nil
        filterSaveTask?.cancel()
        filterSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.saveFilterSettings()
        }
    }

    /// 先定位手柄 X 和同一行文字，再用原有 Paddle 与 Vision 识别物品名。
    private func controllerCandidate(in image: CGImage) async throws -> ControllerPickCandidate? {
        let started = ContinuousClock.now
        guard let prompt = try await recognizer.detectController(in: image) else {
            lastItemName = ""
            lastPickDecision = "等待手柄 X 拾取提示。"
            return nil
        }
        recognitionMilliseconds = Self.milliseconds(ContinuousClock.now - started)
        let name = try await readItemName(match: prompt, in: image, pickKey: autoPickKey, ocrEngine: .automatic) ?? ""
        try Task.checkCancellation()
        guard controllerPickEnabled else { return nil }
        let decision = nameFilter.controllerDecision(name)
        lastPickDecision = decision.reason
        guard decision.shouldPick else { return nil }
        // 数量角标因动画时隐时现，两帧复核与浮层都用名单核对过的名称。
        let item = PickNameFilter.controllerName(name)
        lastItemName = item
        return ControllerPickCandidate(prompt: prompt, name: item)
    }

    /// 单次拾取和路线没有持续帧流，主动重取画面并沿用同一套复核规则。
    private func confirmedControllerPick(_ first: CGImage, recapture: () async throws -> CGImage) async throws -> ControllerPickCandidate? {
        let inputRevision = controllerRevision
        var tracker = ControllerPickTracker()
        guard let candidate = try await controllerCandidate(in: first) else { return nil }
        _ = tracker.confirmed(candidate, at: .now)
        try await Task.sleep(for: .milliseconds(80))
        guard controllerPickEnabled else { return nil }
        let started = ContinuousClock.now
        let second = try await recapture()
        frame = second
        guard let target = try await controllerCandidate(in: second) else { return nil }
        guard controllerRevision == inputRevision, tracker.confirmed(target, at: started),
              ContinuousClock.now - started <= .milliseconds(300) else {
            lastPickDecision = "手柄拾取提示已变化或过期，未发送按键。"
            return nil
        }
        return target
    }

    private func readItemName(match: PickPrompt, in image: CGImage?, pickKey: String,
                              ocrEngine: PickOCREngine, retryPaddle: Bool = true) async throws -> String? {
        if !match.text.isEmpty {
            // 进程已经识别了本帧名称，无需再裁剪、计算指纹或调用另一个 actor。
            itemNameMilliseconds = 0
            lastItemName = match.text
            return match.text
        }
        guard ocrEngine == .automatic, let image else {
            itemNameMilliseconds = 0
            lastItemName = ""
            return nil
        }
        let started = ContinuousClock.now
        let result = try await itemNameRecognizer.recognize(in: image, prompt: match,
                                                            paddle: retryPaddle ? recognizer : nil, pickKey: pickKey)
        try Task.checkCancellation()
        let elapsed = Self.milliseconds(ContinuousClock.now - started)
        itemNameMilliseconds = elapsed
        if elapsed >= 25 {
            Self.pickLogger.debug("\(pickKey, privacy: .public) 后备名称识别 \(elapsed) ms · 重试 Paddle \(retryPaddle)")
        }
        let name = result.text.isEmpty ? nil : result.text
        lastItemName = name ?? ""
        return name
    }

    private func evaluatePick(match: PickPrompt, in image: CGImage?, pickKey: String, ocrEngine: PickOCREngine,
                              retryPaddle: Bool = true, prefetchedName: ItemNameResult? = nil) async throws -> PickDecision {
        let filter = nameFilter
        if let decision = filter.decisionWithoutName(isExcludedIcon: match.isExcludedIcon) {
            lastItemName = ""
            lastPickDecision = decision.reason
            return decision
        }
        let name: String?
        if let prefetchedName {
            name = prefetchedName.text.isEmpty ? nil : prefetchedName.text
            itemNameMilliseconds = 0
            lastItemName = prefetchedName.text
        } else {
            name = try await readItemName(match: match, in: image, pickKey: pickKey,
                                          ocrEngine: ocrEngine, retryPaddle: retryPaddle)
        }
        let decision = nameFilter.decide(name, isExcludedIcon: match.isExcludedIcon)
        lastPickDecision = decision.reason
        return decision
    }

    private func capturePrompt(in app: NSRunningApplication, ocrEngine: PickOCREngine) async throws -> PickPrompt {
        try Task.checkCancellation()
        let started = ContinuousClock.now
        let image = try await captureGameFrame(in: app)
        try Task.checkCancellation()
        frame = image
        return try await detectPrompt(in: image, pickKey: autoPickKey, started: started, needsName: true,
                                      needsExcludedName: true, ocrEngine: ocrEngine)
    }

    /// 持续取帧时直接使用回调交付的像素，不让预览持有流的缓冲区。
    private func detectPrompt(in image: CGImage, pixels: PickFramePixels? = nil, pickKey: String,
                              started: ContinuousClock.Instant, needsName: Bool = false,
                              needsExcludedName: Bool = false, transitionWaitExpired: Bool = false,
                              ocrEngine: PickOCREngine) async throws -> PickPrompt {
        let match: PickPrompt
        do {
            match = try await recognizer.detect(in: image, pixels: pixels, pickKey: pickKey, needsName: needsName,
                                                needsExcludedName: needsExcludedName,
                                                transitionWaitExpired: transitionWaitExpired, ocrEngine: ocrEngine)
        } catch let error as PickPromptRecognizer.UnsupportedFrameSize {
            gameCaptureSource = nil
            throw error
        }
        try Task.checkCancellation()
        recognitionMilliseconds = Self.milliseconds(ContinuousClock.now - started)
        return match
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        return Int(seconds * 1_000 + attoseconds / 1_000_000_000_000_000)
    }

    /// 优先复用监控缓存，截图失败时只重新解析一次窗口。
    private func captureGameFrame(in app: NSRunningApplication) async throws -> CGImage {
        if let source = cachedGameCaptureSource(in: app) {
            do {
                return try await PlayCoverGame.capture(source: source)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                gameCaptureSource = nil
            }
        }
        guard let source = try await refreshGameCaptureSource(in: app) else {
            throw PlayCoverGame.CaptureUnavailable()
        }
        return try await PlayCoverGame.capture(source: source)
    }

    /// 普通窗口仍可手动连接。拾取只参考同一原神进程的窗口。
    private var preferredGameWindowID: CGWindowID? {
        guard let connection = captureConnection, connection.window.isGame, !connection.app.isTerminated else { return nil }
        return connection.window.id
    }

    /// 窗口偏好和所属进程未变化时，回退到的主窗口也可以复用。
    private func cachedGameCaptureSource(in app: NSRunningApplication) -> PlayCoverGame.WindowSource? {
        guard let cached = gameCaptureSource, cached.preferredID == preferredGameWindowID,
              cached.window.target.processID == app.processIdentifier else { return nil }
        return cached.window
    }

    /// 用户选中的窗口暂时缩小或不可见时，在同一进程查找可识别的主窗口。
    private func refreshGameCaptureSource(in app: NSRunningApplication) async throws -> PlayCoverGame.WindowSource? {
        let preferredID = preferredGameWindowID
        let source = try await PlayCoverGame.findWindow(processID: app.processIdentifier, preferredGameWindowID: preferredID)
        guard !app.isTerminated, preferredID == preferredGameWindowID else { return nil }
        // 手动连接过原神时，用重启后同一服务器版本的新主窗口更新截图器目标。
        if let source, let connection = captureConnection, connection.window.isGame,
           connection.app.isTerminated, connection.app.bundleIdentifier == app.bundleIdentifier {
            captureConnection = (source.target, app)
        }
        gameCaptureSource = source.map { (window: $0, preferredID: preferredGameWindowID) }
        return source
    }

    /// 通用截图窗口不会改变拾取的原神目标。剧情始终使用截图器明确选中的原神窗口。
    private var realtimeApplication: NSRunningApplication? {
        if let connection = captureConnection, connection.window.isGame {
            if !connection.app.isTerminated { return connection.app }
            guard let bundleIdentifier = connection.app.bundleIdentifier else { return nil }
            return NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first { !$0.isTerminated }
        }
        return PlayCoverGame.running
    }

    /// 已连接时使用所选应用；连接的应用退出后由用户停止并重新选窗。
    private var gameApplication: NSRunningApplication? {
        if let captureConnection { return captureConnection.app.isTerminated ? nil : captureConnection.app }
        return PlayCoverGame.running
    }

    /// 路线任务可以暂停实时拾取，单次识别和测试操作保留原有互斥限制。
    private func run(allowWhilePicking: Bool = false,
                     _ action: @escaping @MainActor (NSRunningApplication) async throws -> Void) {
        guard !hasExclusiveTask, allowWhilePicking || !isAutoPicking else { return }
        guard let app = gameApplication else {
            hasGame = false
            status = captureStarted ? "所选应用已退出，请停止截图器并重新连接。"
                : "请先用 PlayCover 启动原神，再试一次。"
            return
        }
        run(in: app, allowWhilePicking: allowWhilePicking, action)
    }

    /// 共享已经定位到目标应用的任务生命周期与取消入口。
    private func run(in app: NSRunningApplication, allowWhilePicking: Bool = false, music: MusicAlbumTask.Mode? = nil,
                     onFinish: (() -> Void)? = nil,
                     _ action: @escaping @MainActor (NSRunningApplication) async throws -> Void) {
        guard operation == nil, allowWhilePicking || !isAutoPicking else { return }
        hasGame = true
        runExclusive(music: music, onFinish: onFinish) { try await action(app) }
    }

    /// 进程尚未启动的任务也须先等待实时触发器完全退出，才能使用同一窗口。
    private func runExclusive(music: MusicAlbumTask.Mode? = nil, onFinish: (() -> Void)? = nil,
                              _ action: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        if !tcgStepRunning { tcgSteps.reset() }
        let endingRealtime = realtimeTask
        if isAutoPicking { autoPickRestorePending = true }
        endingRealtime?.cancel()
        mapMaskOverlay.hide()
        skillCooldownTrigger?.reset()
        status = "正在处理…"
        musicMode = music
        operation = Task {
            await endingRealtime?.value
            do {
                try Task.checkCancellation()
                if music != nil { notifications.post("album.start", "自动千音雅集开始演奏") }
                try await action()
                if music != nil { notifications.post("album.end", "自动千音雅集演奏结束") }
            } catch is CancellationError {
                notifications.post("task.cancel", "BetterFI 任务已取消", success: false)
                status = "操作已取消。"
            } catch {
                notifications.post(music == nil ? "task.error" : "album.error",
                                   music == nil ? "任务执行失败，请查看 BetterFI。" : "自动千音雅集演奏失败。", success: false)
                if music != nil || autoFightRunning { showToast(error.localizedDescription) }
                else { status = error.localizedDescription }
            }
            await recognizer.close()
            onFinish?()
            musicMode = nil
            operation = nil
            resumeRealtimeIfReady()
        }
    }

    private func requireScreenAccess() throws {
        // 授权请求返回后，以当前进程的实际可用状态更新菜单。
        defer { screenAccessGranted = CGPreflightScreenCaptureAccess() }
        try PlayCoverGame.requireScreenAccess()
    }

    private func requireInputAccess() throws {
        defer { inputAccessGranted = CGPreflightPostEventAccess() }
        guard CGPreflightPostEventAccess() || CGRequestPostEventAccess() else {
            throw PlayCoverGame.permissionFailure("设备控制和数据访问（辅助功能）")
        }
    }
}

/// 外部访问仅复用已有游戏能力，不向客户端暴露可执行脚本、路径或通用键鼠输入。
private extension GameProbeModel {
    /// 将路径类异常留在本机，避免日志带出用户目录和文件名。
    static func externalMessage(_ text: String) -> String {
        if text.contains("/Users/") || text.contains("file://") || text.contains("/Volumes/") {
            return "状态包含本机路径，请在 BetterFI 内查看详情。"
        }
        return String(text.prefix(512))
    }

    /// 设置页也能查看已接受的外部控制动作，不记录请求参数或凭据。
    func logExternalAction(_ message: String) {
        runtimeLog.append(message, source: "外部访问")
        externalAccess.log(message, source: "ExternalAccess")
    }

    /// 读取应用已有状态不会连接截图器、主动识图或申请系统权限。
    func handleExternalRequest(_ request: ExternalAccessRequest) async -> ExternalAccessService.Response {
        switch request.method {
        case "status":
            return [
                "game": gameAvailability.rawValue, "connected": captureConnection?.window.isGame == true,
                "screenAccess": CGPreflightScreenCaptureAccess(), "inputAccess": CGPreflightPostEventAccess(),
                "controllerMode": controllerMode.enabled, "status": externalStatus ?? permissionStatus,
                "gameEntryState": gameEntryState.rawValue,
                "task": externalTask, "canStop": !maps.isRecording && (operation != nil || realtimeTask != nil),
                "interactionCount": interactionCount, "recognitionMilliseconds": recognitionMilliseconds
            ]
        case "tcg":
            return ["running": tcgRunning, "stepRunning": tcgStepRunning, "status": Self.externalMessage(tcgStatus),
                    "recoveryPending": tcgRecovery.pending, "mcpMonitoring": tcgRecovery.monitoring,
                    "localVisionEnabled": tcgRecovery.localEnabled && tcgRecovery.localConfigured,
                    "strategy": tcgStrategy?.lastPathComponent ?? "默认策略", "controllerMode": controllerMode.enabled]
        case "tcgBoard", "tcgStep": return await externalTcgStep(request)
        case "tcgRecovery":
            return tcgRecovery.poll(running: tcgRunning && operation?.isCancelled == false)
        case "resolveTcgRecovery":
            guard tcgRunning, operation?.isCancelled == false,
                  let id = request.arguments?.requestId, let action = request.arguments?.action else {
                return ["error": "请先取得本局有效的七圣求助。"]
            }
            return tcgRecovery.resolve(id: id, action: action, focus: request.arguments?.focus)
        case "triggers": return externalTriggers
        case "map":
            var result: ExternalAccessService.Response = [
                "map": maps.route.mapName, "points": maps.route.points.count,
                "groups": maps.groups.count, "recording": maps.isRecording, "records": maps.records.count
            ]
            if let position = maps.mapPosition {
                result["lastPosition"] = ["x": position.x, "y": position.y, "heading": position.heading,
                                          "confidence": position.confidence]
            }
            return result
        case "screenshot": return await externalScreenshot()
        case "start": return startExternalTask(request.arguments?.task)
        case "setTrigger": return setExternalTrigger(request.arguments)
        case "stop":
            guard !maps.isRecording else { return ["error": "正在录制路线，请在 BetterFI 内停止录制。"] }
            guard operation != nil || realtimeTask != nil else { return ["error": "没有正在运行的任务。"] }
            // 独立任务结束后按原有规则恢复触发器。只有单独停止实时任务时才清空其运行请求。
            let task = externalTask
            if tcgRunning { stopTcg() }
            else if let operation { operation.cancel() }
            else { cancel() }
            logExternalAction("已请求停止 \(task)。")
            return ["accepted": true, "task": task]
        default: return ["error": "不支持的操作。"]
        }
    }

    /// 根据当前任务槽返回稳定标识，避免客户端从界面文案猜测任务类型。
    var externalTask: String {
        if oneDragon.running { return "oneDragon" }
        if gameEntryState.active { return "enterGame" }
        if tcgRunning { return "tcg" }
        if tcgStepRunning { return "tcgStep" }
        if musicMode != nil { return "music" }
        if autoFightRunning { return "autoFight" }
        if redemption.running { return "redemption" }
        if maps.isRecording { return "recording" }
        if operation != nil { return "operation" }
        if realtimeTask != nil { return "realtime" }
        return "idle"
    }

    /// enabled 为持久设置，running 仅表示当前实时循环中已激活的触发器。
    var externalTriggers: ExternalAccessService.Response {
        let running = realtimeTask?.isCancelled == false && operation == nil
        return [
            "autoPick": ["enabled": autoPickEnabled, "running": running && isAutoPicking],
            "autoStory": ["enabled": storySettings.enabled(.enabled), "running": running && storyActive],
            "quickTeleport": ["enabled": quickTeleportSettings.enabled, "running": running && quickTeleportActive],
            "autoEat": ["enabled": autoEatSettings.enabled, "running": running && autoEatActive],
            "mapMask": ["enabled": mapMask.enabled, "running": running && mapMaskActive],
            "skillCooldown": ["enabled": skillCooldownSettings.enabled, "running": running && skillCooldownActive]
        ]
    }

    /// 外部控制只静默检查权限，禁止代替用户弹出系统授权请求。
    var externalPermissionError: String? {
        if !CGPreflightScreenCaptureAccess() { return "请先在本机授予 BetterFI 屏幕录制权限。" }
        if !CGPreflightPostEventAccess() { return "请先在本机授予 BetterFI 辅助功能权限。" }
        return nil
    }

    /// 除单次进入游戏外，外部控制只能使用已运行的原神。
    var externalStartError: String? {
        if let reason = musicStartBlockReason { return reason }
        if captureConnection?.window.isGame == false || gameApplication == nil { return "请先打开原神并选择游戏窗口。" }
        if gameEntryState.pausesRealtime { return "进门尚未完成，请处理提示后重试 enterGame，或在首页重新连接截图器。" }
        return externalPermissionError
    }

    /// 只启动用户当前配置的任务，保留手动启动时的策略、支援牌和并发限制。
    func startExternalTask(_ task: String?) -> ExternalAccessService.Response {
        if task == "enterGame" {
            if let reason = startGameEntry(external: true) { return ["error": reason] }
            logExternalAction("已请求启动 enterGame。")
            return ["accepted": true, "task": "enterGame"]
        }
        guard let task, task == "tcg" || task == "realtime" else { return ["error": "任务仅支持 enterGame、tcg 或 realtime。"] }
        if let error = externalStartError { return ["error": error] }
        if task == "tcg" {
            guard controllerMode.enabled else { return ["error": "请先在 BetterFI 首页开启手柄模式。"] }
            let support = UserDefaults.standard.object(forKey: "TcgSupportCardsEnabled") as? Bool ?? true
            startTcg(supportCards: support)
            guard operation != nil else { return ["error": "未能启动七圣对局。"] }
        } else {
            guard realtimeTask == nil else { return ["error": "实时任务已启动或正在停止。"] }
            guard gameAvailability == .ready else { return ["error": gameAvailabilityText] }
            guard autoPickEnabled || storySettings.enabled(.enabled) || quickTeleportSettings.enabled ||
                    mapMask.enabled || skillCooldownSettings.enabled || autoEatSettings.enabled else {
                return ["error": "请先开启至少一项实时功能。"]
            }
            autoPickRestorePending = autoPickEnabled
            storyRunRequested = storySettings.enabled(.enabled)
            quickTeleportRunRequested = quickTeleportSettings.enabled
            mapMaskRunRequested = mapMask.enabled
            skillCooldownRunRequested = skillCooldownSettings.enabled
            autoEatRunRequested = autoEatSettings.enabled
            updateStoryAudio()
            resumeRealtimeIfReady()
            guard realtimeTask != nil else { return ["error": "实时任务尚未启动，请检查游戏窗口。"] }
        }
        logExternalAction("已请求启动 \(task)。")
        return ["accepted": true, "task": task]
    }

    /// 仅开放界面已有的六个开关，调用对应入口以统一保存、预热与停止逻辑。
    func setExternalTrigger(_ arguments: ExternalAccessRequest.Arguments?) -> ExternalAccessService.Response {
        guard let name = arguments?.trigger, let enabled = arguments?.enabled else { return ["error": "需要功能名和布尔开关值。"] }
        if let reason = musicStartBlockReason { return ["error": reason] }
        if enabled, let error = externalStartError { return ["error": error] }
        switch name {
        case "autoPick": setAutoPickEnabled(enabled)
        case "autoStory": setStorySetting(.enabled, value: String(enabled))
        case "quickTeleport": setQuickTeleportEnabled(enabled)
        case "autoEat": setAutoEatEnabled(enabled)
        case "mapMask": setMapMaskEnabled(enabled)
        case "skillCooldown": setSkillCooldownEnabled(enabled)
        default: return ["error": "未知功能，请通过 get_bgi_trigger_status 查看支持的名称。"]
        }
        logExternalAction("\(name) 已\(enabled ? "开启" : "关闭")。")
        return externalTriggers
    }

    /// 看牌不发键，出牌沿用独立任务的互斥、暂停实时触发、取消与恢复机制。
    func externalTcgStep(_ request: ExternalAccessRequest) async -> ExternalAccessService.Response {
        guard !externalScreenshotPending else { return ["error": "已有取帧或七圣操作，请稍后重新看牌。"] }
        if let reason = externalStartError { return ["error": reason] }
        guard controllerMode.enabled,
              let keyboard = TcgKeyboard(confirm: storySettings.controllerConfirm.rawValue,
                                         layoutArgument: controllerLayout.rawValue) else {
            return ["error": "请在 BetterFI 和游戏内开启手柄模式，并确认按键布局。"]
        }
        guard let app = gameApplication, PlayCoverGame.isForeground(app) else {
            return ["error": "请保持原神窗口在前台，再重新看牌。"]
        }
        let started = ContinuousClock.now
        let revision = controllerRevision
        let generation = tcgSteps.generation
        let window = preferredGameWindowID
        let coverUID = debugScreenshots[.coverUID]
        externalScreenshotPending = true
        defer { externalScreenshotPending = false }

        // 取帧与按键都要重新核对当前授权，权限切换、停止和其他独立任务使旧画面失效。
        func perform(_ move: TcgStepSession.Move?) async -> ExternalAccessService.Response {
            let result = await tcgSteps.perform(move, app: app, windowID: window, revision: revision, keyboard: keyboard,
                                   coverUID: coverUID, started: started) {
                let access = self.externalAccess
                return access.isRunning && access.settings.mcpEnabled && access.settings.allowScreenshot &&
                    access.settings.allowControl && self.externalPermissionError == nil &&
                    self.tcgSteps.generation == generation && self.controllerRevision == revision &&
                    self.controllerMode.enabled && self.debugScreenshots[.coverUID] == coverUID &&
                    self.preferredGameWindowID == window && self.captureConnection?.window.isGame != false &&
                    self.gameApplication?.processIdentifier == app.processIdentifier && !self.maps.isRecording &&
                    (move == nil ? self.operation == nil : self.tcgStepRunning)
            }
            notifications.observeDuel(result["phase"] as? String)
            return result
        }

        if request.method == "tcgBoard" { return await perform(nil) }
        guard let move = tcgSteps.consume(id: request.arguments?.frameId, action: request.arguments?.action) else {
            return ["error": "画面编号无效、已过期或不支持当前动作。请重新 get_bgi_tcg_board。"]
        }
        var response: ExternalAccessService.Response = ["error": "七圣操作已取消，请重新看牌。"]
        tcgStepRunning = true
        runExclusive(onFinish: { self.tcgStepRunning = false }) {
            response = await perform(move)
            self.status = response["error"] as? String ?? "七圣逐步出牌已发送，等待 AI 查看新画面。"
        }
        await operation?.value
        return response
    }

    /// 通知仅使用有录屏权限的原神窗口，始终遮挡 UID，不经过调试存图和外部访问授权。
    private func notificationScreenshot() async -> String? {
        guard notifications.settings.images, CGPreflightScreenCaptureAccess(),
              captureConnection?.window.isGame != false, let app = gameApplication,
              let source = try? await PlayCoverGame.findWindow(processID: app.processIdentifier, windowID: preferredGameWindowID),
              source.target.isGame, !app.isTerminated, notifications.settings.images,
              let image = try? await PlayCoverGame.capture(source: source) else { return nil }
        return await Task.detached(priority: .utility) {
            try? ExternalGameScreenshot.encode(image, coverUID: true).base64EncodedString()
        }.value
    }

    /// 只获取实时的原神窗口。重新验证进程与窗口归属，不使用预览缓存、全屏或调试存图链路。
    func externalScreenshot() async -> ExternalAccessService.Response {
        guard !externalScreenshotPending else { return ["error": "正在获取游戏画面，请稍后再试。"] }
        guard CGPreflightScreenCaptureAccess() else { return ["error": "BetterFI 尚未获得屏幕录制权限。"] }
        guard captureConnection?.window.isGame != false, let app = gameApplication else {
            return ["error": "未找到可用的原神窗口。"]
        }
        externalScreenshotPending = true
        defer { externalScreenshotPending = false }
        do {
            guard let source = try await PlayCoverGame.findWindow(processID: app.processIdentifier, windowID: preferredGameWindowID),
                  source.target.isGame, !app.isTerminated, externalAccess.settings.allowScreenshot else {
                return ["error": "游戏窗口不可用或截图授权已关闭。"]
            }
            let image = try await PlayCoverGame.capture(source: source)
            let coverUID = debugScreenshots[.coverUID]
            let encoded = try await Task.detached(priority: .userInitiated) {
                try ExternalGameScreenshot.encode(image, coverUID: coverUID).base64EncodedString()
            }.value
            return ["mimeType": "image/jpeg", "data": encoded]
        } catch {
            return ["error": "无法获取原神窗口画面，请检查录屏授权和游戏窗口。"]
        }
    }
}
