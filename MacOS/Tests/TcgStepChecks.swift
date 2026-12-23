import Carbon.HIToolbox
import Foundation
import ImageIO

/// 只验证单步规则、键位与独立识别进程。全程不创建输入事件，不要求原神或系统权限。
@main
struct TcgStepChecks {
    /// 用识别器实际的 JSON 命名构造最小局面，覆盖识别器缺少可选线索的情况。
    private static func board(_ phase: String, _ fields: [String: Any] = [:]) -> TcgBoard {
        let base: [String: Any] = ["phase": phase, "dice": [], "defeated": [], "selected": [], "canEndRound": false]
        let data = try! JSONSerialization.data(withJSONObject: base.merging(fields) { _, value in value })
        return try! JSONDecoder().decode(TcgBoard.self, from: data)
    }

    /// 结算、动画、对方回合及不认识的阶段不签发输入凭据。
    private static func checkPhases() {
        for phase in ["unknown", "victory", "defeat", "endPhase", "exitPrompt", "opponentAction", "partialRoll",
                      "rollStart", "conflict", "confirmOnly", "opponentFirst", "other"] {
            precondition(board(phase).actions.isEmpty, phase)
        }
        for phase in ["initialHand", "roll", "characterTakenOut", "characterPick", "expandedHand", "skillPayment",
                      "cardPayment", "elementalTuning", "characterSwitch", "target", "artifactTarget"] {
            let actions = board(phase, ["canEndRound": true]).actions
            precondition(actions.contains(.confirm) && !actions.contains(.endRound), phase)
        }
        let defeated = board("characterTakenOut", ["defeated": [1], "characterFocus": 1])
        precondition(!defeated.actions.contains(.confirm))
        precondition(board("skillPreview").actions == [.cancel] && board("diceLack").actions == [.cancel])
        precondition(!board("myAction").actions.contains(.endRound))
        let action = board("myAction", ["canEndRound": true, "skillFocus": 2])
        precondition(action.actions.contains(.endRound) && !action.actions.contains(.confirm))
        precondition(JSONSerialization.isValidJSONObject(action.metadata) && action.metadata["activeIndex"] == nil)
        precondition(action.metadata["skillFocus"] as? Int == 2 && TcgStep(rawValue: "Y") == nil)
    }

    /// 同一张画面只能提交一步，新观察、超时、焦点变化、阵亡、切窗或修改布局均应中止原操作。
    private static func checkGate() {
        let at = ContinuousClock.now
        let target = TcgStepGate.Target(process: 42, window: 5, revision: 8)
        let first = board("roll", ["focusedDie": 1, "dice": ["cryo", "pyro"]])
        var gate = TcgStepGate()
        let old = gate.issue(first, target: target, now: at)!
        let current = gate.issue(first, target: target, now: at)!
        precondition(gate.take(old, action: .select, now: at) == nil)
        let ticket = gate.take(current, action: .select, now: at)!
        precondition(gate.take(current, action: .select, now: at) == nil)
        precondition(ticket.matches(first, target: target, now: at + .seconds(29)))
        precondition(!ticket.matches(first, target: target, now: at + .seconds(30)))
        for changed in [board("roll", ["focusedDie": 2, "dice": first.dice]),
                        board("roll", ["focusedDie": 1, "dice": first.dice, "selected": [1]]),
                        board("roll", ["focusedDie": 1, "dice": ["pyro", "cryo"]]), board("defeat")] {
            precondition(!ticket.matches(changed, target: target, now: at))
        }
        for other in [TcgStepGate.Target(process: 43, window: 5, revision: 8),
                      .init(process: 42, window: 6, revision: 8), .init(process: 42, window: 5, revision: 9)] {
            precondition(!ticket.matches(first, target: other, now: at))
        }
        let expired = gate.issue(first, target: target, now: at)!
        precondition(gate.take(expired, action: .select, now: at + .seconds(31)) == nil)
        let wrong = gate.issue(first, target: target, now: at)!
        precondition(gate.take(wrong, action: .endRound, now: at) == nil)
        let blocked = gate.issue(first, target: target, now: at)!
        precondition(gate.issue(board("victory"), target: target, now: at) == nil)
        precondition(gate.take(blocked, action: .confirm, now: at) == nil)
        let pick = board("characterTakenOut", ["defeated": [1], "characterFocus": 2])
        let id = gate.issue(pick, target: target, now: at)!
        let replacement = gate.take(id, action: .confirm, now: at)!
        precondition(!replacement.matches(board("characterTakenOut", ["defeated": [1, 3], "characterFocus": 2]),
                                          target: target, now: at))
    }

    /// 上局用到的两个面键、左摇杆和肩键在两种布局下都应能实际映射。
    @MainActor private static func checkKeys() {
        for layout in ControllerKeyboardLayout.allCases {
            for confirm in ["A", "B"] {
                let keyboard = TcgKeyboard(confirm: confirm, layoutArgument: layout.rawValue)!
                let only = layout == .keyboardOnly
                let east = only ? kVK_ANSI_N : kVK_ANSI_F
                let codes: [TcgStep: Int] = [
                    .hand: only ? kVK_ANSI_Q : kVK_Tab, .skills: only ? kVK_ANSI_E : kVK_ANSI_R,
                    .select: confirm == "A" ? kVK_Space : east, .cancel: confirm == "A" ? east : kVK_Space,
                    .confirm: only ? kVK_ANSI_B : kVK_ANSI_E, .inspect: only ? kVK_ANSI_V : kVK_ANSI_Q,
                    .endRound: confirm == "A" ? east : kVK_Space, .left: kVK_LeftArrow, .right: kVK_RightArrow,
                    .up: kVK_UpArrow, .down: kVK_DownArrow, .cursorLeft: kVK_ANSI_A, .cursorRight: kVK_ANSI_D,
                    .cursorUp: kVK_ANSI_W, .cursorDown: kVK_ANSI_S
                ]
                for step in TcgStep.allCases {
                    precondition(codes[step] != nil && step.code(on: keyboard) == codes[step])
                    precondition(step.hold == .milliseconds(step == .endRound ? 1300 : 80))
                }
            }
        }
    }

    /// 通过生产管道发送空白 BGRA 帧验证协议兼容。额外传入本地回放目录时核对真实样本。
    private static func checkWorker(_ resources: URL) async throws {
        let observer = AutoStoryProcess(arguments: ["--tcg-observe", resources.appending(path: "Tcg").path],
                                        feature: "七圣观察测试", resourceRoot: resources)
        defer { Task { await observer.close() } }
        let context = CGContext(data: nil, width: 960, height: 540, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let empty = try await observer.request(TcgBoard.self, payload: TcgFrame.pack(context.makeImage()!))
        precondition(empty.actions.isEmpty && empty.phase == "unknown")
        guard CommandLine.arguments.count == 3 else { return }
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        for (name, phase) in [("d1", "roll"), ("1-35.jpg", "victory"), ("pub31", "opponentAction"),
                              ("1-14.jpg", "characterSwitch"), ("1-17.jpg", "elementalTuning")] {
            let source = CGImageSourceCreateWithURL(folder.appending(path: name) as CFURL, nil)!
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            let result = try await observer.request(TcgBoard.self, payload: TcgFrame.pack(image))
            precondition(result.phase == phase, "\(name) 得到 \(result.phase)，预期 \(phase)")
        }
    }

    /// 各项规则可在打包前独立检查。
    @MainActor static func main() async throws {
        checkPhases()
        checkGate()
        checkKeys()
        if CommandLine.arguments.count >= 2 {
            try await checkWorker(URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        print("七圣逐步出牌的阶段、按键、一次性编号和局面复核检查通过。")
    }
}
