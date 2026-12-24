import AppKit
import Observation
import SwiftUI

/// 只把 macOS 已有功能绑定到 Windows UI 命令，其他命令保留禁用占位。
@MainActor
@Observable
final class WindowsUISession {
    enum Dialog: String, Identifiable {
        case routes, routeSettings, scripts, dispatcher, redeem, keyMacros
        /// 地图追踪页直接打开官方路线仓库。
        case routeRepository
        var id: String { rawValue }
    }

    /// 配置组名称弹窗的操作类型和初始名称。
    struct GroupPrompt: Identifiable, Equatable {
        enum Kind: Equatable {
            case create
            case rename(UUID)
            case copy(UUID)
        }

        let id = UUID()
        let kind: Kind
        let initialName: String

        var title: String {
            switch kind {
            case .create: "新增配置组"
            case .rename: "重命名配置组"
            case .copy: "复制配置组"
            }
        }
    }

    let model: GameProbeModel
    /// 持有独立的本地模板编辑窗口，切换设置页时不丢失选区。
    @ObservationIgnored private let templateEditor = RecognitionTemplateEditor()
    /// 从开发者功能跳转时定位到游戏截图快捷键。
    var shortcutTarget: String?
    private let openCapturePicker: (CaptureWindowPicker.Purpose) -> Void
    private let openPickRules: (PickNameFilter.Mode) -> Void
    private let openMapMaskSettings: (() -> Void)?
    private let openSkillCooldownRules: (() -> Void)?
    var closePickRules: (() -> Void)?
    var selectedPage = "HomePage"
    var dialog: Dialog?
    var banner: URL?
    var selectedGroupID: UUID?
    var selectedEntryID: UUID?
    var selectedRouteFile: URL?
    var selectedRecordID: UUID?
    private(set) var routeFiles: [URL] = []
    var groupPrompt: GroupPrompt?
    private(set) var nextGroupID: UUID?

    var selectedGroup: MapDispatchGroup? {
        model.maps.groups.first { $0.id == selectedGroupID } ?? model.maps.groups.first
    }

    private var selectedRecord: MapRouteRunRecord? {
        model.maps.records.first { $0.id == selectedRecordID }
    }
    private var pageChoices: [String: Bool] = [:]
    private var tabChoices: [String: Int] = [:]
    private var pickDraft = PickDraft()
    private var pickRuleMode: PickNameFilter.Mode?
    /// 自动演奏页当前选择的演奏方式：false 为自动演奏，true 为引导式跟弹。
    var musicGuidedPlayMode = false
    /// 当前曲名搜索文本。
    var musicSearchText = ""
    /// 当前格式筛选值。
    var musicFormatFilter = "全部格式"
    /// 当前乐器筛选值。
    var musicInstrumentFilter = "全部乐器"
    /// 输入方式与播放模式只驱动界面状态，曲库和播放后端尚未接入。
    var musicUsesBackgroundInput = true
    private var musicPlaybackModeIndex = 0

    private var musicPlaybackMode: (symbol: String, name: String) {
        switch musicPlaybackModeIndex {
        case 1: return ("ArrowRepeatAll24", "单曲循环")
        case 2: return ("ArrowShuffle24", "随机播放")
        default: return ("ArrowWrap20", "顺序播放")
        }
    }

    init(model: GameProbeModel, openCapturePicker: @escaping (CaptureWindowPicker.Purpose) -> Void,
         openPickRules: @escaping (PickNameFilter.Mode) -> Void = { _ in },
         openMapMaskSettings: (() -> Void)? = nil,
         openSkillCooldownRules: (() -> Void)? = nil) {
        self.model = model
        self.openCapturePicker = openCapturePicker
        self.openPickRules = openPickRules
        self.openMapMaskSettings = openMapMaskSettings
        self.openSkillCooldownRules = openSkillCooldownRules
    }

    func expanded(_ key: String, default initial: Bool) -> Binding<Bool> {
        Binding(get: { self.pageChoices[key] ?? initial }, set: { self.pageChoices[key] = $0 })
    }

    func tab(_ key: String, default initial: Int) -> Binding<Int> {
        Binding(get: { self.tabChoices[key] ?? initial }, set: { self.tabChoices[key] = $0 })
    }

    func value(_ binding: String?, page: String) -> String? {
        guard let binding else { return nil }
        // 供 XAML 可见性和联动控件读取同一份战斗配置。
        if let key = AutoFightConfiguration.Toggle(binding: binding) { return String(model.autoFightSettings[key]) }
        if let key = AutoFightConfiguration.Text(binding: binding) { return model.autoFightSettings[key] }
        if let key = AutoFightConfiguration.Number(binding: binding) { return String(model.autoFightSettings[key]) }
        if let option = DebugScreenshotSettings.Option(rawValue: binding) {
            return String(model.debugScreenshots[option])
        }
        if let option = MaskWindowSettings.Option(rawValue: binding) {
            return String(model.maskWindow[option])
        }
        if page == "MusicPage", let value = musicValue(binding) {
            return value
        }
        if page == "TriggerSettingsPage" {
            if let key = AutoStorySettings.Key(binding: binding) { return model.storySettings[key] }
            if AutoStorySettings.deferredBindings.contains(binding) {
                return binding.hasSuffix("PictureInPictureSourceType") ? "60帧模式" : "false"
            }
            if let value = storyDiagnosticValue(binding) { return value }
        }
        switch binding {
        case "FightModeDescription":
            if model.autoFightRunning { return model.status + " · " }
            guard model.controllerMode.enabled else { return "键鼠模式 · 请选择战斗策略并切回游戏 · " }
            let layout = model.automationLayout
            let follow = layout.usesMouseLook && model.autoFightSettings.controllerCamera
            return "手柄模式 · \(layout.title) · \(follow ? "自动水平跟随" : "手动调整镜头") · "
        case "TcgModeDescription":
            // 折叠卡片也显示当前是否可以对局，切换模式不必重新加载页面。
            return model.controllerMode.enabled ? "在原神手柄模式下自动进行一场对局。" : "自动对局已禁用，请在首页开启「手柄模式」。"
        case "GameScreenshotShortcutText":
            let key = model.storyShortcuts.label(for: .gameScreenshot)
            return key == "未设置" ? "绑定快捷键" : "更改快捷键 · \(key)"
        case "GameScreenshotDirectory", "RewardScreenshotDirectory":
            let folder: DebugScreenshotFolder = binding == "GameScreenshotDirectory" ? .game : .reward
            let path = model.debugScreenshots.location(for: folder).path
            return (path as NSString).abbreviatingWithTildeInPath
        // 进门期间截图器尚未绑定，首页也应能立即停止等待。
        case "IsTriggerButtonChecked": return String(model.captureStarted || model.gameEntryState.active)
        case "TaskDispatcherEnabled": return String(model.captureStarted)
        case "CanManuallyAttachCapture": return String(model.canStartCapture)
        case "Config.AutoPickConfig.Enabled": return String(model.autoPickEnabled)
        case "Config.AutoRedeemCodeConfig.ClipboardListenerEnabled": return String(model.redemption.listen)
        case "Config.QuickTeleportConfig.Enabled": return String(model.quickTeleportSettings.enabled)
        case "Config.QuickTeleportConfig.HotkeyTpEnabled": return String(model.quickTeleportSettings.requiresHeldShortcut)
        case "QuickTeleportHoldShortcutText":
            let key = model.storyShortcuts.label(for: .quickTeleportHold)
            return key == "未设置" ? "设置手动触发键" : "按住 \(key) 才进行快速传送 · 更改快捷键"
        case "Config.MapMaskConfig.Enabled": return String(model.mapMask.enabled)
        case "Config.MapMaskConfig.MiniMapMaskEnabled": return String(model.mapMask.miniMapEnabled)
        case "MapMaskStatusText":
            let mask = model.mapMask
            if !mask.enabled { return "显示地图点位、小地图方位和攻略视频中的主播位置" }
            // 即使方位或主播图层已开启，也要单独提示遮罩总开关和点位数据问题。
            if !model.maskWindow[.enabled] { return "请在「设置 → 软件设置」开启「启用遮罩窗口」" }
            if mask.loading { return "正在加载地图点位…" }
            if mask.issue != nil { return "地图点位加载失败，可在「地图点位设置」重试" }
            if mask.selected.isEmpty && (mask.miniMapEnabled || !mask.needsMiniMapHUD) {
                return "请在「地图点位设置」选择要显示的点位"
            }
            if mask.needsMiniMapHUD {
                let layers = [mask.compassEnabled ? "东南西北" : nil, mask.guideEnabled ? "主播位置" : nil]
                return "小地图 · " + layers.compactMap { $0 }.joined(separator: "、")
            }
            return "在大地图上显示所选点位（\(mask.selected.count) 类）"
        case "Config.AutoPickConfig.OcrEngine": return model.pickOCREngine.label
        case "Config.CaptureMode", "Config.GameCaptureConfig.CaptureMode": return "ScreenCaptureKit"
        case "Config.AutoPickConfig.PickKey": return model.autoPickKey
        case "Config.AutoMusicGameConfig.MustCanorusLevel": return String(model.musicAlbumSettings.mustCanorus)
        case "Config.AutoMusicGameConfig.MusicLevel": return model.musicAlbumSettings.difficulty.rawValue
        case "GameAvailabilityText": return model.gameAvailabilityText
        case "Config.TriggerInterval": return String(model.triggerInterval)
        case "Config.GenshinStartConfig.LinkedStartEnabled": return String(model.linkedStartEnabled)
        case "Config.GenshinStartConfig.AutoEnterGameEnabled": return String(model.autoEnterGameEnabled)
        case "GenshinInstallStatusText": return model.genshinInstallStatusText
        case "ShowGenshinDetectButton": return String(model.showsGenshinDetectButton)
        case "IsBlacklistAutoPickMode": return String(model.pickFilterMode == .blacklist)
        case "IsWhitelistAutoPickMode": return String(model.pickFilterMode == .whitelist)
        case "IsPrimary", "IsRoot": return "true"
        case "IsWebViewInstance", "IsDrawerOpen", "DrawerVm.IsDrawerOpen": return "false"
        case "SelectedScriptGroup", "SelectedScriptGroup.Name": return selectedGroup?.name
        case "HasSelectedRun": return String(selectedRecord != nil)
        case "HasRuns", "HasAnyRuns": return String(!model.maps.records.isEmpty)
        case "Runs.Count": return String(model.maps.records.count)
        case "EmptyText": return model.maps.records.isEmpty ? "暂无执行记录" : ""
        case "DataContext.ShowPlanTitle": return "true"
        case "SubtitleText": return selectedRecord.map {
            [$0.account, $0.endedAt.formatted(date: .numeric, time: .standard)].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        case "StatusIcon": return selectedRecord.map { $0.succeeded ? "CheckmarkCircle24" : "ErrorCircle24" }
        case "StatusKind": return selectedRecord.map { $0.succeeded ? "succeeded" : "failed" }
        case "DetailMessage": return selectedRecord?.detail
        case "PlanName", "RunName": return page == "PuloniaTaskHistoryPage" ? selectedRecord?.route : nil
        case "StatusText" where page == "PuloniaTaskHistoryPage": return selectedRecord.map { $0.succeeded ? "成功" : "失败" }
        case "SummaryText", "ResultSummary": return page == "PuloniaTaskHistoryPage" ? selectedRecord?.detail : nil
        case "HasNoAccounts" where page == "AccountRecordsPage": return "true"
        case "HasScriptGroups": return String(!model.maps.groups.isEmpty)
        case "PickText": return pickDraft.pick
        case "DoNotPickText": return pickDraft.exclude
        case "FuzzyDoNotPickText": return pickDraft.fuzzy
        case "PickEnabled": return String(pickDraft.pickEnabled)
        case "DoNotPickEnabled": return String(pickDraft.excludeEnabled)
        case "StatusText" where page == "HomePage": return model.status
        default: return nil
        }
    }

    func textBinding(_ path: String?) -> Binding<String>? {
        if let key = AutoFightConfiguration.Text(binding: path) {
            return Binding(get: { self.model.autoFightSettings[key] }, set: { self.model.autoFightSettings[key] = $0 })
        }
        if let key = AutoStorySettings.Key(binding: path), key == .priorities {
            return Binding(get: { self.model.storySettings[key] },
                           set: { self.model.setStorySetting(key, value: $0) })
        }
        switch path {
        case "ViewModel.SearchText":
            return Binding(get: { self.musicSearchText }, set: { self.musicSearchText = $0 })
        case "PickText": return Binding(get: { self.pickDraft.pick }, set: { self.pickDraft.pick = $0 })
        case "DoNotPickText": return Binding(get: { self.pickDraft.exclude }, set: { self.pickDraft.exclude = $0 })
        case "FuzzyDoNotPickText": return Binding(get: { self.pickDraft.fuzzy }, set: { self.pickDraft.fuzzy = $0 })
        default: return nil
        }
    }

    func toggleBinding(_ path: String?) -> Binding<Bool>? {
        if let key = AutoFightConfiguration.Toggle(binding: path) {
            return Binding(get: { self.model.autoFightSettings[key] }, set: { self.model.autoFightSettings[key] = $0 })
        }
        if let path, let option = DebugScreenshotSettings.Option(rawValue: path) {
            return Binding(get: { self.model.debugScreenshots[option] },
                           set: { self.model.setDebugScreenshot(option, enabled: $0) })
        }
        if let path, let option = MaskWindowSettings.Option(rawValue: path) {
            return Binding(get: { self.model.maskWindow[option] },
                           set: { self.model.setMaskWindow(option, enabled: $0) })
        }
        if let key = AutoStorySettings.Key(binding: path) {
            return Binding(get: { self.model.storySettings.enabled(key) },
                           set: { self.model.setStorySetting(key, value: String($0)) })
        }
        switch path {
        case "Config.AutoFightConfig.FightFinishDetectEnabled":
            return Binding(get: { self.model.autoFightSettings.detectFinish }, set: { self.model.autoFightSettings.detectFinish = $0 })
        case "Config.AutoFightConfig.EnableCombatTargeting":
            return Binding(get: { self.model.autoFightSettings.targetEnemies }, set: { self.model.autoFightSettings.targetEnemies = $0 })
        case "Config.AutoRedeemCodeConfig.ClipboardListenerEnabled":
            return Binding(get: { self.model.redemption.listen }, set: { self.model.redemption.listen = $0 })
        case "ViewModel.UseBackgroundInput":
            return Binding(get: { self.musicUsesBackgroundInput }, set: { self.musicUsesBackgroundInput = $0 })
        case "Config.GenshinStartConfig.LinkedStartEnabled":
            return Binding(get: { self.model.linkedStartEnabled }, set: { self.model.linkedStartEnabled = $0 })
        case "Config.GenshinStartConfig.AutoEnterGameEnabled":
            return Binding(get: { self.model.autoEnterGameEnabled }, set: { self.model.autoEnterGameEnabled = $0 })
        case "Config.AutoPickConfig.Enabled":
            return Binding(get: { self.model.autoPickEnabled }, set: { self.model.setAutoPickEnabled($0) })
        case "Config.QuickTeleportConfig.Enabled":
            return Binding(get: { self.model.quickTeleportSettings.enabled }, set: { self.model.setQuickTeleportEnabled($0) })
        case "Config.QuickTeleportConfig.HotkeyTpEnabled":
            return Binding(get: { self.model.quickTeleportSettings.requiresHeldShortcut },
                           set: { self.model.setQuickTeleportRequiresHeldShortcut($0) })
        case "Config.MapMaskConfig.Enabled":
            return Binding(get: { self.model.mapMask.enabled }, set: { self.model.setMapMaskEnabled($0) })
        case "Config.MapMaskConfig.MiniMapMaskEnabled":
            return Binding(get: { self.model.mapMask.miniMapEnabled }, set: { self.model.mapMask.miniMapEnabled = $0 })
        case "Config.AutoMusicGameConfig.MustCanorusLevel":
            return Binding(get: { self.model.musicAlbumSettings.mustCanorus },
                           set: { self.model.musicAlbumSettings.mustCanorus = $0 })
        case "Config.SkillCdConfig.Enabled":
            return Binding(get: { self.model.skillCooldownSettings.enabled }, set: { self.model.setSkillCooldownEnabled($0) })
        case "Config.SkillCdConfig.TriggerOnSkillUse":
            return Binding(get: { self.model.skillCooldownSettings.triggerOnSkillUse },
                           set: { self.model.skillCooldownSettings.triggerOnSkillUse = $0 })
        case "Config.SkillCdConfig.HideWhenZero":
            return Binding(get: { self.model.skillCooldownSettings.hideWhenZero },
                           set: { self.model.skillCooldownSettings.hideWhenZero = $0 })
        case "Config.AutoEatConfig.Enabled":
            return Binding(get: { self.model.autoEatSettings.enabled }, set: { self.model.setAutoEatEnabled($0) })
        case "PickEnabled": return Binding(get: { self.pickDraft.pickEnabled }, set: { self.pickDraft.pickEnabled = $0 })
        case "DoNotPickEnabled": return Binding(get: { self.pickDraft.excludeEnabled }, set: { self.pickDraft.excludeEnabled = $0 })
        default: return nil
        }
    }

    func action(_ name: String?, page: String) -> (() -> Void)? {
        guard let name else { return nil }
        let command = page == "MusicPage" && name.hasPrefix("ViewModel.")
            ? String(name.dropFirst("ViewModel.".count))
            : name
        if let url = Self.documentation[command] { return { NSWorkspace.shared.open(url) } }
        if page == "MusicPage", let action = musicAction(command) {
            return action
        }
        switch command {
        case "StartTriggerCommand" where model.canStartCapture:
            return model.startCapture
        case "StopTriggerCommand":
            if model.gameEntryState.active { return model.stopGameEntry }
            return model.stopCapture
        case "ToggleVoiceDiagnosticRecordingCommand" where page == "TriggerSettingsPage":
            return model.storyAudio.toggleRecording
        case "GoToKeyMacroPageCommand" where page == "MacroSettingsPage":
            return { self.dialog = .keyMacros }
        case "GoToHotKeyPageCommand" where page == "TriggerSettingsPage":
            return { self.selectedPage = "HotKeyPage" }
        case "GoToHotKeyPageCommand" where page == "CommonSettingsPage":
            return {
                self.shortcutTarget = AutoStoryShortcuts.Item.gameScreenshot.id
                self.selectedPage = "HotKeyPage"
            }
        case "OpenRecognitionTemplateEditorFromImageCommand" where page == "CommonSettingsPage":
            return {
                self.templateEditor.chooseImage(in: self.model.debugScreenshots.location(for: .game))
            }
        case "GoToFolderCommand" where page == "CommonSettingsPage":
            return { self.model.openDebugFolder(.game) }
        case "GoToRewardRecognitionFolderCommand" where page == "CommonSettingsPage":
            return { self.model.openDebugFolder(.reward) }
        case "ChooseGameScreenshotDirectoryCommand" where page == "CommonSettingsPage":
            return { self.model.chooseDebugFolder(.game) }
        case "ChooseRewardScreenshotDirectoryCommand" where page == "CommonSettingsPage":
            return { self.model.chooseDebugFolder(.reward) }
        case "ResetGameScreenshotDirectoryCommand" where page == "CommonSettingsPage":
            return { self.model.setDebugFolder(.game, directory: nil) }
        case "ResetRewardScreenshotDirectoryCommand" where page == "CommonSettingsPage":
            return { self.model.setDebugFolder(.reward, directory: nil) }
        case "EditSkillCdConfigCommand" where page == "TriggerSettingsPage":
            return openSkillCooldownRules
        case "OpenMapMaskSettingsCommand" where page == "TriggerSettingsPage":
            return openMapMaskSettings
        case "StartCaptureTestCommand":
            return { self.openCapturePicker(.test) }
        case "ManualPickWindowCommand":
            return { self.openCapturePicker(.manual) }
        case "SelectInstallPathCommand":
            return model.selectGenshinInstallPath
        case "DetectGenshinInstallPathCommand":
            return model.detectGenshinInstallPath
        case "OpenBlacklistModeConfigCommand":
            return { self.openPickRules(.blacklist) }
        case "OpenWhitelistModeConfigCommand":
            return { self.openPickRules(.whitelist) }
        case "SaveCommand" where page.hasPrefix("AutoPick"):
            return savePickRules
        case "CancelCommand" where page.hasPrefix("AutoPick"):
            return { self.closePickRules?() }
        case "OpenDevToolsCommand" where page == "MapPathingPage":
            return { self.dialog = .routes }
        case "OpenLocalScriptRepoCommand" where page == "MapPathingPage":
            return { self.dialog = .routeRepository }
        case "OpenSettingsCommand" where page == "MapPathingPage":
            return { self.dialog = .routeSettings }
        case "OpenScriptsFolderCommand" where page == "MapPathingPage":
            return openRoutesFolder
        case "OpenScriptsFolderCommand" where page == "JsListPage":
            return { self.dialog = .scripts }
        case "AddScriptGroupCommand" where model.canStartMapTask:
            return presentCreateScriptGroupPrompt
        case "StartScriptGroupCommand" where model.canStartMapTask:
            guard let group = selectedGroup, group.entries.contains(where: \.enabled) else { return nil }
            return { self.model.startMapGroup(group) }
        case "OpenScriptGroupSettingsCommand", "AddJsScriptCommand", "AddPathingCommand",
             "RenameScriptGroupCommand", "CopyScriptGroupCommand", "DeleteScriptGroupCommand":
            return { self.dialog = .dispatcher }
        case "ChangeBannerImageCommand":
            return changeBanner
        case "ResetBannerImageCommand":
            return { self.banner = nil }
        default: return nil
        }
    }

    /// 新建配置组必须先通过名称弹窗，确认后才写入列表。
    func presentCreateScriptGroupPrompt() {
        groupPrompt = GroupPrompt(kind: .create, initialName: "")
    }

    /// 打开重命名弹窗，并带入当前组名供用户全选替换。
    func presentRenameScriptGroupPrompt(_ id: UUID) {
        guard let group = model.maps.groups.first(where: { $0.id == id }) else { return }
        groupPrompt = GroupPrompt(kind: .rename(id), initialName: group.name)
    }

    /// 打开复制弹窗，沿用原版将当前组名作为初始输入。
    func presentCopyScriptGroupPrompt(_ id: UUID) {
        guard let group = model.maps.groups.first(where: { $0.id == id }) else { return }
        groupPrompt = GroupPrompt(kind: .copy(id), initialName: group.name)
    }

    func cancelGroupPrompt() {
        groupPrompt = nil
    }

    /// 校验并提交名称操作；返回错误时保留弹窗并显示原因。
    func commitGroupPrompt(_ rawName: String) -> String? {
        guard let prompt = groupPrompt else { return nil }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "配置组名称不能为空。" }

        let groups = model.maps.groups
        switch prompt.kind {
        case .create:
            guard !groups.contains(where: { $0.name == name }) else {
                return "配置组 \(name) 已经存在，请勿重复添加。"
            }
            let group = MapDispatchGroup(name: name)
            model.maps.groups.append(group)
            selectedGroupID = group.id

        case .rename(let id):
            guard let index = groups.firstIndex(where: { $0.id == id }) else {
                groupPrompt = nil
                return nil
            }
            if groups[index].name == name {
                groupPrompt = nil
                return nil
            }
            guard !groups.contains(where: { $0.id != id && $0.name == name }) else {
                return "配置组 \(name) 已经存在，重命名失败。"
            }
            model.maps.groups[index].name = name

        case .copy(let id):
            guard let source = groups.first(where: { $0.id == id }) else {
                groupPrompt = nil
                return nil
            }
            guard !groups.contains(where: { $0.name == name }) else {
                return "配置组 \(name) 已经存在，复制失败。"
            }
            var copy = source
            copy.id = UUID()
            copy.name = name
            copy.entries = source.entries.map { entry in
                var copiedEntry = entry
                copiedEntry.id = UUID()
                return copiedEntry
            }
            model.maps.groups.append(copy)
            selectedGroupID = copy.id
        }

        groupPrompt = nil
        saveGroups()
        return nil
    }

    /// 与 Windows 版一致，删除后把选择移到同位置下一组或最后一组。
    func deleteScriptGroup(_ id: UUID) {
        guard let index = model.maps.groups.firstIndex(where: { $0.id == id }) else { return }
        model.maps.groups.remove(at: index)
        if selectedGroupID == id {
            selectedGroupID = model.maps.groups.indices.contains(index)
                ? model.maps.groups[index].id
                : model.maps.groups.last?.id
        }
        if nextGroupID == id {
            nextGroupID = nil
        }
        saveGroups()
    }

    /// 连续执行按钮稍后从此组开始；标记沿用原版运行时状态。
    func setNextScriptGroup(_ id: UUID) {
        guard model.maps.groups.contains(where: { $0.id == id }) else { return }
        nextGroupID = id
    }

    func refreshRoutes() {
        defer {
            if let selectedRouteFile, !routeFiles.contains(selectedRouteFile) { self.selectedRouteFile = nil }
        }
        guard let files = FileManager.default.enumerator(at: MapRouteLibrary.routes,
                                                        includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                        options: [.skipsHiddenFiles]) else {
            routeFiles = []
            return
        }
        routeFiles = files.compactMap { $0 as? URL }.filter {
            guard $0.pathExtension.lowercased() == "json",
                  let values = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink != true
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// 自动演奏页的界面状态。曲库扫描和播放后端尚未接入。
    /// 接入原版 Silero 诊断卡片的数据和录音按钮。
    private func storyDiagnosticValue(_ binding: String) -> String? {
        guard binding.hasPrefix("VoiceDiagnosticState.") else { return nil }
        let audio = model.storyAudio
        switch binding {
        case "VoiceDiagnosticState.VerdictText": return audio.verdict
        case "VoiceDiagnosticState.Probability": return String(audio.reading?.probability ?? 0)
        case "VoiceDiagnosticState.ProbabilityText": return audio.reading?.probability.formatted(.percent.precision(.fractionLength(0))) ?? "—"
        case "VoiceDiagnosticState.RmsText": return audio.reading?.rms.formatted(.number.precision(.fractionLength(4))) ?? "—"
        case "VoiceDiagnosticState.PeakText": return audio.reading?.peak.formatted(.number.precision(.fractionLength(4))) ?? "—"
        case "VoiceDiagnosticState.StatusText": return audio.status
        case "VoiceDiagnosticState.DecisionText": return audio.decision
        case "VoiceDiagnosticState.ThresholdText": return "人声 ≥ 60% · 疑似人声 > 35% · 起播确认 160 毫秒 · 静音确认 1.5 秒"
        case "VoiceDiagnosticState.RecordingStatusText": return audio.recordingStatus
        case "VoiceDiagnosticState.RecordingButtonText": return audio.isRecording ? "停止录音" : "开始录音"
        default: return nil
        }
    }

    private func musicValue(_ binding: String) -> String? {
        switch binding {
        case "ViewModel.MusicFolderDisplayText": return "尚未选择曲谱目录"
        case "ViewModel.SelectedFormatFilter": return musicFormatFilter
        case "ViewModel.SelectedInstrumentFilter": return musicInstrumentFilter
        case "ViewModel.HasMusicItems": return "false"
        case "ViewModel.IsRefreshing": return "false"
        case "ViewModel.LibraryStatusText": return "尚未选择有效的曲谱目录"
        case "ViewModel.CurrentPositionMilliseconds": return "0"
        case "ViewModel.TotalDurationMilliseconds": return "1"
        case "ViewModel.CurrentTimeText": return "00:00"
        case "ViewModel.TotalTimeText": return "00:00"
        case "ViewModel.CurrentTrackName": return "未播放"
        case "ViewModel.PlayPauseSymbol": return "Play24"
        case "ViewModel.PlaybackModeSymbol": return musicPlaybackMode.symbol
        case "ViewModel.PlaybackModeToolTip": return "播放模式：\(musicPlaybackMode.name)（点击切换）"
        case "ViewModel.IsGuidedPlayMode": return String(musicGuidedPlayMode)
        case "ViewModel.IsGuidedPlaying": return "false"
        case "ViewModel.GuidedStatusText": return ""
        case "ViewModel.IsPlaying": return "false"
        case "ViewModel.IsPaused": return "false"
        case "ViewModel.InputModeDisplayText": return musicUsesBackgroundInput ? "后台" : "前台"
        case "ViewModel.InputModeToolTip":
            return musicUsesBackgroundInput
                ? "已选后台输入。曲库播放尚未移植。"
                : "已选前台输入。曲库播放尚未移植。"
        case "ViewModel.UseBackgroundInput": return String(musicUsesBackgroundInput)
        default: return nil
        }
    }

    /// 让自动演奏页保持原版可用外观；未接入的入口通过 Toast 说明状态。
    private func musicAction(_ name: String) -> (() -> Void)? {
        switch name {
        case "CyclePlaybackModeCommand":
            return {
                self.musicPlaybackModeIndex = (self.musicPlaybackModeIndex + 1) % 3
            }
        case "ChooseFolderCommand", "OpenFolderCommand", "DeleteMusicFolderCommand",
             "OpenSettingsCommand", "SelectMusicFolderCommand", "RefreshCommand",
             "PlaySelectedCommand", "PreviousCommand", "PlayPauseCommand", "NextCommand",
             "StopCommand", "BeginSeekCommand", "SeekCommand":
            return { self.model.presentMessage("自动演奏曲库功能尚未移植。") }
        default:
            return nil
        }
    }

    func openRoute(_ file: URL) {
        do {
            try model.maps.open(file)
            dialog = .routes
        } catch { model.showMapError(error) }
    }

    func runRoute(_ file: URL) {
        do { model.startRoute(try MapRouteLibrary.read(file)) } catch { model.showMapError(error) }
    }

    func entryEnabled(_ id: UUID) -> Binding<Bool> {
        Binding(get: {
            self.selectedGroup?.entries.first { $0.id == id }?.enabled ?? false
        }, set: { value in
            let maps = self.model.maps
            guard let group = maps.groups.firstIndex(where: { $0.id == self.selectedGroup?.id }),
                  let entry = maps.groups[group].entries.firstIndex(where: { $0.id == id }) else { return }
            maps.groups[group].entries[entry].enabled = value
            self.saveGroups()
        })
    }

    private func saveGroups() {
        do { try model.maps.saveGroups() } catch { model.showMapError(error) }
    }

    func selectPickMode(_ mode: PickNameFilter.Mode) {
        model.pickFilterMode = mode
        model.nameFilterEnabled = true
    }

    func preparePickRules(_ mode: PickNameFilter.Mode) {
        pickRuleMode = mode
        switch mode {
        case .blacklist:
            pickDraft = PickDraft(pick: model.blacklistAllowedNames, exclude: model.blacklistExcludedNames,
                                  fuzzy: model.blacklistFuzzyNames, pickEnabled: model.blacklistAllowedEnabled)
        case .whitelist:
            pickDraft = PickDraft(pick: model.whitelistAllowedNames, exclude: model.whitelistExcludedNames,
                                  excludeEnabled: model.whitelistExcludedEnabled)
        }
    }

    private func savePickRules() {
        switch pickRuleMode {
        case .blacklist:
            model.blacklistAllowedNames = pickDraft.pick
            model.blacklistExcludedNames = pickDraft.exclude
            model.blacklistFuzzyNames = pickDraft.fuzzy
            model.blacklistAllowedEnabled = pickDraft.pickEnabled
        case .whitelist:
            model.whitelistAllowedNames = pickDraft.pick
            model.whitelistExcludedNames = pickDraft.exclude
            model.whitelistExcludedEnabled = pickDraft.excludeEnabled
        default: return
        }
        closePickRules?()
    }

    private func openRoutesFolder() {
        do {
            try FileManager.default.createDirectory(at: MapRouteLibrary.routes, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([MapRouteLibrary.routes])
        } catch { model.showMapError(error) }
    }

    private func changeBanner() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.begin { response in if response == .OK { self.banner = panel.url } }
    }

    private struct PickDraft {
        var pick = ""
        var exclude = ""
        var fuzzy = ""
        var pickEnabled = false
        var excludeEnabled = false
    }

    private static let documentation = [
        "GoToWikiUrlCommand": "doc.html",
        "GoToAutoFightUrlCommand": "feats/task/domain.html",
        "GoToAutoMusicGameUrlCommand": "feats/task/music.html",
        "GoToPathingUrlCommand": "feats/autos/pathing.html",
        "GoToJsScriptUrlCommand": "feats/autos/jsscript.html",
        "GoToScriptGroupUrlCommand": "feats/autos/dispatcher.html"
    ].compactMapValues { URL(string: "https://www.bettergi.com/" + $0) }
}
