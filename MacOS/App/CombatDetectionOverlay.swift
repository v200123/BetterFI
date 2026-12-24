import AppKit

/// 绘制识别框和状态文字的非激活面板，键鼠事件继续由游戏接收。
@MainActor
final class CombatDetectionOverlay {
    /// 游戏画面中的归一化识别框。
    struct Region: Decodable, Sendable {
        /// 左边缘位置。
        let x: Double
        /// 上边缘位置。
        let y: Double
        /// 相对画面宽度。
        let width: Double
        /// 相对画面高度。
        let height: Double

        /// 镜头修正瞄准的中心。
        var center: MapScreenPoint { MapScreenPoint(x: x + width / 2, y: y + height / 2) }
    }

    /// 不参与键鼠交互的识别浮窗。
    private var panel: NSPanel?
    /// 当前目标轮廓。
    private let stroke = CAShapeLayer()
    /// 可选的识别结果文字。
    private let captionLayer = CATextLayer()

    /// 将游戏画面左上角坐标换算成屏幕坐标，保持边框和目标同步。
    func show(_ region: Region, within game: CGRect, caption: String? = nil, color: NSColor = .systemGreen) {
        guard let screenTop = NSScreen.screens.first?.frame.maxY else { hide(); return }
        let frame = CGRect(x: game.minX, y: screenTop - game.maxY, width: game.width, height: game.height)
        let panel = panel ?? makePanel()
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        let box = CGRect(x: region.x * frame.width, y: (1 - region.y - region.height) * frame.height,
                         width: region.width * frame.width, height: region.height * frame.height).insetBy(dx: -2, dy: -2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stroke.path = CGPath(rect: box, transform: nil)
        stroke.strokeColor = color.cgColor
        captionLayer.isHidden = caption == nil
        if let caption {
            let font = NSFont.systemFont(ofSize: 12, weight: .medium)
            let width = min(frame.width, ceil((caption as NSString).size(withAttributes: [.font: font]).width) + 12)
            captionLayer.frame = CGRect(x: max(0, min(box.minX, frame.width - width)),
                                        y: min(box.maxY + 3, frame.height - 20), width: width, height: 19)
            captionLayer.contentsScale = panel.screen?.backingScaleFactor ?? 2
            captionLayer.string = NSAttributedString(string: caption, attributes: [.font: font, .foregroundColor: color])
        }
        CATransaction.commit()
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// 非战斗画面及任务结束时撤下浮窗。
    func hide() { panel?.orderOut(nil) }

    /// 透明浮窗跟随全屏空间且不抢占焦点。
    private func makePanel() -> NSPanel {
        let window = DrawingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let canvas = NSView()
        canvas.wantsLayer = true
        stroke.lineWidth = 2
        stroke.strokeColor = NSColor.systemGreen.cgColor
        stroke.fillColor = nil
        canvas.layer?.addSublayer(stroke)
        captionLayer.alignmentMode = .center
        captionLayer.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
        captionLayer.cornerRadius = 3
        canvas.layer?.addSublayer(captionLayer)
        window.contentView = canvas
        panel = window
        return window
    }

    /// 禁止识别框成为输入目标。
    private final class DrawingPanel: NSPanel {
        /// 不接收键盘输入。
        override var canBecomeKey: Bool { false }
        /// 不作为应用主窗口。
        override var canBecomeMain: Bool { false }
    }
}
