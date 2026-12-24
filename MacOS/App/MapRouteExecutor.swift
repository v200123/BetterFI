import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// 共享的路线执行器，提供地图页、调度器和脚本一致的执行、错误与取消语义。
@MainActor
final class MapRouteExecutor {
    private let game: MapGameSession
    private let scene: MapRouteScene
    private let worker: MapRecognitionWorker
    /// 借用的识别器由外层脚本负责释放，独立执行仍在每次结束时关闭。
    private let ownsWorker: Bool
    /// 从脚本刚刚取得的坐标附近查找首帧，失败时回退全图匹配。
    private var useLocalSearch: Bool
    private let teleporter: MapRouteTeleporter
    private let gameActions: MapGameActions
    private let options: MapRouteOptions
    /// 仅显式开启手柄跑图后，按该布局映射移动和战斗。
    private let controller: MapRouteController?
    private let status: (String) -> Void
    private let pick: (CGImage) async throws -> Bool
    private var previousMode: String?
    private var lastPosition: MapPlayerPosition?
    private var lastWalkSlot: Int?
    private var lastGuardianSkill: ContinuousClock.Instant?
    private var lastGadgetUse: ContinuousClock.Instant?
    /// 元素采集按槽位记录战技就绪时间，普攻采集不等待。
    private var collectionReady: [Int: ContinuousClock.Instant] = [:]

    init(game: MapGameSession, scene: MapRouteScene, method: String, options: MapRouteOptions, controller: MapRouteController?,
         scriptWorker: MapRecognitionWorker? = nil,
         status: @escaping (String) -> Void, pick: @escaping (CGImage) async throws -> Bool) {
        self.game = game
        self.scene = scene
        self.options = options
        self.controller = controller
        self.status = status
        self.pick = pick
        ownsWorker = scriptWorker == nil
        useLocalSearch = scriptWorker != nil
        worker = scriptWorker ?? MapRecognitionWorker(scene: scene, method: method)
        teleporter = MapRouteTeleporter(game: game, worker: worker, scene: scene)
        gameActions = MapGameActions(game: game, worker: worker)
    }

    func run(_ route: MapRoute) async throws {
        guard ownsWorker else { return try await execute(route) }
        do {
            try await execute(route)
            await worker.close()
        } catch {
            await worker.close()
            throw error
        }
    }

    private func execute(_ route: MapRoute) async throws {
        try MapRouteActions.validate(route, options: options, controller: controller)
        if !options.partyName.isEmpty { try await gameActions.switchParty(named: options.partyName) }
        let enablePick = route.autoPickEnabled(options.autoPick)
        for (index, point) in route.points.enumerated() {
            try Task.checkCancellation()
            status("\(route.name) · \(index + 1)/\(route.points.count) · \(MapRouteActions.title(point.action))")
            do {
                if options.recoverAtStatue && scene == .teyvat {
                    try await healIfNeeded(near: point)
                }
                if point.type == "teleport" {
                    if controller != nil {
                        lastPosition = try await teleporter.waitForManualArrival(at: point) { hint in
                            status("第 \(index + 1) 点 · \(hint)")
                        }
                    } else {
                        lastPosition = try await teleporter.teleport(to: point)
                    }
                    previousMode = nil
                } else if controller == nil || point.type != "orientation" {
                    // 手柄同坐标朝向点只执行下方的附加动作，避免战斗后折返。
                    try await switchCharacter(to: options.walkingSlot)
                    let nextMode = index + 1 < route.points.count ? route.points[index + 1].moveMode : nil
                    try await move(to: point, nextMode: nextMode, enablePick: enablePick)
                    previousMode = point.moveMode
                }
                try await act(at: point)
                if enablePick && point.type == "target" { try await collect(limit: 5) }
            } catch is CancellationError {
                throw CancellationError()
            } catch let recovered as MapRouteRecovered {
                throw recovered
            } catch {
                throw MapRouteError("\(route.name)第 \(index + 1) 点 · \(error.localizedDescription)",
                                    retryable: (error as? MapRouteError)?.retryable ?? true)
            }
        }
    }

    private func healIfNeeded(near point: MapRoutePoint) async throws {
        guard try await gameActions.needsHealing(allowReviveClick: controller == nil) else { return }
        // 手柄不能操作键鼠传送面板。只有识别到低血量或复苏提示时才中断。
        if controller != nil {
            throw MapRouteError("检测到低血量或复苏提示，手柄路线已停止。请手动恢复后重新运行。", retryable: false)
        }
        status("低血量，正前往七天神像。")
        let current = lastPosition.map { MapRoutePoint(x: $0.x, y: $0.y) } ?? point
        _ = try await teleporter.teleport(to: current, only: "Goddess")
        try await Task.sleep(for: .seconds(4))
        throw MapRouteRecovered()
    }

    /// 使用连续坐标反馈走向目标，中断定位时停止输入，避免按旧坐标盲走。
    private func move(to point: MapRoutePoint, nextMode: String?, enablePick: Bool) async throws {
        // 手柄固定路线的连续短点可能仅相距数米，靠近后再触发动作。
        let tolerance: Double = controller == nil ? (point.type == "target" ? 4.5 : 10) : (point.type == "target" ? 1.6 : 3.5)
        let deadline = ContinuousClock.now + .seconds(60)
        let orientationOnly = point.type == "orientation"
        var lastBest = Double.infinity
        var steady = 0
        var turnAttempts = 0
        var headingMisses = 0
        var recoveryCount = 0
        var misses = 0
        var steps = 0
        var dash = MapVaresaDash()

        while ContinuousClock.now < deadline {
            let frame = try await game.capture()
            let command: MapRecognitionWorker.Command = lastPosition == nil && !useLocalSearch ? .relocate : .locate
            useLocalSearch = false
            guard let position = try await worker.recognize(MapPlayerPosition?.self, command: command, image: frame),
                  lastPosition.map({ hypot($0.x - position.x, $0.y - position.y) < 190 }) ?? true else {
                misses += 1
                if misses >= 4 { throw MapRouteError("连续无法识别小地图位置。请检查小地图方向锁定和所选地图。") }
                try await Task.sleep(for: .milliseconds(180))
                continue
            }
            lastPosition = position
            misses = 0
            let distance = position.distance(to: point)
            if distance <= tolerance && !orientationOnly && controller == nil { return }
            if orientationOnly && distance < 0.5 { return }

            guard position.confidence >= 0.2 else {
                headingMisses += 1
                if headingMisses >= 10 { throw MapRouteError("无法读取镜头朝向。请确认小地图方向锁定且游戏主界面可见。") }
                try await Task.sleep(for: .milliseconds(150))
                continue
            }
            headingMisses = 0
            let difference = angleDifference(position.bearing(to: point), position.heading)
            // 手柄用左摇杆修正路线，保留当前镜头方向。
            if controller != nil && distance <= tolerance { return }
            if controller == nil && abs(difference) > (orientationOnly ? 5 : 14) {
                let ratio = abs(difference) > 45 ? 3.0 : 1.7
                try game.rotate(dx: Int((difference * ratio).rounded()))
                try await Task.sleep(for: .milliseconds(105))
                turnAttempts += 1
                if turnAttempts >= 20 { throw MapRouteError("镜头未能转向路线目标。") }
                continue
            }
            if orientationOnly { return }
            turnAttempts = 0

            if distance < lastBest - 1.2 {
                lastBest = distance
                steady = 0
            } else if steady >= 11 {
                guard recoveryCount < 2 else { throw MapRouteError("路线卡住，尝试脱困后仍无法前进。") }
                recoveryCount += 1
                let back = controller?.movementKeys(difference: difference + 180) ?? [kVK_ANSI_S]
                let forward = controller?.movementKeys(difference: difference) ?? [kVK_ANSI_W]
                try await game.keys(back, .milliseconds(220))
                try await Task.sleep(for: .milliseconds(80))
                try await game.keys([jumpKey] + forward, .milliseconds(480))
                try await Task.sleep(for: .milliseconds(150))
                steady = 0
                lastBest = distance
                continue
            }

            if steps == 0 && previousMode != point.moveMode && point.moveMode == "fly" {
                try await game.key(jumpKey)
                try await Task.sleep(for: .milliseconds(260))
            }
            try await maintainParty()
            if let slot = options.varesaSlot, (1...4).contains(slot),
               MapVaresaDash.canEnter(mode: point.moveMode, nextMode: nextMode, distance: distance) {
                // 切人后必须重新取帧，避免用上一角色的技能栏判断充能。
                let switching = slot != lastWalkSlot
                try await switchCharacter(to: slot)
                let current = switching ? try await game.capture() : frame
                if dash.shouldCast(in: current) {
                    try await game.keys([kVK_ANSI_W, kVK_ANSI_E], .milliseconds(300))
                    try await game.key(kVK_ANSI_W, .milliseconds(200))
                } else {
                    // 夜魂疾冲期间不额外按 Shift，充能耗尽时继续普通移动。
                    try await advance(mode: "walk", distance: distance)
                }
            } else {
                if let slot = options.varesaSlot, lastWalkSlot == slot {
                    try await switchCharacter(to: options.walkingSlot)
                }
                try await advance(mode: point.moveMode, distance: distance, difference: difference)
            }
            steps += 1
            steady += 1
            try await Task.sleep(for: .milliseconds(90))
            if enablePick && steps.isMultiple(of: 3), try await pick(try await game.capture()) {
                try await Task.sleep(for: .milliseconds(125))
            }
        }
        throw MapRouteError("走向目标点超时。")
    }

    private func angleDifference(_ target: Double, _ current: Double) -> Double {
        let delta = (target - current).truncatingRemainder(dividingBy: 360)
        if delta < -180 { return delta + 360 }
        if delta > 180 { return delta - 360 }
        return delta
    }

    /// 打开风之翼、跳跃和脱困都使用手柄 A。
    private var jumpKey: Int { controller?.key(.south) ?? kVK_Space }

    /// 移动和战斗共用冲刺键。
    private var dashKey: Int { controller?.key(.rightShoulder) ?? kVK_Shift }

    /// 通过同一按压时长区分普攻、重击与下落攻击。
    private func attack(hold: Duration = .milliseconds(85)) async throws {
        if let controller {
            try await game.key(controller.key(.east), hold)
        } else {
            try await game.attack(hold: hold)
        }
    }

    /// 战斗脚本和生存位使用同一个战技入口，长按时长不随输入布局变化。
    private func skill(hold: Duration) async throws {
        if let controller {
            try await game.controllerSkill(controller, hold: hold)
        } else {
            try await game.key(kVK_ANSI_E, hold)
        }
    }

    private func advance(mode: String, distance: Double, difference: Double = 0) async throws {
        let duration = Duration.milliseconds(Int(min(max(distance * 9, 130), 475)))
        let modifier: Int?
        switch mode {
        case "run", "dash": modifier = distance > 18 ? dashKey : nil
        case "jump": modifier = jumpKey
        default: modifier = nil
        }
        var keys = controller?.movementKeys(difference: difference) ?? [kVK_ANSI_W]
        if let modifier { keys.append(modifier) }
        try await game.keys(keys, duration)
    }

    /// 根据设置定期释放生存位战技或使用小道具，然后切回行走位。
    private func maintainParty() async throws {
        let now = ContinuousClock.now
        let interval = Duration.seconds(options.guardianIntervalSeconds)
        if options.guardianSlot > 0, options.walkingSlot > 0, interval > .zero,
           lastGuardianSkill.map({ now - $0 >= interval }) ?? true {
            try await switchCharacter(to: options.guardianSlot)
            try await skill(hold: options.guardianHold ? .milliseconds(700) : .milliseconds(100))
            try await Task.sleep(for: .milliseconds(330))
            try await switchCharacter(to: options.walkingSlot)
            lastGuardianSkill = .now
        }
        let gadgetInterval = Duration.seconds(options.gadgetIntervalSeconds)
        if gadgetInterval > .zero, lastGadgetUse.map({ now - $0 >= gadgetInterval }) ?? true {
            try await game.key(kVK_ANSI_Z)
            try await Task.sleep(for: .milliseconds(100))
            lastGadgetUse = .now
        }
    }

    private func switchCharacter(to slot: Int) async throws {
        guard slot > 0, MapRouteOptions.slotKeys.indices.contains(slot - 1), slot != lastWalkSlot else { return }
        try await game.key(controller?.slotKey(slot) ?? MapRouteOptions.slotKeys[slot - 1])
        try await Task.sleep(for: .milliseconds(280))
        lastWalkSlot = slot
    }

    private func collect(limit: Int) async throws {
        for _ in 0..<limit {
            guard try await pick(try await game.capture()) else { return }
            try await Task.sleep(for: .milliseconds(125))
        }
    }

    /// 采集点复用冷却提示的队伍识别，避免把法器普攻和战技能互换使用。
    private func gather(_ action: String) async throws {
        let preferred = options.actionSlot(for: action)
        let image = try await game.capture()
        let hud = try await worker.recognize(SkillCooldownHUD?.self, command: .skillCooldownTeam, image: image)
        guard hud?.coOp != true else { throw MapRouteError("联机状态下无法按单人队伍槽位采集。") }
        let team = (hud?.team ?? []).map { $0.flatMap(SkillCooldownAvatar.find) }
        guard let plan = MapRouteSkillPlan.select(action: action, preferred: preferred, team: team) else {
            throw MapRouteError("未识别到可执行「\(MapRouteActions.title(action))」的角色，请在运行设置中指定槽位。")
        }
        let commands = try MapCombatCommands.parse(plan.script)
        try await switchCharacter(to: plan.slot)
        if plan.cooldown > 0, let ready = collectionReady[plan.slot], ready > .now {
            try await Task.sleep(until: ready, clock: .continuous)
        }
        if plan.aimDown { try game.rotate(dx: 0, dy: 2000) }
        let started = ContinuousClock.now
        try await fight(commands)
        if plan.cooldown > 0 { collectionReady[plan.slot] = started + .seconds(plan.cooldown) }
        if plan.aimDown { try await game.resetMiningView() }
    }

    private func act(at point: MapRoutePoint) async throws {
        // 需要判断角色的动作先读取队伍，避免在联机状态下提前切人。
        if ["nahida_collect", "linnea_mining", "pick_up_collect"].contains(point.action) {
            try await switchCharacter(to: options.actionSlot(for: point.action))
        }
        switch point.action {
        case "", "force_tp": break
        case "log_output":
            if !point.actionParameters.isEmpty { status(point.actionParameters) }
        case "use_gadget":
            try await game.key(kVK_ANSI_Z)
            try await Task.sleep(for: .milliseconds(300))
        case "stop_flying":
            if let wait = Int(point.actionParameters), (0...15000).contains(wait) {
                try await game.key(jumpKey)
                try await Task.sleep(for: .milliseconds(wait))
                try await game.key(jumpKey)
            } else {
                try await attack()
            }
            try await Task.sleep(for: .milliseconds(450))
        case "pick_around":
            try await pickAround(turns: min(max(Int(point.actionParameters) ?? 1, 1), 6))
        case "nahida_collect":
            try await game.holdSkillAndSweep()
            try await Task.sleep(for: .milliseconds(800))
            try await collect(limit: 6)
        case "hydro_collect", "electro_collect", "anemo_collect", "pyro_collect":
            try await gather(point.action)
            try await Task.sleep(for: .milliseconds(650))
            try await collect(limit: 6)
        case "mining", "linnea_mining":
            if point.action == "mining" {
                try await gather(point.action)
            } else {
                try await game.key(kVK_ANSI_E, .milliseconds(900))
            }
            try await Task.sleep(for: .milliseconds(650))
            if !point.actionParameters.localizedCaseInsensitiveContains("disablePickupAround") {
                try await pickAround(turns: 1)
            }
        case "pick_up_collect":
            try await game.key(kVK_ANSI_E, .milliseconds(650))
            try await Task.sleep(for: .milliseconds(550))
            try await collect(limit: 8)
        case "up_down_grab_leaf":
            try game.rotate(dx: 0, dy: point.actionParameters == "up" ? -140 : 140)
            try await Task.sleep(for: .milliseconds(150))
            try await game.key(kVK_ANSI_T)
            try await Task.sleep(for: .milliseconds(500))
        case "combat_script", "fight":
            let automatic = point.action == "fight"
            let script = automatic && point.actionParameters.isEmpty ? options.fightStrategy : point.actionParameters
            let commands = try controller?.commands(for: point, options: options) ?? MapCombatCommands.parse(script)
            if automatic { try await autoFight(commands) } else { try await fight(commands) }
        case "fishing":
            try await MapFishingTask(game: game, worker: worker).run()
            lastPosition = nil
            lastWalkSlot = nil
        case "set_time":
            try await gameActions.setTime(point.actionParameters)
        case "exit_and_relogin":
            try await gameActions.relogin()
            lastPosition = nil
            lastWalkSlot = nil
        case "wonderland_cycle":
            try await gameActions.visitWonderland()
            lastPosition = nil
            lastWalkSlot = nil
        default:
            throw MapRouteError("未实现动作「\(point.action)」。")
        }
    }

    private func pickAround(turns: Int) async throws {
        for _ in 0..<turns {
            for key in [kVK_ANSI_A, kVK_ANSI_W, kVK_ANSI_D, kVK_ANSI_S] {
                try await game.key(key, .milliseconds(260))
                try await Task.sleep(for: .milliseconds(90))
                try await collect(limit: 4)
            }
        }
    }

    /// 在原版血条区域查找敌人，按已配置的策略循环，并核验敌人是否连续消失。
    private func autoFight(_ commands: [MapCombatCommands.Command]) async throws {
        let deadline = ContinuousClock.now + .seconds(110)
        var sawEnemy = false
        var emptyFrames = 0
        while ContinuousClock.now < deadline {
            let image = try await game.capture()
            if let target = try await worker.recognize(MapScreenPoint?.self, command: .combatTarget, image: image) {
                sawEnemy = true
                emptyFrames = 0
                // 仅键盘手柄保持原视角。混合布局可用右摇杆，按可见目标的水平偏移修正镜头。
                if let controller {
                    if controller.layout.usesMouseLook, let dx = ControllerCombatAim.correction(for: target.location), dx != 0 {
                        try game.checkCombatInput()
                        try game.rotate(dx: dx)
                    }
                } else {
                    try game.rotate(dx: Int(((target.x - 0.5) * 280).rounded()))
                }
                try await Task.sleep(for: .milliseconds(120))
                try await fight(commands)
            } else {
                emptyFrames += 1
                if sawEnemy && emptyFrames >= 6 { return }
                if !sawEnemy && emptyFrames >= (controller == nil ? 11 : 32) { throw MapRouteError("没有识别到敌人血条。") }
                if controller == nil { try game.rotate(dx: sawEnemy ? 38 : 92) }
                else if !sawEnemy && emptyFrames == 1 { status("未看到敌人血条，请将镜头转向敌人。") }
                try await Task.sleep(for: .milliseconds(220))
            }
        }
        throw MapRouteError("自动战斗未能核验结束。")
    }

    private func fight(_ commands: [MapCombatCommands.Command]) async throws {
        for command in commands {
            try await switchCharacter(to: command.slot ?? 0)
            let hold = Duration.seconds(command.seconds ?? 0.12)
            switch command.name {
            case "attack", "普攻", "普通攻击":
                // 原版 attack(n) 每 200 毫秒点按一次；持续按住鼠标是 charge(n)。
                for _ in 0..<command.attackCount {
                    try await attack()
                    try await Task.sleep(for: .milliseconds(115))
                }
            case "charge", "重击": try await attack(hold: .seconds(command.seconds ?? 0.9))
            case "e", "skill", "战技": try await skill(hold: hold)
            case "q", "burst", "爆发": try await game.key(controller?.key(.north) ?? kVK_ANSI_Q, hold)
            case "jump", "j", "跳跃": try await game.key(jumpKey, hold)
            case "dash", "冲刺": try await game.key(dashKey, hold)
            case "keypress(f)": try await collect(limit: 1)
            case "w": try await game.key(controller?.key(.stickUp) ?? kVK_ANSI_W, hold)
            case "a": try await game.key(controller?.key(.stickLeft) ?? kVK_ANSI_A, hold)
            case "s": try await game.key(controller?.key(.stickDown) ?? kVK_ANSI_S, hold)
            case "d": try await game.key(controller?.key(.stickRight) ?? kVK_ANSI_D, hold)
            case "wait", "after", "等待": try await Task.sleep(for: .seconds(command.seconds ?? 1))
            default: break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
