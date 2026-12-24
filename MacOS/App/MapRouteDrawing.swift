import AppKit

/// 路线和目标复用地图遮罩窗口，由调用方应用圆形或矩形裁剪。
@MainActor
extension RouteDrawing {
    /// 在标点下绘制路线，暗色轮廓在雪地上保持对比度。
    func drawLines(in area: CGRect, mini: Bool) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if mini { reservePlayer(in: area) }
        for past in [true, false] {
            let lines = NSBezierPath()
            for segment in segments where segment.passed == past {
                lines.move(to: segment.start)
                lines.line(to: segment.end)
            }
            guard !lines.isEmpty else { continue }
            lines.lineCapStyle = .round
            if past { lines.setLineDash([4, 5], count: 2, phase: 0) }
            let width: CGFloat = mini ? 2.3 : 3.0
            lines.lineWidth = width + 2
            NSColor.black.withAlphaComponent(past ? 0.38 : 0.75).setStroke()
            lines.stroke()
            lines.lineWidth = width
            (past ? NSColor(white: 0.92, alpha: 0.75) : NSColor(srgbRed: 0.1, green: 0.94, blue: 1, alpha: 1)).setStroke()
            lines.stroke()
        }
    }

    /// 小地图中心留空，使玩家箭头在经过路线和目标时仍然清晰可见。
    private func reservePlayer(in area: CGRect) {
        let radius = min(area.width, area.height) * 0.049
        let mask = NSBezierPath(rect: area)
        mask.appendOval(in: CGRect(x: area.midX - radius, y: area.midY - radius, width: radius * 2, height: radius * 2))
        mask.windingRule = .evenOdd
        mask.addClip()
    }

    /// 绘制路线标记。远处的下一点以黄色三角标出方向。
    func drawGoals(in area: CGRect, mini: Bool) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if mini { reservePlayer(in: area) }
        let side: CGFloat = mini ? 6 : 10
        for (points, color) in [(targets, NSColor.systemGreen), (fights, .systemOrange), (teleports, .white)] {
            for point in points {
                let bounds = CGRect(x: point.x - side/2, y: point.y - side/2, width: side, height: side)
                let dot = NSBezierPath(ovalIn: bounds)
                color.setFill()
                dot.fill()
                NSColor.black.withAlphaComponent(0.85).setStroke()
                dot.lineWidth = 1.3
                dot.stroke()
            }
        }
        // 起点与下一点重合时保留黄色圆心，走完路线后仍能看到起点。
        if let start { drawStart(at: start, in: area) }
        guard let next else { return }
        let dx = next.x - area.midX, dy = next.y - area.midY
        let length = hypot(dx, dy)
        let radius = min(area.width, area.height) / 2
        let target: NSBezierPath
        if mini && length > max(0, radius - 7) {
            let x = dx / length, y = dy / length
            let tip = CGPoint(x: area.midX + x * (radius - 3), y: area.midY + y * (radius - 3))
            let base = CGPoint(x: tip.x - x * 12, y: tip.y - y * 12)
            target = NSBezierPath()
            target.move(to: tip)
            target.line(to: CGPoint(x: base.x - y * 6, y: base.y + x * 6))
            target.line(to: CGPoint(x: base.x + y * 6, y: base.y - x * 6))
            target.close()
        } else {
            let r: CGFloat = mini ? 5.2 : 8
            target = NSBezierPath(ovalIn: CGRect(x: next.x - r, y: next.y - r, width: r * 2, height: r * 2))
        }
        target.lineJoinStyle = .round
        target.lineWidth = 2
        NSColor(srgbRed: 1, green: 0.84, blue: 0.12, alpha: 1).setFill()
        target.fill()
        NSColor.black.withAlphaComponent(0.9).setStroke()
        target.stroke()
    }

    /// 用空心圆标出准确位置，露出中心的传送锚点和导航标记。
    private func drawStart(at point: CGPoint, in area: CGRect) {
        let purple = NSColor(srgbRed: 0.39, green: 0.18, blue: 0.77, alpha: 1)
        let radius: CGFloat = 15
        let ring = NSBezierPath(ovalIn: CGRect(x: point.x - radius, y: point.y - radius,
                                               width: 2 * radius, height: 2 * radius))
        NSColor.white.setStroke()
        ring.lineWidth = 5
        ring.stroke()
        purple.setStroke()
        ring.lineWidth = 2.5
        ring.stroke()

        // 优先贴在圆环上方，靠近地图边缘时换到能避开黄色下一点的一侧。
        let label = NSAttributedString(string: "起点", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.white
        ])
        let size = label.size()
        let width = size.width + 16, height = size.height + 6
        let visible = area.insetBy(dx: 2, dy: 2)
        let x = min(max(visible.minX, point.x - width / 2), visible.maxX - width)
        let y = min(max(visible.minY, point.y - height / 2), visible.maxY - height)
        let boxes = [
            CGRect(x: x, y: point.y - radius - height, width: width, height: height),
            CGRect(x: x, y: point.y + radius, width: width, height: height),
            CGRect(x: point.x + radius, y: y, width: width, height: height),
            CGRect(x: point.x - radius - width, y: y, width: width, height: height)
        ].filter { visible.contains($0) }
        guard let box = boxes.first(where: { rect in
            guard let next else { return true }
            return !rect.insetBy(dx: -10, dy: -10).contains(next)
        }) ?? boxes.first else { return }
        let badge = NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7)
        purple.setFill()
        badge.fill()
        NSColor.white.setStroke()
        badge.lineWidth = 1.5
        badge.stroke()
        label.draw(at: CGPoint(x: box.minX + 8, y: box.minY + 3))
    }

    /// 提示紧贴小地图下方，避开可选的南方标记。
    func drawCaption(in area: CGRect, compass: Bool, bounds: CGRect) {
        guard !caption.isEmpty else { return }
        let text = NSAttributedString(string: caption, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white
        ])
        let size = text.size()
        let x = max(2, min(bounds.maxX - size.width - 18, area.midX - size.width / 2 - 8))
        let box = CGRect(x: x.rounded(), y: (area.maxY + (compass ? 27 : 5)).rounded(),
                         width: size.width + 16, height: size.height + 7)
        NSColor(white: 0.06, alpha: 0.82).setFill()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        text.draw(at: CGPoint(x: box.minX + 8, y: box.minY + 3))
    }
}
