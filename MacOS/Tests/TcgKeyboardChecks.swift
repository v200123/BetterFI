import Carbon.HIToolbox
import Foundation

/// 离线检查从七圣操作到键盘键码的转换，不连接游戏、不投递输入事件。
@main
struct TcgKeyboardChecks {
    /// 既验证主程序里的手柄仿真，也验证独立进程收到的控制方案与 A/B 交换配置。
    static func main() {
        checkPreferences()
        checkTaskArguments()
        checkWaiting()
        precondition(TcgKeyboard(confirm: "A")?.input(for: "Y")?.code == kVK_ANSI_E)
        precondition(TcgKeyboard(confirm: "Y") == nil && TcgKeyboard(confirm: "A", layoutArgument: "无效") == nil)
        precondition(TcgKeyboard(confirm: "A", layoutArgument: "B")?.layout == .keyboardOnly)
        precondition(TcgKeyboard(confirm: "A", layoutArgument: "E")?.layout == .keyboardMouse)

        // 逐键对照 macOS 两张仿真示意图，特别区分键盘 B、手柄 B 和右肩键。
        checkLayout(.keyboardOnly, east: kVK_ANSI_N, west: kVK_ANSI_V, north: kVK_ANSI_B, lb: kVK_ANSI_Q, rb: kVK_ANSI_E)
        checkLayout(.keyboardMouse, east: kVK_ANSI_F, west: kVK_ANSI_Q, north: kVK_ANSI_E, lb: kVK_Tab, rb: kVK_ANSI_R)
        print("辅助牌开关传参、两种控制方案、历史偏好、手柄面键、A/B 交换、手牌栏、技能栏、方向键、左摇杆和无输入状态通过")
    }

    /// 使用模拟时长验证无输入提醒、恢复正常采样和整局上限，无需启动游戏或实际等候。
    private static func checkWaiting() {
        let reason = "等待对方行动"
        for seconds in [0, 34, 35, 36, 90, 300, 1199] {
            let elapsed = Duration.seconds(seconds)
            precondition(TcgTaskTiming.canContinue(elapsed: elapsed, presses: 7))
            let wait = TcgTaskTiming.wait(reason: reason, sinceInput: elapsed)
            precondition(wait.message.contains(reason))
            precondition(wait.interval == (seconds < 35 ? .milliseconds(160) : .milliseconds(450)))
            precondition(wait.message.contains("继续识别") == (seconds >= 35))
        }
        precondition(TcgTaskTiming.wait(reason: reason, sinceInput: .zero).message == reason)
        precondition(!TcgTaskTiming.canContinue(elapsed: .seconds(1200), presses: 1))
        precondition(!TcgTaskTiming.canContinue(elapsed: .seconds(1), presses: 360))
        print("七圣 35 秒等待提醒、持续取帧、恢复及整局限制通过")
    }

    /// 核对主进程、独立任务、识别进程三者的参数约定。旧参数默认不出辅助牌。
    private static func checkTaskArguments() {
        let old = ["BetterFI.TcgTask", "-", "A"]
        let plain = ["--tcg-duel", "/Tcg", "-"]
        for extra in [[], ["E"], ["B"], ["keyboardOnly"], ["keyboardMouse"]] {
            precondition(TcgTaskArguments(old + extra)?.recognitionArguments(assets: "/Tcg") == plain)
        }
        for enabled in [false, true] {
            for script in ["-", "/Tcg/Strategies/10.迪卢克凯亚砂糖.txt"] {
                let worker = TcgTaskArguments.workerArguments(script: script, confirm: "B", layout: .keyboardOnly,
                                                              supportCards: enabled)
                precondition(worker == [script, "B", "keyboardOnly", enabled ? "--support" : "--no-support"])
                let parsed = TcgTaskArguments(["BetterFI.TcgTask"] + worker)!
                precondition(parsed.keyboard.confirm == "B" && parsed.keyboard.layout == .keyboardOnly)
                precondition(parsed.supportCards == enabled)
                let expected = ["--tcg-duel", "/Tcg", script] + (enabled ? ["--support"] : [])
                precondition(parsed.recognitionArguments(assets: "/Tcg") == expected)
            }
        }
        for invalid in [[], ["task", "-"], ["task", "", "A"], ["task", "-", "X"], old + ["--support"],
                        old + ["keyboardOnly", "true"], old + ["keyboardOnly", "--support", "--support"]] {
            precondition(TcgTaskArguments(invalid) == nil)
        }
    }

    /// 使用独立偏好域模拟从原七圣 Y 键升级，显式选中的控制方案优先。
    private static func checkPreferences() {
        let domain = "BetterFI.KeyboardChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        precondition(ControllerKeyboardLayout.selected(in: defaults) == .keyboardMouse)
        defaults.set("B", forKey: "TcgYKeyboardKey")
        precondition(ControllerKeyboardLayout.selected(in: defaults) == .keyboardOnly)
        for layout in ControllerKeyboardLayout.allCases {
            defaults.set(layout.rawValue, forKey: ControllerKeyboardLayout.storageKey)
            precondition(ControllerKeyboardLayout.selected(in: defaults) == layout)
        }
    }

    /// 七圣和剧情、拾取必须对同一个手柄按键给出相同的键码。
    private static func checkLayout(_ layout: ControllerKeyboardLayout, east: Int, west: Int, north: Int, lb: Int, rb: Int) {
        let expected: [(PlayCoverGame.EmulatedControllerButton, Int)] = [
            (.south, kVK_Space), (.east, east), (.west, west), (.north, north), (.leftShoulder, lb), (.rightShoulder, rb),
            (.stickUp, kVK_ANSI_W), (.stickDown, kVK_ANSI_S), (.stickLeft, kVK_ANSI_A), (.stickRight, kVK_ANSI_D)
        ]
        for (button, code) in expected {
            precondition(button.key(for: layout).code == code)
        }
        for choice in ["A", "B"] {
            let keyboard = TcgKeyboard(confirm: choice, layoutArgument: layout.rawValue)!
            let y = keyboard.input(for: "Y")
            precondition(y?.button == .north && y?.code == north)
            precondition(y?.name == (layout == .keyboardOnly ? "B" : "E"))
            precondition(keyboard.input(for: "select")?.code == (choice == "A" ? kVK_Space : east))
            precondition(keyboard.input(for: "cancel")?.code == (choice == "A" ? east : kVK_Space))
            let hand = keyboard.input(for: "LB")
            precondition(hand?.button == .leftShoulder && hand?.code == lb)
            precondition(hand?.name == (layout == .keyboardOnly ? "Q" : "Tab"))
            precondition(keyboard.input(for: "RB")?.code == rb)
            for (action, code) in [("up", kVK_UpArrow), ("down", kVK_DownArrow),
                                   ("left", kVK_LeftArrow), ("right", kVK_RightArrow)] {
                precondition(keyboard.input(for: action)?.code == code)
            }
            for action in ["wait", "stop", "unknown"] {
                precondition(keyboard.input(for: action) == nil)
            }
        }
    }
}
