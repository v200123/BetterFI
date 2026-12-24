import AppKit
import Carbon.HIToolbox
import Foundation

/// 独立编译时替换真实游戏会话。只记录按键，不捕获窗口或向系统投递事件。
@MainActor
final class MapGameSession {
    /// 每次同时按下的手柄映射键。
    private(set) var events: [[Int]] = []
    /// 键鼠策略显式按下的按键。
    private(set) var presses: [CombatInput] = []
    /// 键鼠策略释放按键的次数。
    private(set) var releases = 0
    /// 模拟录制时的原始像素比例。
    let combatWindowScale = 1.0
    /// 可由测试指定的前台状态。
    var focused = true
    /// 每次写入事件后允许测试撤销焦点。
    var onKey: (() -> Void)?
    /// 仅在验证取消时模拟持续按压。
    var simulateHold = false
    /// 识别请求只需一张占位图，测试进程不依赖录屏权限。
    private let image = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!

    /// 保留取消和前台检查，便于发现任务退出后的错误操作。
    func checkCombatInput() throws {
        try Task.checkCancellation()
        guard focused else { throw MapRouteError("模拟失焦") }
    }

    /// 将手柄会话的前台保护指向内存状态。
    func requireControllerGame() throws { try checkCombatInput() }

    /// 记录单键切人。
    func key(_ key: Int, _ duration: Duration = .milliseconds(90)) async throws {
        try await keys([key], duration)
    }

    /// 记录组合键，在按压期间允许任务取消。
    func keys(_ keys: [Int], _ duration: Duration) async throws {
        try checkCombatInput()
        events.append(keys)
        onKey?()
        if simulateHold { try await Task.sleep(for: duration) }
    }

    /// 模拟键鼠录制，空事件只作为释放凭据。
    func beginCombatInput(_ input: CombatInput, at: CGPoint? = nil) throws -> CGEvent {
        try checkCombatInput()
        presses.append(input)
        return CGEvent(source: nil)!
    }

    /// 核对超时和正常释放是否成对。
    func release(_ event: CGEvent) { releases += 1 }

    /// 返回内存中的占位图。
    func capture() async throws -> CGImage {
        try checkCombatInput()
        return image
    }

    /// 这些场景均已关闭浮层。
    func combatDrawingBounds() throws -> CGRect { fatalError("不应绘制浮层") }
    /// 手柄模式不允许使用滚轮。
    func combatScroll(_ count: Int32) throws { fatalError("不应使用鼠标滚轮") }
    /// 手柄模式不允许定位鼠标。
    func moveCombatPointer(to point: CGPoint, held: [CombatInput]) throws -> CGPoint { fatalError("不应移动鼠标") }
    /// 手柄模式不允许鼠标扫视。
    func holdSkillAndSweep() async throws { fatalError("不应使用鼠标扫视") }
    /// 即使沿用键鼠索敌配置，手柄也不能旋转镜头。
    func rotate(dx: Int, dy: Int = 0) throws { fatalError("不应旋转镜头") }
}

/// 以帧序列替代游戏识别进程，同时保留生产代码的返回值解码。
@MainActor
final class MapRecognitionWorker {
    /// 覆盖战斗执行器和战后拾取涉及的识别命令。
    enum Command {
        case combatParty, combatTeam, combatSkills, combatFrame, combatDamage
        case combatWorld, skillCooldownNumber, sandroneOverheat, heading
    }

    /// 战斗画面判定次数，首帧用于确认可操控状态。
    private(set) var frames = 0
    /// 默认从第二帧发现敌人，第三帧进入第一轮。
    var enemyFrames: Set<Int> = [2, 3]
    /// 这些帧表示过场或菜单，不能作为清场证据。
    var unavailableFrames: Set<Int> = []
    /// 条件策略请求次数。
    private(set) var conditionReads = 0

    /// 模拟没有可用的冷却数字。
    static func skillNumberImage(_ image: CGImage) -> CGImage? { nil }

    /// 固定选择第一个可用动作，条件表达式求值由识别进程另行测试。
    func chooseCombatAction(_ state: ConditionalCombatStrategy.Evaluation) async throws -> Int? {
        conditionReads += 1
        return state.choices.first?.id
    }

    /// 根据当前帧给出模拟识别结果，意外访问键鼠 HUD 或模型立即失败。
    func recognize<T: Decodable>(_ type: T.Type, command: Command, image: CGImage) async throws -> T {
        try Task.checkCancellation()
        let text: String
        switch command {
        case .combatFrame:
            frames += 1
            let target = enemyFrames.contains(frames) ? #"{"x":0.4,"y":0.2}"# : "null"
            text = """
            {"playable":\(!unavailableFrames.contains(frames)),"target":\(target),"partyOpen":false,
             "partyLoading":false,"eliteExperience":false,"swimming":false,"reviveCandidate":false}
            """
        case .combatSkills:
            text = #"{"activeSlot":null,"burstReady":[],"lowHealth":false}"#
        default:
            fatalError("意外的识别请求 \(command)")
        }
        return try JSONDecoder().decode(type, from: Data(text.utf8))
    }
}

/// 当前用例不允许在游戏内切换预设队伍。
@MainActor
struct MapGameActions {
    /// 测试中的游戏会话。
    let game: MapGameSession
    /// 只读内存中预设的画面。
    let worker: MapRecognitionWorker
    /// 手柄不能打开编队菜单探测队名。
    func currentPartyName() async throws -> String? { fatalError("不应打开编队菜单") }
    /// 验证没有触发自动换队。
    func switchParty(named: String) async throws { fatalError("不应切换预设队伍") }
}

/// 手柄和超时测试均不允许触发神像传送。
@MainActor
struct MapRouteTeleporter {
    /// 测试中的游戏会话。
    let game: MapGameSession
    /// 内存识别结果。
    let worker: MapRecognitionWorker
    /// 神像恢复的地图场景。
    let scene: MapRouteScene
    /// 一旦执行传送立即报错。
    func teleport(to: MapRoutePoint, only: String) async throws -> Int { fatalError("不应自动传送") }
}

/// 测试实际独立战斗执行器，输入、画面和条件返回值全部隔离。
@main @MainActor
enum AutoFightExecutionChecks {
    /// 仅键盘布局包含战技所需的右扳机映射。
    private static let pad = MapRouteController(layout: .keyboardOnly, pickEnabled: true)

    /// 控制器模式故意保留索敌开关，用来验证启动时能隔离键鼠设置。
    private static func run(_ game: MapGameSession, _ worker: MapRecognitionWorker, _ script: String,
                            autoMatch: Bool = false, timeout: Duration = .seconds(5),
                            controller: MapRouteController? = pad, detectFinish: Bool = true,
                            pick: ((CGImage) async throws -> Bool)? = nil) async throws -> String {
        var status = ""
        var settings = AutoFightTask.Options()
        settings.timeout = timeout
        settings.targetEnemies = controller != nil
        settings.detectFinish = detectFinish
        if autoMatch { settings.teamOverride = "安柏,凯亚,丽莎,砂糖" }
        settings.drawRecognition = false
        settings.finish.turnToFindEnemy = controller != nil
        settings.finish.initialSearch = controller != nil
        settings.finish.beforeBurst = controller != nil
        let task = AutoFightTask(game: game, worker: worker, status: { status = $0 }, pick: pick, controller: controller)
        let strategy: CombatStrategyLibrary.Strategy
        if script.hasPrefix("{") {
            let plan = try ConditionalCombatStrategy(data: Data(script.utf8), fallbackTitle: "JSON")
            strategy = .init(title: "JSON", commands: [], conditional: plan)
        } else {
            let commands = try CombatStrategyLibrary.normalized(CombatCommands.parse(script))
            strategy = .init(title: "TXT", commands: commands)
        }
        try await task.run([strategy], autoMatch: autoMatch, options: settings)
        return status
    }

    /// 覆盖队伍映射、脱战、输入隔离、超时、丢失焦点和用户停止。
    static func main() async throws {
        // 按角色名打乱出场顺序，验证四个槽位和所有手柄基础动作。
        do {
            let game = MapGameSession(), worker = MapRecognitionWorker()
            let script = "丽莎 e; 凯亚 q; 砂糖 attack; 安柏 charge(0.1),jump,dash,walk(wa,0.1)"
            let result = try await run(game, worker, script, autoMatch: true, timeout: .seconds(8))
            let expected = [
                [pad.slotKey(3)], [try pad.skillKey()], [pad.slotKey(2)], [pad.key(.north)],
                [pad.slotKey(4)], [pad.key(.east)], [pad.slotKey(1)], [pad.key(.east)],
                [pad.key(.south)], [pad.key(.rightShoulder)], [pad.key(.stickUp), pad.key(.stickLeft)]
            ]
            precondition(game.events == expected && game.presses.isEmpty)
            precondition(worker.frames == 9 && result.contains("已检测"))
        }

        // 从未观察到交战的画面不会被视为清场，也不能在超时后触发拾取。
        do {
            let game = MapGameSession(), worker = MapRecognitionWorker()
            worker.enemyFrames = []
            let result = try await run(game, worker, "1 e", timeout: .milliseconds(250),
                                       pick: { _ in fatalError("超时后不应拾取") })
            precondition(game.events.isEmpty && game.presses.isEmpty && result.contains("时限"))
        }

        // 首次丢失血条后又看到敌人，第二次检测遇到过场，第三次才连续确认六帧。
        do {
            let game = MapGameSession(), worker = MapRecognitionWorker()
            worker.enemyFrames = [2, 3, 5, 6]
            worker.unavailableFrames = [8]
            let result = try await run(game, worker, "attack")
            precondition(game.events.count == 3 && worker.frames == 15 && result.contains("已检测"))
        }

        // 数字槽位的条件策略可独立运行，无需读取键鼠队伍栏。
        do {
            let game = MapGameSession(), worker = MapRecognitionWorker()
            let script = #"{"info":{"name":"槽位"},"actions":[{"character":"2","action":"e,check"}]}"#
            let result = try await run(game, worker, script)
            let skill = try pad.skillKey()
            precondition(game.events == [[pad.slotKey(2)], [skill]])
            precondition(worker.conditionReads == 1 && result.contains("已检测"))
        }

        // 指令在后半段才出现不支持的按键，仍应在发出第一条指令前拒绝。
        do {
            let game = MapGameSession(), worker = MapRecognitionWorker()
            do {
                _ = try await run(game, worker, "1 e; 2 click(left)")
                fatalError("没有拦截键鼠专属指令")
            } catch is MapRouteError {}
            precondition(game.events.isEmpty && game.presses.isEmpty)
        }

        // 失焦后不得继续执行后续大招。
        do {
            let game = MapGameSession(), worker = MapRecognitionWorker()
            game.onKey = { [weak game] in game?.focused = false }
            do {
                _ = try await run(game, worker, "e,q")
                fatalError("失焦后未停止")
            } catch is MapRouteError {}
            precondition(game.events.count == 1 && game.presses.isEmpty)
        }

        // 键鼠键按下后超时，验证 defer 会释放全部按键。
        do {
            let game = MapGameSession(), worker = MapRecognitionWorker()
            let result = try await run(game, worker, "keydown(w),wait(2),keyup(w)",
                                       timeout: .milliseconds(250), controller: nil, detectFinish: false)
            precondition(game.presses == [.key(kVK_ANSI_W)] && game.releases == 1 && result.contains("时限"))
        }

        // 等待记录器收到重击再取消，避免按固定时间猜测任务启动进度。
        do {
            let game = MapGameSession(), worker = MapRecognitionWorker()
            game.simulateHold = true
            let task = Task { try await run(game, worker, "charge(5),e", detectFinish: false) }
            let deadline = ContinuousClock.now + .seconds(2)
            while game.events.isEmpty && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            task.cancel()
            do {
                _ = try await task.value
                fatalError("取消未生效")
            } catch is CancellationError {}
            precondition(game.events == [[pad.key(.east)]] && game.presses.isEmpty)
        }
        print("独立战斗执行检查通过，已覆盖手柄出招、条件策略、脱战判定、失焦、超时和取消。")
    }
}
