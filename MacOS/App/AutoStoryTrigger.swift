import AppKit
import Carbon.HIToolbox
import CoreGraphics
import os

/// 对话选择、延迟与连续任务共用一条状态机，每次动作使用当前帧的识别结果。
@MainActor
final class AutoStoryTrigger {
    private enum FollowUp {
        case daily(confirmed: Bool)
        case collect
        case reDispatch
        case exitExpedition
        case goods(remaining: [CGPoint], count: Int)
        case placeGoods(remaining: [CGPoint], count: Int)
        case deliverGoods
    }

    /// 用识别到的文字和位置区分两个连续出现的选项列表。
    private struct Target: Equatable {
        let box: AutoStoryBox
        let text: String
    }

    private struct PendingOption {
        let target: Target
        let since: ContinuousClock.Instant
        let voice: Bool
        var fallbackSince: ContinuousClock.Instant?
    }

    private let settings: AutoStorySettings
    /// 每轮截图流开始时由主模型明确允许手柄输入。
    var controllerModeEnabled = false
    /// 手柄总开关关闭时，黑屏、对白和邀约均遵循原有的非手柄处理。
    private var usesController: Bool { controllerModeEnabled && settings.enabled(.controllerInput) }
    private let audio: AutoStoryAudio
    /// 选项、手柄焦点和对白共用当前会话的识别器。
    private let vision: AutoStoryVision
    /// 简介独立识别和展示，绝不参与选项决策和按键发送。
    private let synopsis: StorySynopsisController
    private let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "AutoStory")
    /// 同时记录对话和手柄布局，便于区分识别失败与输入失败。
    private var lastTalkRecognition: (talk: Bool, controller: Bool, narration: Bool)?
    /// 缓存手柄画面与操作状态，避免对同一画面逐帧写日志。
    private var lastControllerStatus: String?
    private var lastInputKind: String?
    private var prepared = false
    /// 普通对白连续推进单独计时，不延长回复选项的等待。
    private var advanceTiming = StoryAdvanceTiming()
    /// 普通对白按键后仍保留原来的手柄选项防误触时间。
    private var controllerChoiceAfter = ContinuousClock.now
    private var hangoutCoolingUntil = ContinuousClock.now
    private var nextBlack = ContinuousClock.now
    private var nextDialog = ContinuousClock.now
    private var lastTalk: ContinuousClock.Instant?
    private var closePageSince: ContinuousClock.Instant?
    private var pendingOption: PendingOption?
    private var pendingAdvance: ContinuousClock.Instant?
    private var lastChoiceSignal: ContinuousClock.Instant?
    /// 焦点未移动时只补试一次左摇杆，然后等待画面或玩家改变选择。
    private var controllerMove: (target: Target, focus: CGPoint, triedStick: Bool)?
    /// 失焦或停用后丢弃上一轮异步识别，即使重新打开时仍显示同一页回复。
    private var replySession: UInt64 = 0
    /// 只重置对话操作，不中断正在显示的剧情简介。
    private var dialogueRevision: UInt64 = 0
    /// 单条普通回复缺少焦点图标时，等下一次截图复核同一条回复，避免在列表淡入时误按。
    private var singleReply: (target: Target, seen: ContinuousClock.Instant)?
    private var followUp: FollowUp?
    private var earliestAction = ContinuousClock.now
    private var followUpExpires = ContinuousClock.now
    private var followUpBounds: CGRect?
    private var handlesScreen = false

    init(settings: AutoStorySettings, audio: AutoStoryAudio, vision: AutoStoryVision = AutoStoryVision(),
         synopsis: StorySynopsisController? = nil) {
        self.settings = settings
        self.audio = audio
        self.vision = vision
        self.synopsis = synopsis ?? StorySynopsisController(settings: settings)
    }

    func prepare() async {
        guard !prepared else { return }
        prepared = true
        await vision.warmUp()
    }

    /// 只有临近剧情检测且剧情尚未占用画面时，才在另一条队列提前跑同帧拾取识别。
    var canPreparePickConcurrently: Bool { !handlesScreen && ContinuousClock.now >= advanceTiming.nextCheck }

    /// 切换快进或独立回复开关后，原先等待语音、延迟或焦点变化的回复均失效。
    private func refreshDialogueSettings() {
        guard dialogueRevision != settings.dialogueRevision else { return }
        dialogueRevision = settings.dialogueRevision
        replySession &+= 1
        pendingAdvance = nil
        clearOption()
        controllerMove = nil
        singleReply = nil
        lastChoiceSignal = nil
        lastControllerStatus = nil
    }

    /// 返回剧情是否占有画面，避免拾取把对话交互键当作地面拾取。
    func process(_ image: CGImage, displayedAt: ContinuousClock.Instant, maxAge: Duration,
                 source: PlayCoverGame.WindowSource, app: NSRunningApplication, windowSize: CGSize?,
                 key: String, keyCode: Int,
                 isCurrent: @MainActor () -> Bool, report: (String) -> Void,
                 receivedFrame: () -> Void) async throws -> Bool {
        let now = ContinuousClock.now
        guard now >= advanceTiming.nextCheck else { return handlesScreen }
        refreshDialogueSettings()
        let revision = dialogueRevision
        guard isCurrent(), now - displayedAt <= maxAge,
              let bounds = PlayCoverGame.windowBounds(source.windowID, processID: app.processIdentifier),
              bounds.size == windowSize else { return true }
        advanceTiming.beginCheck(at: now)
        if followUp != nil, now >= followUpExpires || followUpBounds != bounds { followUp = nil }
        if followUp != nil, now < earliestAction { return true }

        var checks: AutoStoryVision.Checks = []
        let sinceTalk = lastTalk.map { now - $0 }
        if settings.enabled(.closePopups), sinceTalk.map({ $0 < .seconds(10) }) == true { checks.insert(.popups) }
        if settings.enabled(.submit), sinceTalk.map({ $0 < .seconds(3) }) == true { checks.insert(.goods) }
        if settings.enabled(.hangout) { checks.insert(.hangout) }
        switch followUp {
        case .daily: checks.insert(.daily)
        case .collect: checks.insert(.expedition)
        case .reDispatch: checks.insert(.expeditionRepeat)
        case .goods: checks.insert(.goods)
        case .placeGoods: checks.insert(.goodsConfirm)
        case .deliverGoods: checks.insert(.goodsDeliver)
        case .exitExpedition: checks.insert(.expeditionRepeat)
        case nil: break
        }

        guard let frame = try await vision.recognize(image, checks: checks, key: key) else {
            handlesScreen = false
            return false
        }
        try Task.checkCancellation()
        guard valid() else { return true }
        receivedFrame()
        let observation = frame.observation
        synopsis.observe(frame, app: app, windowID: source.windowID)
        let narration = observation.controllerContinue != nil
        // 不允许普通对白积累的确认延迟直接带到独白页，反向切换时也清空。
        if lastTalkRecognition?.narration != narration { pendingAdvance = nil }
        if lastTalkRecognition?.talk != observation.talk || lastTalkRecognition?.controller != observation.controllerTalk
            || lastTalkRecognition?.narration != narration {
            lastTalkRecognition = (observation.talk, observation.controllerTalk, narration)
            logger.notice("剧情画面 \(image.width) × \(image.height)，对话标识 \(observation.talk)，手柄布局 \(observation.controllerTalk)，黑底叙事 \(narration)，普通选项 \(observation.options.count)。")
        }
        let canSkipHangout = settings.enabled(.hangout) && settings.enabled(.hangoutSkip)
            && (observation.talk || sinceTalk.map { $0 < .seconds(10) } == true)
        handlesScreen = observation.talk || observation.black || followUp != nil
            || (canSkipHangout && observation.skip != nil)

        func valid() -> Bool {
            !Task.isCancelled && isCurrent() && settings.enabled(.enabled)
                && settings.dialogueRevision == revision
                && ContinuousClock.now - displayedAt <= maxAge
                && PlayCoverGame.windowBounds(source.windowID, processID: app.processIdentifier) == bounds
        }

        func logInput(_ kind: String) {
            guard lastInputKind != kind else { return }
            lastInputKind = kind
            logger.notice("自动剧情已向前台原神发送输入：\(kind, privacy: .public)。")
        }

        @discardableResult
        func click(_ position: CGPoint, _ message: String) async throws -> Bool {
            guard valid() else { return false }
            let point = CGPoint(x: bounds.minX + bounds.width * (frame.content.minX + position.x * frame.content.width),
                                y: bounds.minY + bounds.height * (frame.content.minY + position.y * frame.content.height))
            guard CGDisplayBounds(CGMainDisplayID()).contains(point) || NSScreen.screens.contains(where: { screen in
                guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
                return CGDisplayBounds(number.uint32Value).contains(point)
            }) else { return false }
            guard CGPreflightPostEventAccess(),
                  let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
                  let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
            else { throw PlayCoverGame.failure("无法发送剧情鼠标事件，请检查辅助功能权限。") }
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            down.post(tap: .cghidEventTap)
            defer {
                if PlayCoverGame.isForeground(app) { up.post(tap: .cghidEventTap) }
                else if !app.isTerminated { up.postToPid(app.processIdentifier) }
            }
            logInput("鼠标点击")
            report("自动剧情：\(message)")
            try await Task.sleep(for: .milliseconds(32))
            return true
        }

        /// 每个阶段使用当前窗口几何，移动或缩放会取消连续点击。
        func move(to state: FollowUp, after delay: Duration, timeout: Duration) {
            followUp = state
            followUpBounds = bounds
            earliestAction = .now + delay
            followUpExpires = .now + timeout
            handlesScreen = true
        }

        @discardableResult
        func tap(_ code: Int, _ message: String) async throws -> Bool {
            guard valid() else { return false }
            try await PlayCoverGame.tap(code, in: app, holdDuration: .milliseconds(32))
            logInput(code == kVK_Space ? "空格推进" : "剧情按键")
            report("自动剧情：\(message)")
            return true
        }

        // 切换输入布局时丢弃另一种布局的选项位置，防止复用旧的语音或延迟状态。
        if let pendingHangout, pendingHangout.controller != observation.controllerTalk {
            self.pendingHangout = nil
            clearOption()
        }
        if observation.controllerTalk {
            // 已进入手柄布局，结束上一段键鼠对白可能遗留的坐标点击。
            followUp = nil
            lastTalk = nil
            closePageSince = nil
            guard usesController else {
                replySession &+= 1
                logController(observation, "手柄模式未开启")
                return true
            }
            try await processController(frame, now: now, valid: valid) { button, message in
                guard valid(), usesController else {
                    logController(observation, "输入前画面已失效或手柄模式已关闭")
                    return false
                }
                try await PlayCoverGame.tapController(button, in: app)
                report("自动剧情：\(message)")
                return true
            }
            return true
        }

        lastControllerStatus = nil
        controllerMove = nil
        singleReply = nil
        switch followUp {
        case .daily(let confirmed):
            if observation.reward {
                if try await click(CGPoint(x: 0.5, y: 5.0 / 6), "关闭每日委托奖励") { followUp = nil }
                return true
            }
            if !confirmed, let confirm = observation.confirm,
               try await click(frame.point(confirm), "确认领取每日委托奖励") {
                followUp = .daily(confirmed: true)
                earliestAction = .now + .milliseconds(200)
                return true
            }
        case .collect:
            if let collect = observation.collect, try await click(frame.point(collect), "领取探索派遣奖励") {
                move(to: .reDispatch, after: .milliseconds(1100), timeout: .seconds(5))
            }
            return true
        case .reDispatch:
            if let reDispatch = observation.repeatExpedition, try await click(frame.point(reDispatch), "再次派遣") {
                move(to: .exitExpedition, after: .milliseconds(500), timeout: .seconds(3))
            }
            return true
        case .exitExpedition:
            if observation.talk || observation.main { followUp = nil }
            else if try await tap(kVK_Escape, "退出探索派遣") { followUp = nil }
            return true
        case .goods(let remaining, let count):
            guard observation.goodsScreen, let next = remaining.first else { return true }
            if try await click(next, "选择第 \(count + 1) 项物品") {
                move(to: .placeGoods(remaining: Array(remaining.dropFirst()), count: count + 1),
                     after: .milliseconds(650), timeout: .seconds(3))
            }
            return true
        case .placeGoods(let remaining, let count):
            if let confirm = observation.confirm, try await click(frame.point(confirm), "放入第 \(count) 项物品") {
                if remaining.isEmpty {
                    move(to: .deliverGoods, after: .milliseconds(500), timeout: .seconds(3))
                } else {
                    move(to: .goods(remaining: remaining, count: count), after: .milliseconds(200), timeout: .seconds(3))
                }
            }
            return true
        case .deliverGoods:
            if observation.goodsScreen, let confirm = observation.confirm,
               try await click(frame.point(confirm), "交付物品") { followUp = nil }
            return true
        case nil: break
        }

        if settings.enabled(.hangout) {
            if observation.talk, !observation.hangout.isEmpty {
                pendingAdvance = nil
                guard now >= hangoutCoolingUntil else { return true }
                let options = try await vision.options(in: frame, hangout: true)
                guard valid(), settings.enabled(.hangout) else { return true }
                synopsis.responses(options.map(\.text))
                let competingPrompt = !observation.options.isEmpty || observation.exclamation != nil || observation.interaction
                let replies = competingPrompt ? options.filter { !AutoHangoutRoute.normalize($0.text).isEmpty } : options
                if let chosen = chooseHangout(from: replies) {
                    handlesScreen = true
                    lastTalk = now
                    closePageSince = nil
                    guard canChooseHangout(chosen, now: now, controller: false) else { return true }
                    if try await click(frame.point(chosen.box), "邀约 · \(chosen.text.isEmpty ? "选择分支" : chosen.text)") {
                        self.pendingHangout = nil
                        clearOption()
                        hangoutCoolingUntil = .now + .milliseconds(1200)
                    }
                    return true
                }
                if !competingPrompt { return true }
            }
            // 等待过程中偶尔漏识别一帧时，保留计时并暂缓默认回复。
            if let pendingHangout, now - pendingHangout.lastSeen < .milliseconds(700) {
                handlesScreen = true
                pendingAdvance = nil
                return true
            }
        }
        if pendingHangout != nil {
            pendingHangout = nil
            clearOption()
        }

        let voiceMaximum = voiceWaitMaximum
        let showsChoice = observation.talk && (
            !observation.options.isEmpty || observation.exclamation != nil || observation.interaction
                || !observation.hangout.isEmpty
        )
        if showsChoice { lastChoiceSignal = now }
        if voiceMaximum > .zero, !showsChoice,
           lastChoiceSignal.map({ now - $0 < .milliseconds(700) }) == true {
            // 选项淡入或短暂漏识别时保留正在等待的目标，防止空格选中游戏默认回复。
            pendingAdvance = nil
            return true
        }

        if observation.talk {
            lastTalk = now
            closePageSince = nil
            if !observation.options.isEmpty || observation.exclamation != nil {
                pendingAdvance = nil
                guard now >= nextDialog else { return true }
                // 暂停选项时仍可为简介读取回复，但禁止普通选项、任务和自定义关键词触发点击。
                guard settings.allowsDialogueReplies || (synopsis.allowsDisplay && settings.synopsis.enabled) else { return true }
                let options = try await vision.options(in: frame, hangout: false)
                // 识别进程预热或本帧文字不完整时，不提交任何回复或任务选项。
                guard valid(), options.count == observation.options.count else { return true }
                synopsis.responses(options.map(\.text))
                guard settings.allowsDialogueReplies else { return true }
                let option = chooseOption(from: options)
                let service = option?.service
                if let exclamation = observation.exclamation,
                   prefersTask(exclamation, over: option, in: options) {
                    let target = Target(box: exclamation, text: "任务选项")
                    if canChoose(target, now: now), try await click(frame.point(exclamation), target.text) { clearOption() }
                    return true
                }
                guard let option else { clearOption(); return true }
                let target = Target(box: option.box, text: option.text)
                guard canChoose(target, now: now) else { return true }
                let label = service?.title ?? (option.text.isEmpty ? "点击对话选项" : option.text)
                let point = CGPoint(x: (option.box.rect.minX + min(30, option.box.rect.width / 2)) / frame.size.width,
                                    y: option.box.rect.midY / frame.size.height)
                if try await click(point, label) {
                    clearOption()
                    nextDialog = .now + .milliseconds(200)
                    if let service {
                        logger.notice("自动剧情选择凯瑟琳的\(service.title, privacy: .public)选项。")
                        switch service {
                        case .daily:
                            move(to: .daily(confirmed: false), after: .milliseconds(800), timeout: .seconds(10))
                        case .expedition:
                            move(to: .collect, after: .milliseconds(800), timeout: .seconds(4))
                        }
                    }
                }
                return true
            }
            if observation.interaction {
                pendingAdvance = nil
                guard settings.allowsDialogueReplies, settings.choice != .manual else { clearOption(); return true }
                let prompt = AutoStoryBox(x: 0, y: 0, width: 0, height: 0, selected: false, orange: false)
                if canChoose(Target(box: prompt, text: key), now: now),
                   try await tap(keyCode, "按下交互键 \(key)") { clearOption() }
                return true
            }

            clearOption()
            if let skip = observation.skip, canSkipHangout, now >= hangoutCoolingUntil,
               try await click(frame.point(skip), "跳过邀约已读剧情") {
                hangoutCoolingUntil = .now + .milliseconds(1200)
                return true
            }
            if settings.enabled(.quick), now >= hangoutCoolingUntil {
                pendingAdvance = pendingAdvance ?? now
                let pressedAt = ContinuousClock.now
                let interval = settings.duration(.advanceInterval)
                if let pendingAdvance, now - pendingAdvance >= settings.duration(.confirmDelay),
                   voiceAllowsAdvance(since: pendingAdvance, maximum: voiceMaximum),
                   advanceTiming.canAdvance(at: pressedAt, interval: interval),
                   try await tap(kVK_Space, "推进对话") {
                    advanceTiming.didAdvance(at: pressedAt, interval: interval)
                    self.pendingAdvance = nil
                }
            } else {
                pendingAdvance = nil
            }
            return true
        }

        clearOption()
        pendingAdvance = nil
        if let skip = observation.skip, canSkipHangout, now >= hangoutCoolingUntil,
           try await click(frame.point(skip), "跳过邀约已读剧情") {
            hangoutCoolingUntil = .now + .milliseconds(1200)
            return true
        }
        if !observation.goods.isEmpty {
            move(to: .goods(remaining: observation.goods.map(frame.point), count: 0), after: .zero, timeout: .seconds(3))
            return true
        }
        if let triangle = observation.triangle {
            handlesScreen = true
            if try await click(frame.point(triangle), "关闭道具弹页") { lastTalk = .now }
            return true
        }
        if observation.characterPopup {
            handlesScreen = true
            if try await click(CGPoint(x: 0.05, y: 0.09), "关闭角色介绍弹页") { lastTalk = .now }
            return true
        }
        if observation.closePage {
            handlesScreen = true
            closePageSince = closePageSince ?? now
            if let closePageSince, now - closePageSince >= .milliseconds(200),
               try await tap(kVK_Escape, "关闭剧情弹页") { self.closePageSince = nil }
            return true
        }
        closePageSince = nil
        if observation.black, settings.enabled(.quick), !usesController, now >= nextBlack,
           try await click(CGPoint(x: 0.5, y: 0.5), "推进黑屏剧情") {
            nextBlack = .now + .milliseconds(1200)
        }
        return handlesScreen
    }

    /// 仅记录识别数量、位置和固定操作说明，不将 OCR 内容或自定义关键词写入系统日志。
    private func logController(_ observation: AutoStoryObservation, _ state: StaticString,
                               targetY: Int? = nil, sent: PlayCoverGame.EmulatedControllerButton? = nil) {
        let focus = observation.controllerHangoutFocus.map { "\($0.x),\($0.y)" }
            ?? observation.controllerFocusY.map { String($0) } ?? "未知"
        let target = targetY.map { "，目标 Y \($0)" } ?? ""
        let input = sent.map { "，已发送 \($0.rawValue)" } ?? ""
        let status = "普通选项 \(observation.options.count)，任务图标 \(observation.exclamation != nil)，邀约 \(observation.hangout.count)，焦点 \(focus)\(target)，\(state)\(input)"
        guard status != lastControllerStatus else { return }
        lastControllerStatus = status
        logger.notice("自动剧情手柄：\(status, privacy: .public)。")
    }

    /// 先复用选项规则，再按当前焦点决定移动一步或确认。每个动作后等新画面复核。
    func processController(
        _ frame: AutoStoryVision.Frame, now: ContinuousClock.Instant, valid: () -> Bool,
        press: (PlayCoverGame.EmulatedControllerButton, String) async throws -> Bool
    ) async throws {
        guard usesController else { return }
        refreshDialogueSettings()
        let observation = frame.observation
        guard now >= hangoutCoolingUntil else { return }
        if !observation.hangout.isEmpty {
            pendingAdvance = nil
            lastChoiceSignal = now
            singleReply = nil
            guard settings.enabled(.hangout) else {
                pendingHangout = nil
                controllerMove = nil
                logController(observation, "自动邀约未开启，等待手动选择")
                return
            }
            guard now >= nextDialog, now >= controllerChoiceAfter else { return }
            try await processControllerHangout(frame, now: now, valid: valid, press: press)
            return
        }

        // 图标动画可能只留下一帧普通气泡，不能在此时按普通回复规则提交。
        if let pendingHangout {
            guard now - pendingHangout.lastSeen >= .milliseconds(700) else { return }
            self.pendingHangout = nil
            controllerMove = nil
            clearOption()
        }
        if !observation.options.isEmpty || observation.exclamation != nil {
            pendingAdvance = nil
            lastChoiceSignal = now
            // 不记录每次按键后的短暂冷却，以免与重复输入交替刷屏。
            guard now >= nextDialog, now >= controllerChoiceAfter else { return }
            guard !observation.controllerHangoutHearts else {
                logController(observation, "邀约选项尚未识别完整")
                return
            }

            // 慢速识别只生成文字。焦点、关键词规则和按键许可均在复核成功的当前帧重新取得。
            guard settings.allowsDialogueReplies || (synopsis.allowsDisplay && settings.synopsis.enabled) else {
                logController(observation, "快速推进已关闭，等待手动回复")
                return
            }
            let session = replySession
            let replies = await vision.controllerOptions(in: frame, session: session)
            guard session == replySession, settings.dialogueRevision == dialogueRevision, valid() else {
                logController(observation, "选项复核后画面已失效，等待新帧")
                return
            }
            guard let options = replies, options.count == observation.options.count else {
                singleReply = nil
                logController(observation, "等待识别完整回复列表")
                return
            }
            synopsis.responses(options.map(\.text))
            // 只读模式不得移动焦点或发送确认，包括单条回复、任务选项与自定义优先项。
            guard settings.allowsDialogueReplies else {
                logController(observation, "快速推进已关闭，等待手动回复")
                return
            }
            let option = chooseOption(from: options)
            let target: Target
            if let task = observation.exclamation, prefersTask(task, over: option, in: options) {
                target = Target(box: task, text: "任务选项")
            } else if let option, option.service == nil {
                target = Target(box: option.box, text: option.text)
            } else {
                if option?.service != nil {
                    logController(observation, "等待手动选择服务")
                } else if settings.choice == .manual {
                    logController(observation, "已设置为不选择选项")
                } else {
                    logController(observation, "选项规则暂停或无可选回复")
                }
                clearOption()
                controllerMove = nil
                singleReply = nil
                return
            }

            let targetY = Int(target.box.rect.midY)
            let focus: Int
            if let current = observation.controllerFocusY {
                singleReply = nil
                focus = current
            } else if options.count == 1, observation.exclamation == nil,
                      !observation.controllerAdvance, !target.text.isEmpty, option?.service == nil {
                // 仅对规则已允许的普通回复做兜底，多选、任务和服务仍需明确的焦点。
                defer { singleReply = (target, now) }
                guard let previous = singleReply, previous.target == target,
                      now - previous.seen < .milliseconds(700) else {
                    logController(observation, "等待单条回复稳定", targetY: targetY)
                    return
                }
                focus = targetY
            } else {
                singleReply = nil
                logController(observation, "未识别到唯一焦点", targetY: targetY)
                return
            }
            guard canChoose(target, now: now) else {
                if pendingOption?.voice == true, pendingOption?.fallbackSince == nil {
                    logController(observation, "等待选项语音", targetY: targetY)
                } else {
                    logController(observation, "等待选项延迟", targetY: targetY)
                }
                return
            }
            let position = CGPoint(x: target.box.rect.midX, y: CGFloat(focus))
            if try await moveController(to: target, from: position, observation: observation, press: press) { return }
            controllerMove = nil
            let confirm = settings.controllerConfirm
            if try await press(confirm, target.text.isEmpty ? "确认手柄回复" : target.text) {
                logController(observation, "确认回复", targetY: targetY, sent: confirm)
                replySession &+= 1
                singleReply = nil
                clearOption()
                nextDialog = .now + .milliseconds(350)
            }
            return
        }

        clearOption()
        controllerMove = nil
        singleReply = nil
        // 只有好感度栏与已读跳过文字同时出现才按 Y，分支、普通回复和服务选项始终优先。
        if observation.controllerHangoutHearts, settings.enabled(.hangout), settings.enabled(.hangoutSkip),
           now >= nextDialog, now >= controllerChoiceAfter, lastChoiceSignal.map({ now - $0 >= .milliseconds(700) }) ?? true,
           try await vision.showsControllerSkip(in: frame) {
            guard valid(), settings.enabled(.hangout), settings.enabled(.hangoutSkip) else { return }
            if try await press(.north, "跳过邀约已读剧情") {
                logController(observation, "跳过邀约已读剧情", sent: .north)
                pendingAdvance = nil
                hangoutCoolingUntil = .now + .milliseconds(1200)
            }
            return
        }
        guard observation.controllerAdvance, settings.enabled(.quick), now >= nextDialog,
              lastChoiceSignal.map({ now - $0 >= .milliseconds(700) }) ?? true else {
            pendingAdvance = nil
            if !observation.controllerAdvance {
                logController(observation, "等待推进提示或回复选项")
            } else if !settings.enabled(.quick) {
                logController(observation, "快速推进未开启")
            } else if now >= nextDialog {
                logController(observation, "等待回复选项消失后画面稳定")
            }
            return
        }

        let narration = observation.controllerContinue != nil
        // 黑底过场可能短暂闪过操作栏，至少等下一次有效取帧再次读到「继续」。
        if narration, now < controllerChoiceAfter { return }
        if narration, pendingAdvance == nil {
            pendingAdvance = now
            logController(observation, "等待复核黑底叙事继续提示")
            return
        }
        pendingAdvance = pendingAdvance ?? now
        guard let pendingAdvance, now - pendingAdvance >= settings.duration(.confirmDelay) else {
            logController(observation, "等待对白推进延迟")
            return
        }
        guard voiceAllowsAdvance(since: pendingAdvance, maximum: voiceWaitMaximum) else {
            logController(observation, "等待对白语音")
            return
        }
        let confirm = settings.controllerConfirm
        let pressedAt = ContinuousClock.now
        let interval = settings.duration(.advanceInterval)
        guard narration || advanceTiming.canAdvance(at: pressedAt, interval: interval) else { return }
        if try await press(confirm, narration ? "手柄继续黑底叙事" : "手柄推进对白") {
            logController(observation, narration ? "继续黑底叙事" : "推进对白", sent: confirm)
            self.pendingAdvance = nil
            if narration {
                nextDialog = .now + .milliseconds(1200)
            } else {
                advanceTiming.didAdvance(at: pressedAt, interval: interval)
                controllerChoiceAfter = .now + .milliseconds(220)
            }
        }
    }

    /// 手柄和键鼠使用同一份邀约关键词及语音设置，手柄额外复核焦点和列表是否稳定。
    private func processControllerHangout(
        _ frame: AutoStoryVision.Frame, now: ContinuousClock.Instant, valid: () -> Bool,
        press: (PlayCoverGame.EmulatedControllerButton, String) async throws -> Bool
    ) async throws {
        let observation = frame.observation
        let options = try await vision.options(in: frame, hangout: true)
        guard valid(), settings.enabled(.hangout), usesController else { return }
        synopsis.responses(options.map(\.text))
        // 文字缺失时无法判断是否命中结局，等待下一帧，避免过早选中未体验分支。
        guard options.count == observation.hangout.count,
              options.allSatisfy({ AutoHangoutRoute.isReadable($0.text) }),
              let chosen = chooseHangout(from: options) else {
            logController(observation, "等待邀约选项文字")
            return
        }
        guard canChooseHangout(chosen, now: now, controller: true), let pendingHangout else {
            logController(observation, "等待邀约选项稳定、延迟或语音")
            return
        }
        guard let focus = observation.controllerHangoutFocus,
              options.contains(where: { $0.box == focus }) else {
            logController(observation, "邀约焦点不明确，等待新帧")
            return
        }
        let position = CGPoint(x: focus.rect.midX, y: focus.rect.midY)
        if try await moveController(to: pendingHangout.target, from: position,
                                    observation: observation, press: press) { return }
        controllerMove = nil
        let confirm = settings.controllerConfirm
        if try await press(confirm, "确认邀约分支") {
            logController(observation, "确认邀约分支", targetY: Int(chosen.box.rect.midY), sent: confirm)
            self.pendingHangout = nil
            clearOption()
            hangoutCoolingUntil = .now + .milliseconds(1200)
        }
    }

    /// 先换列，再逐行靠近目标。返回 true 表示需要等待后续画面，此帧不能确认。
    private func moveController(
        to target: Target, from focus: CGPoint, observation: AutoStoryObservation,
        press: (PlayCoverGame.EmulatedControllerButton, String) async throws -> Bool
    ) async throws -> Bool {
        let box = target.box.rect
        let horizontal = abs(box.midX - focus.x) > box.width
        guard horizontal || abs(box.midY - focus.y) > box.height / 2 else { return false }
        let targetY = Int(box.midY)
        let retry = controllerMove.map { $0.target == target &&
            abs($0.focus.x - focus.x) < 6 && abs($0.focus.y - focus.y) < 6 } ?? false
        if retry, controllerMove?.triedStick == true {
            logController(observation, "方向键和摇杆均未移动焦点，等待选择变化", targetY: targetY)
            return true
        }

        let button: PlayCoverGame.EmulatedControllerButton
        if horizontal {
            button = box.midX < focus.x ? (retry ? .stickLeft : .left) : (retry ? .stickRight : .right)
        } else {
            button = box.midY < focus.y ? (retry ? .stickUp : .up) : (retry ? .stickDown : .down)
        }
        if try await press(button, "移动手柄焦点") {
            logController(observation, "移动焦点", targetY: targetY, sent: button)
            controllerMove = (target, focus, retry)
            nextDialog = .now + .milliseconds(220)
        }
        return true
    }

    /// 同一分支的小幅抖动不重置语音或延迟计时。手柄需在连续画面中识别到同一目标。
    private func canChooseHangout(_ chosen: AutoStoryVision.Option, now: ContinuousClock.Instant,
                                  controller: Bool) -> Bool {
        let box = chosen.box.rect
        if let pending = pendingHangout,
           pending.target.box.rect.insetBy(dx: -2, dy: -2).contains(CGPoint(x: box.midX, y: box.midY)),
           !controller || (now - pending.lastSeen < .milliseconds(700) &&
               AutoHangoutRoute.normalize(pending.target.text) == AutoHangoutRoute.normalize(chosen.text)) {
            pendingHangout?.lastSeen = now
        } else {
            pendingHangout = (Target(box: chosen.box, text: chosen.text), now, now, controller)
            controllerMove = nil
        }
        guard let pending = pendingHangout else { return false }
        let voiceReady = canChoose(pending.target, now: now, fallbackDelay: .zero)
        return voiceReady && (!controller || pending.since < now)
            && now - pending.since >= settings.duration(.hangoutDelay)
    }

    /// 等待同一行邀约回复时保持稳定的起始时间，并记录最后一次识别到该行的时间。
    private var pendingHangout: (target: Target, since: ContinuousClock.Instant,
                                 lastSeen: ContinuousClock.Instant, controller: Bool)?

    /// 图标和文字只识别服务类型，橙色高亮才表示凯瑟琳的对应服务可领取。
    private func isSelectable(_ option: AutoStoryVision.Option) -> Bool {
        guard let service = option.service else { return true }
        return option.orange && settings.enabled(service.setting)
    }

    /// 任务图标与禁用的凯瑟琳服务在同一行时，保留玩家配置。
    private func prefersTask(_ task: AutoStoryBox, over option: AutoStoryVision.Option?,
                             in options: [AutoStoryVision.Option]) -> Bool {
        settings.choice != .manual && option?.service == nil && !options.contains { row in
            row.service != nil && !isSelectable(row)
                && abs(row.box.rect.midY - task.rect.midY) <= row.box.rect.height / 2
        }
    }

    /// 自定义命中优先，然后按原版的关键词、特殊选项和默认顺序选择。
    private func chooseOption(from options: [AutoStoryVision.Option]) -> AutoStoryVision.Option? {
        let candidates = options.filter { isSelectable($0) }
        let custom = settings.customRules
        if let match = candidates.first(where: { option in custom.contains(where: { option.text.contains($0) }) }) {
            return match
        }
        guard settings.choice != .manual else { return nil }
        let rules = settings.catalog
        for option in options {
            if isSelectable(option), rules.select.contains(where: { option.text.contains($0) }) { return option }
            if rules.pause.contains(where: { option.text.contains($0) }) { return nil }
        }
        if let service = candidates.first(where: { $0.service != nil }) { return service }
        let replies = candidates
        if let highlighted = replies.first(where: \.orange) { return highlighted }
        if options.contains(where: { option in rules.defaultPause.contains(where: { option.text.contains($0) }) }) {
            return nil
        }
        switch settings.choice {
        case .first: return replies.first
        case .last: return replies.last
        case .random:
            // 延迟期间维持随机决定，直到同一选项消失或被点选。
            return replies.first { option in
                pendingOption?.target == Target(box: option.box, text: option.text)
            } ?? replies.randomElement()
        case .manual: return nil
        }
    }

    /// 对手柄和鼠标使用相同的结局关键词优先级和未体验分支回退规则。
    private func chooseHangout(from options: [AutoStoryVision.Option]) -> AutoStoryVision.Option? {
        let keywords = settings.catalog.keywords(character: settings[.character], ending: settings[.ending])
        return AutoHangoutRoute.choose(from: options, keywords: keywords, text: \.text,
                                       selected: \.box.selected, top: \.box.y)
    }

    private var voiceWaitMaximum: Duration {
        settings.enabled(.waitForVoice) ? settings.duration(.voiceTimeout) : .zero
    }

    /// 开启语音等待后，快速推进同样会等待正在播放的台词，纯文本只用较短的起播宽限。
    private func voiceAllowsAdvance(since start: ContinuousClock.Instant, maximum: Duration) -> Bool {
        guard maximum > .zero else { return true }
        if case .waiting = audio.waitResult(since: start, maximum: maximum, speechStartGrace: .seconds(1)) {
            return false
        }
        return true
    }

    private func canChoose(_ target: Target, now: ContinuousClock.Instant, fallbackDelay: Duration? = nil) -> Bool {
        let maximum = voiceWaitMaximum
        let voice = maximum > .zero
        let delay = fallbackDelay ?? settings.duration(.optionDelay)
        if pendingOption?.target != target || pendingOption?.voice != voice {
            pendingOption = PendingOption(target: target, since: now, voice: voice)
        }
        guard let pending = pendingOption else { return false }
        if voice, pending.fallbackSince == nil {
            switch audio.waitResult(since: pending.since, maximum: maximum) {
            case .done: return true
            case .waiting(let status):
                audio.report(status)
                return false
            case .unavailable:
                pendingOption?.fallbackSince = now
                audio.report("无法读取游戏音频，使用固定延迟")
            }
        }
        return now - (pendingOption?.fallbackSince ?? pending.since) >= delay
    }

    private func clearOption() {
        pendingOption = nil
        audio.report("当前没有等待选项")
    }

    /// 失焦、停用或更换目标时放弃尚未完成的画面操作。
    func reset() {
        replySession &+= 1
        synopsis.reset()
        lastTalk = nil
        lastTalkRecognition = nil
        lastControllerStatus = nil
        lastInputKind = nil
        closePageSince = nil
        clearOption()
        pendingAdvance = nil
        lastChoiceSignal = nil
        controllerMove = nil
        singleReply = nil
        pendingHangout = nil
        followUp = nil
        followUpBounds = nil
        handlesScreen = false
        advanceTiming = StoryAdvanceTiming()
        controllerChoiceAfter = .now
        nextDialog = .now
        nextBlack = .now
        hangoutCoolingUntil = .now
    }

    func close() async { reset(); await vision.close() }
}
