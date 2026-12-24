import Carbon.HIToolbox
import Foundation

/// 直接运行策略加载和手柄预检，不创建游戏会话或发出输入。
@main
enum AutoFightChecks {
    /// 手柄支持的动作、按队伍匹配和不兼容动作都使用真实解析器。
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        // 绝对路径和用户通过「选择文件」打开的路径走同一个入口。
        func load(_ name: String, _ text: String) throws -> CombatStrategyLibrary.Strategy {
            let file = folder.appending(path: name)
            try text.write(to: file, atomically: true, encoding: .utf8)
            return try CombatStrategyLibrary.candidates(for: file.path(percentEncoded: false))[0]
        }
        // 夹具位于独立测试程序的资源目录。目录 URL 末尾带斜线时仍须完整保留首字。
        let catalog = CombatStrategyLibrary.entries()
        precondition(catalog.contains { $0.reference == "首层/测试队伍.txt" })
        let scoped = try CombatStrategyLibrary.candidates(for: "auto:首层")
        precondition(scoped.contains { $0.title == "测试队伍" && $0.names == ["砂糖"] })
        let pad = MapRouteController(layout: .keyboardOnly, pickEnabled: false)
        let mixed = MapRouteController(layout: .keyboardMouse, pickEnabled: false)
        // Swift 的 precondition 是非抛出闭包，先解析并映射再核对。
        let slots = try load("固定槽位.txt", """
        # 槽位不参与按名匹配
        3 e,wait(0.75),q
        2 e(hold)；4 attack(0.2),dash,jump
        1 charge(0.6),walk(wa,0.5),s(0.7),check,ready
        """)
        try pad.validateCombat([slots])
        let mapped = try slots.commands.map { try pad.combatKeys(for: $0.action) }
        precondition(mapped == [[kVK_ANSI_R], [], [kVK_ANSI_B], [kVK_ANSI_R], [kVK_ANSI_N], [kVK_ANSI_E],
                                [kVK_Space], [kVK_ANSI_N], [kVK_ANSI_W, kVK_ANSI_A], [kVK_ANSI_S], [], []])
        precondition((1...4).map(pad.slotKey) == [kVK_UpArrow, kVK_RightArrow, kVK_LeftArrow, kVK_DownArrow])
        try mixed.validateCombat([slots])
        // 混合布局的 RT 由会话按住左键，不能把 RB 的 R 错当成战技。
        precondition(pad.skillInput == .key(kVK_ANSI_R) && mixed.skillInput == .leftMouse)
        let mixedSlots = try slots.commands.map { try mixed.combatKeys(for: $0.action) }
        precondition(mixedSlots == [[], [], [kVK_ANSI_E], [], [kVK_ANSI_F], [kVK_ANSI_R],
                                     [kVK_Space], [kVK_ANSI_F], [kVK_ANSI_W, kVK_ANSI_A], [kVK_ANSI_S], [], []])
        let basic = try load("无扳机.txt", "当前角色 attack,q,dash")
        let mixedKeys = try basic.commands.map { try mixed.combatKeys(for: $0.action) }
        precondition(mixedKeys == [[kVK_ANSI_F], [kVK_ANSI_E], [kVK_ANSI_R]])

        // 自动匹配只考虑角色名。别名标准化后，完整队伍优先于单角色。
        let named = try load("带空格 的队伍.txt", "空 e；Sucrose round(1,3-5),q | round(2),attack")
        let one = try load("单角色.txt", "砂糖 q")
        let chosen = try CombatStrategyLibrary.select([slots, one, named], for: ["空", "砂糖"])
        precondition(chosen.names == ["空", "砂糖"] && chosen.commands.count == 3)
        precondition(chosen.commands[1].runs(in: 4) && !chosen.commands[1].runs(in: 2))
        precondition((try? CombatStrategyLibrary.select([slots], for: ["空"])) == nil)

        // 键鼠录制和手柄不支持的操作必须在启动前被拒绝，包括未选中的分支和前置动作。
        let json = try load("条件.json", #"{"Info":{"Name":"条件","PreActions":["1 e"]},"Actions":[{"Character":"砂糖","Action":"q","Condition":{"Expression":"battle-time() > 1"}}]}"#)
        try pad.validateCombat([json])
        precondition(json.conditional?.actions.first?.commands.first?.target == .avatar("砂糖"))
        try mixed.validateCombat([json])
        let invalid = try [
            load("按键.txt", "1 attack | round(2),keyPress(f)"),
            load("方向.txt", "2 walk(ws,0.5)"),
            load("录制.json", #"{"macroEvents":[{"type":0,"keyCode":69,"time":0},{"type":1,"keyCode":69,"time":100}]}"#),
            load("前置.json", #"{"info":{"preActions":["moveby(1,2)"]},"actions":[{"action":"q"}]}"#),
            load("检测.json", #"{"info":{},"actions":[{"action":"q","condition":{"expression":"q-ready(砂糖)"}}]}"#),
            load("确认.json", #"{"info":{},"actions":[{"action":"e","ensureCast":true}]}"#)
        ]
        for strategy in invalid {
            precondition((try? pad.validateCombat([strategy])) == nil, strategy.title)
            precondition((try? mixed.validateCombat([strategy])) == nil, strategy.title)
        }
        for text in ["5 e", "1 e(-1)", "当前角色 wait(400)", "空 round(2-1),e", "不存在的角色 q", "# 空文件"] {
            precondition((try? load("无效.txt", text)) == nil)
        }
        // 屏顶固定血条和中心死区不转向。丢失目标时先等，最多向两侧各探一次并归位。
        var aim = ControllerCombatAim()
        let now = ContinuousClock.now
        let delay = Duration.milliseconds(500)
        precondition(aim.horizontalDelta(target: CGPoint(x: 0.92, y: 0.05), at: now, delay: delay) == 0)
        precondition(aim.horizontalDelta(target: CGPoint(x: 0.54, y: 0.30), at: now, delay: delay) == 0)
        precondition(aim.horizontalDelta(target: CGPoint(x: 0.92, y: 0.30), at: now, delay: delay) == 40)
        precondition(aim.horizontalDelta(target: CGPoint(x: 0.10, y: 0.30), at: now, delay: delay) == -40)
        let offsets = [0, 200, 500, 700, 900, 1100, 1800].map { elapsed in
            aim.horizontalDelta(target: nil, at: now + .milliseconds(elapsed), delay: delay)
        }
        precondition(offsets == [0, 0, -20, 40, -20, 0, 0])
        precondition(aim.horizontalDelta(target: CGPoint(x: 0.60, y: 0.30), at: now + .seconds(2), delay: delay) > 0)
        precondition(aim.horizontalDelta(target: nil, at: now + .seconds(3), delay: delay) == 0)
        precondition(aim.horizontalDelta(target: nil, at: now + .seconds(4), delay: delay) == 20)
        // 可选参数读取现有用户文件进行预检，不修改原文件。
        for file in CommandLine.arguments.dropFirst(2) {
            let items = try CombatStrategyLibrary.candidates(for: file)
            try pad.validateCombat(items)
            try mixed.validateCombat(items)
            print(items[0].title, items[0].commands.count, "条动作")
        }
        print("独立战斗 TXT、条件 JSON、队伍匹配、键鼠录制和两种手柄映射校验通过。")
    }
}
