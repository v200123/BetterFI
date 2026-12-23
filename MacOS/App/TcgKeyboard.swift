/// 七圣单局的键盘映射。游戏内的 A/B 选择习惯与 macOS 控制方案相互独立。
struct TcgKeyboard: Sendable {
    /// 用户在游戏里选择的手柄确认键。
    let confirm: String
    /// 由主进程传入，避免子进程读取其他偏好域。
    let layout: ControllerKeyboardLayout

    /// 第一次取帧前校验参数。兼容旧版传入的 Y 实体键 B、E 以及未指定时的默认 E。
    init?(confirm: String, layoutArgument: String? = nil) {
        guard ["A", "B"].contains(confirm) else { return nil }
        self.confirm = confirm
        switch layoutArgument {
        case "B": layout = .keyboardOnly
        case nil, "E": layout = .keyboardMouse
        case .some(let value):
            guard let known = ControllerKeyboardLayout(rawValue: value) else { return nil }
            layout = known
        }
    }

    /// 每条视觉指令只产生一次按键，起手、出战、重投及技能支付均走同一套映射。
    func input(for action: String) -> (button: PlayCoverGame.EmulatedControllerButton, code: Int, name: String)? {
        let button: PlayCoverGame.EmulatedControllerButton
        switch action {
        case "select": button = confirm == "A" ? .south : .east
        case "cancel": button = confirm == "A" ? .east : .south
        case "Y": button = .north
        case "LB": button = .leftShoulder
        case "RB": button = .rightShoulder
        case "left": button = .left
        case "right": button = .right
        case "up": button = .up
        case "down": button = .down
        default: return nil
        }
        let key = button.key(for: layout)
        return (button, key.code, key.name)
    }
}

/// 主程序、独立任务与识别进程之间传递本局设置，兼容原有的无辅助牌参数。
struct TcgTaskArguments: Sendable {
    /// 策略文件路径，通用模式为短横线。
    let script: String
    /// 已校验的手柄确认习惯和键盘布局。
    let keyboard: TcgKeyboard
    /// 仅主程序显式开启时允许识别器自动打辅助牌。
    let supportCards: Bool

    /// 主程序向独立任务传递全套选项，关和开都给出明确参数。
    static func workerArguments(script: String, confirm: String, layout: ControllerKeyboardLayout,
                                supportCards: Bool) -> [String] {
        [script, confirm, layout.rawValue, supportCards ? "--support" : "--no-support"]
    }

    /// 接收包含进程名的完整命令行，拒绝未知开关、额外参数或无效键位。
    init?(_ arguments: [String]) {
        guard (3...5).contains(arguments.count), !arguments[1].isEmpty,
              let keyboard = TcgKeyboard(confirm: arguments[2], layoutArgument: arguments.count >= 4 ? arguments[3] : nil)
        else { return nil }
        script = arguments[1]
        self.keyboard = keyboard
        switch arguments.count == 5 ? arguments[4] : nil {
        case "--support": supportCards = true
        case nil, "--no-support": supportCards = false
        default: return nil
        }
    }

    /// 关闭时沿用原识别命令，保持旧版只使用角色技能的流程。
    func recognitionArguments(assets: String) -> [String] {
        ["--tcg-duel", assets, script] + (supportCards ? ["--support"] : [])
    }
}
