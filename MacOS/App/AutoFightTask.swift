import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// 独立自动战斗调度。策略、切人和超时共用，键鼠与手柄分别执行输入及脱战检查。
@MainActor
final class AutoFightTask {
    /// 启动时冻结的出招、探测及拾取参数。
    struct Options: Sendable {
        /// 等待交战与出招循环的总时限。
        var timeout: Duration = .seconds(120)
        /// 是否按战斗界面判断结束。
        var detectFinish = true
        /// 键鼠或手柄混合布局下持续索敌。
        var targetEnemies = true
        /// 由用户按槽位填写的角色名单。
        var teamOverride = ""
        /// 脱战探测和寻敌设置。
        var finish = AutoFightFinishOptions()
        /// 连续索敌的最短帧间隔。
        var targetInterval: Duration = .milliseconds(50)
        /// 血条消失后开始转动的等待时间。
        var targetLostDelay: Duration = .milliseconds(500)
        /// 战技未就绪时需要跳过的角色和冷却时间。
        var cooldownRules = ""
        /// 定时补盾或治疗的队伍槽位。
        var guardianSlot: Int?
        /// 盾奶角色是否长按战技。
        var guardianHold = false
        /// 是否跳过该角色在策略中的普通出招。
        var guardianSkip = false
        /// 键鼠界面是否允许可用时释放盾奶角色爆发。
        var guardianBurst = false
        /// 检测持续游泳并中断战斗。
        var detectSwimming = true
        /// 是否在出招间隙处理拾取提示。
        var pickDuringCombat = false
        /// 战后拾取参数。
        var loot = CombatLootTask.Options()
        /// 普通血条缺失时的伤害数字识别方式。
        var damageMode = DamageMode.color
        /// 是否绘制目标识别框。
        var drawRecognition = true
    }

    /// 对同一截图进行的战斗界面判定。
    private struct Frame: Decodable, Sendable {
        /// 是否处于可以操控角色的界面。
        let playable: Bool
        /// 当前可见的敌方血条中心。
        let target: MapScreenPoint?
        /// 编队界面是否开始加载。
        let partyLoading: Bool
        /// 是否已经进入队伍配置页。
        let partyOpen: Bool
        /// 是否出现精英敌人的经验提示。
        let eliteExperience: Bool
        /// 键鼠界面游泳图标状态。
        let swimming: Bool
        /// 血条外接框，归一化至当前游戏画面。
        let targetBounds: CombatDetectionOverlay.Region?
        /// 是否需要进一步识别复苏按钮文字。
        let reviveCandidate: Bool
    }

    /// 索敌时的伤害数字识别选项。
    enum DamageMode: String, Sendable {
        case disabled = "Disabled"
        case ocr = "Ocr"
        case color = "Color"
    }

    /// 当前队伍栏的槽位及可选角色信息。
    private struct TeamHUD: Decodable, Sendable {
        /// 是否处于联机状态。
        let coOp: Bool
        /// 已识别的零基出战槽位。
        let activeSlot: Int?
        /// 从上到下排列的角色名，未识别项保留原位。
        var team: [String?]?
        /// 本机可操控的角色数。
        let slotCount: Int
        /// 用于文字复核的队伍栏区域。
        let nameRegions: [CombatDetectionOverlay.Region]?
    }

    /// 条件策略所需的生命和元素爆发状态。
    private struct Skills: Decodable, Sendable {
        /// 读取技能状态时的零基出战槽位。
        let activeSlot: Int?
        /// 确认指定槽位的元素爆发图标已亮起。
        let burstReady: [Int]
        /// 当前生命条是否处于低血量状态。
        let lowHealth: Bool
    }

    /// 明确区分已确认脱战与主动放弃搜索。
    private enum BattleExit: Sendable { case confirmed, timeLimit, searchLimit }
    /// 单轮旋转扫描的结果。
    private enum SearchResult { case foundEnemy, missed, unavailable }
    /// 连续未找到目标时结束本次循环。
    private struct SearchLimit: Error {}

    /// 本轮独占的前台游戏会话。
    private let game: MapGameSession
    /// 隔离截图识别与条件求值。
    private let worker: MapRecognitionWorker
    /// 启动时固定控制器布局，空值表示键鼠模式。
    private let controller: MapRouteController?
    /// 将当前阶段回报给任务界面。
    private let status: (String) -> Void
    /// 由宿主按启动时的输入方案处理一次拾取。
    private let pick: ((CGImage) async throws -> Bool)?
    /// 用于显示当前索敌位置。
    private let overlay = CombatDetectionOverlay()
    /// 伤害和反应文字识别。
    private let damageReader = CombatDamageReader()
    /// 角色和复苏界面的文字复核。
    private let textReader = MapTextReader()
    /// 脚本使用的一基槽位，手柄以最近发送的切换为准。
    private var selectedSlot: Int?
    /// 一次任务使用的角色表，未知槽位保留为空。
    private var team: [CombatStrategyLibrary.Avatar?] = []
    /// 每个槽位的战技预计就绪时刻。
    private var skillReadyAt: [Int: ContinuousClock.Instant] = [:]
    /// 最近一次脱战探测时间。
    private var lastCheck = ContinuousClock.now
    /// 用于计算开场检测阻断时长。
    private var battleStarted = ContinuousClock.now
    /// 最近一次索敌时间。
    private var lastSeek = ContinuousClock.now
    /// 手柄混合布局单独跟踪水平偏差与有限搜索进度。
    private var controllerAim = ControllerCombatAim()
    /// 开始连续丢失目标的时刻。
    private var lostTargetAt: ContinuousClock.Instant?
    /// 因血条仍可见而跳过编队探测的次数。
    private var visibleSkips = 0
    /// 持续未找到目标的完整扫描次数。
    private var searchMisses = 0
    /// 是否启用文本策略的连续搜索上限。
    private var limitSearchMisses = false
    /// 已展开的角色冷却规则，零值代表使用内置冷却。
    private var cooldownRules: [String: Double] = [:]
    /// 手动配置时允许在未识别到数字提示的情况下按槽位出招。
    private var manualTeam = false
    /// 本轮是否已观察到精英经验值。
    private var sawEliteExperience = false
    /// 战斗期间累计的出招角色轮次。
    private var battleTurns = 0
    /// 与最近一次战斗判定对应的截图。
    private var lastCombatImage: CGImage?
    /// 下次允许识别拾取提示的时间。
    private var nextBattlePickup = ContinuousClock.now
    /// 只为需要特化动作的策略补做一次角色识别。
    private var triedIdentifyActiveAvatar = false

    /// 创建仅供本次独立任务使用的战斗状态。
    init(game: MapGameSession, worker: MapRecognitionWorker, status: @escaping (String) -> Void,
         pick: ((CGImage) async throws -> Bool)? = nil, controller: MapRouteController? = nil) {
        self.game = game
        self.worker = worker
        self.status = status
        self.pick = pick
        self.controller = controller
    }

    /// 确认策略后并行监控时限，超时、取消或搜索失败均跳过战后拾取。
    func run(_ strategies: [CombatStrategyLibrary.Strategy], autoMatch: Bool, options: Options,
             requireConfirmedFinish: Bool = false) async throws {
        defer { overlay.hide() }
        var options = options
        if let controller {
            try game.requireControllerGame()
            // 手柄混合布局只使用鼠标模拟右摇杆。限制采样频率，等待镜头变化反映在新截图上。
            options.targetEnemies = controller.layout.usesMouseLook && options.targetEnemies
            options.targetInterval = max(.milliseconds(150), options.targetInterval)
            // 手柄界面不使用键鼠编队探测、游泳快捷键识别或爆发就绪检测。
            options.finish.turnToFindEnemy = false
            options.detectSwimming = false
            options.guardianBurst = false
        }
        let strategy = try await prepareFight(strategies, autoMatch: autoMatch, options: options)
        // 只校验已经选中的策略，策略库里无关的键鼠录制不应拦截本次启动。
        try controller?.validateCombat([strategy])
        battleStarted = .now
        lastCheck = battleStarted
        if controller != nil { lastSeek = battleStarted - options.targetInterval }
        sawEliteExperience = false
        limitSearchMisses = strategy.conditional == nil && !strategy.recording
        let settings = options
        let exit = try await withThrowingTaskGroup(of: BattleExit.self) { group in
            group.addTask {
                do {
                    try await self.fight(strategy, options: settings)
                    return .confirmed
                } catch is SearchLimit {
                    return .searchLimit
                }
            }
            group.addTask {
                try await Task.sleep(for: settings.timeout)
                return .timeLimit
            }
            defer { group.cancelAll() }
            return try await group.next() ?? .confirmed
        }
        try Task.checkCancellation()
        if requireConfirmedFinish && options.detectFinish && exit != .confirmed {
            let reason = exit == .timeLimit ? "已到达自动战斗时限" : "旋转寻敌次数达到上限"
            throw MapRouteError("\(reason)，清场未确认。")
        }
        if exit == .confirmed { try await collectAfterBattle(options) }
        switch exit {
        case .confirmed: break
        case .timeLimit: status("已到达自动战斗时限，出招已停止，清场未确认。")
        case .searchLimit: status("旋转寻敌次数达到上限，出招已停止，清场未确认。")
        }
    }

    /// 按策略的目标类型决定是否需要识别队伍，并编译冷却规则。
    private func prepareFight(_ strategies: [CombatStrategyLibrary.Strategy], autoMatch: Bool,
                              options: Options) async throws -> CombatStrategyLibrary.Strategy {
        status("自动战斗 · 等待游戏画面")
        try await waitForPlayableFrame()
        guard let first = strategies.first else { throw MapRouteError("没有可运行的战斗策略。") }
        // 手柄上纯槽位的条件策略也能运行，避免把键鼠版队伍栏当成必需条件。
        let namedCondition = first.conditional.map { plan in
            controller == nil || (plan.preActions + plan.actions.map(\.commands)).contains { commands in
                commands.contains { command in
                    if case .avatar = command.target { return true }
                    return false
                }
            }
        } ?? false
        if autoMatch || !first.names.isEmpty || namedCondition || !options.teamOverride.isEmpty
            || options.guardianSlot != nil || !options.cooldownRules.isEmpty {
            status("自动战斗 · 识别队伍")
            try await loadParty(override: options.teamOverride)
        }
        let partyNames = Set(team.compactMap { $0?.name })
        for item in AutoFightFinishOptions.fields(options.cooldownRules) {
            let parts = item.split(whereSeparator: { $0 == "," || $0 == "，" }).map(AutoFightFinishOptions.clean)
            guard let name = parts.first else { continue }
            cooldownRules[AutoFightFinishOptions.name(name)] = parts.count == 2
                ? AutoFightFinishOptions.number(parts[1], in: 0...120) ?? 0 : 0
        }
        return autoMatch ? try CombatStrategyLibrary.select(strategies, for: partyNames) : first
    }

    /// 按策略类型执行条件选择或顺序出招循环。
    private func fight(_ strategy: CombatStrategyLibrary.Strategy, options: Options) async throws {
        let partyNames = Set(team.compactMap { $0?.name })
        guard strategy.conditional != nil || strategy.commands.contains(where: {
            if case .avatar(let name) = $0.target { partyNames.contains(name) } else { true }
        }) else { throw MapRouteError("当前队伍没有可执行此策略的角色。") }
        // 手柄没有键鼠的编队探测。需要先确认交战，避免把进场动画或空白帧当成清场。
        if controller != nil && options.detectFinish {
            status(options.targetEnemies ? "自动战斗 · 正在水平寻找敌人，若未找到请手动调整镜头" :
                   "自动战斗 · 手柄模式等待敌人血条，请将镜头转向敌人")
            while true {
                let frame = try await inspect()
                _ = try steerController(frame, options: options)
                if frame.playable && frame.target != nil { break }
                try await pause(.milliseconds(200))
            }
        }
        if options.finish.turnToFindEnemy && options.finish.initialSearch && !strategy.recording {
            _ = try await searchForEnemy(options, startingWith: inspect())
        }
        if let conditional = strategy.conditional {
            try await executeConditional(conditional, party: partyNames, options: options)
            return
        }
        var options = options
        // 键鼠录制控制镜头和动作时序，只在整轮结束后做脱战检查。
        if strategy.recording {
            options.targetEnemies = false
            options.finish.turnToFindEnemy = false
            options.guardianSlot = nil
        }
        var commandOptions = options
        if strategy.recording { commandOptions.pickDuringCombat = false }
        var round = 0
        while true {
            let frame = try await inspect()
            try await checkSwimming(frame, enabled: options.detectSwimming)
            guard frame.playable else {
                try await Task.sleep(for: .milliseconds(200))
                continue
            }
            try await serviceCombatFrame(frame, options: options)
            round += 1
            let title = strategy.title.isEmpty ? "自动战斗" : strategy.title
            status("\(title) · 第 \(round) 轮")
            var finished = try await execute(strategy.commands, round: round, options: commandOptions)
            if !finished && options.detectFinish { finished = try await findEndOfFight(options) }
            if finished {
                status("已检测到战斗结束。")
                return
            }
        }
    }

    /// 优先使用手动队伍，否则保留多次识别中最完整的单帧结果。
    private func loadParty(override: String) async throws {
        team = []
        selectedSlot = nil
        manualTeam = false
        if !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            manualTeam = true
            let names = override
                .split(omittingEmptySubsequences: false, whereSeparator: { $0 == "," || $0 == "，" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard (1...4).contains(names.count), !names.contains("") else {
                throw MapRouteError("请按槽位连续填写 1～4 名队伍角色。")
            }
            team = try names.map { name in
                guard let avatar = CombatStrategyLibrary.avatar(named: name) else {
                    throw MapRouteError("未知队伍角色「\(name)」。")
                }
                return avatar
            }
            guard Set(team.compactMap { $0?.name }).count == team.count else {
                throw MapRouteError("队伍中有重复角色，请按游戏槽位重新填写。")
            }
            // 手柄的出战槽位没有数字提示，按已指定队伍直接使用方向键。
            if controller != nil { return }
            let hud = try await partyHUD()
            if let hud, hud.coOp && hud.slotCount > 0 && hud.slotCount != team.count {
                throw MapRouteError("联机时当前只可操控 \(hud.slotCount) 名角色，请按实际槽位填写队伍。")
            }
            selectedSlot = hud?.activeSlot.map { $0 + 1 }
            return
        }
        var bestWasCoOp: Bool?
        for attempt in 0..<5 {
            if let hud = try await partyHUD(identify: true), let names = hud.team,
               (1...4).contains(hud.slotCount), names.count == hud.slotCount {
                let identified = names.map(Self.knownAvatar)
                let counts = Dictionary(grouping: identified.compactMap { $0?.name }, by: { $0 })
                let candidate = identified.map { avatar in
                    avatar.flatMap { counts[$0.name]?.count == 1 ? $0 : nil }
                }
                let changed = bestWasCoOp != hud.coOp || team.count != candidate.count ||
                    zip(team, candidate).contains { previous, observed in
                        previous != nil && observed != nil && previous?.name != observed?.name
                    }
                // 候选身份保持在同一帧，避免不同的编队被合并。槽位选择以最后的布局为准。
                if changed || candidate.compactMap({ $0 }).count >= team.compactMap({ $0 }).count {
                    team = candidate
                    bestWasCoOp = hud.coOp
                }
                selectedSlot = hud.activeSlot.map { $0 + 1 }
                if team.allSatisfy({ $0 != nil }) { return }
            }
            if attempt < 4 { try await Task.sleep(for: .milliseconds(180)) }
        }
        guard !team.isEmpty else { throw MapRouteError("无法识别队伍槽位，请在自动战斗设置中按槽位指定队伍角色。") }
        let unknown = team.indices.filter { team[$0] == nil }.map { String($0 + 1) }.joined(separator: "、")
        if controller != nil && !unknown.isEmpty {
            throw MapRouteError("手柄第 \(unknown) 槽角色未识别，请按出战顺序手动指定队伍。")
        }
        if !unknown.isEmpty { status("自动战斗 · 第 \(unknown) 槽角色未识别，保留已识别角色") }
    }

    /// 用角色头像分类结果定位各槽，再以文字补齐未知角色。
    private func partyHUD(identify: Bool = false) async throws -> TeamHUD? {
        let image = try await game.capture()
        let result = try await worker.recognize(TeamHUD?.self,
                                                command: identify ? .combatTeam : .combatParty, image: image)
        guard identify, var hud = result, var names = hud.team, let regions = hud.nameRegions,
              names.count == regions.count else { return result }
        for slot in names.indices where Self.knownAvatar(names[slot]) == nil {
            let region = regions[slot]
            let crop = CGRect(x: region.x, y: region.y, width: region.width, height: region.height)
            do {
                let candidates = try await textReader.avatarNames(in: image, region: crop)
                names[slot] = candidates.lazy.compactMap(CombatStrategyLibrary.avatar(recognizedName:)).first?.name
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                names[slot] = nil
            }
        }
        hud.team = names
        return hud
    }

    /// 统一角色别名，过滤分类器的未知占位项。
    private nonisolated static func knownAvatar(_ name: String?) -> CombatStrategyLibrary.Avatar? {
        guard let name, let avatar = CombatStrategyLibrary.avatar(named: name), avatar.nameEn != "Unknown" else { return nil }
        return avatar
    }

    private func burstReady(in slot: Int) async throws -> Bool {
        let skills = try await worker.recognize(Skills.self, command: .combatSkills, image: game.capture())
        return skills.activeSlot != nil && skills.burstReady.contains(slot)
    }

    /// 切人后重新读场上爆发。按键提交后根据图标和队伍栏确认是否进入爆发动作。
    private func useRecognizedBurst(hold: Duration) async throws {
        let before = try await worker.recognize(Skills.self, command: .combatSkills, image: game.capture())
        guard let slot = before.activeSlot.map({ $0 + 1 }), before.burstReady.contains(slot) else { return }
        try await retryBurstWhileReady(
            pauseAfterCast: .milliseconds(1500),
            press: {
                let release = try self.game.beginCombatInput(.key(kVK_ANSI_Q))
                defer { self.game.release(release) }
                try await self.pause(hold)
            }, observe: {
                let frame = try await self.inspect()
                guard frame.playable else { return false }
                let skills = try await self.worker.recognize(Skills.self, command: .combatSkills, image: self.game.capture())
                return skills.activeSlot == slot - 1 && skills.burstReady.contains(slot)
            }, wait: { try await self.pause($0) }
        )
    }

    /// 按 Windows 设置应用检测阻断、可见跳过、寻敌和前后延时。
    private func findEndOfFight(_ options: Options, afterSwitch: Bool = false) async throws -> Bool {
        overlay.hide()
        let finish = options.finish
        lastCheck = .now
        guard lastCheck - battleStarted >= finish.blockAtStart else { return false }
        status("自动战斗 · 正在检查战斗结束")
        let frame = try await inspect()
        guard frame.playable else { return false }
        if controller != nil {
            // 手柄不打开编队界面。至少六帧可操作且血条连续消失才结束，最后一次转向后再补一帧。
            var sample = frame
            for index in 1...6 {
                let moved = try steerController(sample, options: options)
                guard sample.playable, sample.target == nil else { return false }
                if index == 6 && !moved { return true }
                try await pause(.milliseconds(220))
                sample = try await inspect()
            }
            return sample.playable && sample.target == nil
        }
        if finish.skipWhileEnemyVisible && frame.target != nil && visibleSkips < 5 {
            visibleSkips += 1
            return false
        }
        visibleSkips = 0
        let delay = afterSwitch ? .milliseconds(50) : finish.delay(after: activeAvatar)
        if !finish.turnToFindEnemy {
            try await pause(delay)
            guard try await inspect().playable else { return false }
            return try await verifyPartySetup(finish)
        }

        if try await engageSearchTarget(frame) {
            searchMisses = 0
            return false
        }
        // 原版先尝试编队探测，只有尚未脱战时才完整旋转搜索。
        try await pause(delay)
        guard try await inspect().playable else { return false }
        if try await verifyPartySetup(finish) {
            searchMisses = 0
            return true
        }
        switch try await searchForEnemy(options, startingWith: inspect()) {
        case .foundEnemy:
            searchMisses = 0
            return false
        case .unavailable:
            return false
        case .missed:
            searchMisses += 1
        }
        if try await verifyPartySetup(finish) {
            searchMisses = 0
            return true
        }
        if limitSearchMisses && searchMisses >= CombatSearchPattern.consecutiveMissLimit { throw SearchLimit() }
        return false
    }

    /// 使用原版分档的扫描节奏，找到敌人或离开可操作画面时立即停止转动。
    private func searchForEnemy(_ options: Options, startingWith initial: Frame) async throws -> SearchResult {
        guard initial.playable else { return .unavailable }
        if try await engageSearchTarget(initial) { return .foundEnemy }
        let pattern = CombatSearchPattern(speed: options.finish.rotationSpeed, consecutiveMisses: searchMisses)
        let bounds = try game.combatDrawingBounds()
        if pattern.shouldRecenter {
            let release = try game.beginCombatInput(.mouse(2))
            do {
                defer { game.release(release) }
                try await pause(.milliseconds(55))
            }
            try await pause(.milliseconds(500))
        }
        status("自动战斗 · 旋转寻找敌人")
        for step in 0..<pattern.steps {
            try game.checkCombatInput()
            let offset = pattern.offset(at: step, width: bounds.width, height: bounds.height)
            try game.rotate(dx: offset.x, dy: offset.y)
            try await Task.sleep(for: pattern.interval)
            let frame = try await inspect()
            guard frame.playable else { return .unavailable }
            if try await engageSearchTarget(frame) { return .foundEnemy }
        }
        return .missed
    }

    /// 普通血条用于确定朝向与接近距离，屏幕上方的固定血条只用于确认敌人存在。
    private func engageSearchTarget(_ frame: Frame) async throws -> Bool {
        guard let bar = frame.targetBounds, let image = lastCombatImage else { return false }
        guard bar.y >= 0.095 else { return true }
        try await faceTarget(bar.center)
        let scale = min(Double(image.width) / 1920, 1)
        if let advance = CombatSearchPattern.approachDuration(x: bar.center.x, y: bar.center.y,
                                                              barHeight: bar.height * Double(image.height) / scale) {
            try await inspectAndAdvance(for: advance)
        }
        return true
    }

    /// 转向后仍在画面中心附近时才接近目标。
    private func inspectAndAdvance(for duration: Duration) async throws {
        // 朝向改变后重新确认血条仍在画面中，再短按前进。
        let frame = try await inspect()
        if frame.playable, let bar = frame.targetBounds, bar.y >= 0.095, abs(bar.center.x - 0.5) <= 0.20 {
            try await game.key(kVK_ANSI_W, duration)
        }
    }

    /// 只在手柄混合布局下调整水平视角。过场、关闭追踪或失焦时不移动鼠标。
    private func steerController(_ frame: Frame, options: Options) throws -> Bool {
        guard controller?.layout.usesMouseLook == true, options.targetEnemies, frame.playable else { return false }
        let now = ContinuousClock.now
        guard now - lastSeek >= options.targetInterval else { return false }
        lastSeek = now
        let dx = controllerAim.horizontalDelta(target: frame.target?.location, at: now, delay: options.targetLostDelay)
        guard dx != 0 else { return false }
        try game.checkCombatInput()
        try game.rotate(dx: dx, dy: 0)
        return true
    }

    /// 优先跟踪血条，失去目标一段时间后才搜索。
    private func seek(_ frame: Frame, options: Options) async throws {
        let now = ContinuousClock.now
        guard now - lastSeek >= options.targetInterval else { return }
        lastSeek = now
        guard frame.playable else { return }
        if let region = try await targetRegion(frame, mode: options.damageMode) {
            lostTargetAt = nil
            try await showAndFace(region, draw: options.drawRecognition, settle: false)
        } else {
            overlay.hide()
            if lostTargetAt == nil { lostTargetAt = now }
            if let since = lostTargetAt, now - since >= options.targetLostDelay {
                try game.checkCombatInput()
                try game.rotate(dx: 15 + options.finish.rotationSpeed * 6)
            }
        }
    }

    /// 按索敌与拾取各自的间隔决定是否需要新截图。
    private func combatFrameDue(_ options: Options, at now: ContinuousClock.Instant) -> Bool {
        (options.targetEnemies && now - lastSeek >= options.targetInterval)
            || (options.pickDuringCombat && pick != nil && now >= nextBattlePickup)
    }

    /// 在按键已释放的出招间隔处理脚下提示，拾取与索敌复用当前帧。
    private func serviceCombatFrame(_ frame: Frame, options: Options) async throws {
        // 拾取可能会重新截图，先按当前帧处理手柄镜头。
        if controller != nil { _ = try steerController(frame, options: options) }
        if options.pickDuringCombat, .now >= nextBattlePickup, let pick {
            if frame.playable, options.loot.eliteOnly != .noPickup || sawEliteExperience, let image = lastCombatImage {
                _ = try await pick(image)
            }
            nextBattlePickup = .now + .milliseconds(250)
        }
        if controller != nil {
            if options.drawRecognition, let bar = frame.targetBounds, frame.playable {
                overlay.show(bar, within: try game.combatDrawingBounds())
            } else {
                overlay.hide()
            }
        } else if options.targetEnemies {
            try await seek(frame, options: options)
        }
    }

    /// 优先用普通血条定位，首领战可按选项使用伤害数字。
    private func targetRegion(_ frame: Frame, mode: DamageMode) async throws -> CombatDetectionOverlay.Region? {
        guard frame.playable else { return nil }
        // 传奇敌人的血条可能固定在屏幕顶部，改用伤害数字定位。
        if let region = frame.targetBounds, region.y >= 0.085 { return region }
        guard let image = lastCombatImage else { return nil }
        switch mode {
        case .disabled: return nil
        case .color:
            return try await worker.recognize(CombatDetectionOverlay.Region?.self, command: .combatDamage, image: image)
        case .ocr: return try await damageReader.find(in: image)
        }
    }

    /// 将目标绘制和镜头修正绑定到同一帧。
    private func showAndFace(_ region: CombatDetectionOverlay.Region, draw: Bool, settle: Bool = true) async throws {
        if draw { overlay.show(region, within: try game.combatDrawingBounds()) }
        try await faceTarget(region.center, adjustPitch: true, settle: settle)
    }

    /// 将归一化目标位置换算成相对鼠标移动。
    private func faceTarget(_ target: MapScreenPoint, adjustPitch: Bool = false, settle: Bool = true) async throws {
        let movement = Int(((target.x - 0.5) * 280).rounded())
        let pitch = adjustPitch ? Int(((target.y - 480.0 / 1080) * 120).rounded()) : 0
        guard abs(movement) >= 10 || abs(pitch) >= 10 else { return }
        try game.checkCombatInput()
        try game.rotate(dx: movement, dy: pitch)
        if settle { try await pause(.milliseconds(100)) }
    }

    /// 敌人暂时不可见时，用原版编队探测核验是否确实脱战。
    private func verifyPartySetup(_ options: AutoFightFinishOptions) async throws -> Bool {
        try game.checkCombatInput()
        var closeKey = kVK_ANSI_X
        let result: Result<Bool, Error>
        do {
            try await game.key(kVK_ANSI_L)
            let firstDelay = options.paimonCheck ? min(options.paimonDelay, options.probe) : options.probe
            try await Task.sleep(for: firstDelay)
            var frame = try await inspect()
            if options.paimonCheck && !frame.playable && !frame.partyOpen && !frame.partyLoading && options.probe > firstDelay {
                try await Task.sleep(for: options.probe - firstDelay)
                frame = try await inspect()
            }
            if frame.partyOpen { closeKey = kVK_Escape }
            result = .success(frame.partyLoading || frame.partyOpen)
        } catch {
            result = .failure(error)
        }
        // 即使战斗被取消，仍撤销本次发起的编队探测。失焦后 GameSession 会阻止新的按键。
        let key = closeKey
        let cleanup = Task { @MainActor in try await game.key(key) }
        let cleanupResult = await cleanup.result
        let finished = try result.get()
        try cleanupResult.get()
        try Task.checkCancellation()
        return finished
    }

    /// 等待确认游戏画面可以操控角色。
    private func waitForPlayableFrame() async throws {
        for _ in 0..<8 {
            if try await inspect().playable { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw MapRouteError("未识别到原神战斗界面，请返回可操控角色的画面。")
    }

    /// 检查战斗界面并保留本次截图，候选复苏界面需要再做文字复核。
    private func inspect() async throws -> Frame {
        let image = try await game.capture()
        let frame = try await worker.recognize(Frame.self, command: .combatFrame, image: image)
        lastCombatImage = image
        if !frame.playable {
            overlay.hide()
        }
        if frame.reviveCandidate,
           try await textReader.find(["复苏", "復甦", "Revival", "Revive"], in: image,
                                     region: CGRect(x: 0.13, y: 0.45, width: 0.74, height: 0.5)) != nil {
            throw Defeated()
        }
        sawEliteExperience = sawEliteExperience || frame.eliteExperience
        return frame
    }

    /// 游泳状态阻止继续出招。
    struct Swimming: LocalizedError {
        /// 供任务状态栏显示的停止原因。
        var errorDescription: String? { "检测到角色正在游泳，已停止战斗输入。" }
    }

    /// 复苏确认界面阻止继续出招。
    struct Defeated: LocalizedError {
        /// 供任务状态栏显示的停止原因。
        var errorDescription: String? { "检测到复苏界面，有角色被击败。" }
    }

    /// 没有路线战斗点时，沿用原版独立任务的道成林神像恢复点。
    func recoverWithoutWaypoint(from interruption: any Error, scene: MapRouteScene) async throws {
        let defeated = interruption is Defeated
        guard controller == nil, scene == .teyvat, defeated || interruption is Swimming else { throw interruption }
        status("自动战斗 · 前往七天神像恢复")
        let point = MapRoutePoint(x: 2296.4, y: -824.4)
        if defeated {
            try await game.key(kVK_Escape)
            try await Task.sleep(for: .milliseconds(600))
        }
        _ = try await MapRouteTeleporter(game: game, worker: worker, scene: scene)
            .teleport(to: point, only: "Goddess")
        try await Task.sleep(for: .seconds(4))
        status("已前往七天神像恢复，自动战斗已结束。")
    }

    /// 复查游泳状态，避免瞬间图标变化误触发神像恢复。
    private func checkSwimming(_ frame: Frame, enabled: Bool) async throws {
        guard enabled, frame.swimming else { return }
        try await Task.sleep(for: .milliseconds(800))
        if try await inspect().swimming { throw Swimming() }
    }

    /// 仅确认脱战后执行，手柄不操作编队菜单或鼠标。
    private func collectAfterBattle(_ options: Options) async throws {
        let loot = options.loot
        guard let pick, (loot.gather || loot.scan),
              loot.threshold < 2 || battleTurns >= loot.threshold else { return }
        try await waitForPlayableFrame()
        // 独立战斗没有路线标注的敌人类型，以精英经验提示决定是否执行战后拾取。
        if !sawEliteExperience && (loot.eliteOnly != .closed || (loot.gather && loot.needEliteExperience)) {
            try await waitForEliteExperience()
        }
        guard loot.eliteOnly == .closed || sawEliteExperience else { return }
        if let controller {
            // 手柄只处理脚下经识别的物品提示，保持用户镜头和当前队伍。
            guard loot.scan, controller.pickEnabled else { return }
            let deadline = ContinuousClock.now + loot.scanLength
            while .now < deadline {
                guard try await pick(game.capture()) else { break }
                try await pause(.milliseconds(180))
            }
            return
        }
        let shouldGather = loot.gather && (!loot.needEliteExperience || sawEliteExperience)
        status("自动战斗 · 战后拾取")
        var restoreParty: String?
        let partyActions = MapGameActions(game: game, worker: worker)
        if shouldGather {
            if team.isEmpty {
                try? await loadParty(override: options.teamOverride)
                try Task.checkCancellation()
            }
            if pickupSlot == nil && !loot.pickupParty.isEmpty,
               let original = try await partyActions.currentPartyName(), original != loot.pickupParty {
                try await partyActions.switchParty(named: loot.pickupParty)
                restoreParty = original
                selectedSlot = nil
                skillReadyAt.removeAll()
                try? await loadParty(override: "")
                try Task.checkCancellation()
            }
        }

        let result: Result<Void, Error>
        do {
            if shouldGather, let slot = pickupSlot, let name = team[slot - 1]?.name {
                try await gatherDrops(slot: slot, name: name, secondGather: loot.secondGather, pick: pick)
            }
            if loot.scan {
                try await CombatLootTask(game: game, worker: worker, pick: pick).scan(for: loot.scanLength)
            }
            result = .success(())
        } catch {
            result = .failure(error)
        }
        if let restoreParty, !Task.isCancelled {
            try await partyActions.switchParty(named: restoreParty)
        }
        try result.get()
        status("战斗和战后拾取已结束。")
    }

    /// 敌人倒下后经验值文字可能迟到，沿用原版约 1.1 秒的观察窗口。
    private func waitForEliteExperience() async throws {
        status("自动战斗 · 等待精英经验提示")
        let deadline = ContinuousClock.now + .milliseconds(1100)
        while !sawEliteExperience && .now < deadline {
            try await pause(min(.milliseconds(100), max(.zero, deadline - .now)))
            _ = try await inspect()
        }
    }

    /// 优先使用枫原万叶，其次使用琴。
    private var pickupSlot: Int? {
        for name in ["枫原万叶", "琴"] {
            if let index = team.firstIndex(where: { $0?.name == name }) { return index + 1 }
        }
        return nil
    }

    /// 使用对应角色战技聚集掉落物。
    private func gatherDrops(slot: Int, name: String, secondGather: Bool,
                             pick: (CGImage) async throws -> Bool) async throws {
        if name == "枫原万叶" && !secondGather && slot == selectedSlot,
           skillReadyAt[slot].map({ $0 - .now > .seconds(3) }) == true { return }
        try await switchSlot(slot)
        let attempts = name == "琴" && secondGather ? 2 : 1
        for _ in 0..<attempts {
            if let ready = skillReadyAt[slot], ready > .now { try await pause(ready - .now) }
            let script: String
            if name == "枫原万叶" {
                script = "当前角色 e(hold), attack(1.2), wait(1.5)"
            } else {
                let sweep = String(repeating: "moveby(500,0),wait(0.1),", count: 36)
                script = "当前角色 click(middle),keydown(E),wait(0.4)," + sweep +
                    "moveby(1000,3500),wait(1.8),keyup(E),wait(0.3),click(middle)"
            }
            _ = try await execute(CombatCommands.parse(script), round: 1, options: nil)
            if try await recordCooldown() == nil { noteSkill(slot: slot) }
            if try await pick(game.capture()) { return }
        }
    }

    /// 条件策略每轮只执行第一项满足条件的动作，再按最新画面重新求值。
    private func executeConditional(_ strategy: ConditionalCombatStrategy, party: Set<String>,
                                    options: Options) async throws {
        let choices = strategy.choices.filter { choice in
            guard let name = choice.character else { return true }
            if let slot = Int(name) { return (1...4).contains(slot) && (team.isEmpty || team.indices.contains(slot - 1)) }
            return name == "当前角色" || party.contains(name)
        }
        guard !choices.isEmpty else { throw MapRouteError("当前队伍没有可执行此 JSON 策略的角色。") }
        let start = ContinuousClock.now
        lastCheck = start
        for commands in strategy.preActions {
            _ = try await execute(commands, round: 1, options: nil)
            try await pause(.milliseconds(300))
        }
        var actionNames: [String]? = strategy.actions.map(\.name).filter { !$0.isEmpty }
        var completed: ConditionalCombatStrategy.Evaluation.Completed?
        var round = 0
        while true {
            let frame = try await inspect()
            try await checkSwimming(frame, enabled: options.detectSwimming)
            guard frame.playable else {
                try await Task.sleep(for: .milliseconds(200))
                continue
            }
            try await serviceCombatFrame(frame, options: options)
            let image = try await game.capture()
            let skills = try await worker.recognize(Skills.self, command: .combatSkills, image: image)
            if controller == nil, let active = skills.activeSlot { selectedSlot = active + 1 }
            let now = ContinuousClock.now
            // 条件引擎以角色名关联槽位的能量、冷却和出战状态。
            func name(at slot: Int) -> String? { team.indices.contains(slot - 1) ? team[slot - 1]?.name : nil }
            var cooldown: [String: Double] = [:]
            for (slot, ready) in skillReadyAt {
                if let name = name(at: slot) { cooldown[name.lowercased()] = max(0, seconds(ready - now)) }
            }
            let snapshot = ConditionalCombatStrategy.Evaluation.Snapshot(
                time: seconds(now - start), sinceCheck: seconds(now - lastCheck),
                active: selectedSlot.flatMap(name(at:)), party: party.sorted(),
                burstReady: skills.burstReady.compactMap { name(at: $0) }, skillCooldown: cooldown,
                lowHealth: skills.lowHealth)
            let request = ConditionalCombatStrategy.Evaluation(actionNames: actionNames, choices: choices,
                                                               state: snapshot, lastAction: completed)
            let id = try await worker.chooseCombatAction(request)
            actionNames = nil
            completed = nil
            guard let id, strategy.actions.indices.contains(id) else {
                if options.detectFinish, .now - lastCheck >= .seconds(2),
                   try await findEndOfFight(options) { break }
                try await pause(.milliseconds(200))
                continue
            }
            let action = strategy.actions[id]
            // 条件策略没有固定的轮末。手柄界面每两秒额外检查一次血条，避免一直重复出招。
            let checkController = controller != nil && .now - lastCheck >= .seconds(2)
            if options.detectFinish && (checkController || options.finish.shouldCheck(since: .now - lastCheck, after: activeAvatar)) {
                let oldSlot = selectedSlot
                if options.finish.afterSwitch, let name = action.character,
                   let index = team.firstIndex(where: { $0?.name == name }) {
                    try await switchSlot(index + 1)
                }
                if try await findEndOfFight(options, afterSwitch: selectedSlot != oldSlot) { break }
            }
            round += 1
            status(action.name.isEmpty ? "\(strategy.title) · 第 \(round) 个动作" : "\(strategy.title) · \(action.name)")
            if try await execute(action.commands, round: round, options: options) { break }
            if action.ensureCast {
                for _ in 0..<5 {
                    try await pause(.milliseconds(120))
                    if try await recordCooldown() != nil { break }
                    if try await execute(action.commands, round: round, options: options) {
                        status("已检测到战斗结束。")
                        return
                    }
                }
            }
            completed = .init(index: action.index, name: action.name, time: seconds(.now - start))
        }
        status("已检测到战斗结束。")
    }

    /// 将单调时钟间隔转换为条件策略使用的秒数。
    private func seconds(_ duration: Duration) -> Double {
        let value = duration.components
        return Double(value.seconds) + Double(value.attoseconds) / 1e18
    }

    /// 读取出战角色的冷却数字。无数字时由调用者决定是否等待、重试或采用内置 CD。
    private func recordCooldown() async throws -> Double? {
        guard let slot = selectedSlot else { return nil }
        let image = try await game.capture()
        let result = try await readCooldownNumber(image)
        if let result { noteSkill(slot: slot, measured: result) }
        return result
    }

    /// 识别键鼠版战技倒计时区域。
    private func readCooldownNumber(_ image: CGImage) async throws -> Double? {
        guard let crop = MapRecognitionWorker.skillNumberImage(image) else { return nil }
        return try await worker.recognize(Double?.self, command: .skillCooldownNumber, image: crop)
    }

    /// 已识别的当前出战角色名。
    private var activeAvatar: String? {
        guard let slot = selectedSlot, team.indices.contains(slot - 1) else { return nil }
        return team[slot - 1]?.name
    }

    /// 优先采用指定冷却秒数，其次使用识别值或角色表。
    private func noteSkill(slot: Int, measured: Double? = nil) {
        guard team.indices.contains(slot - 1), let avatar = team[slot - 1] else { return }
        let override = cooldownRules[avatar.name].flatMap { $0 > 0 ? $0 : nil }
        guard let seconds = override ?? measured ?? avatar.skillCD,
              seconds.isFinite, (0...120).contains(seconds) else { return }
        skillReadyAt[slot] = .now + .seconds(seconds)
    }

    /// 等待角色切换反馈，避免在技能动画未结束时把下一条指令发给旧角色。
    private func switchSlot(_ slot: Int) async throws {
        guard slot != selectedSlot else { return }
        guard (1...4).contains(slot), team.isEmpty || team.indices.contains(slot - 1) else {
            throw MapRouteError("游戏队伍没有第 \(slot) 个槽位。")
        }
        if let controller {
            // 方向键直接对应单人队伍槽位。手柄界面不显示键鼠数字提示，避免重复切换。
            try game.checkCombatInput()
            try await game.key(controller.slotKey(slot))
            try await pause(.milliseconds(280))
            selectedSlot = slot
            return
        }
        let initialHUD = try await partyHUD()
        if let initialHUD, initialHUD.slotCount > 0 {
            guard slot <= initialHUD.slotCount else { throw MapRouteError("当前游戏队伍没有可操控的第 \(slot) 槽。") }
            if initialHUD.activeSlot == slot - 1 {
                selectedSlot = slot
                return
            }
        }
        for _ in 0..<4 {
            try game.checkCombatInput()
            try await game.key(MapRouteOptions.slotKeys[slot - 1])
            try await pause(.milliseconds(230))
            let hud = try await partyHUD()
            if team.isEmpty && initialHUD == nil && hud == nil {
                selectedSlot = slot
                return
            }
            let active = hud?.activeSlot.map { $0 + 1 }
            if active == slot || (active == nil && manualTeam && initialHUD?.coOp != true && hud?.coOp != true) {
                selectedSlot = slot
                return
            }
        }
        selectedSlot = nil
        throw MapRouteError("原神没有切换到第 \(slot) 位角色。")
    }

    /// 在策略指定角色上场前补充护盾或治疗。
    private func useGuardian(_ options: Options) async throws {
        guard let slot = options.guardianSlot, team.indices.contains(slot - 1) else { return }
        if skillReadyAt[slot].map({ $0 > .now }) != true {
            try await switchSlot(slot)
            let hold: Duration = .milliseconds(options.guardianHold ? 800 : 90)
            if let controller {
                try await performController(.skill(hold: hold, cooldown: .none, longPress: options.guardianHold),
                                            with: controller, options: options)
            } else {
                try await useSkill(hold: hold, longPress: options.guardianHold)
                try await pause(.milliseconds(120))
                if try await recordCooldown() == nil { noteSkill(slot: slot) }
            }
        } else if options.guardianBurst, try await burstReady(in: slot) {
            try await switchSlot(slot)
            try await useRecognizedBurst(hold: .milliseconds(90))
        }
    }

    /// 只在需要长按或重击特化而队伍身份尚未读取时补做一次头像识别。
    private func avatarForSpecialAction() async throws -> String? {
        if let activeAvatar { return activeAvatar }
        if !team.isEmpty {
            selectedSlot = try await partyHUD()?.activeSlot.map { $0 + 1 }
        } else if !triedIdentifyActiveAvatar {
            triedIdentifyActiveAvatar = true
            if let hud = try await partyHUD(identify: true), let names = hud.team {
                team = names.map(Self.knownAvatar)
                selectedSlot = hud.activeSlot.map { $0 + 1 } ?? selectedSlot
            }
        }
        return activeAvatar
    }

    /// 为需要特殊长按动作的角色执行键鼠输入。
    private func useSkill(hold: Duration, longPress: Bool) async throws {
        let special = longPress ? CombatAvatarAction.skill(for: try await avatarForSpecialAction()) : nil
        switch special {
        case .sweep:
            try game.checkCombatInput()
            try await game.holdSkillAndSweep()
        case .holdThreeSeconds, nil:
            let duration: Duration = special == .holdThreeSeconds ? .seconds(3) : hold
            let release = try game.beginCombatInput(.key(kVK_ANSI_E))
            defer { game.release(release) }
            try await pause(duration)
        }
    }

    /// 仅键鼠模式执行特定角色的转向重击。
    private func useChargedAttack(hold: Duration, options: Options?, cursor: CGPoint?) async throws {
        let avatar = try await avatarForSpecialAction()
        let release = try game.beginCombatInput(.mouse(0), at: cursor)
        defer { game.release(release) }
        let deadline = ContinuousClock.now + hold
        let special = CombatAvatarAction.charge(for: avatar)
        switch special {
        case .continuousSpin, .segmentedSpin:
            let segmented = special == .segmentedSpin
            let interval: Duration = .milliseconds(segmented ? 25 : 50)
            var tick = -4
            while .now < deadline {
                try game.checkCombatInput()
                let offset = segmented ? CombatAvatarAction.segmentedOffset(at: tick) : (x: 110, y: 0)
                try game.rotate(dx: offset.x, dy: offset.y)
                try await pause(min(interval, max(.zero, deadline - .now)))
                tick = (tick + 1) % 100
            }
        case .trackAndCheckOverheat:
            try await trackSandroneCharge(until: deadline, options: options ?? .init())
        case nil:
            try await pause(max(.zero, deadline - .now))
        }
    }

    /// 检查过热和目标丢失状态，提前停止桑多涅重击。
    private func trackSandroneCharge(until deadline: ContinuousClock.Instant, options: Options) async throws {
        defer { overlay.hide() }
        let start = ContinuousClock.now
        var lastSeen = start
        var overheatFrames = 0
        while .now < deadline {
            let frame = try await inspect()
            guard frame.playable else { return }
            if .now - start >= .seconds(3), let image = lastCombatImage {
                let hot = try await worker.recognize(Bool.self, command: .sandroneOverheat, image: image)
                overheatFrames = hot ? overheatFrames + 1 : 0
                if overheatFrames >= 3 { return }
            }
            guard .now < deadline else { return }
            if let region = try await targetRegion(frame, mode: options.damageMode) {
                lastSeen = .now
                try await showAndFace(region, draw: options.drawRecognition)
            } else {
                overlay.hide()
                let lost = ContinuousClock.now - lastSeen
                let legendary = frame.targetBounds.map { $0.y < 0.085 } ?? false
                if !legendary && lost >= .milliseconds(1500) { return }
                if lost >= options.targetLostDelay {
                    try game.checkCombatInput()
                    try game.rotate(dx: 110)
                }
            }
            try await pause(min(options.targetInterval, max(.zero, deadline - .now)))
        }
    }

    /// 手柄按住和抬起交给游戏会话处理。每条指令结束后留出至少 100 毫秒供游戏响应。
    private func performController(_ action: CombatCommands.Action, with controller: MapRouteController,
                                   options: Options?) async throws {
        try game.requireControllerGame()
        let keys = try controller.combatKeys(for: action)
        switch action {
        case .skill(let hold, let rule, _):
            if let ready = selectedSlot.flatMap({ skillReadyAt[$0] }), ready > .now {
                if rule == .skip { return }
                if rule == .wait { try await pause(ready - .now, combat: options) }
            }
            try await game.controllerSkill(controller, hold: hold)
            // 手柄 HUD 无键鼠版冷却数字，使用角色表或手动冷却配置。
            if let selectedSlot { noteSkill(slot: selectedSlot) }
        case .attack(let duration):
            // 与现有手柄跑图保持一致，每 200 毫秒一次，含第 0 毫秒和恰好到达的终点。
            let count = 1 + Int((duration / .milliseconds(1)).rounded()) / 200
            for _ in 0..<count {
                try game.checkCombatInput()
                try await game.keys(keys, .milliseconds(85))
                try await pause(.milliseconds(115), combat: options)
            }
        case .burst(let hold), .charge(let hold), .jump(let hold), .dash(let hold), .movement(_, let hold):
            try await game.keys(keys, hold)
        case .wait(let time):
            try await pause(time, combat: options)
        case .ready:
            try await waitForPlayableFrame()
        default:
            throw MapRouteError("自动战斗遇到未映射的手柄动作。")
        }
        try await pause(.milliseconds(100))
    }

    /// 策略宏可以跨多个命令保留输入。正常结束、取消、超时和失焦都走同一条释放路径。
    private func execute(_ commands: [CombatCommands.Command], round: Int, options: Options?) async throws -> Bool {
        let started = ContinuousClock.now
        var held: [(input: CombatInput, release: CGEvent)] = []
        var recordedCursor: CGPoint?
        var lastCommandSlot: Int?
        var skippedSlot: Int?
        var lastBattleTurn: Int?
        defer { for (_, release) in held.reversed() { game.release(release) } }
        /// 单次按键不重复按下由录制动作持有的输入。
        func press(_ input: CombatInput, for hold: Duration) async throws {
            guard !held.contains(where: { $0.input == input }) else { return }
            let release = try game.beginCombatInput(input, at: recordedCursor)
            defer { game.release(release) }
            try await pause(hold)
        }

        for command in commands where command.runs(in: round) {
            try game.checkCombatInput()
            let slot: Int?
            switch command.target {
            case .current: slot = nil
            case .slot(let value): slot = value
            case .avatar(let name):
                guard let index = team.firstIndex(where: { $0?.name == name }) else { continue }
                slot = index + 1
            }
            if let options, held.isEmpty {
                if combatFrameDue(options, at: .now) {
                    try await serviceCombatFrame(inspect(), options: options)
                }
                if let slot, slot != lastCommandSlot {
                    if lastCommandSlot != nil && options.detectFinish,
                       options.finish.shouldCheck(since: .now - lastCheck, after: activeAvatar),
                       try await findEndOfFight(options) { return true }
                    try await useGuardian(options)
                    skippedSlot = nil
                    if slot == options.guardianSlot && (options.guardianSkip || options.guardianBurst) {
                        skippedSlot = slot
                    } else if team.indices.contains(slot - 1), let name = team[slot - 1]?.name,
                              cooldownRules[name] != nil, skillReadyAt[slot].map({ $0 > .now }) == true {
                        skippedSlot = slot
                    }
                }
            }
            lastCommandSlot = slot
            if let slot {
                if skippedSlot == slot { continue }
                try await switchSlot(slot)
            }
            if options != nil && lastBattleTurn != (selectedSlot ?? 0) {
                battleTurns += 1
                lastBattleTurn = selectedSlot ?? 0
            }
            // 手柄动作由同一映射表预检和执行，任何未映射的动作都不走键鼠分支。
            if let controller {
                if case .check = command.action {
                    if let options, options.detectFinish, try await findEndOfFight(options) { return true }
                } else {
                    try await performController(command.action, with: controller, options: options)
                }
                continue
            }
            switch command.action {
            case .skill(let hold, let cooldown, let longPress):
                if let ready = selectedSlot.flatMap({ skillReadyAt[$0] }), ready > .now {
                    if cooldown == .skip { continue }
                    if cooldown == .wait { try await pause(ready - .now, combat: held.isEmpty ? options : nil) }
                }
                if held.isEmpty {
                    try await useSkill(hold: hold, longPress: longPress)
                } else {
                    try await press(.key(kVK_ANSI_E), for: hold)
                }
                if let selectedSlot {
                    if held.isEmpty {
                        try await pause(.milliseconds(100))
                        if try await recordCooldown() == nil { noteSkill(slot: selectedSlot) }
                    } else {
                        noteSkill(slot: selectedSlot)
                    }
                }
            case .burst(let hold):
                if let options, options.detectFinish, options.finish.turnToFindEnemy, options.finish.beforeBurst,
                   held.isEmpty, try await findEndOfFight(options) { return true }
                if held.isEmpty {
                    try await useRecognizedBurst(hold: hold)
                } else {
                    try await press(.key(kVK_ANSI_Q), for: hold)
                }
            case .attack(let length):
                let deadline = ContinuousClock.now + length
                repeat {
                    try await press(.mouse(0), for: .milliseconds(65))
                    try await pause(.milliseconds(135), combat: held.isEmpty ? options : nil)
                } while ContinuousClock.now < deadline
            case .charge(let hold):
                if held.isEmpty {
                    try await useChargedAttack(hold: hold, options: options, cursor: recordedCursor)
                } else {
                    try await press(.mouse(0), for: hold)
                }
            case .wait(let time): try await pause(time, combat: held.isEmpty ? options : nil)
            case .movement(let directions, let time):
                let inputs = directions.compactMap { CombatInput(named: String($0)) }
                var releases: [CGEvent] = []
                defer { for release in releases.reversed() { game.release(release) } }
                for input in Set(inputs) where !held.contains(where: { $0.input == input }) {
                    releases.append(try game.beginCombatInput(input))
                }
                try await pause(time)
            case .jump(let hold): try await press(.key(kVK_Space), for: hold)
            case .dash(let hold): try await press(.mouse(1), for: hold)
            case .ready: try await waitForPlayableFrame()
            case .check:
                if let options, options.detectFinish, held.isEmpty, try await findEndOfFight(options) {
                    return true
                }
            case .press(let input): try await press(input, for: .milliseconds(65))
            case .down(let input):
                if !held.contains(where: { $0.input == input }) {
                    held.append((input, try game.beginCombatInput(input, at: recordedCursor)))
                }
            case .up(let input):
                if let index = held.firstIndex(where: { $0.input == input }) {
                    game.release(held.remove(at: index).release)
                }
            case .moveBy(let x, let y): try game.rotate(dx: Int(x), dy: Int(y))
            case .scroll(let count): try game.combatScroll(count)
            case .atTime(let instant): try await pause(started + instant - .now)
            case .cursor(let x, let y):
                let location = try game.moveCombatPointer(to: CGPoint(x: x, y: y), held: held.map(\.input))
                recordedCursor = location
                for (input, release) in held {
                    if case .mouse = input { release.location = location }
                }
            case .recordedMovement(let x, let y, let heading):
                recordedCursor = nil
                let scale = game.combatWindowScale
                var dx = Int((Double(x) * scale).rounded())
                if let heading, (-360...360).contains(heading) {
                    let image = try await game.capture()
                    if let current = try await worker.recognize(Double?.self, command: .heading, image: image) {
                        let delta = Int(current.rounded()) - heading
                        let normalized = ((delta + 180) % 360 + 360) % 360 - 180
                        if abs(normalized) < 8 { dx -= normalized }
                    }
                }
                try game.checkCombatInput()
                try game.rotate(dx: dx, dy: Int((Double(y) * scale).rounded()))
            }
        }
        return false
    }

    /// 普通等待期间可以处理战斗帧。录制时序、已按住的键鼠和角色特化动作使用纯等待。
    private func pause(_ duration: Duration, combat options: Options? = nil) async throws {
        let deadline = ContinuousClock.now + duration
        while .now < deadline {
            try game.checkCombatInput()
            let now = ContinuousClock.now
            if let options, deadline - now >= .milliseconds(100), combatFrameDue(options, at: now) {
                let frame = try await inspect()
                if .now < deadline { try await serviceCombatFrame(frame, options: options) }
            }
            try await Task.sleep(for: min(.milliseconds(50), max(.zero, deadline - .now)))
        }
    }
}

/// 与原版爆发流程一致，最多重试十次。离开就绪状态后等待动画，停止发送按键。
@MainActor
func retryBurstWhileReady(pauseAfterCast: Duration, press: () async throws -> Void,
                          observe: () async throws -> Bool, wait: (Duration) async throws -> Void) async throws {
    for _ in 0..<10 {
        try Task.checkCancellation()
        try await press()
        try await wait(.milliseconds(200))
        if try await observe() == false {
            try await wait(pauseAfterCast)
            return
        }
    }
}
