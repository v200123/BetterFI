import AppKit

/// 在原神窗口上绘制四个圆角计时器，并让鼠标事件穿过整个窗口。
@MainActor
final class SkillCooldownOverlay {
    final class Badge: NSView {
        private var textLayout: NSAttributedString?
        private var textOrigin = CGPoint.zero
        /// 轨道与前景均由当前视图绘制，不增加任何可交互窗口。
        private var track = CGRect.zero
        /// 色相按进度更新，轨道左侧为起点。
        private var progress: CGFloat = 0
        /// 用上游的 HSV 曲线标示剩余时间。
        private var progressColor: NSColor = .clear

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerCurve = .continuous
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            textLayout?.draw(at: textOrigin)
            NSColor.white.withAlphaComponent(0.21).setFill()
            let radius = track.height / 2
            NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()
            guard progress > 0 else { return }
            var filled = track
            filled.size.width *= progress
            progressColor.setFill()
            NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
        }

        func update(_ text: String, slot: SkillCooldownSlot, font: NSFont, foreground: NSColor, background: NSColor,
                    unit: CGFloat, minimumTextWidth: CGFloat, center: CGPoint, backingScale: CGFloat) {
            // 测量和绘制使用同一段文字，保留字形周围完整的标签留白。
            let layout = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: foreground])
            let textSize = layout.size()
            let width = ceil(max(74 * unit, max(minimumTextWidth, textSize.width) + 16 * unit))
            let height = ceil(max(36 * unit, textSize.height + 9 * unit))
            let badgeFrame = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
            if frame != badgeFrame { frame = badgeFrame }
            let origin = CGPoint(x: (width - textSize.width) / 2, y: (height - textSize.height) / 2 + 2 * unit)
            let bar = CGRect(x: 7 * unit, y: 3 * unit, width: width - 14 * unit, height: 3 * unit)
            if track != bar || progress != slot.progress {
                track = bar
                progress = slot.progress
                progressColor = NSColor(hue: slot.hue, saturation: 0.82, brightness: 1, alpha: 1)
                needsDisplay = true
            }
            if textLayout != layout || textOrigin != origin {
                if textLayout?.string != text { setAccessibilityValue(text) }
                textLayout = layout
                textOrigin = origin
                needsDisplay = true
            }

            let fill = background.cgColor
            let border = foreground.withAlphaComponent(0.16 * foreground.alphaComponent * background.alphaComponent).cgColor
            if layer?.backgroundColor != fill { layer?.backgroundColor = fill }
            if layer?.borderColor != border { layer?.borderColor = border }
            layer?.borderWidth = 1 / backingScale
            layer?.cornerRadius = min(9 * unit, height / 2)
        }
    }

    private let settings: SkillCooldownSettings
    /// 遮罩关闭时保留技能计时，只移除游戏上方的浮窗。
    var allowsDisplay = true {
        didSet { if !allowsDisplay { detach() } }
    }
    private var panel: NSPanel?
    private var badges: [Badge] = []

    init(settings: SkillCooldownSettings) {
        self.settings = settings
    }

    func render(slots: [SkillCooldownSlot], offsetY: Double, slotGap: Double, imageSize: CGSize, window: CGRect) {
        guard allowsDisplay, settings[.scale] > 0, let screenTop = NSScreen.screens.first?.frame.maxY,
              !settings.hideWhenZero || slots.contains(where: { $0.remaining > 0 }) else { hide(); return }
        let frame = CGRect(x: window.minX, y: screenTop - window.maxY, width: window.width, height: window.height)
        let panel = panel ?? makePanel()
        if panel.frame != frame { panel.setFrame(frame, display: false) }

        let scale = min(imageSize.width / 1920, 1)
        let pointsPerPixel = window.width / imageSize.width
        let unit = scale * pointsPerPixel * settings[.scale]
        let font = NSFont.monospacedDigitSystemFont(ofSize: 22 * unit, weight: .semibold)
        let format = FloatingPointFormatStyle<Double>.number.grouping(.never).precision(.fractionLength(1))
        let minimumTextWidth = (88.8.formatted(format) as NSString).size(withAttributes: [.font: font]).width
        // 旧设置记录的是左上角，按原版 74×36 的尺寸换算到中心，缩放时保持头像锚点不动。
        let x = window.width - (1920 - settings[.x] - 37) * scale * pointsPerPixel
        let gap = settings.slotSpacing(measured: slotGap)
        let normalText = settings.color(.textNormal)
        let normalBackground = settings.color(.backgroundNormal)
        let readyText = settings.color(.textReady)
        let readyBackground = settings.color(.backgroundReady)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, badge) in badges.enumerated() {
            let slot = slots[i]
            badge.isHidden = settings.hideWhenZero && slot.remaining <= 0
            guard !badge.isHidden else { continue }
            let y = (settings[.y] + 18 + offsetY + Double(i) * gap) * scale / imageSize.height
            badge.update(slot.displayed.formatted(format), slot: slot, font: font,
                         foreground: slot.ready ? readyText : normalText,
                         background: slot.ready ? readyBackground : normalBackground, unit: unit,
                         minimumTextWidth: minimumTextWidth, center: CGPoint(x: x, y: frame.height * (1 - y)),
                         backingScale: panel.backingScaleFactor)
        }
        CATransaction.commit()
        panel.contentView?.isHidden = false
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        panel?.contentView?.isHidden = true
    }

    /// 会话结束才移出窗口排序。短暂漏识和零冷却只更新绘制内容。
    func detach() {
        hide()
        if panel?.isVisible == true { panel?.orderOut(nil) }
    }

    private func makePanel() -> NSPanel {
        let window = DisplayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let canvas = NSView()
        badges = (0..<4).map { _ in
            let badge = Badge()
            canvas.addSubview(badge)
            return badge
        }
        window.contentView = canvas
        panel = window
        return window
    }

    /// 只承载绘制，游戏继续拥有键盘焦点。
    private final class DisplayPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}
