import AppKit
import SwiftUI

/// 两个入口共用草稿和进度，关闭应用后不保存兑换码。
@MainActor
@Observable
final class RedeemCodeSession {
    /// 与原版任务设置中的剪贴板开关对应，首次使用默认关闭。
    static let preference = "AutoRedeemCode.ClipboardListenerEnabled"
    /// 用户明确启用后，仅在切回 BetterFI 时读取剪贴板。
    var listen = UserDefaults.standard.bool(forKey: preference) {
        didSet { UserDefaults.standard.set(listen, forKey: Self.preference) }
    }
    /// 用户未单独选择时，沿用已有的剧情或拾取手柄模式。
    var controller = UserDefaults.standard.object(forKey: "AutoRedeemCode.Controller") as? Bool {
        didSet { UserDefaults.standard.set(controller, forKey: "AutoRedeemCode.Controller") }
    }
    /// 菜单键在各个仿真方案中并不统一。只提供单键，排除改变系统状态的修饰键。
    static let menuKeys = ["Esc", "Return", "Tab", "Space"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".map(String.init)
        + (1...12).map { "F\($0)" }
    /// 只保存打开派蒙菜单的方法，不保存兑换码或改写游戏设置。
    var menuChoice = UserDefaults.standard.string(forKey: "AutoRedeemCode.MenuEntry") ?? "icon" {
        didSet { UserDefaults.standard.set(menuChoice, forKey: "AutoRedeemCode.MenuEntry") }
    }
    /// 与按键宏共用物理键码表。未绑定菜单键时只使用已识别的图标。
    var menuEntry: RedeemCodeFlow.MenuEntry {
        if menuChoice == "physical" { return .physicalController }
        guard Self.menuKeys.contains(menuChoice),
              let key = KeyMacroScript.keyboardCodes[menuChoice.lowercased()] else { return .icon }
        return .keyboard(key)
    }
    /// 已提示过的剪贴板版本。
    private var lastRead: Int?
    /// 允许用户修改的本次兑换内容。
    var text = ""
    /// 仅影响公开活动列表的筛选，不更改游戏登录账号。
    var international = PlayCoverGame.running?.bundleIdentifier == "com.miHoYo.GenshinImpact"
    /// 本次任务状态。监控结束后保留汇总，便于切回查看。
    var running = false
    var progress = ""

    /// 仅在草稿为空时填入候选项。跳过私密、临时及不合适的剪贴板内容。
    func importClipboardIfEnabled(_ board: NSPasteboard = .general) -> Bool {
        guard listen, !running, text.isEmpty, lastRead != board.changeCount else { return false }
        lastRead = board.changeCount
        guard let types = board.types, !types.contains(.init("org.nspasteboard.ConcealedType")),
              !types.contains(.init("org.nspasteboard.TransientType")),
              let value = board.string(forType: .string), value.count <= 1000 else { return false }
        let codes = RedeemCodeParser.extract(value)
        guard !codes.isEmpty else { return false }
        text = codes.joined(separator: "\n")
        progress = "从剪贴板提取到 \(codes.count) 个候选码，请核对后再开始。"
        return true
    }
}

/// 输入与获取候选码都只修改草稿。只有点击开始才允许向游戏发出输入。
struct RedeemCodeDialog: View {
    /// 共享任务控制和全局手柄配置。
    let model: GameProbeModel

    /// 将操作区固定在底部，避免活动列表展开后遮住停止按钮。
    var body: some View {
        @Bindable var session = model.redemption
        let codes = RedeemCodeParser.parse(session.text)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("活动列表").fontWeight(.medium)
                Picker("活动列表", selection: $session.international) {
                    Text("国服").tag(false)
                    Text("国际服").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 148).disabled(session.running)
                Spacer()
                Text(model.redeemUsesController ? "手柄模式" : "键鼠模式").foregroundStyle(.secondary)
            }
            if model.redeemUsesController {
                HStack {
                    Picker("派蒙菜单", selection: $session.menuChoice) {
                        Text("自动点按派蒙图标").tag("icon")
                        Text("等待手柄菜单键").tag("physical")
                        Divider()
                        ForEach(RedeemCodeSession.menuKeys, id: \.self) { key in
                            Text("键盘 \(key)").tag(key)
                        }
                    }.frame(width: 245).disabled(session.running)
                    Text(session.menuChoice == "physical" ? "开始后按一次手柄菜单键。" : "有菜单键映射时可选对应键。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("原神使用简体中文。从大世界开始会自动进入设置并尝试返回，也可从空白兑换框开始。请核对当前角色和兑换码。")
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                RedeemCodeInput(text: $session.text, international: session.international)
                    .padding(.trailing, 8).disabled(session.running)
            }
            Divider()
            Text(session.progress.isEmpty ? "检查界面仅识别游戏画面。开始兑换后请让原神保持前台。" : session.progress)
                .font(.callout).lineLimit(3).frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                .textSelection(.enabled).help(session.progress)
            HStack {
                if session.running {
                    ProgressView().controlSize(.small)
                    Spacer()
                    Button("停止") { model.stopRedemption() }
                } else {
                    Button("检查界面") { model.startRedemption(checkOnly: true) }
                    Spacer()
                    Button("开始兑换（\(codes.count)）") { model.startRedemption(checkOnly: false) }
                        .buttonStyle(.borderedProminent).disabled(codes.isEmpty)
                }
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 16)
    }
}
