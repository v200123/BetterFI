import AppKit

/// 原神左下角的只读遮罩，显示当前任务和最近两条日志。窗口跟踪由截图会话负责。
@MainActor
final class GameStatusOverlay {
    /// 浮窗不参与应用的主窗口切换，也不接受键盘焦点。
    private final class DisplayPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    /// 行高和上下留白使用 AppKit 逻辑点，跨 Retina 和普通显示器保持可读。
    private static let rowHeight: CGFloat = 20
    /// 文本与面板上下边缘之间的间隔。
    private static let padding: CGFloat = 6
    /// 首次有内容才创建面板，切出游戏时保留以便复用。
    private var panel: DisplayPanel?
    /// 第一项固定为状态，其余两项为日志，切换显示设置无需重建视图。
    private var labels: [NSTextField] = []

    /// 将 CGWindow 的左上坐标转换为 AppKit 坐标，保留副屏的负坐标。
    static func frame(in bounds: CGRect, screenTop: CGFloat, rows: Int) -> CGRect {
        guard rows > 0, !bounds.isEmpty, !bounds.isInfinite,
              bounds.minX.isFinite, bounds.maxY.isFinite, screenTop.isFinite else { return .zero }
        let height = CGFloat(min(rows, 3)) * rowHeight + padding * 2
        let inset = max(10, (bounds.width * 0.012).rounded())
        // 预留底部手柄操作提示的位置，限制宽度以免盖住中央对白。
        let bottom = max(40, (bounds.height * 0.10).rounded())
        let width = min(440, max(248, bounds.width * 0.28), bounds.width - inset * 2).rounded(.down)
        guard width >= 120, bounds.height >= bottom + height + padding else { return .zero }
        return CGRect(x: (bounds.minX + inset).rounded(), y: (screenTop - bounds.maxY + bottom).rounded(),
                      width: width, height: height)
    }

    /// 日志按时间从旧到新排列。只更新变化的标签和位置，避免反复排序抢占其它浮窗。
    func render(status: String?, logs: [String], bounds: CGRect) {
        guard let screenTop = NSScreen.screens.first?.frame.maxY,
              let window = preparePanel(status: status, logs: logs, bounds: bounds, screenTop: screenTop)
        else { hide(); return }
        if !window.isVisible { window.orderFrontRegardless() }
    }

    /// 构建布局与窗口排序分离，定位完成后才允许显示。
    func preparePanel(status: String?, logs: [String], bounds: CGRect, screenTop: CGFloat) -> NSPanel? {
        let heading = status?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let recent = logs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.suffix(2)
        let rows = (heading.isEmpty ? 0 : 1) + recent.count
        let target = Self.frame(in: bounds, screenTop: screenTop, rows: rows)
        guard !target.isEmpty else { return nil }
        let window = panel ?? makePanel()
        if window.frame != target { window.setFrame(target, display: false) }

        // 状态或日志单独开启时不为隐藏的行保留空白。
        let lines = [heading] + recent
        var top = target.height - Self.padding
        for (index, label) in labels.enumerated() {
            guard index < lines.count, !lines[index].isEmpty else {
                if !label.isHidden { label.isHidden = true }
                continue
            }
            top -= Self.rowHeight
            let rect = CGRect(x: 10, y: top + 1, width: target.width - 20, height: Self.rowHeight - 2)
            if label.frame != rect { label.frame = rect }
            if label.stringValue != lines[index] { label.stringValue = lines[index] }
            if label.isHidden { label.isHidden = false }
        }
        return window
    }

    /// 停止截图或游戏不可见时立即移出窗口排序。
    func hide() {
        if panel?.isVisible == true { panel?.orderOut(nil) }
    }

    /// 透明非激活面板允许全屏空间显示，鼠标操作直接交给下方游戏。
    private func makePanel() -> DisplayPanel {
        let window = DisplayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: true)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let canvas = NSView()
        canvas.wantsLayer = true
        canvas.layer?.backgroundColor = NSColor(srgbRed: 0.05, green: 0.07, blue: 0.11, alpha: 0.78).cgColor
        canvas.layer?.cornerRadius = 9
        canvas.layer?.cornerCurve = .continuous
        labels = (0..<3).map { index in
            let label = NSTextField(labelWithString: "")
            label.font = .monospacedDigitSystemFont(ofSize: index == 0 ? 13 : 12, weight: index == 0 ? .semibold : .regular)
            label.textColor = index == 0 ? NSColor(srgbRed: 0.56, green: 0.92, blue: 0.87, alpha: 1) : .white
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            canvas.addSubview(label)
            return label
        }
        window.contentView = canvas
        panel = window
        return window
    }
}
