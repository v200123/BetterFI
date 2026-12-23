import Foundation

/// 逐帧决定下一步。只有明确的成功或拒绝才会消耗队列中的一项。
struct RedeemCodeFlow {
    /// 手柄有对应的键盘映射时直接发键，否则使用图标或等待实体手柄开菜单。
    enum MenuEntry: Equatable {
        case icon
        case keyboard(UInt16)
        case physicalController
    }

    /// 每帧最多执行一个已验证的操作，下一步必须使用新的截图。
    enum Step: Equatable {
        case wait
        case input(RedeemCodePage.Control)
        case paste(RedeemCodePage.Control, String)
        /// 仅再次点按粘贴，保持剪贴板内容及其版本不变。
        case retryPaste(RedeemCodePage.Control)
        case finish
        case stop(String)
    }

    /// 发送提交后只能等结果，超时也不会重发。
    private enum Phase {
        case locate, verify, submitted, cleanup, returning
    }

    /// 已去重的队列，在本批执行期间保持不变。
    let codes: [String]
    /// 一次任务只使用启动时确定的入口。
    let menuEntry: MenuEntry
    /// 当前步骤及上一次已经尝试过的导航位置。
    private var phase = Phase.locate
    private var lastLocation: RedeemCodePage.Location?
    /// 当前项首次粘贴的控件。发现输入或补点一次后立即撤销重试资格。
    private var retryTarget: RedeemCodePage.Control?
    /// 仅统计连续、明确读到空白占位提示的有效帧。
    private var emptyFrames = 0
    /// 区分已填入但无法核对、持续空白以及弹窗丢失。
    private var sawInput = false
    /// 只关闭由任务从大世界打开的菜单。用户已经打开的设置、账户或兑换框留在原处。
    private var startedInWorld = false
    /// 回程不再允许导航或提交，只能逐级关闭已识别页面。
    var returning: Bool { phase == .returning }
    /// 保留手动开菜单的时间，不重复发送菜单键。
    var waitingForMenu: Bool {
        phase == .locate && index == 0
            && (lastLocation == .world || (lastLocation == nil && menuEntry == .physicalController))
    }
    /// 失败项仅记序号，避免日志中出现明文。
    private(set) var rejected: [Int] = []
    /// 游戏明确确认成功的数量。
    private(set) var accepted = 0
    /// 下一项的下标。
    var index: Int { accepted + rejected.count }
    /// 首次进入设置和最后返回大世界时才匹配派蒙与设置图标。
    var allowMenu: Bool {
        returning || (phase == .locate && index == 0 && (lastLocation == nil || lastLocation == .world))
    }
    /// 已尝试提交后即使用户切走窗口，也提醒核对结果。
    var pendingResult: Bool { phase == .submitted }
    /// 按序号显示游戏拒绝的输入，供用户核对。
    var summary: String {
        let failed = rejected.isEmpty ? "" : "，第 " + rejected.map(String.init).joined(separator: "、") + " 项被拒绝"
        return "共 \(codes.count) 个，成功 \(accepted) 个\(failed)。"
    }
    /// 每次结束一项后为游戏留出下一次兑换的间隔。
    var needsCooldown: Bool { phase == .cleanup && index < codes.count }

    /// 初始化一次独立任务。
    init(codes: [String], menuEntry: MenuEntry = .icon) {
        self.codes = codes
        self.menuEntry = menuEntry
    }

    /// 等待超时后仅报告最后一次可确认的步骤。
    var timeout: String {
        switch phase {
        case .locate:
            if waitingForMenu { return "未检测到派蒙菜单，请检查菜单键映射，或先打开派蒙菜单再试。" }
            if lastLocation == .menu { return "未进入设置，请手动打开「设置 → 账户」后重试。" }
            if lastLocation != nil { return "页面没有按预期切换，请手动进入「兑换奖励」再试。" }
            return "未识别兑换入口，请在原神简体中文界面打开「设置 → 账户 → 前往兑换」。"
        case .verify:
            if emptyFrames >= 2 { return "第 \(index + 1) 项粘贴后输入框仍为空，未提交。请在游戏里手动粘贴并兑换。" }
            if sawInput { return "第 \(index + 1) 项已检测到输入，未能核对完整兑换码或「兑换」按钮，未提交。" }
            return "未能确认第 \(index + 1) 项的输入框状态，未提交。请检查游戏画面。"
        case .submitted: return "未能确认第 \(index + 1) 项的结果，请在游戏内核对，程序不会重试。"
        case .cleanup: return "上次的结果或输入框未清空，已停止后续兑换。"
        case .returning: return "兑换已结束，未能确认返回路径。请手动返回大世界。"
        }
    }

    /// 账户和设置共用一个面板。只有层级降低后才允许再次返回，防止在动画中连按或退出游戏。
    private mutating func returnStep(_ page: RedeemCodePage) -> Step {
        guard page.result == nil, let location = page.location else { return .wait }
        if location == .world { return .finish }
        let level: RedeemCodePage.Location = location == .account ? .settings : location
        if let lastLocation, level.rawValue >= lastLocation.rawValue { return .wait }
        guard let back = page.back, back != page.confirm, back != page.navigate else { return .wait }
        if location == .dialog && (!page.codes.isEmpty || page.clear != nil) { return .wait }
        lastLocation = level
        return .input(back)
    }

    /// 粘贴后必须逐字读回。只有原控件仍在、连续三帧明确为空时，才补点一次粘贴。
    private mutating func verify(_ page: RedeemCodePage) -> Step {
        if !page.codes.isEmpty || page.clear != nil {
            sawInput = true
            retryTarget = nil
        }
        if page.codes == [codes[index]], !page.hasEmptyPrompt, let submit = page.availableSubmit {
            phase = .submitted
            return .input(submit)
        }
        guard page.hasEmptyPrompt, let paste = page.availablePaste, page.availableSubmit != nil,
              retryTarget.map({ paste.matchesPaste($0) }) ?? true else {
            emptyFrames = 0
            return .wait
        }
        emptyFrames += 1
        guard emptyFrames == 3, retryTarget != nil else { return .wait }
        retryTarget = nil
        emptyFrames = 0
        return .retryPaste(paste)
    }

    /// 优先处理游戏反馈，不在结果弹窗背后操作账户页面。
    mutating func next(_ page: RedeemCodePage?) -> Step {
        // 过期截图不能用于操作，也会打断空框的连续计数。
        guard let page else { emptyFrames = 0; return .wait }
        if page.result == .blocked { return .stop("游戏提示需要验证或操作过于频繁，请手动查看。") }
        if returning { return returnStep(page) }
        if phase == .submitted {
            let dismiss: RedeemCodePage.Control?
            switch page.result {
            case .accepted:
                accepted += 1
                dismiss = page.confirm
            case .rejected:
                rejected.append(index + 1)
                dismiss = page.codes == [codes[index - 1]] ? page.clear : nil
            default: return .wait
            }
            // 必须先处理最后一项的确认或清空，下一帧才能根据实际画面决定如何返回。
            phase = startedInWorld && index == codes.count ? .returning : .cleanup
            lastLocation = nil
            if let dismiss { return .input(dismiss) }
            return index == codes.count && !returning ? .finish : .wait
        }
        guard index < codes.count else { return .finish }
        if phase == .verify { return verify(page) }
        guard page.result == nil else { return .wait }
        if phase == .cleanup {
            // 有的客户端成功后返回账户页，失败后则停在原输入框。
            guard page.location == .account || (page.location == .dialog && page.codes.isEmpty && page.clear == nil) else { return .wait }
            lastLocation = nil
            phase = .locate
        }
        guard let location = page.location else { return .wait }
        if location == .dialog {
            guard page.codes.isEmpty, page.clear == nil else { return .stop("兑换框内已有内容，请先清空再开始。") }
            guard let paste = page.availablePaste else { return .wait }
            retryTarget = paste
            emptyFrames = 0
            sawInput = false
            phase = .verify
            return .paste(paste, codes[index])
        }
        guard location.rawValue > (lastLocation?.rawValue ?? -1), let next = page.navigate else { return .wait }
        lastLocation = location
        if location == .world {
            startedInWorld = true
            switch menuEntry {
            case .keyboard(let code): return .input(.menuKey(code))
            case .physicalController: return .wait
            case .icon: break
            }
        }
        return .input(next)
    }
}
