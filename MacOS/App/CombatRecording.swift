import Foundation

/// 原版 KeyMouseScript 中的时间是相对录制开始的毫秒，位置是录制桌面的像素。
struct CombatRecording: Decodable, Sendable {
    /// 按原版录制序列保留键鼠事件发生的时间和位置。
    struct Event: Decodable, Sendable {
        /// 与录制文件中的整数编号一致。
        enum Kind: Int, Decodable, Sendable {
            case keyDown, keyUp, mouseMoveTo, mouseMoveBy, mouseDown, mouseUp, mouseWheel
        }

        /// 录制事件类型。
        let type: Kind
        /// 按键的 Windows 虚拟键码。
        let keyCode: Int?
        /// 鼠标横坐标或相对位移。
        let mouseX: Int?
        /// 鼠标纵坐标、相对位移或滚轮刻度。
        let mouseY: Int?
        /// 鼠标按钮名称。
        let mouseButton: String?
        /// 距录制开始的毫秒数。
        let time: Double
        /// 录制时的镜头朝向，回放时用于微调。
        let cameraOrientation: Int?
    }

    /// 把录制桌面坐标换算为当前游戏画面的比例。
    struct Info: Decodable, Sendable {
        /// 录制显示名。
        let name: String?
        /// 录制窗口左边界。
        let x: Int?
        /// 录制窗口上边界。
        let y: Int?
        /// 录制窗口宽度。
        let width: Int?
        /// 录制窗口高度。
        let height: Int?
        /// 相对鼠标位移的缩放倍率。
        let recordDpi: Double?
    }

    /// 原始事件，时间必须单调不减。
    let macroEvents: [Event]
    /// 缺少几何信息时不能使用绝对坐标。
    let info: Info?

    /// 将键鼠按下、松开、移动和时间点转换为策略动作。
    func commands() throws -> [CombatCommands.Command] {
        guard !macroEvents.isEmpty else { throw MapRouteError("键鼠录制中没有事件。") }
        var previous = 0.0
        var commands = [CombatCommands.Command]()
        /// 录制自行处理切人，动作不引入额外换人步骤。
        func append(_ action: CombatCommands.Action) {
            commands.append(.init(target: .current, action: action, rounds: []))
        }

        for event in macroEvents {
            guard event.time.isFinite, event.time >= previous, event.time <= 3_600_000 else {
                throw MapRouteError("键鼠录制时间轴无效。")
            }
            let instant = Duration.milliseconds(event.time)
            previous = event.time
            append(.atTime(instant))
            switch event.type {
            case .keyDown, .keyUp:
                guard let key = event.keyCode.flatMap(CombatInput.init(windowsCode:)) else {
                    throw MapRouteError("键鼠录制包含 macOS 无法映射的键码。")
                }
                append(event.type == .keyDown ? .down(key) : .up(key))
            case .mouseDown, .mouseUp, .mouseMoveTo:
                if let x = event.mouseX, let y = event.mouseY {
                    let (u, v) = try normalizedPosition(x: x, y: y)
                    append(.cursor(x: u, y: v))
                } else if event.type == .mouseMoveTo {
                    throw MapRouteError("键鼠录制缺少鼠标位置。")
                }
                if event.type != .mouseMoveTo {
                    guard let name = event.mouseButton, let button = CombatInput.mouse(named: name) else {
                        throw MapRouteError("键鼠录制包含不支持的鼠标按钮。")
                    }
                    append(event.type == .mouseDown ? .down(button) : .up(button))
                }
            case .mouseMoveBy:
                let dpi = info?.recordDpi ?? 1
                guard dpi.isFinite, dpi > 0, let x = event.mouseX, let y = event.mouseY,
                      let dx = Int32(exactly: (Double(x) / dpi).rounded()),
                      let dy = Int32(exactly: (Double(y) / dpi).rounded()) else {
                    throw MapRouteError("键鼠录制的相对移动坐标无效。")
                }
                append(.recordedMovement(x: dx, y: dy, heading: event.cameraOrientation))
            case .mouseWheel:
                guard let delta = event.mouseY.flatMap({ Int32(exactly: $0 / 120) }) else {
                    throw MapRouteError("键鼠录制缺少有效的滚轮方向。")
                }
                if delta != 0 { append(.scroll(delta)) }
            }
        }
        return commands
    }

    /// 只接受录制窗口内的位置。
    private func normalizedPosition(x: Int, y: Int) throws -> (Double, Double) {
        guard let info, let width = info.width, let height = info.height, width > 0, height > 0 else {
            throw MapRouteError("录制绝对坐标缺少原窗口尺寸。")
        }
        let u = (Double(x) - Double(info.x ?? 0)) / Double(width)
        let v = (Double(y) - Double(info.y ?? 0)) / Double(height)
        guard (0...1).contains(u), (0...1).contains(v) else {
            throw MapRouteError("键鼠录制包含原神窗口外的鼠标位置。")
        }
        return (u, v)
    }
}

extension CombatInput {
    /// Windows 的录制策略使用数字 VK 值，文本策略仍使用同一个按键名称映射。
    init?(windowsCode code: Int) {
        let name: String
        switch code {
        case 0x30...0x39, 0x41...0x5A:
            guard let scalar = UnicodeScalar(code) else { return nil }
            name = String(scalar)
        case 0x70...0x7B: name = "f\(code - 0x6F)"
        default:
            guard let known = Self.windowsKeyNames[code] else { return nil }
            name = known
        }
        self.init(named: name)
    }

    /// 非字母数字键按原始 VK 值查找对应名称。
    private static let windowsKeyNames: [Int: String] = [
        0x01: "lbutton", 0x02: "rbutton", 0x04: "mbutton", 0x08: "back", 0x09: "tab",
        0x0D: "enter", 0x10: "shift", 0x11: "ctrl", 0x12: "alt", 0x1B: "escape",
        0x20: "space", 0x21: "prior", 0x22: "next", 0x23: "end", 0x24: "home",
        0x25: "left", 0x26: "up", 0x27: "right", 0x28: "down", 0x2E: "delete",
        0xA0: "lshift", 0xA1: "rshift", 0xA2: "lcontrol", 0xA3: "rcontrol", 0xA4: "lmenu", 0xA5: "rmenu",
        0xBA: "oem_1", 0xBB: "oem_plus", 0xBC: "oem_comma", 0xBD: "oem_minus", 0xBE: "oem_period",
        0xBF: "oem_2", 0xC0: "oem_3", 0xDB: "oem_4", 0xDC: "oem_5", 0xDD: "oem_6", 0xDE: "oem_7"
    ]
}
