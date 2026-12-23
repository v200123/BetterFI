import Foundation

/// MCP 每次只能选择一个七圣动作。按键、按压时间和布局均由本机确定。
enum TcgStep: String, CaseIterable, Sendable {
    /// 方向键移动白框，左摇杆移动棋盘上的自由光标。
    case left, right, up, down, cursorLeft, cursorRight, cursorUp, cursorDown
    /// 切换面板、选中、查看、返回、提交，以及唯一的长按操作。
    case hand, skills, select, inspect, cancel, confirm, endRound

    /// 短按跨过两帧以上，只有沙漏结束回合需要长按。
    var hold: Duration { self == .endRound ? .milliseconds(1300) : .milliseconds(80) }

    /// 选择和取消跟随游戏的 A/B 交换设置，面键 Y、X 和肩键保持固定。
    @MainActor func code(on keyboard: TcgKeyboard) -> Int? {
        switch self {
        case .hand: keyboard.input(for: "LB")?.code
        case .skills: keyboard.input(for: "RB")?.code
        case .confirm: keyboard.input(for: "Y")?.code
        case .endRound: keyboard.input(for: "cancel")?.code
        case .inspect: PlayCoverGame.EmulatedControllerButton.west.key(for: keyboard.layout).code
        case .cursorLeft: PlayCoverGame.EmulatedControllerButton.stickLeft.key(for: keyboard.layout).code
        case .cursorRight: PlayCoverGame.EmulatedControllerButton.stickRight.key(for: keyboard.layout).code
        case .cursorUp: PlayCoverGame.EmulatedControllerButton.stickUp.key(for: keyboard.layout).code
        case .cursorDown: PlayCoverGame.EmulatedControllerButton.stickDown.key(for: keyboard.layout).code
        case .left, .right, .up, .down, .select, .cancel: keyboard.input(for: rawValue)?.code
        }
    }
}

/// 当前帧可见的局面。用相同的结构比较操作前后两次识别，不保留游戏图片。
struct TcgBoard: Decodable, Equatable, Sendable {
    /// 识别器给出的阶段，未支持的阶段一律只读。
    let phase: String
    /// 本帧识别出的骰子，不推断被遮挡的骰子。
    let dice: [String]
    /// 我方出战位，从左到右 1～3。
    let activeIndex: Int?
    /// 已阵亡的我方卡位。
    let defeated: [Int]
    /// 角色选择页的金勾位置。
    let characterFocus: Int?
    /// 从右向左编号的技能。
    let skillFocus: Int?
    /// 按 1080 高度归一化的手牌焦点横坐标。
    let handFocus: Int?
    /// 重投时白框所在的骰子编号。
    let focusedDie: Int?
    /// 当前已勾选重投的骰子编号。
    let selected: [Int]
    /// 沙漏处有可长按的结束按钮。
    let canEndRound: Bool
    /// 屏幕上明确读出的返回键，用于防止 A/B 配置与游戏相反。
    let cancelButton: String?

    /// 当前界面只开放有意义的操作。退出、结算、动画、对手行动和不明画面不允许按键。
    var actions: [TcgStep] {
        let directions: [TcgStep] = [.left, .right, .up, .down]
        let cursor: [TcgStep] = [.cursorLeft, .cursorRight, .cursorUp, .cursorDown]
        switch phase {
        case "initialHand": return directions + [.select, .inspect, .confirm]
        case "roll": return directions + [.select, .confirm]
        case "characterPick", "characterTakenOut":
            guard defeated.count < 3 else { return [] }
            return [.left, .right, .inspect] + (characterFocus.map(defeated.contains) == true ? [] : [.confirm])
        case "myAction":
            return directions + cursor + [.hand, .skills, .select, .inspect, .cancel] + (canEndRound ? [.endRound] : [])
        case "expandedHand": return directions + [.skills, .select, .inspect, .cancel, .confirm]
        case "skillPayment", "cardPayment", "elementalTuning":
            return directions + [.select, .inspect, .cancel, .confirm]
        case "characterSwitch", "artifactTarget", "target":
            return directions + cursor + [.select, .inspect, .cancel, .confirm]
        case "skillPreview", "diceLack": return [.cancel]
        default: return []
        }
    }

    /// 输出有限的识别线索；没有足够证据的可选值省略，以游戏画面为准。
    var metadata: [String: any Sendable] {
        var values: [String: any Sendable] = [
            "phase": phase, "actions": actions.map(\.rawValue), "dice": dice, "defeated": defeated,
            "selected": selected, "canEndRound": canEndRound
        ]
        values["activeIndex"] = activeIndex
        values["characterFocus"] = characterFocus
        values["skillFocus"] = skillFocus
        values["handFocus"] = handFocus
        values["focusedDie"] = focusedDie
        return values
    }
}

/// 每个可操作画面只签发一个短期编号，绑定进程、窗口和控制方案。多客户端共享同一个最新编号。
struct TcgStepGate {
    /// 控制模式或窗口变动后，即使画面相同也不能沿用原来的编号。
    struct Target: Equatable {
        /// 原神进程编号。
        let process: Int32
        /// 窗口编号，避免同一进程换窗。
        let window: UInt32
        /// 主应用中手柄配置的版本。
        let revision: UInt64
    }

    /// 最新画面的摘要，只在内存中用于一次复核。
    struct Ticket {
        /// 随机编号不依赖外部客户端的请求序号。
        let id = UUID()
        /// 截图目标和控制方案。
        let target: Target
        /// 该编号对应的牌局证据。
        let board: TcgBoard
        /// 使用单调时钟，避免修改系统时间后旧画面重新可用。
        let expires: ContinuousClock.Instant

        /// 真正按键前必须重新看牌。阶段、焦点、骰面、存活位或可用操作发生变化都放弃。
        func matches(_ current: TcgBoard, target: Target, now: ContinuousClock.Instant = .now) -> Bool {
            now < expires && self.target == target && board == current
        }
    }

    /// 只保留最新一张可操作画面。新观察到的只读画面也会使旧编号失效。
    private var latest: Ticket?

    /// 客户端需要时间分析画面，30 秒内也须再取一帧复核。
    mutating func issue(_ board: TcgBoard, target: Target, now: ContinuousClock.Instant = .now) -> String? {
        latest = board.actions.isEmpty ? nil : Ticket(target: target, board: board, expires: now + .seconds(30))
        return latest?.id.uuidString
    }

    /// 先消费编号再异步取帧，避免并发提交或丢失响应时重复出牌。
    mutating func take(_ id: String, action: TcgStep, now: ContinuousClock.Instant = .now) -> Ticket? {
        guard let ticket = latest, ticket.id == UUID(uuidString: id) else { return nil }
        latest = nil
        guard now < ticket.expires, ticket.board.actions.contains(action) else { return nil }
        return ticket
    }
}
