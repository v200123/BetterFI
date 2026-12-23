import Foundation
import Vision

/// 一帧原神画面中可安全使用的兑换控件。坐标以游戏内容左上角为原点。
struct RedeemCodePage: Sendable {
    /// OCR 文本及其中心点。输入码只做大小写和空格归一化。
    struct Line: Sendable {
        /// 标签可做繁简转换，输入框保留原字符。
        let literal: String
        let text: String
        let center: CGPoint

        /// 设置栏的菱形与按钮尾部的箭头可能和文字一起被读出。仅在匹配标签时去掉符号。
        var label: String { text.filter { $0.isLetter || $0.isNumber } }

        /// 游戏字体可能让 Vision 在字符之间插入空格。
        init(_ text: String, _ x: CGFloat, _ y: CGFloat) {
            let compact = text.filter { !$0.isWhitespace }.uppercased()
            self.literal = compact
            // 同一标签中 Vision 偶尔混用「兑換」。保留英文数字原样，避免改写输入码。
            self.text = compact.allSatisfy(\.isASCII) ? compact
                : (compact.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? compact)
            center = CGPoint(x: x, y: y)
        }
    }

    /// 有明确面键提示时沿用通用设置的手柄映射。
    enum Control: Equatable, Sendable {
        case click(CGPoint)
        case button(String)
        /// 只在已确认的派蒙入口发送一次用户指定的键。
        case menuKey(UInt16)

        /// 不沿用旧坐标。新画面须显示同一面键，或仅有少量 OCR 框抖动的同一按钮。
        func matchesPaste(_ previous: Control) -> Bool {
            if case .click(let point) = self, case .click(let old) = previous {
                return abs(point.x - old.x) < 0.015 && abs(point.y - old.y) < 0.015
            }
            return self == previous
        }
    }

    /// 按顺序限定导航目标，界面动画期间不会回退去点上一步。
    enum Location: Int, Sendable {
        case world, menu, settings, account, dialog
    }

    /// 仅以本次提交后出现的明确反馈作为兑换结果。
    enum Result: Sendable {
        case accepted, rejected, blocked
    }

    /// 当前可识别的页面及操作。
    var location: Location?
    var navigate: Control?
    /// 当前页面可见的返回操作，和前进、兑换操作分开识别。
    var back: Control?
    var paste: Control?
    var clear: Control?
    var confirm: Control?
    var result: Result?
    /// 输入框区域读到的完整字符，不对 0/O、1/I 等做猜测。
    var codes: [String] = []
    /// 必须实际读到空框提示，不能仅凭没有识别出兑换码就补点粘贴。
    private(set) var hasEmptyPrompt = false

    /// 初次粘贴及写入剪贴板后的复核共用控件冲突和已有输入检查。
    var availablePaste: Control? {
        guard location == .dialog, result == nil, codes.isEmpty, clear == nil,
              let paste, paste != back, paste != confirm else { return nil }
        return paste
    }

    /// 只接受不会与其他操作混淆的兑换按钮。
    var availableSubmit: Control? {
        guard location == .dialog, result == nil, let confirm,
              confirm != back, confirm != clear, confirm != paste else { return nil }
        return confirm
    }

    /// 关闭自然语言纠错，避免系统将兑换码改为相近单词。
    private static let reader = StoryTextRecognition { image, request in
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
    }

    /// 在主线程之外进行文字和菜单识别。
    static func read(_ image: CGImage, controller: Bool, allowMenu: Bool, returning: Bool = false,
                     resources: URL? = Bundle.main.resourceURL) async throws -> Self {
        let lines = try reader.read(image).compactMap { item -> Line? in
            // 两字按钮在 Vision 中的正确读数也常为 0.3，仍需通过区域和完整名称检查。
            guard let match = item.topCandidates(1).first, match.confidence >= 0.30 else { return nil }
            let rect = item.boundingBox
            return Line(match.string, rect.midX, 1 - rect.midY)
        }
        var page = Self(lines, controller: controller, allowMenu: allowMenu)
        if let resources, allowMenu, page.result == nil {
            page.readIcons(in: image, resources: resources, returning: returning)
        }
        return page
    }

    /// 手柄页面可能只显示名片和设置齿轮。两类文字必须同时出现在左侧，单独一处不能授权点击。
    private var profileVisible = false

    /// 有明确面键时优先用面键。无面键时按模板定位真实可点的入口，不使用固定屏幕坐标。
    mutating func readIcons(in image: CGImage, resources: URL, returning: Bool) {
        guard result == nil else { return }
        if location == nil {
            switch RedeemMenuRecognition.target(in: image, resources: resources, profileVisible: profileVisible) {
            case .openMenu(let point): location = .world; navigate = .click(point)
            case .openSettings(let point): location = .menu; navigate = .click(point)
            case nil: break
            }
        }
        if returning, back == nil, location == .menu || location == .settings || location == .account,
           let point = RedeemMenuRecognition.back(in: image, resources: resources, settings: location != .menu) {
            back = .click(point)
        }
    }

    /// 只接受目标区域内唯一的完整按钮名和紧邻的面键提示。
    init(_ lines: [Line], controller: Bool, allowMenu: Bool = false) {
        func region(_ x: ClosedRange<CGFloat>, _ y: ClosedRange<CGFloat>) -> [Line] {
            lines.filter { x.contains($0.center.x) && y.contains($0.center.y) }
        }
        func button(_ names: [String], in area: [Line]) -> Control? {
            let keys = ["A", "B", "X", "Y"]
            // Vision 会将 X 面键读成乘号。只在匹配操作提示时替换首字，不改变兑换码原文。
            func faceText(_ text: String) -> String {
                guard controller, let first = text.first, "×✕✖╳".contains(first) else { return text }
                return "X" + text.dropFirst()
            }
            let matches = area.compactMap { line -> Control? in
                let label = controller ? faceText(line.text).filter { $0.isLetter || $0.isNumber } : line.label
                if controller, let key = keys.first(where: { names.contains(String(label.dropFirst())) && label.hasPrefix($0) }) {
                    return .button(key)
                }
                guard names.contains(label) else { return nil }
                if controller {
                    let adjacent = lines.filter {
                        keys.contains(faceText($0.text)) && abs($0.center.y - line.center.y) < 0.021
                            && (0.012...0.085).contains(line.center.x - $0.center.x)
                    }
                    guard adjacent.count <= 1 else { return nil }
                    if let key = adjacent.first { return .button(faceText(key.text)) }
                }
                return .click(line.center)
            }
            return matches.count == 1 ? matches.first : nil
        }

        // 手柄的面键会出现在底部操作栏，只有当前页面已确定时才使用对应提示。
        func footer(_ names: [String]) -> Control? {
            guard controller, case .button(let key) = button(names, in: region(0.28...1, 0.86...1)) else { return nil }
            return .button(key)
        }
        back = footer(["返回", "取消", "关闭"])
        let middle = region(0.20...0.80, 0.13...0.82)
        let messages = middle.map(\.text)
        let errors = ["已过期", "已失效", "不存在", "无效", "错误", "已使用", "已被使用", "已领取", "已兑换", "已被兑换", "已达上限", "不符合"]
        if messages.contains(where: { $0.contains("频繁") || $0.contains("稍后再试") || $0.contains("验证码") }) {
            result = .blocked
        } else if messages.contains(where: { message in
            (message.contains("兑换码") || message.contains("礼包码") || message.contains("礼包"))
                && errors.contains(where: message.contains)
        }) {
            result = .rejected
        } else if messages.contains(where: { $0 == "兑换成功" || $0.hasPrefix("兑换成功，") || $0.hasPrefix("兑换成功！") }) {
            result = .accepted
            confirm = button(["确认", "确定", "好的"], in: region(0.34...0.66, 0.5...0.86))
                ?? footer(["确认", "确定", "好的"])
            return
        }

        // 弹窗优先于背景的账户设置。空输入框和已填入兑换码时右侧按钮会发生变化。
        let title = region(0.35...0.65, 0.14...0.50).contains { ["兑换奖励", "兑换码兑换"].contains($0.text) }
        if title {
            location = .dialog
            let right = region(0.52...0.86, 0.30...0.65)
            paste = footer(["粘贴", "黏贴"]) ?? button(["粘贴", "黏贴"], in: right)
            clear = footer(["清除", "清空"]) ?? button(["清除", "清空"], in: right)
            confirm = footer(["兑换", "确认兑换"]) ?? button(["兑换", "确认兑换", "确认", "确定"], in: region(0.48...0.85, 0.51...0.88))
            back = button(["取消", "返回"], in: region(0.18...0.49, 0.51...0.85)) ?? back
            let input = region(0.18...0.64, 0.31...0.61)
            // 触屏的粘贴按钮与占位提示在同一行。面键提示也可能在手柄界面底部。
            let prompts = input.filter { ["输入兑换码", "请输入兑换码"].contains($0.text) }
            if prompts.count == 1, let prompt = prompts.first, let paste {
                let rowText = input.filter { abs($0.center.y - prompt.center.y) < 0.035 }
                switch paste {
                case .click(let point):
                    hasEmptyPrompt = rowText.count == 1 && prompt.center.x < point.x
                        && abs(point.y - prompt.center.y) < 0.035
                case .button: hasEmptyPrompt = rowText.count == 1
                case .menuKey: break
                }
            }
            let row = right.first { $0.text.hasSuffix("清除") || $0.text.hasSuffix("清空") }?.center.y
            codes = input.filter { line in
                if line.literal.count >= 4 && line.literal.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) { return true }
                // 中文口令须出现在清除按钮同行，避免误认标题、输入提示和底部的确认按钮。
                guard let row, abs(line.center.y - row) < 0.045 else { return false }
                return RedeemCodeParser.chinesePhrase(line.literal)
            }.map(\.literal)
            return
        }
        guard result == nil else { return }
        let left = region(0...0.28, controller ? 0.08...0.96 : 0.12...0.96)
        let account = button(["账户", "账号"], in: left)
        let rows = controller ? lines.filter { $0.text == "兑换码" }
            : region(0.28...0.64, 0.10...0.93).filter { $0.label == "兑换码" }
        let next = footer(["前往兑换"]) ?? button(["前往兑换"], in: region(0.64...0.99, 0.10...0.93))
        // 触屏账户页上下还有多个「点击跳转」。读到兑换码行时要求唯一、同行，避免动画期间退回点击账户标签。
        if !controller, !rows.isEmpty {
            guard rows.count == 1, case .click(let point) = next,
                  abs(point.y - rows[0].center.y) < 0.04 else { return }
        }
        let categories = Set(left.map(\.label)).intersection(["控制", "图像", "声音", "其他", "语言", "按键", "消息", "资源"])
        if let next, account != nil || !rows.isEmpty {
            location = .account
            navigate = next
        } else if let account, categories.count >= 2 {
            location = .settings
            navigate = account
        } else if controller && allowMenu {
            let profile = region(0...0.50, 0...0.36)
            let shortcuts = region(0...0.50, 0.18...0.94)
            profileVisible = profile.contains { $0.text.hasPrefix("冒险等阶") || $0.text.hasPrefix("世界等级") }
                && shortcuts.contains { ["队伍配置", "好友", "成就", "图鉴", "角色图鉴", "背包"].contains($0.text) }
            if profileVisible, let settings = footer(["设置", "打开设置"]) ?? button(["设置"], in: shortcuts) {
                location = .menu
                navigate = settings
            }
        }
    }

    /// 仅读取模式明确报告下一步，不点击任何控件。
    var diagnosis: String {
        if result != nil { return "请先关闭之前的兑换结果，等提示消失后再试。" }
        switch location {
        case .world: return "已识别派蒙图标，可以尝试自动进入设置。"
        case .menu: return "已识别派蒙菜单和设置按钮。"
        case .settings: return "已识别设置中的账户入口。"
        case .account: return "已识别「前往兑换」。"
        case .dialog:
            if !codes.isEmpty || clear != nil { return "兑换框内已有内容，请先清空。" }
            return paste == nil ? "已识别兑换窗口，未找到「粘贴」。" : "已识别「兑换奖励」和「粘贴」，可以开始兑换。"
        case nil: return "未识别兑换入口，请在原神简体中文界面打开「设置 → 账户 → 前往兑换」。"
        }
    }
}
