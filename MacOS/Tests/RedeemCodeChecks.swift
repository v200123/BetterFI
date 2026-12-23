import Foundation

/// 使用合成帧回放导航、分批提交和各种停止条件。不会启动游戏或投递输入。
@main
struct RedeemCodeChecks {
    /// 统一执行状态机、模板及独立命名剪贴板检查。Vision 单独按需运行。
    @MainActor
    static func main() async throws {
        checkFlow()
        checkTouchRoute()
        checkTouchPasteRetry()
        checkControllerRoute()
        try RedeemPasteboardChecks.run()
        let resources = URL(fileURLWithPath: CommandLine.arguments[1])
        RedeemMenuChecks.run(resources: resources)
        if CommandLine.arguments.contains("--vision") {
            try await RedeemVisionChecks.run()
            try await RedeemVisionChecks.runNavigation(resources: resources)
        }
        print("兑换码流程、模板识别及剪贴板保护检查通过")
    }

    /// 覆盖成功、拒绝、未确认、已有输入和重复画面。
    static func checkFlow() {
        typealias Line = RedeemCodePage.Line
        let codes = ["TEST1234ABCD", "TEST2222ABCD", "TEST3333ABCD"]
        let title = Line("兑換奖励", 0.5, 0.33)
        let paste = Line("Y 粘贴", 0.7, 0.46)
        let clear = Line("X 清除", 0.7, 0.46)
        let submit = Line("A 兑换", 0.59, 0.64)
        let empty = RedeemCodePage([title, paste, submit], controller: true)
        func filled(_ code: String, _ extra: [Line] = []) -> RedeemCodePage {
            RedeemCodePage([title, clear, submit, Line(code, 0.42, 0.46)] + extra, controller: true)
        }
        let account = RedeemCodePage([Line("账户", 0.15, 0.62), Line("前往兑换", 0.82, 0.43)], controller: true)
        let success = RedeemCodePage([Line("兑换成功", 0.5, 0.34), Line("A 确认", 0.5, 0.65)], controller: true)
        let rejected = Line("兑换码已被使用", 0.5, 0.53)
        var flow = RedeemCodeFlow(codes: codes)
        precondition(flow.next(account) == .input(.click(CGPoint(x: 0.82, y: 0.43))))
        precondition(flow.next(account) == .wait)
        precondition(flow.next(empty) == .paste(.button("Y"), codes[0]))
        precondition(flow.next(empty) == .wait)
        precondition(flow.next(filled("OTHER1234ABCD")) == .wait)
        precondition(flow.next(filled(codes[0] + "A")) == .wait)
        precondition(flow.next(filled(codes[0], [submit])) == .wait)
        precondition(flow.next(filled(codes[0])) == .input(.button("A")))
        for _ in 0..<12 { precondition(flow.next(filled(codes[0])) == .wait) }
        precondition(flow.pendingResult && flow.index == 0)
        precondition(flow.next(success) == .input(.button("A")))
        precondition(flow.needsCooldown && flow.next(success) == .wait && flow.index == 1)
        precondition(flow.next(account) == .input(.click(CGPoint(x: 0.82, y: 0.43))))
        precondition(flow.next(empty) == .paste(.button("Y"), codes[1]))
        precondition(flow.next(filled(codes[1])) == .input(.button("A")))
        precondition(flow.next(filled(codes[1], [rejected])) == .input(.button("X")))
        precondition(flow.needsCooldown && flow.next(filled(codes[1])) == .wait)
        precondition(flow.next(empty) == .paste(.button("Y"), codes[2]))
        precondition(flow.next(filled(codes[2])) == .input(.button("A")))
        precondition(flow.next(success) == .input(.button("A")))
        precondition(!flow.needsCooldown && flow.next(empty) == .finish)
        precondition(flow.accepted == 2 && flow.rejected == [2] && !flow.summary.contains("TEST"))

        // 不能使用未知弹窗、残留输入或原先的结果来推进新一批兑换。
        var fresh = RedeemCodeFlow(codes: codes)
        precondition(fresh.next(success) == .wait && fresh.index == 0)
        if case .stop = fresh.next(filled("OTHER1234ABCD")) {} else { fatalError("不应覆盖用户已有输入") }
        let limited = RedeemCodePage([Line("请稍后再试", 0.5, 0.43)], controller: true)
        if case .stop = fresh.next(limited) {} else { fatalError("不应继续请求") }
        let unknown = RedeemCodePage([paste, submit], controller: true)
        precondition(fresh.next(unknown) == .wait)
        let separated = RedeemCodePage([title, Line("Y", 0.63, 0.44), Line("粘贴", 0.67, 0.44)], controller: true)
        precondition(fresh.next(separated) == .paste(.button("Y"), codes[0]))
        precondition(fresh.next(filled(codes[0], [rejected])) == .wait)
        precondition(!fresh.pendingResult && fresh.index == 0)
        // 合并或拆分的乘号仅用于面键识别，不能纠正误读的兑换码。
        let cross = RedeemCodePage([title, Line("✕粘贴", 0.63, 0.95), Line("×", 0.60, 0.46),
                                    Line("清除", 0.65, 0.46), Line("TEST×234ABCD", 0.43, 0.46)], controller: true)
        precondition(cross.paste == .button("X") && cross.clear == .button("X") && cross.codes.isEmpty)
    }

    /// 回放触屏设置和账户页，保留相邻跳转项、图标符号与页面过渡时的重复按钮。
    static func checkTouchRoute() {
        typealias Line = RedeemCodePage.Line
        let categories = ["控制", "按键", "图像", "声音", "消息", "语言", "账户", "资源", "其他"]
        let left = categories.enumerated().map { Line("◆ " + $0.element, 0.115, 0.16 + CGFloat($0.offset) * 0.085) }
        let row = Line("兑换码", 0.354, 0.341)
        let next = Line("前往兑换 ▶", 0.865, 0.341)
        let other = [Line("用户中心", 0.365, 0.265), Line("点击跳转", 0.865, 0.265),
                     Line("点击跳转", 0.865, 0.417), Line("点击跳转", 0.865, 0.494)]
        let settings = RedeemCodePage(left + [Line("账户", 0.12, 0.085)], controller: false)
        precondition(settings.location == .settings && settings.navigate == .click(left[6].center))
        let panel = left + other + [row]
        let account = RedeemCodePage(panel + [next], controller: false)
        precondition(account.location == .account && account.navigate == .click(next.center))
        let wrong = Line("前往兑换", 0.865, 0.265)
        for extra in [[], [wrong], [wrong, next], [next, row]] {
            precondition(RedeemCodePage(panel + extra, controller: false).navigate == nil)
        }
        var flow = RedeemCodeFlow(codes: ["TEST0000ABCD"])
        precondition(flow.next(settings) == .input(.click(left[6].center)))
        precondition(flow.next(settings) == .wait)
        precondition(flow.next(account) == .input(.click(next.center)))
        precondition(flow.next(account) == .wait)
        print("触屏设置、账户、同行校验和重复按钮检查通过")
    }

    /// 回放触屏兑换框。只有连续三帧确认仍为空才补点一次粘贴，提交始终需要核对完整字符。
    static func checkTouchPasteRetry() {
        typealias Line = RedeemCodePage.Line
        let codes = ["TEST0001ABCD", "TEST0002ABCD"]
        let title = Line("兑换奖励", 0.500, 0.270)
        let prompt = Line("输入兑换码", 0.308, 0.480)
        let paste = Line("粘贴", 0.721, 0.480)
        let clear = Line("清空", 0.721, 0.480)
        let submit = Line("兑换", 0.646, 0.730)
        let cancel = Line("取消", 0.354, 0.730)

        // 复用同一弹窗的标题和底部按钮，按帧改变输入行。
        func dialog(_ row: [Line]) -> RedeemCodePage {
            RedeemCodePage([title, cancel, submit] + row, controller: false)
        }
        let empty = dialog([prompt, paste])
        let alternate = dialog([Line("请输入兑换码", 0.308, 0.480), paste])
        var started = RedeemCodeFlow(codes: codes)
        precondition(started.next(empty) == .paste(.click(paste.center), codes[0]))

        // 不能把 OCR 漏读当成空框。画面缺失或占位消失会打断连续计数。
        for gap in [dialog([paste]), RedeemCodePage([], controller: false), nil] {
            var flow = started
            for frame in [empty, empty, gap, empty, empty] { precondition(flow.next(frame) == .wait) }
            precondition(flow.next(empty) == .retryPaste(.click(paste.center)))
        }

        // 不唯一、错行、按钮错位、缺失提交按钮或出现旧反馈时，不能补点。
        let uncertain = [
            dialog([prompt, prompt, paste]), dialog([Line("输入兑换码", 0.308, 0.390), paste]),
            dialog([prompt, Line("粘贴", 0.580, 0.480)]), dialog([prompt, paste, paste]),
            RedeemCodePage([title, prompt, paste, cancel], controller: false),
            dialog([prompt, paste, Line("兑换码已使用", 0.5, 0.58)])
        ]
        for frame in uncertain {
            var flow = started
            for _ in 0..<4 { precondition(flow.next(frame) == .wait) }
        }

        // 看到错码或清空按钮后，即使后来只读到空框也不能再粘贴。
        for filled in [dialog([Line(codes[1], 0.400, 0.480)]), dialog([clear])] {
            var flow = started
            precondition(flow.next(filled) == .wait)
            for _ in 0..<4 { precondition(flow.next(empty) == .wait) }
        }

        // 首次粘贴已生效时立即提交，未使用的补点机会不能带到等待结果阶段。
        var direct = RedeemCodeFlow(codes: codes)
        precondition(direct.next(dialog([paste])) == .paste(.click(paste.center), codes[0]))
        let ready = dialog([Line(codes[0], 0.400, 0.480), clear])
        precondition(direct.next(ready) == .input(.click(submit.center)))
        for _ in 0..<4 { precondition(direct.next(empty) == .wait) }
        precondition(direct.next(ready) == .wait && direct.pendingResult)

        // 两条各有一次补点机会。提交后即使回到空框，也必须等待游戏明确反馈。
        var flow = started
        let ok = Line("确认", 0.5, 0.68)
        let success = RedeemCodePage([Line("兑换成功", 0.5, 0.34), ok], controller: false)
        for (index, code) in codes.enumerated() {
            let page = index == 0 ? empty : alternate
            if index > 0 { precondition(flow.next(page) == .paste(.click(paste.center), code)) }
            precondition(flow.next(page) == .wait)
            precondition(flow.next(page) == .wait)
            precondition(flow.next(page) == .retryPaste(.click(paste.center)))
            for _ in 0..<4 { precondition(flow.next(page) == .wait) }
            precondition(flow.timeout.contains("仍为空"))
            precondition(flow.next(dialog([Line(code + "A", 0.400, 0.480), clear])) == .wait)
            precondition(flow.timeout.contains("已检测到输入") && !flow.timeout.contains(code))
            let filled = dialog([Line(code, 0.400, 0.480), clear])
            precondition(flow.next(filled) == .input(.click(submit.center)))
            precondition(flow.next(filled) == .wait)
            for _ in 0..<4 { precondition(flow.next(page) == .wait) }
            precondition(flow.pendingResult && flow.index == index)
            precondition(flow.next(success) == .input(.click(ok.center)))
        }
        precondition(flow.accepted == codes.count && flow.next(empty) == .finish)
        print("粘贴重试、输入框核对、分项超时提示及防止重复提交检查通过")
    }

    /// 回放手柄菜单、设置、账户、兑换、逐层返回及手动开菜单，确保新画面到来前不重复按键。
    static func checkControllerRoute() {
        typealias Line = RedeemCodePage.Line
        let code = "TEST0000ABCD"
        let unknown = RedeemCodePage([], controller: true)
        var world = unknown
        let icon = CGPoint(x: 0.025, y: 0.04)
        world.location = .world
        world.navigate = .click(icon)
        let back = Line("B 返回", 0.88, 0.95)
        let menu = RedeemCodePage([Line("冒险等阶60", 0.15, 0.19), Line("好友", 0.24, 0.5),
                                   Line("Y 设置", 0.7, 0.95), back], controller: true, allowMenu: true)
        let settings = RedeemCodePage([Line("图像", 0.1, 0.22), Line("控制", 0.1, 0.3),
                                       Line("A 账户", 0.1, 0.62), back], controller: true)
        let account = RedeemCodePage([Line("兑换码", 0.36, 0.44), Line("A 前往兑换", 0.8, 0.44), back], controller: true)
        let title = Line("兑换奖励", 0.5, 0.27)
        let submit = Line("A 兑换", 0.68, 0.95)
        let empty = RedeemCodePage([title, Line("X 粘贴", 0.46, 0.95), submit, back], controller: true)
        let saved = [title, Line(code, 0.38, 0.47), Line("Y 清除", 0.45, 0.95), submit, back]
        let filled = RedeemCodePage(saved, controller: true)
        let rejected = RedeemCodePage(saved + [Line("兑换码已使用", 0.54, 0.58)], controller: true)
        let success = RedeemCodePage([Line("兑换成功", 0.5, 0.33), Line("A 确认", 0.71, 0.95)], controller: true)
        precondition(menu.location == .menu && settings.location == .settings && account.location == .account)
        // 手柄方案覆盖映射键、真实菜单键等待和自动点按。返回时不得复用前进操作。
        for route in [RedeemCodeFlow.MenuEntry.keyboard(36), .physicalController, .icon] {
            var flow = RedeemCodeFlow(codes: [code], menuEntry: route)
            precondition(flow.next(unknown) == .wait)
            switch route {
            case .icon: precondition(flow.next(world) == .input(.click(icon)))
            case .physicalController: precondition(flow.next(world) == .wait)
            case .keyboard(let key): precondition(flow.next(world) == .input(.menuKey(key)))
            }
            precondition(flow.waitingForMenu && flow.allowMenu && flow.next(world) == .wait)
            precondition(flow.next(menu) == .input(.button("Y")) && !flow.allowMenu)
            precondition(flow.next(menu) == .wait && flow.next(world) == .wait)
            precondition(flow.next(settings) == .input(.button("A")))
            precondition(flow.next(account) == .input(.button("A")))
            var mixed = empty
            mixed.paste = mixed.confirm
            precondition(flow.next(mixed) == .wait)
            precondition(flow.next(empty) == .paste(.button("X"), code))
            mixed = filled
            mixed.back = mixed.confirm
            precondition(flow.next(mixed) == .wait && !flow.pendingResult)
            precondition(flow.next(filled) == .input(.button("A")))
            precondition(flow.next(account) == .wait && flow.pendingResult)
            if route == .icon {
                precondition(flow.next(rejected) == .input(.button("Y")) && flow.rejected == [1])
            } else {
                precondition(flow.next(success) == .input(.button("A")) && flow.accepted == 1)
            }
            precondition(flow.returning && flow.allowMenu && !flow.pendingResult && !flow.needsCooldown)
            precondition(flow.next(success) == .wait && flow.next(filled) == .wait && flow.next(unknown) == .wait)
            var conflict = empty
            conflict.back = conflict.confirm
            precondition(flow.next(conflict) == .wait)
            precondition(flow.next(empty) == .input(.button("B")) && flow.next(empty) == .wait)
            precondition(flow.next(account) == .input(.button("B")) && flow.next(settings) == .wait)
            precondition(flow.next(menu) == .input(.button("B")) && flow.next(menu) == .wait)
            precondition(flow.next(world) == .finish && flow.index == 1)
        }
        // 从用户已经打开的对话框进入时，保留原来的完成方式。
        var direct = RedeemCodeFlow(codes: [code], menuEntry: .keyboard(36))
        precondition(direct.next(empty) == .paste(.button("X"), code))
        precondition(direct.next(filled) == .input(.button("A")))
        precondition(direct.next(success) == .input(.button("A")) && !direct.returning)
        precondition(direct.next(account) == .finish)
        print("三种派蒙入口、手柄兑换、结果复核、逐级返回与中途启动检查通过")
    }
}
