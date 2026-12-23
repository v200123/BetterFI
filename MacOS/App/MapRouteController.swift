import Foundation

/// 一次路线固定使用同一套控制器仿真键位，底层发键和取消仍由游戏会话负责。
struct MapRouteController {
    /// 在启动任务时固定，保证移动、战斗和拾取使用同一方案。
    let layout: ControllerKeyboardLayout

    /// 显式的拾取指令也必须走物品识别，不能直接操作未确认的交互。
    let pickEnabled: Bool
    /// 原版默认战斗策略在 macOS 上没有对应队伍，手柄模式先以当前角色普攻。
    static let defaultFight = "attack(1.0),wait(0.3)"

    /// 读取本机偏好。路线文件本身不能主动打开手柄模式。
    static func resolve(options: MapRouteOptions, enabled: Bool, layout: ControllerKeyboardLayout,
                        needsPickup: Bool, pickEnabled: Bool) throws -> Self? {
        guard options.useController == true else { return nil }
        guard enabled else { throw MapRouteError("请先在首页开启手柄模式，并在原神中切换到手柄。") }
        guard !needsPickup || pickEnabled else {
            throw MapRouteError("请在手柄适配中开启手柄拾取，或关闭路线自动拾取并移除周围拾取动作。")
        }
        // 神像选项在手柄模式下只检查血量，实际需要恢复时才停止路线。
        guard options.partyName.isEmpty else { throw MapRouteError("手柄跑图暂不支持自动换队，请清空运行设置中的队伍名称。") }
        guard (options.varesaSlot ?? 0) == 0 else { throw MapRouteError("手柄跑图请将「瓦雷莎赶路」改为「未指定」。") }
        guard options.gadgetIntervalSeconds == 0 else { throw MapRouteError("手柄跑图请将「定时使用小道具」设为 0 秒。") }
        if options.guardianSlot > 0 && options.walkingSlot > 0 && options.guardianIntervalSeconds > 0 {
            _ = try Self(layout: layout, pickEnabled: pickEnabled).skillKey()
        }
        return Self(layout: layout, pickEnabled: pickEnabled)
    }

    /// 全程只放行已映射的动作，避免走到一半才在手柄界面发送键鼠操作。
    func validate(_ point: MapRoutePoint, previous: MapRoutePoint?, options: MapRouteOptions, prefix: String) throws {
        // 上游锄地路线常用前一点原坐标追加等待动作，此时无需转镜头。
        if point.type == "orientation" && (previous?.x != point.x || previous?.y != point.y) {
            throw MapRouteError("\(prefix)需要右摇杆转向，手柄路线暂不支持。")
        }
        switch point.action {
        case "", "force_tp", "log_output", "stop_flying", "pick_around": break
        case "combat_script", "fight":
            do { _ = try commands(for: point, options: options) }
            catch { throw MapRouteError("\(prefix) · \(error.localizedDescription)") }
        default: throw MapRouteError("\(prefix)的动作「\(point.action)」暂未适配手柄路线。")
        }
    }

    /// 预检和执行共用同一套映射。优先用路线策略，其次用本机策略。
    func commands(for point: MapRoutePoint, options: MapRouteOptions) throws -> [MapCombatCommands.Command] {
        var script = point.actionParameters.trimmingCharacters(in: .whitespacesAndNewlines)
        if point.action == "fight" && script.isEmpty {
            script = options.fightStrategy.trimmingCharacters(in: .whitespacesAndNewlines)
            if script.isEmpty { script = Self.defaultFight }
        }
        let commands = try MapCombatCommands.parse(script, controller: true)
        for command in commands {
            if ["e", "skill", "战技"].contains(command.name) { _ = try skillKey() }
            if command.name == "keypress(f)" && !pickEnabled {
                throw MapRouteError("路线含 F 拾取，请先开启「手柄拾取」。")
            }
        }
        return commands
    }

    /// 右扳机仅在系统提供键盘映射时可用。
    func skillKey() throws -> Int {
        guard let code = layout.rightTriggerCode else {
            throw MapRouteError("手柄路线的元素战技需要在系统和 BetterFI 同时选择「仅键盘」。")
        }
        return code
    }

    /// 与手柄设置预览、按键宏共用面键和肩键映射。
    func key(_ button: PlayCoverGame.EmulatedControllerButton) -> Int {
        button.key(for: layout).code
    }

    /// 单人队伍的 1～4 号位通过手柄方向键选择。
    func slotKey(_ slot: Int) -> Int {
        let buttons: [PlayCoverGame.EmulatedControllerButton] = [.up, .right, .left, .down]
        return key(buttons[slot - 1])
    }

    /// 小地图角度顺时针增大。每次重新定位后，选择相对镜头最近的左摇杆方向。
    func movementKeys(difference: Double) -> [Int] {
        let sector = Int((difference.truncatingRemainder(dividingBy: 360) / 45).rounded())
        switch (sector + 8) % 8 {
        case 0: return [key(.stickUp)]
        case 1: return [key(.stickUp), key(.stickRight)]
        case 2: return [key(.stickRight)]
        case 3: return [key(.stickDown), key(.stickRight)]
        case 4: return [key(.stickDown)]
        case 5: return [key(.stickDown), key(.stickLeft)]
        case 6: return [key(.stickLeft)]
        default: return [key(.stickUp), key(.stickLeft)]
        }
    }
}
