import AppKit
import SwiftUI

/// 透明浮窗跟随独立游戏窗口。小地图和普通鼠标操作始终穿透。
@MainActor
final class MapMaskOverlay {
    /// 覆盖跟踪中偶发丢帧和下一次识别的时间，同时限制旧点位在移动中的保留时间。
    private static let movingMiniMapLifetime: Duration = .milliseconds(350)
    private let model: MapMaskModel
    /// 总开关只控制绘制，关闭时同时撤下点位详情和鼠标热区。
    var allowsDisplay = true {
        didSet { if !allowsDisplay { hide() } }
    }
    private let canvas = MapMaskCanvas()
    /// 方位锚点只接受通过时效和前台检查的画面，独立于点位与视频投影。
    private var compassAnchor = MapMaskProjection.CompassAnchor()
    private var panel: NSPanel?
    private var detailPanel: NSPanel?
    private var detailPointID: Int?
    private var monitor: Task<Void, Never>?
    private var lastDetailAnchor: CGPoint?
    private var targetBounds: CGRect?
    private var visibleUntil: ContinuousClock.Instant?
    private var isCurrentCapture: (@MainActor () -> Bool)?
    /// 当前主播标记对应的视频源，换源后立即撤下旧位置。
    private var guideRevision: UInt64?

    init(model: MapMaskModel) {
        self.model = model
        canvas.onMarker = { [weak self] hits, hide in
            guard let self, let anchor = hits.first else { return }
            if hits.count > 1 {
                showSelection(hits, anchor: anchor, hide: hide)
            } else {
                select(anchor.id, hide: hide)
            }
        }
    }

    @discardableResult
    func render(area: CGRect, isMiniMap: Bool, app: NSRunningApplication, windowID: CGWindowID, windowBounds: CGRect,
                stableFrame: Bool = false, projectAvailable: Bool = true, compass: Bool = false, guideOffset: CGPoint? = nil,
                isCurrent: @escaping @MainActor () -> Bool,
                project: (Double, Double) -> CGPoint?) -> Int {
        guard allowsDisplay, model.hasOverlay, PlayCoverGame.isForeground(app),
              let screenTop = NSScreen.screens.first?.frame.maxY else { hide(); return 0 }
        let windowFrame = CGRect(x: windowBounds.minX, y: screenTop - windowBounds.maxY,
                                 width: windowBounds.width, height: windowBounds.height)
        let drawingArea = CGRect(x: area.minX * windowFrame.width, y: area.minY * windowFrame.height,
                                 width: area.width * windowFrame.width, height: area.height * windowFrame.height)
        let waypointSize: CGFloat = isMiniMap ? 12 : 24
        let palette: [NSColor] = [.systemTeal, .systemOrange, .systemPurple, .systemBlue, .systemGreen, .systemPink]
        var cells = Set<Int>()
        var markers: [MapMaskCanvas.Marker] = []
        let columns = Int(windowFrame.width / waypointSize) + 2
        // 小地图的资源点、方位和主播位置互相独立，大小地图都能单独显示导航。
        let route = isMiniMap && projectAvailable == false ? nil : model.navigation?.project(in: drawingArea, mini: isMiniMap, using: project)
        // 只有圆框、没有地形投影时不扫描全图点位。同一帧只读一次可观察模型的几个集合。
        let points = model.enabled && (!isMiniMap || (model.miniMapEnabled && projectAvailable)) ? model.points : []
        let hidden = model.hidden
        let corrections = model.waypointCorrections
        let icons = model.icons
        for point in points where !hidden.contains(point.id) {
            let correction = corrections[point.id]
            guard let projected = project(correction?.x ?? point.x, correction?.y ?? point.y) else { continue }
            // 绝大多数点位离小地图很远，先用外接方框排除，再按原有圆形边界精确裁剪。
            if isMiniMap && (abs(projected.x - 0.5) > 0.5 || abs(projected.y - 0.5) > 0.5) { continue }
            let waypoint = point.labelId == MapMaskAPI.Point.waypointLabelID
            // 采集物可能密集分布，保留每个中心，小地图用更小的圆点露出相邻位置。
            let size: CGFloat = waypoint ? waypointSize : (isMiniMap ? 5 : 12)
            guard let location = MapMaskProjection.location(projected, in: drawingArea, circle: isMiniMap, size: size) else { continue }
            // 小地图仍按格去重，大地图保留被遮挡的锚点供点选。
            if waypoint && isMiniMap {
                let cell = Int(location.y / waypointSize) * columns + Int(location.x / waypointSize)
                guard cells.insert(cell).inserted else { continue }
            }
            let icon = waypoint || !isMiniMap ? icons[point.labelId] : nil
            let color = palette[abs(point.labelId % palette.count)]
            markers.append(.init(id: point.id, location: location, size: size, icon: icon, tint: color))
        }
        let showCompass = isMiniMap && compass
        let guide = isMiniMap ? guideOffset : nil
        guard route != nil || !markers.isEmpty || showCompass || guide != nil else { hide(); return 0 }

        if let detailPointID {
            let next = markers.first { $0.id == detailPointID }?.location
            let shifted = lastDetailAnchor.flatMap { last in
                next.map { hypot($0.x - last.x, $0.y - last.y) > 10 }
            } ?? false
            if isMiniMap || targetBounds != windowBounds || next == nil || shifted {
                closeDetail()
            }
        }
        let window = panel ?? makeOverlay()
        if window.frame != windowFrame { window.setFrame(windowFrame, display: false) }
        targetBounds = windowBounds
        isCurrentCapture = isCurrent
        canvas.isMiniMap = isMiniMap
        canvas.mapArea = drawingArea
        canvas.route = route
        if showCompass {
            canvas.compassArea = compassAnchor.update(drawingArea, in: windowFrame.size)
        } else {
            resetCompass()
        }
        canvas.guideOffset = guide
        guideRevision = guide == nil ? nil : model.guideSource.revision
        canvas.markers = markers
        let lifetime: Duration = switch (isMiniMap, stableFrame) {
        case (true, true): .milliseconds(400)
        case (true, false): Self.movingMiniMapLifetime
        case (false, _): .milliseconds(800)
        }
        visibleUntil = .now + lifetime
        if !window.isVisible { window.orderFrontRegardless() }
        startMonitor(app: app, windowID: windowID)
        updateMouseState()
        return markers.count
    }

    func hide() {
        guard monitor != nil || panel?.isVisible == true else { return }
        monitor?.cancel()
        monitor = nil
        closeDetail()
        panel?.orderOut(nil)
        panel?.ignoresMouseEvents = true
        canvas.markers = []
        canvas.route = nil
        resetCompass()
        canvas.guideOffset = nil
        guideRevision = nil
        targetBounds = nil
        visibleUntil = nil
        isCurrentCapture = nil
    }

    /// 画面开始变化后，静止帧的定位只保留到下一次正常更新窗口。
    func noteNewFrame() {
        guard canvas.isMiniMap, let visibleUntil else { return }
        self.visibleUntil = min(visibleUntil, .now + Self.movingMiniMapLifetime)
    }

    /// 小地图短暂失去匹配时沿用上一帧的资源点和方位，主播位置必须由新帧确认。
    func missedRecognition() {
        guard canvas.isMiniMap, canvas.route != nil || compassAnchor.isTracking || !canvas.markers.isEmpty else { hide(); return }
        canvas.guideOffset = nil
        guideRevision = nil
    }

    private func makeOverlay() -> NSPanel {
        let window = makePanel()
        window.contentView = canvas
        window.ignoresMouseEvents = true
        panel = window
        return window
    }

    private func makePanel() -> NSPanel {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isMovable = false
        window.animationBehavior = .none
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return window
    }

    /// 切换场景、隐藏浮窗或关闭方位时丢弃旧的圆框和待确认样本。
    private func resetCompass() {
        guard compassAnchor.isTracking else { return }
        compassAnchor = .init()
        canvas.compassArea = nil
    }

    /// 识别间隔内也响应各项开关，只清掉失效的内容，保留其余图层。
    private func refreshMiniMapVisibility() -> Bool {
        guard canvas.isMiniMap else { return true }
        if !canvas.markers.isEmpty, !model.miniMapEnabled { canvas.markers = [] }
        if !model.compassEnabled { resetCompass() }
        if let guideRevision, !model.guideEnabled || model.guideSource.revision != guideRevision {
            canvas.guideOffset = nil
            self.guideRevision = nil
        }
        return canvas.route != nil || !canvas.markers.isEmpty || compassAnchor.isTracking || canvas.guideOffset != nil
    }

    private func startMonitor(app: NSRunningApplication, windowID: CGWindowID) {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, model.hasOverlay, refreshMiniMapVisibility(),
                      let visibleUntil, ContinuousClock.now < visibleUntil,
                      isCurrentCapture?() == true,
                      PlayCoverGame.isForeground(app),
                      PlayCoverGame.windowBounds(windowID, processID: app.processIdentifier, requireOnscreen: true) == targetBounds else {
                    self?.hide()
                    return
                }
                updateMouseState()
                do { try await Task.sleep(for: .milliseconds(45)) }
                catch { return }
            }
        }
    }

    private func updateMouseState() {
        guard let panel, panel.isVisible, !canvas.isMiniMap,
              NSEvent.modifierFlags.contains(.option) else {
            panel?.ignoresMouseEvents = true
            return
        }
        let cursor = panel.convertPoint(fromScreen: NSEvent.mouseLocation)
        panel.ignoresMouseEvents = canvas.marker(at: canvas.convert(cursor, from: nil)) == nil
    }

    /// 展开与游戏同一空间的非激活浮窗，选择时无需继续按住 Option。
    private func showSelection(_ hits: [MapMaskCanvas.Marker], anchor: MapMaskCanvas.Marker, hide: Bool) {
        let choices = hits.map { marker in
            let point = model.points.first { $0.id == marker.id }
            let name = point.flatMap { model.labels[$0.labelId]?.name } ?? "地图点位"
            return MapMaskPointPicker.Choice(id: marker.id, name: name)
        }
        let picker = MapMaskPointPicker(choices: choices, hide: hide, choose: { [weak self] id in
            self?.closeDetail()
            self?.select(id, hide: hide)
        }, close: { [weak self] in self?.closeDetail() })
        showPanel(at: anchor, content: NSHostingView(rootView: picker), height: min(320, 64 + 36 * CGFloat(hits.count)))
    }

    /// 菜单打开后点位可能已被刷新，操作前重新取当前画面中的图标。
    private func select(_ id: Int, hide: Bool) {
        guard let marker = canvas.markers.first(where: { $0.id == id }) else { return }
        if hide {
            model.hide(id)
            canvas.markers.removeAll { $0.id == id }
            if detailPointID == id { closeDetail() }
            return
        }
        if detailPointID == id { closeDetail(); return }
        guard let point = model.points.first(where: { $0.id == id }) else { return }
        let detail = MapMaskPointDetailView(
            model: model, id: id, name: model.labels[point.labelId]?.name ?? "地图点位",
            close: { [weak self] in self?.closeDetail() }
        )
        showPanel(at: marker, content: NSHostingView(rootView: detail), height: 280)
    }

    /// 菜单和详情共用位置跟踪，地图移动、关闭或切到小地图时一起失效。
    private func showPanel(at marker: MapMaskCanvas.Marker, content: NSView, height: CGFloat) {
        guard allowsDisplay, let panel, panel.isVisible else { return }
        closeDetail()
        let window = makePanel()
        window.level = .popUpMenu
        window.hasShadow = true
        let location = marker.location
        let size = CGSize(width: min(320, panel.frame.width), height: min(height, panel.frame.height))
        let base = panel.frame
        let frame = CGRect(x: min(max(base.minX + location.x + 16, base.minX), base.maxX - size.width),
                           y: min(max(base.maxY - location.y - size.height / 2, base.minY), base.maxY - size.height),
                           width: size.width, height: size.height)
        window.contentView = content
        window.setFrame(frame, display: false)
        detailPointID = marker.id
        lastDetailAnchor = location
        detailPanel = window
        window.orderFrontRegardless()
    }

    private func closeDetail() {
        detailPanel?.orderOut(nil)
        detailPanel = nil
        detailPointID = nil
        lastDetailAnchor = nil
    }
}
