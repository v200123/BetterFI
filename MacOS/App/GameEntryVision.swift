import CoreGraphics
import Foundation
import ImageIO
import Vision

/// 启动识别只输出场景和点击候选。坐标相对游戏截图左上角，范围为 0…1，不向任务层传递 OCR 原文。
enum GameEntryScene: Equatable, Sendable {
    case unknown, world, manual
    case enter(CGPoint), welkin(CGPoint), reward(CGPoint)
}

/// 在本机分析当前一帧，既不保存游戏画面，也不发出键鼠输入。
enum GameEntryVision {
    /// 复用本地 Vision 识别器的设备故障重试。
    private static let reader = StoryTextRecognition()

    /// 仅在本帧内使用的文字及位置。离线检查可直接构造识别结果。
    struct Line {
        /// 忽略字间空格、大小写及按钮上的菱形等装饰符。
        let label: String
        /// 文字框的实际中心。
        let point: CGPoint
        /// 低置信度文字只可阻止操作。
        let confidence: Float

        /// 国服 OCR 偶尔会混入繁体字。
        init(_ text: String, _ x: CGFloat, _ y: CGFloat, confidence: Float = 1) {
            let compact = text.filter { !$0.isWhitespace }.uppercased()
            let normalized = compact.allSatisfy(\.isASCII) ? compact :
                (compact.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? compact)
            label = normalized.filter { $0.isLetter || $0.isNumber }
            point = CGPoint(x: x, y: y)
            self.confidence = confidence
        }

        /// 自动登录、更新和文件验证有独立进度页，等待其自行消失。
        var loading: Bool {
            ["正在登录", "自动登录中", "正在自动登录", "登录中", "正在检查更新", "正在检查资源", "正在更新",
             "正在下载", "正在验证", "验证文件完整性",
             "LOGGINGIN", "CHECKINGFORUPDATES", "VERIFYINGGAMEFILES", "VERIFYINGRESOURCES"]
                .contains { label.hasPrefix($0) }
        }

        /// 登录、切号、选服、协议与确认弹窗优先于背后仍然可见的入口。
        var requiresUser: Bool {
            // 标题页角落常驻的分级标志和账号状态不属于弹窗。仅豁免位于边角的完整短标签。
            let side = abs(point.x - 0.5)
            if side > 0.42 || (side > 0.30 && abs(point.y - 0.5) > 0.30),
               ["适龄提示", "已登录", "退出登录", "LOGGEDIN", "LOGOUT", "SIGNOUT"].contains(label) {
                return false
            }
            if ["进入游戏", "确认", "确定", "取消", "重试", "更新", "下载", "我知道了",
                "ENTERGAME", "CONFIRM", "OK", "CANCEL", "RETRY", "UPDATE", "DOWNLOAD", "ACCEPT"].contains(label) {
                return true
            }
            return [
                "登录", "登陆", "注册", "验证", "密码", "手机号", "扫码", "二维码", "实名", "切换账号",
                "切换帐号", "切换账户", "协议", "隐私", "条款", "同意", "监护", "适龄提示", "未成年",
                "选择服务器", "切换服务器", "选择区服", "更换服务器", "确认更新", "更新确认", "立即更新", "是否更新",
                "是否下载", "资源下载提示", "前往更新", "购买", "支付", "充值", "续费",
                "LOGIN", "LOGOUT", "SIGNIN", "SIGNOUT", "REGISTER", "SIGNUP", "PASSWORD", "VERIFY", "VERIFICATION", "CAPTCHA",
                "SWITCHACCOUNT", "AGREEMENT", "PRIVACY", "TERMSOF", "AGREE", "CONSENT", "SELECTSERVER",
                "CHANGESERVER", "SWITCHSERVER", "UPDATENOW", "UPDATEAVAILABLE", "UPDATEREQUIRED", "PURCHASE", "PAYMENT"
            ].contains { label.contains($0) }
        }
    }

    /// 执行完整识别。错误交由任务处理，不把 OCR 故障看作可以继续的空画面。
    static func read(_ image: CGImage, resources: URL) throws -> GameEntryScene {
        let lines = try reader.read(image).compactMap { item -> Line? in
            guard let match = item.topCandidates(1).first else { return nil }
            let box = item.boundingBox
            return Line(match.string, box.midX, 1 - box.midY, confidence: match.confidence)
        }
        return classify(lines, in: image, resources: resources)
    }

    /// 只接受位于下方中央的完整提示。候选重复时放弃该帧。
    static func classify(_ lines: [Line], in image: CGImage, resources: URL) -> GameEntryScene {
        guard image.width >= 960, image.height >= 540, image.width > image.height else { return .unknown }
        if lines.contains(where: { !$0.loading && $0.requiresUser }) { return .manual }
        if lines.contains(where: \.loading) { return .unknown }
        // PlayCover 每次启动都先使用触屏。只有左上角的派蒙入口能确认已进入大世界。
        switch RedeemMenuRecognition.target(in: image, resources: resources) {
        case .openMenu: return .world
        case .openSettings: return .unknown
        case nil: break
        }

        // 官服切号、顶号弹窗的金色「进入游戏」不可代替普通的白色「点击进入」。
        if find("GameLoading/choose_enter_game", in: image, resources: resources,
                area: CGRect(x: 0.41, y: 0.50, width: 0.18, height: 0.18)) != nil { return .manual }
        let center = lines.filter { $0.confidence >= 0.3 && abs($0.point.x - 0.5) <= 0.07 }
        let lower = center.filter { (0.60...0.96).contains($0.point.y) }
        let prompts = lower.filter {
            ["点击进入", "点击进入游戏", "点击任意处进入", "点击任意处进入游戏", "点击任意位置进入游戏",
             "TAPTOBEGIN", "CLICKTOBEGIN", "TAPTOENTER", "TAPANYWHERETOBEGIN"].contains($0.label)
        }
        if let prompt = prompts.first {
            // OCR 可能将「点击进入」和后续活动名称拆开。同一行还有相邻文字时不点。
            guard prompts.count == 1, !lines.contains(where: {
                !$0.label.isEmpty && $0.point != prompt.point && abs($0.point.y - prompt.point.y) < 0.02
                    && abs($0.point.x - prompt.point.x) < 0.18
            }) else { return .unknown }
            return .enter(prompt.point)
        }

        // 只有标题或领取提示与原版图案相互印证，才认作空月祝福。商店和普通领取按钮不授权点击。
        let blessing = center.contains { ["空月祝福", "BLESSINGOFTHEWELKINMOON"].contains($0.label) }
        // 触屏版把领取动作和奖励名称放在同一行。整行匹配，避免点到活动或商店说明。
        let claims = lower.filter {
            ["点击领取今日空月祝福奖励", "点击领取", "点击任意处领取", "TAPTOCLAIM", "CLICKTOCLAIM"].contains($0.label)
        }
        if blessing || !claims.isEmpty {
            guard claims.count <= 1 else { return .unknown }
            let band = CGRect(x: 0.25, y: 0.46, width: 0.50, height: 0.51)
            guard let icon = find("GameLoading/welkin_moon_logo", in: image, resources: resources, area: band)
                ?? find("GameLoading/girl_moon", in: image, resources: resources, area: band)
            else { return .unknown }
            return .welkin(claims.first?.point ?? icon)
        }

        // 仅在原石卡片和奖励标题同时出现时识别关闭提示。流程层另行检查前一步是否已领取月卡。
        if center.contains(where: { (0.12...0.42).contains($0.point.y)
            && ["获得", "获得奖励", "获得物品", "恭喜获得", "OBTAINED", "REWARDS"].contains($0.label) }) {
            let dismiss = lower.filter {
                ["点击任意位置关闭", "点击任意处关闭", "点击空白处关闭", "点击空白区域关闭",
                 "TAPANYWHERETOCLOSE", "CLICKANYWHERETOCLOSE"].contains($0.label)
            }
            guard dismiss.count == 1, find("AutoStory/primogem", in: image, resources: resources,
                area: CGRect(x: 0.42, y: 0.33, width: 0.16, height: 0.34)) != nil else { return .unknown }
            return .reward(dismiss[0].point)
        }

        // 仅在 OCR 漏掉提示时回退到原版完整模板，避免在更长的句子里匹配「点击进入」。
        if let point = find("GameLoading/enter_game", in: image, resources: resources,
                            area: CGRect(x: 0.40, y: 0.58, width: 0.20, height: 0.4)),
           abs(point.x - 0.5) <= 0.07, (0.60...0.96).contains(point.y),
           !lines.contains(where: { abs($0.point.y - point.y) < 0.04 && abs($0.point.x - point.x) < 0.15 }) {
            return .enter(point)
        }
        return .unknown
    }

    /// 沿用兑换菜单的多尺度模板匹配。宽高比改变时按游戏短边缩放，再换算为整帧坐标。
    private static func find(_ name: String, in image: CGImage, resources: URL, area: CGRect) -> CGPoint? {
        let url = resources.appending(path: "\(name).png")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let template = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let region = area.applying(CGAffineTransform(scaleX: width, y: height)).integral
        let scale = min(width / 1920, height / 1080)
        // 文字的笔画较细，需要比月卡图案更高的采样率。
        let sampling = template.height < 40 ? 0.5 : 0.25
        guard let point = RedeemMenuRecognition.locate(template, in: image, region: region, scale: scale,
            sizes: [0.9, 1, 1.1, 1.2, 1.3, 1.4], sampling: sampling, threshold: 0.82) else { return nil }
        return CGPoint(x: point.x / width, y: point.y / height)
    }
}
