import AppKit

/// 绘制已定位的点位，只有按住 Option 时才处理大地图标点上的鼠标事件。
@MainActor
final class MapMaskCanvas: NSView {
    struct Marker: Equatable {
        let id: Int
        let location: CGPoint
        let size: CGFloat
        let icon: NSImage?
        let tint: NSColor

        /// 按顺序比较可见图标。异步载入的新图标也必须触发一次重绘。
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id && lhs.location == rhs.location && lhs.size == rhs.size
                && lhs.icon === rhs.icon && lhs.tint == rhs.tint
        }

        /// 与实际绘制的圆共用中心和大小，排除外沿的一点描边。
        var hitCircle: MapMaskProjection.HitCircle {
            .init(center: location, radius: size / 2 - 1)
        }
    }

    var markers: [Marker] = [] { didSet { if markers != oldValue { invalidateMap(mapArea) } } }
    /// 只读导航不创建鼠标热区。
    var route: RouteDrawing? {
        didSet {
            guard !sameDrawing(route, oldValue) else { return }
            invalidateMap(mapArea, caption: route?.caption != oldValue?.caption)
        }
    }
    var isMiniMap = false { didSet { if isMiniMap != oldValue { needsDisplay = true } } }
    /// 锁定朝北的小地图边缘方位。
    var compassArea: CGRect? {
        didSet {
            guard compassArea != oldValue else { return }
            // 方位锚点可能与当前圆框不同，开关方位还会改变路线说明的位置。
            invalidateMap(oldValue)
            invalidateMap(compassArea)
            if route != nil { invalidateMap(mapArea, caption: true) }
        }
    }
    /// 主播相对玩家的偏移，以小地图直径为单位，向右、向下为正。
    var guideOffset: CGPoint? { didSet { if guideOffset != oldValue { invalidateMap(mapArea) } } }
    /// 实际游戏画面中的地图范围，边缘图标不会盖住标题栏。
    var mapArea: CGRect? {
        didSet {
            guard mapArea != oldValue else { return }
            // 只显示已锁定的方位时，圆框检测的轻微波动不会改变任何像素。
            guard route != nil || !markers.isEmpty || guideOffset != nil else { return }
            invalidateMap(oldValue, caption: route != nil)
            invalidateMap(mapArea, caption: route != nil)
        }
    }
    /// 第一个候选是实际点击的图标，其余为被遮挡的可选点位。
    var onMarker: (([Marker], Bool) -> Void)?
    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 静止帧仍会更新导航进度，比较实际绘制内容，避免漏掉跳点、距离或虚实线变化。
    private func sameDrawing(_ a: RouteDrawing?, _ b: RouteDrawing?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.caption == b.caption && a.start == b.start && a.next == b.next && a.targets == b.targets
            && a.fights == b.fights && a.teleports == b.teleports
            && a.segments.elementsEqual(b.segments) {
                $0.start == $1.start && $0.end == $1.end && $0.passed == $1.passed
            }
    }

    /// 大地图仍按整窗刷新。小地图为圆外方位字及阴影留边，进度条变化时覆盖旧文字的完整宽度。
    private func invalidateMap(_ area: CGRect?, caption: Bool = false) {
        guard isMiniMap else { needsDisplay = true; return }
        guard let area else { return }
        setNeedsDisplay(area.insetBy(dx: -40, dy: -40).integral)
        if caption {
            setNeedsDisplay(CGRect(x: bounds.minX, y: floor(area.maxY), width: bounds.width, height: 64))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSGraphicsContext.saveGraphicsState()
        if let mapArea {
            let clip = isMiniMap ? NSBezierPath(ovalIn: mapArea) : NSBezierPath(rect: mapArea)
            clip.addClip()
            route?.drawLines(in: mapArea, mini: isMiniMap)
        }
        for marker in markers {
            let side = marker.size
            let box = CGRect(x: marker.location.x - side / 2, y: marker.location.y - side / 2, width: side, height: side)
            guard dirtyRect.intersects(box) else { continue }
            let background = NSBezierPath(ovalIn: box)
            if let icon = marker.icon {
                NSColor.black.withAlphaComponent(0.72).setFill()
                background.fill()
                icon.draw(in: box.insetBy(dx: side / 8, dy: side / 8), from: .zero,
                          operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                marker.tint.setFill()
                background.fill()
            }
            NSColor.white.withAlphaComponent(0.9).setStroke()
            background.lineWidth = 1
            background.stroke()
        }
        if let mapArea { route?.drawGoals(in: mapArea, mini: isMiniMap) }
        NSGraphicsContext.restoreGraphicsState()

        // 方位字贴在圆周外侧，不能沿用资源图标的圆形裁剪。
        guard isMiniMap, let mapArea, !mapArea.isEmpty else { return }
        route?.drawCaption(in: mapArea, compass: compassArea != nil, bounds: bounds)
        if let compassArea { drawCompass(in: compassArea) }
        if let guideOffset { drawGuide(guideOffset, in: mapArea, diameter: min(mapArea.width, mapArea.height)) }
    }

    /// 用细阴影分隔浅色地形和文字，北方用红色突出。
    private func drawCompass(in area: CGRect) {
        let font = NSFont.systemFont(ofSize: min(20, max(11, (area.width * 0.095).rounded())), weight: .bold)
        // 固定字号和文字落点，避免细小的分数坐标改变字形抗锯齿。
        let scale = window?.backingScaleFactor ?? 1
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.95)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = CGSize(width: 0, height: -0.5)
        let gap = font.pointSize * 0.55
        let labels: [(String, CGFloat, CGFloat)] = [
            ("北", area.midX, area.minY - gap), ("南", area.midX, area.maxY + gap),
            ("西", area.minX - gap, area.midY), ("东", area.maxX + gap, area.midY)
        ]
        for (text, x, y) in labels {
            let color = text == "北" ? NSColor(srgbRed: 1, green: 0.28, blue: 0.28, alpha: 1) : .white
            let label = NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: color, .shadow: shadow
            ])
            let size = label.size()
            label.draw(at: CGPoint(x: max(0, ((x - size.width / 2) * scale).rounded() / scale),
                                   y: max(0, ((y - size.height / 2) * scale).rounded() / scale)))
        }
    }

    /// 圆内标出主播位置，超出视野时只在圆周内沿指示方向。
    private func drawGuide(_ offset: CGPoint, in area: CGRect, diameter: CGFloat) {
        let distance = hypot(offset.x, offset.y)
        guard distance.isFinite else { return }
        let size = min(9, max(4, diameter * 0.04))
        let path: NSBezierPath
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if distance > 0.5 {
            // 三角形的尖端沿玩家到主播的连线，底边垂直于连线。
            let dx = offset.x / distance, dy = offset.y / distance
            let radius = diameter / 2 - 3
            let tip = CGPoint(x: area.midX + radius * dx, y: area.midY + radius * dy)
            let base = CGPoint(x: tip.x - 2 * size * dx, y: tip.y - 2 * size * dy)
            path = NSBezierPath()
            path.move(to: tip)
            path.line(to: CGPoint(x: base.x - size * dy, y: base.y + size * dx))
            path.line(to: CGPoint(x: base.x + size * dy, y: base.y - size * dx))
            path.close()
        } else {
            // 两人重合时放大空心圆，并始终留出中心的玩家箭头。
            let player = diameter * 0.045
            let clip = NSBezierPath(rect: bounds)
            clip.appendOval(in: CGRect(x: area.midX - player, y: area.midY - player,
                                      width: 2 * player, height: 2 * player))
            clip.windingRule = .evenOdd
            clip.addClip()
            let radius = size + max(0, player - distance * diameter)
            // 留出描边宽度，避免边界上的圆环压住方位字。
            let limit = max(0, diameter / 2 - radius - 2)
            let scale = distance > 0 ? min(diameter, limit / distance) : 0
            path = NSBezierPath(ovalIn: CGRect(x: area.midX + offset.x * scale - radius,
                                               y: area.midY + offset.y * scale - radius,
                                               width: 2 * radius, height: 2 * radius))
        }
        // 深色衬边让粉色标记在雪地和浅色道路上也能辨认。
        path.lineJoinStyle = .round
        path.lineWidth = 4
        NSColor.black.withAlphaComponent(0.75).setStroke()
        path.stroke()
        path.lineWidth = 2.4
        NSColor(srgbRed: 1, green: 0.28, blue: 0.65, alpha: 1).setStroke()
        path.stroke()
    }

    /// 按绘制的反序查找，最上层图标优先。
    func marker(at point: CGPoint) -> Marker? {
        guard mapArea?.contains(point) != false else { return nil }
        return markers.reversed().first { $0.hitCircle.contains(point) }
    }

    override func mouseDown(with event: NSEvent) { handle(event, hide: false) }
    override func rightMouseDown(with event: NSEvent) { handle(event, hide: true) }

    private func handle(_ event: NSEvent, hide: Bool) {
        guard !isMiniMap, event.modifierFlags.contains(.option),
              let hit = marker(at: convert(event.locationInWindow, from: nil)) else { return }
        // 只与命中的图标比较，避免把一串相邻标记都加入菜单。
        let others = markers.reversed().filter { $0.id != hit.id && hit.hitCircle.overlaps($0.hitCircle) }
        onMarker?([hit] + others, hide)
    }
}
