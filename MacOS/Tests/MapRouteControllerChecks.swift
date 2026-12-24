import Carbon.HIToolbox
import Foundation

/// 离线核对路线输入、落地坐标和原版 JSON，不创建游戏会话。
@main
struct MapRouteControllerChecks {
    /// 校验启动条件、两套控制方案及可选的本地路线样本。
    @MainActor static func main() throws {
        // 只接收 pathing 目录，仓库其他脚本和无效路径不能进入导入清单。
        let index = Data(#"""
        {"indexes":[
            {"name":"js","type":"directory","children":[{"type":"file","name":"skip.json"}]},
            {"name":"pathing","type":"directory","children":[
                {"name":"..","type":"directory","children":[{"type":"file","name":"outside.json"}]},
                {"name":"锄地","type":"directory","children":[
                    {"type":"file","name":"main.js"},{"type":"file","name":"路.json"},{"type":"file","name":"路.json"}
                ]}
            ]}
        ]}
        """#.utf8)
        let items = try MapRouteRepository.parse(index)
        precondition(items.count == 1 && items.first?.id == "锄地/路.json")
        var options = MapRouteOptions()
        let old = try JSONEncoder().encode(options)
        let decoded = try JSONDecoder().decode(MapRouteOptions.self, from: old)
        precondition(decoded.useController == nil)
        let disabled = try MapRouteController.resolve(options: decoded, enabled: true, layout: .keyboardOnly,
                                                      needsPickup: true, pickEnabled: false)
        precondition(disabled == nil)
        options.useController = true
        // 复现已保存的神像回血设置，手柄模式只在实际需要恢复时停止。
        options.recoverAtStatue = true
        options.walkingSlot = 1
        options.guardianSlot = 4
        options.guardianHold = true
        options.guardianIntervalSeconds = 12
        options.cooldownHours = 24
        precondition((try? MapRouteController.resolve(options: options, enabled: false, layout: .keyboardOnly,
                                                       needsPickup: true, pickEnabled: true)) == nil)
        precondition((try? MapRouteController.resolve(options: options, enabled: true, layout: .keyboardMouse,
                                                       needsPickup: true, pickEnabled: false)) == nil)

        let anchor = MapTeleportCatalog.Destination(name: "传送锚点", country: "至冬", type: "TeleportWaypoint",
                                                   position: [9454.61, 253.82, 2762.28], tranPosition: [9452.008, 247.9678, 2786.641])
        let landing = MapRouteTeleporter.landingPoint(for: MapRoutePoint(x: anchor.x, y: anchor.y), anchor: anchor)
        precondition(landing.x == 2786.641 && landing.y == 9452.008)
        let custom = MapRoutePoint(x: 3100, y: 9300)
        precondition(MapRouteTeleporter.landingPoint(for: custom, anchor: anchor).id == custom.id)

        for layout in ControllerKeyboardLayout.allCases {
            guard let controller = try MapRouteController.resolve(options: options, enabled: true, layout: layout,
                                                                  needsPickup: true, pickEnabled: true) else {
                fatalError("手柄跑图未启用")
            }
            let keyboard = layout == .keyboardOnly
            precondition(controller.key(.east) == (keyboard ? kVK_ANSI_N : kVK_ANSI_F))
            precondition(controller.key(.west) == (keyboard ? kVK_ANSI_V : kVK_ANSI_Q))
            // 两种手柄布局都有 RT，混合布局的 R 仍为 RB，不允许冒充战技或按键宏的 RT。
            precondition(controller.skillInput == (keyboard ? .key(kVK_ANSI_R) : .leftMouse))
            precondition(layout.rightTriggerCode == (keyboard ? kVK_ANSI_R : nil))
            precondition(layout.usesMouseLook == !keyboard)
            precondition(controller.key(.rightShoulder) == (keyboard ? kVK_ANSI_E : kVK_ANSI_R))
            precondition(controller.key(.south) == kVK_Space)
            let w = kVK_ANSI_W, a = kVK_ANSI_A, s = kVK_ANSI_S, d = kVK_ANSI_D
            let expected = [[w], [w, d], [d], [s, d], [s], [s, a], [a], [w, a]]
            for i in -8...8 {
                precondition(controller.movementKeys(difference: Double(i * 45)) == expected[(i + 8) % 8])
            }
            // 镜头朝北，目标在东侧，左摇杆应向右。
            let north = MapPlayerPosition(x: 10, y: 10, heading: 270, confidence: 1)
            let east = north.bearing(to: MapRoutePoint(x: 5, y: 10))
            precondition(controller.movementKeys(difference: east - north.heading) == [d])
            var route = MapRoute()
            var point = MapRoutePoint(x: 5, y: 5, type: "target")
            point.action = "combat_script"
            point.actionParameters = "attack(1.0),wait(0.65)"
            route.points = [point]
            try MapRouteActions.validate(route, options: options, controller: controller)
            // 同时覆盖战技短按、长按、指定时长和上游脚本中的按住组合。
            route.points[0].actionParameters = "e,skill(hold),战技(0.5),keydown(e),wait(1.2),keyup(e)"
            try MapRouteActions.validate(route, options: options, controller: controller)
            let skills = try controller.commands(for: route.points[0], options: options)
            precondition(skills.map(\.seconds) == [nil, 0.8, 0.5, 1.2])
            // 拾取走 X 白名单，成对按键合并成一次有时限的按压。
            route.points[0].actionParameters = "keypress(VK_F), keydown(w),wait(0.5),keyup(w), keypress(space),keypress(q)"
            let mapped = try controller.commands(for: route.points[0], options: options)
            precondition(mapped.map(\.name) == ["keypress(f)", "w", "jump", "q"] && mapped[1].seconds == 0.5)
            let noPick = MapRouteController(layout: layout, pickEnabled: false)
            precondition((try? noPick.commands(for: route.points[0], options: options)) == nil)
            precondition((try? MapCombatCommands.parse("keypress(VK_F)")) == nil)
            for invalid in ["keydown(w)", "keydown(w),wait(1),keyup(d)", "keypress(escape)", "keydown(e),wait(31),keyup(e)"] {
                route.points[0].actionParameters = invalid
                precondition((try? MapRouteActions.validate(route, options: options, controller: controller)) == nil)
            }
            // 同坐标收尾点只附加等待动作，真正需要转向的点仍须拒绝。
            route.points[0].action = "fight"
            route.points[0].actionParameters = ""
            let defaultFight = try controller.commands(for: route.points[0], options: options)
            precondition(defaultFight.first?.name == "attack")
            var custom = options
            custom.fightStrategy = "2 e(hold),q"
            let strategy = try controller.commands(for: route.points[0], options: custom)
            precondition(strategy.map(\.name) == ["e", "q"] && strategy.first?.seconds == 0.8)
            precondition(strategy.allSatisfy { $0.slot == 2 })
            route.points.append(MapRoutePoint(x: 5, y: 5, type: "orientation"))
            try MapRouteActions.validate(route, options: options, controller: controller)
            route.points[1].x += 1
            precondition((try? MapRouteActions.validate(route, options: options, controller: controller)) == nil)
            route.points.removeLast()
            route.points[0].action = "use_gadget"
            precondition((try? MapRouteActions.validate(route, options: options, controller: controller)) == nil)
            try MapRouteActions.validate(route, options: decoded, controller: nil)
            for path in CommandLine.arguments.dropFirst() {
                let file = URL(fileURLWithPath: path)
                let sample = try MapRoute(data: Data(contentsOf: file))
                try MapRouteActions.validate(sample, options: options, controller: controller)
                let allowPickup = sample.config["realtime_triggers"]?.object?["AutoPick"] != .bool(false)
                precondition(sample.autoPickEnabled(true) == allowPickup && !sample.autoPickEnabled(false))
                print("\(layout.title) \(file.lastPathComponent) · \(sample.points.count) 点")
            }
        }
        print("手柄路线离线检查通过")
    }
}
