import AppKit
import Carbon.HIToolbox
import os

/// 跟踪四个队伍槽位，切人时用切换前的画面读取冷却，使用单调时钟独立倒计时。
@MainActor
final class SkillCooldownTrigger {
    private struct Sample {
        let source: CGImage
        let image: CGImage
        let hud: SkillCooldownHUD?
    }

    private struct NumberFrame {
        let image: CGImage
        let time: ContinuousClock.Instant
    }

    private struct ActiveFrame {
        let slot: Int
        let source: CGImage
        let number: NumberFrame?
        let previousNumber: NumberFrame?
    }

    private struct SkillPress {
        let slot: Int
        let time: ContinuousClock.Instant
        let confirmed: Bool
    }

    private struct SkillUse {
        let pressedAt: ContinuousClock.Instant
        let releasedAt: ContinuousClock.Instant
        let confirmed: Bool
    }

    private struct OverlayLayout {
        let offsetY: Double
        /// 实测队伍编号的平均间距。
        let slotGap: Double
        let imageSize: CGSize
    }

    private struct SlotObservation {
        let slot: Int
        let time: ContinuousClock.Instant
    }

    private struct SwitchRequest {
        let from: Int
        let to: Int
        let time: ContinuousClock.Instant
    }

    private struct Cooldown {
        let deadline: ContinuousClock.Instant
        /// 本轮进度条使用的完整时长。
        let total: Double
        let estimatedFrom: ContinuousClock.Instant?
        let sampleTime: ContinuousClock.Instant
    }

    private struct Frame {
        let image: CGImage
        let content: CGRect?
        let time: ContinuousClock.Instant
        let repeated: Bool
        let app: NSRunningApplication
        let windowID: CGWindowID
        let isCurrent: @MainActor () -> Bool
        let onCoOp: @MainActor () -> Void
    }

    private struct NumberRead {
        let slot: Int
        let identity: String?
        let frames: [NumberFrame]
        let outgoing: Bool
        let isCurrent: @MainActor () -> Bool
    }

    private static let partyKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4].map { CGKeyCode($0) }
    private let settings: SkillCooldownSettings
    private let overlay: SkillCooldownOverlay
    private let keyIsDown: @MainActor (CGKeyCode) -> Bool
    private let worker = MapRecognitionWorker(scene: .teyvat, method: "SIFT")
    private let numberWorker = MapRecognitionWorker(scene: .teyvat, method: "SIFT")
    private let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "SkillCooldown")
    private var recognition: Task<Void, Never>?
    private var pendingFrame: Frame?
    private var numberRecognition: Task<Void, Never>?
    private var pendingNumbers: [NumberRead] = []
    private var lastImmediateRead: ContinuousClock.Instant?
    private var incomingRead: SlotObservation?
    private var keyPolling: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var nextSample = ContinuousClock.now
    private var nextTeamRead = ContinuousClock.now
    private var lastHUD: ContinuousClock.Instant?
    private var missingHUDSince: ContinuousClock.Instant?
    private var layout: OverlayLayout?
    private var layoutCandidate: OverlayLayout?
    private var active: ActiveFrame?
    private var switchCandidate: SlotObservation?
    private var switchRequests: [SwitchRequest] = []
    private var lastConfirmed = [ContinuousClock.Instant?](repeating: nil, count: 4)
    private var transitionUntil: ContinuousClock.Instant?
    private var cachedSample: Sample?
    private var team = [String?](repeating: nil, count: 4)
    private var cooldowns = [Cooldown?](repeating: nil, count: 4)
    private var teamCandidates = [String?](repeating: nil, count: 4)
    private var teamNeedsValidation = true
    private var coOpSince: ContinuousClock.Instant?
    private var coOpSource: CGImage?
    private var keyWasDown = false
    private var partyKeysDown = 0
    private var skillPress: SkillPress?
    private var skillUses: [Int: SkillUse] = [:]
    private var lastError: String?

    init(settings: SkillCooldownSettings, overlay: SkillCooldownOverlay,
         keyIsDown: @escaping @MainActor (CGKeyCode) -> Bool = {
             CGEventSource.keyState(.hidSystemState, key: $0)
         }) {
        self.settings = settings
        self.overlay = overlay
        self.keyIsDown = keyIsDown
    }

    func submit(_ windowImage: CGImage, surfaceContent: CGRect?, at displayedAt: ContinuousClock.Instant, repeated: Bool,
                app: NSRunningApplication, windowID: CGWindowID,
                isCurrent: @escaping @MainActor () -> Bool, onCoOp: @escaping @MainActor () -> Void) {
        let frame = Frame(image: windowImage, content: surfaceContent, time: displayedAt, repeated: repeated,
                          app: app, windowID: windowID, isCurrent: isCurrent, onCoOp: onCoOp)
        if recognition != nil {
            pendingFrame = frame
            return
        }
        recognize(frame)
    }

    private func recognize(_ frame: Frame) {
        let (windowImage, displayedAt, repeated, isCurrent) = (frame.image, frame.time, frame.repeated, frame.isCurrent)
        let (app, windowID) = (frame.app, frame.windowID)
        let now = ContinuousClock.now
        expireHUD(at: now)
        guard now >= nextSample, now - displayedAt < .milliseconds(300), isCurrent() else { return }
        let recentCast = active.flatMap { skillUses[$0.slot] }.map { now - $0.releasedAt < .milliseconds(250) } ?? false
        nextSample = now + .milliseconds(lastHUD == nil ? 100 : (inTransition(at: now) || recentCast ? 16 : 48))
        let token = generation
        recognition = Task {
            defer {
                recognition = nil
                if let pendingFrame {
                    self.pendingFrame = nil
                    if !Task.isCancelled { recognize(pendingFrame) }
                }
            }
            do {
                let identify = now >= nextTeamRead && !inTransition(at: now) && !recentCast && skillPress == nil
                let sample: Sample
                let didIdentify: Bool
                if let cachedSample, cachedSample.source === windowImage, !identify || cachedSample.hud == nil {
                    sample = cachedSample
                    didIdentify = false
                } else {
                    let (image, _) = MapCaptureContent.cropWindowSurface(windowImage, reportedContent: frame.content)
                    let command: MapRecognitionWorker.Command = identify ? .skillCooldownTeam : .skillCooldownHUD
                    // 队伍头像识别可能尚未预热或漏识。下一帧优先恢复轻量 HUD 识别。
                    if identify { nextTeamRead = now + .milliseconds(700) }
                    let hud = try await worker.recognize(SkillCooldownHUD?.self, command: command, image: image)
                    sample = Sample(source: windowImage, image: image, hud: hud)
                    didIdentify = identify
                }
                guard valid(token, at: displayedAt, isCurrent: isCurrent) else { return }
                cachedSample = sample
                let hud = sample.hud
                lastError = nil
                if let hud, hud.coOp {
                    // 换人高亮可能误命中联机模板，同一张缓存截图也不算第二次确认。
                    if inTransition(at: .now) {
                        clearCoOpObservation()
                    } else if let coOpSince, displayedAt - coOpSince >= .milliseconds(250),
                              coOpSource !== windowImage {
                        leaveHUD()
                        frame.onCoOp()
                    } else if coOpSince == nil {
                        coOpSince = displayedAt
                        coOpSource = windowImage
                    }
                    return
                }
                clearCoOpObservation()
                guard let hud else {
                    if missingHUDSince == nil { missingHUDSince = .now }
                    return
                }
                lastHUD = .now
                missingHUDSince = nil
                if layout == nil || (hud.activeSlot == active?.slot && !inTransition(at: .now)) {
                    updateLayout(offsetY: hud.offsetY, slotGap: hud.slotGap, imageSize: MapRecognitionWorker.skillFrameSize(sample.image))
                }
                let activeSlot = repeated
                    ? (hud.activeSlot == active?.slot ? hud.activeSlot : nil)
                    : confirmedSlot(hud.activeSlot, at: displayedAt)
                if didIdentify, activeSlot != nil, !inTransition(at: .now),
                   let names = hud.team, names.count == 4 {
                    let needsFollowUp = updateTeam(names) || names.contains(nil)
                    nextTeamRead = .now + .seconds(needsFollowUp ? 0.7 : 3.0)
                }

                if let slot = activeSlot {
                    let prior = active
                    if !repeated { lastConfirmed[slot] = displayedAt }
                    if let prior, prior.slot != slot {
                        transitionUntil = .now + .milliseconds(800)
                        lastImmediateRead = nil
                        incomingRead = SlotObservation(slot: slot, time: displayedAt)
                        let frames = [prior.number, prior.previousNumber].compactMap { $0 }.filter {
                            displayedAt - $0.time < .milliseconds(500)
                        }
                        enqueueNumberRead(slot: prior.slot, frames: frames, outgoing: true, context: frame)
                    }

                    let leavingSlot = switchRequests.last.map {
                        $0.from == slot && displayedAt >= $0.time && displayedAt - $0.time < .seconds(1)
                    } ?? false
                    if prior?.slot != slot || (!leavingSlot && prior?.source !== windowImage) {
                        let number = numberFrame(in: sample.image, at: displayedAt)
                        active = ActiveFrame(slot: slot, source: windowImage, number: number,
                                             previousNumber: prior?.slot == slot ? prior?.number : nil)
                        if !repeated, !leavingSlot, let number {
                            let readIncoming = takeIncomingRead(slot: slot, at: displayedAt)
                            if readIncoming || (settings.triggerOnSkillUse && incomingRead == nil &&
                                (lastImmediateRead.map { displayedAt - $0 >= .milliseconds(90) } ?? true)) {
                                lastImmediateRead = displayedAt
                                enqueueNumberRead(slot: slot, frames: [number], outgoing: false, context: frame)
                            }
                        }
                    }
                }
                startSkillKeyPolling(in: app, windowID: windowID)
            } catch {
                guard !Task.isCancelled, token == generation, settings.enabled, isCurrent() else { return }
                clearCoOpObservation()
                if lastError != error.localizedDescription {
                    lastError = error.localizedDescription
                    logger.error("冷却提示识别失败：\(error.localizedDescription, privacy: .public)")
                }
                nextSample = .now + (lastHUD == nil ? .seconds(1) : .milliseconds(100))
            }
        }
    }

    /// 离开游戏画面或更换窗口时拒绝在途结果，重新识别队伍后再沿用未到期的冷却。
    func reset(discardCooldowns: Bool = false) {
        generation &+= 1
        cachedSample = nil
        nextSample = .now
        leaveHUD()
        overlay.detach()
        clearCoOpObservation()
        if discardCooldowns {
            cooldowns = Array(repeating: nil, count: 4)
            team = Array(repeating: nil, count: 4)
        }
    }

    func close() async {
        reset()
        recognition?.cancel()
        await recognition?.value
        await worker.close()
        await numberRecognition?.value
        await numberWorker.close()
    }

    private func leaveHUD() {
        lastHUD = nil
        missingHUDSince = nil
        layout = nil
        layoutCandidate = nil
        active = nil
        switchCandidate = nil
        switchRequests.removeAll()
        lastConfirmed = Array(repeating: nil, count: 4)
        transitionUntil = nil
        pendingFrame = nil
        pendingNumbers.removeAll()
        numberRecognition?.cancel()
        lastImmediateRead = nil
        incomingRead = nil
        keyPolling?.cancel()
        keyPolling = nil
        skillPress = nil
        skillUses.removeAll()
        keyWasDown = false
        partyKeysDown = 0
        teamNeedsValidation = true
        teamCandidates = Array(repeating: nil, count: 4)
        nextTeamRead = .now
        overlay.hide()
    }

    private func valid(_ token: UInt64, at time: ContinuousClock.Instant, isCurrent: @MainActor () -> Bool) -> Bool {
        !Task.isCancelled && token == generation && settings.enabled && isCurrent() && .now - time < .milliseconds(650)
    }

    private func updateTeam(_ names: [String?]) -> Bool {
        for slot in cooldowns.indices {
            guard let name = names[slot] else {
                if teamNeedsValidation {
                    cooldowns[slot] = nil
                    team[slot] = nil
                }
                teamCandidates[slot] = nil
                continue
            }
            if let previous = team[slot], previous != name {
                guard teamCandidates[slot] == name else {
                    teamCandidates[slot] = name
                    continue
                }
                cooldowns[slot] = nil
                skillUses[slot] = nil
            }
            team[slot] = name
            teamCandidates[slot] = nil
        }
        teamNeedsValidation = false
        return teamCandidates.contains { $0 != nil }
    }

    /// 沿用最近一次确认的位置，持续出现的队伍布局变化才重新定位。
    private func updateLayout(offsetY: Double, slotGap: Double, imageSize: CGSize) {
        let candidate = OverlayLayout(offsetY: offsetY, slotGap: slotGap, imageSize: imageSize)
        guard let layout else {
            self.layout = candidate
            return
        }
        guard abs(offsetY - layout.offsetY) >= 5 || abs(slotGap - layout.slotGap) >= 1.5 || imageSize != layout.imageSize else {
            layoutCandidate = nil
            return
        }
        if let previous = layoutCandidate, abs(previous.offsetY - offsetY) <= 2, abs(previous.slotGap - slotGap) <= 1 {
            self.layout = candidate
            layoutCandidate = nil
        } else {
            layoutCandidate = candidate
        }
    }

    private func render(app: NSRunningApplication, windowID: CGWindowID) {
        let now = ContinuousClock.now
        guard let layout, lastHUD != nil,
              let bounds = PlayCoverGame.windowBounds(windowID, processID: app.processIdentifier, requireOnscreen: true) else {
            overlay.hide()
            return
        }
        let slots = cooldowns.map { cooldown in
            SkillCooldownSlot(remaining: max(0, cooldown.map { secondsValue($0.deadline - now) } ?? 0),
                              total: cooldown?.total ?? 0)
        }
        overlay.render(slots: slots, offsetY: layout.offsetY, slotGap: layout.slotGap,
                       imageSize: layout.imageSize, window: bounds)
    }

    /// 编号键与画面一致可确认切换。没有按键线索时，允许两次有效观测之间漏识。
    private func confirmedSlot(_ slot: Int?, at time: ContinuousClock.Instant) -> Int? {
        guard let slot, cooldowns.indices.contains(slot) else { return nil }
        if let active, slot != active.slot {
            let matchesKey = switchRequests.contains { $0.to == slot &&
                time >= $0.time && time - $0.time < .seconds(1) }
            let matchesCandidate = switchCandidate.map { $0.slot == slot &&
                time > $0.time && time - $0.time < .milliseconds(400) } ?? false
            if !matchesKey, !matchesCandidate {
                switchCandidate = SlotObservation(slot: slot, time: time)
                layoutCandidate = nil
                transitionUntil = .now + .milliseconds(800)
                return nil
            }
        }
        switchCandidate = nil
        return slot
    }

    private func inTransition(at now: ContinuousClock.Instant) -> Bool {
        transitionUntil.map { now < $0 } ?? false
    }

    private func expireHUD(at now: ContinuousClock.Instant) {
        guard let lastHUD, !inTransition(at: now) else { return }
        // 连续有效帧确认离开 HUD 可以更快收起，取帧重连或识别繁忙时保留上次布局。
        guard missingHUDSince.map({ now - $0 >= .milliseconds(650) }) == true
                || now - lastHUD >= .seconds(2) else { return }
        leaveHUD()
    }

    private func clearCoOpObservation() {
        coOpSince = nil
        coOpSource = nil
    }

    /// 轮询按键并独立刷新计时，识别延迟期间沿用已经确认的布局。
    private func startSkillKeyPolling(in app: NSRunningApplication, windowID: CGWindowID) {
        guard keyPolling == nil else { return }
        keyWasDown = keyIsDown(CGKeyCode(kVK_ANSI_E))
        partyKeysDown = partyKeyMask()
        keyPolling = Task { [weak self] in
            var nextRender = ContinuousClock.now
            while !Task.isCancelled, self != nil {
                guard let self else { return }
                let now = ContinuousClock.now
                self.pollKeys(in: app, at: now)
                if now >= nextRender {
                    guard self.settings.enabled, PlayCoverGame.isForeground(app) else {
                        self.reset()
                        return
                    }
                    self.expireHUD(at: now)
                    if Task.isCancelled { return }
                    self.applyPendingFallbacks(at: now)
                    self.render(app: app, windowID: windowID)
                    nextRender = now + .milliseconds(100)
                }
                do { try await Task.sleep(for: .milliseconds(10)) }
                catch { return }
            }
        }
    }

    private func partyKeyMask() -> Int {
        Self.partyKeys.enumerated().reduce(0) { mask, key in
            keyIsDown(key.element) ? mask | (1 << key.offset) : mask
        }
    }

    private func pollKeys(in app: NSRunningApplication, at now: ContinuousClock.Instant) {
        let down = keyIsDown(CGKeyCode(kVK_ANSI_E))
        let partyDown = partyKeyMask()
        let newPartyKeys = partyDown & ~partyKeysDown
        let skillChanged = down != keyWasDown
        keyWasDown = down
        partyKeysDown = partyDown
        guard skillChanged || newPartyKeys != 0 else { return }
        guard settings.enabled, lastHUD != nil,
              PlayCoverGame.isForeground(app) else {
            skillPress = nil
            return
        }
        let inputSlot = intendedSlot(at: now)
        if skillChanged {
            if down {
                if let inputSlot {
                    skillPress = SkillPress(slot: inputSlot, time: now, confirmed: inputSlot == active?.slot)
                    nextSample = now
                }
            } else if let press = skillPress {
                skillUses[press.slot] = SkillUse(pressedAt: press.time, releasedAt: now, confirmed: press.confirmed)
                skillPress = nil
                nextSample = now
            }
        }
        if let slot = inputSlot, newPartyKeys.nonzeroBitCount == 1 {
            let target = newPartyKeys.trailingZeroBitCount
            if target != slot {
                switchRequests.removeAll { now - $0.time >= .seconds(1.2) }
                if switchRequests.count == 8 { switchRequests.removeFirst() }
                switchRequests.append(SwitchRequest(from: slot, to: target, time: now))
                transitionUntil = now + .milliseconds(1250)
                layoutCandidate = nil
                nextSample = now
            }
        }
    }

    /// 角色高亮可能晚于按键。短时间内按输入顺序归属战技，画面持续显示原槽位时回退。
    private func intendedSlot(at now: ContinuousClock.Instant) -> Int? {
        guard let slot = active?.slot, let request = switchRequests.last,
              now - request.time < .milliseconds(500),
              !(lastConfirmed[slot].map { $0 - request.time >= .milliseconds(240) } ?? false) else {
            return active?.slot
        }
        return request.to
    }

    private func numberFrame(in image: CGImage, at time: ContinuousClock.Instant) -> NumberFrame? {
        let size = MapRecognitionWorker.skillFrameSize(image)
        let scale = min(size.width / 1920, 1)
        let transform = CGAffineTransform(scaleX: Double(image.width) / size.width, y: Double(image.height) / size.height)
        let rect = CGRect(x: size.width - 241 * scale, y: size.height - 97 * scale,
                          width: 41 * scale, height: 18 * scale).applying(transform).integral
        guard let crop = image.cropping(to: rect) else { return nil }
        return NumberFrame(image: crop, time: time)
    }

    /// 换入角色可能已经在冷却。等技能栏切换稳定后补读一次，避开上一位角色残留的数字。
    private func takeIncomingRead(slot: Int, at time: ContinuousClock.Instant) -> Bool {
        guard let incomingRead, incomingRead.slot == slot, time - incomingRead.time >= .milliseconds(60) else { return false }
        self.incomingRead = nil
        return time - incomingRead.time < .milliseconds(350)
            && (cooldowns[slot] == nil || cooldowns[slot]?.estimatedFrom != nil)
    }

    private func enqueueNumberRead(slot: Int, frames: [NumberFrame], outgoing: Bool, context: Frame) {
        guard !frames.isEmpty, outgoing || !pendingNumbers.contains(where: { $0.slot == slot && $0.outgoing }) else { return }
        pendingNumbers.removeAll { $0.slot == slot }
        let job = NumberRead(slot: slot, identity: team[slot], frames: frames, outgoing: outgoing,
                             isCurrent: context.isCurrent)
        if outgoing { pendingNumbers.insert(job, at: 0) }
        else { pendingNumbers.append(job) }
        startNumberRecognition()
    }

    /// 数字 OCR 单独排队，读上一位的冷却时仍可确认下一位出战角色。
    private func startNumberRecognition() {
        guard numberRecognition == nil, !pendingNumbers.isEmpty else { return }
        let token = generation
        numberRecognition = Task {
            defer {
                numberRecognition = nil
                startNumberRecognition()
            }
            while !Task.isCancelled, token == generation, !pendingNumbers.isEmpty {
                let job = pendingNumbers.removeFirst()
                for number in job.frames where validNumberRead(token, number: number, job: job) {
                    do {
                        let remaining = try await numberWorker.recognize(Double?.self, command: .skillCooldownNumber, image: number.image)
                        guard validNumberRead(token, number: number, job: job), let remaining else { continue }
                        setCooldown(remaining, slot: job.slot, at: number.time)
                        break
                    } catch {
                        if !Task.isCancelled {
                            logger.debug("冷却数字识别失败：\(error.localizedDescription, privacy: .public)")
                        }
                        break
                    }
                }
            }
        }
    }

    private func validNumberRead(_ token: UInt64, number: NumberFrame, job: NumberRead) -> Bool {
        let pressedAt = skillUses[job.slot]?.pressedAt ?? (skillPress?.slot == job.slot ? skillPress?.time : nil)
            ?? cooldowns[job.slot]?.estimatedFrom
        return !Task.isCancelled && token == generation && settings.enabled && job.isCurrent()
            && job.identity == team[job.slot] && number.time >= (pressedAt ?? number.time)
            && ContinuousClock.now - number.time < .milliseconds(950)
    }

    private func setCooldown(_ seconds: Double, slot: Int, at time: ContinuousClock.Instant) {
        if let previous = cooldowns[slot], time < previous.sampleTime { return }
        let deadline = time + .seconds(seconds)
        let matchesUse = skillUses[slot].map { time >= $0.pressedAt && time - $0.releasedAt < .seconds(1.2) } ?? false
        if let previous = cooldowns[slot], previous.estimatedFrom == nil, previous.deadline > time + .milliseconds(200),
           abs(secondsValue(previous.deadline - deadline)) >= 2, !matchesUse {
            // 单帧 OCR 不能把正在正常递减的数字跳到另一个量级。
            return
        }
        let previous = cooldowns[slot].map { SkillCooldownSlot(remaining: secondsValue($0.deadline - time), total: $0.total) }
        let total = SkillCooldownSlot.total(remaining: seconds, previous: previous,
                                            known: team[slot].flatMap { settings.fallbackSeconds(for: $0) })
        cooldowns[slot] = Cooldown(deadline: deadline, total: total, estimatedFrom: nil, sampleTime: time)
        if matchesUse { skillUses[slot] = nil }
    }

    private func secondsValue(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    private func applyPendingFallbacks(at now: ContinuousClock.Instant) {
        for slot in cooldowns.indices {
            guard let use = skillUses[slot] else { continue }
            let age = now - use.releasedAt
            if age >= .seconds(1.2) || cooldowns[slot].map({ $0.deadline > use.releasedAt }) == true {
                skillUses[slot] = nil
                continue
            }
            let requestedSwitch = switchRequests.contains {
                $0.from == slot && use.pressedAt <= $0.time && now - $0.time >= .milliseconds(120)
                    && now - $0.time < .seconds(1)
            }
            let confirmedUse = use.confirmed || (lastConfirmed[slot].map { $0 >= use.pressedAt } ?? false)
            guard requestedSwitch || (confirmedUse && active?.slot != slot)
                    || (settings.triggerOnSkillUse && confirmedUse && age >= .milliseconds(400)),
                  let identity = team[slot], let seconds = settings.fallbackSeconds(for: identity) else { continue }
            cooldowns[slot] = Cooldown(deadline: use.releasedAt + .seconds(seconds), total: seconds,
                                       estimatedFrom: use.pressedAt, sampleTime: use.pressedAt)
            skillUses[slot] = nil
        }
    }
}
