import AppKit
import SwiftUI

/// 在路线坐标上绘制地图、路径点和当前位置，双击可在地图上添加途径点。
struct MapRoutePlot: View {
    let workspace: MapWorkspace
    @State private var zoom: Double = 1
    @State private var showsWholeMap = false
    /// 仅保存图层的显示偏好，不修改路线文件。
    @AppStorage("mapRoute.showStatuesOfTheSeven") private var showsStatues = true
    /// 当前场景中有地图坐标的七天神像。
    @State private var statues: [MapTeleportCatalog.Destination] = []
    /// 鼠标附近的神像说明，不拦截路线点的点击与拖动。
    @State private var statueHint: String?
    /// 按屏幕物理像素请求局部图，避免 Retina 屏幕损失一半清晰度。
    @Environment(\.displayScale) private var displayScale
    /// 本视图独占地图索引和后台解码队列。
    @State private var atlas = MapRouteAtlas()
    /// 小比例尺预览和局部缺图时的底图。
    @State private var backdrop: MapRouteAtlas.Tile?
    /// 最近一次完成的局部图，平移过程中仍按其世界坐标绘制。
    @State private var detail: MapRouteAtlas.Tile?
    /// 拖动后记住视口中心，继续缩放时保持焦点。
    @State private var panCenter: CGPoint?
    /// 拖动中的暂时屏幕位移。
    @GestureState private var translation = CGSize.zero

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("全图", isOn: $showsWholeMap)
                    .toggleStyle(.checkbox)
                    .disabled(backdrop == nil)
                Toggle("七天神像", isOn: $showsStatues)
                    .toggleStyle(.checkbox)
                    .disabled(statues.isEmpty)
                    .help(statues.isEmpty ? "当前地图没有七天神像数据" : "显示本地记录的 \(statues.count) 座七天神像，悬停查看地区")
                if panCenter != nil {
                    Button("回到中心") { panCenter = nil }
                }
                Spacer()
                Button("缩小", systemImage: "minus.magnifyingglass") { zoom = max(1, zoom / 1.6) }
                Button("放大", systemImage: "plus.magnifyingglass") { zoom = min(showsWholeMap || workspace.route.points.isEmpty ? 256 : 12, zoom * 1.6) }
            }
            GeometryReader { proxy in
                let space = plotSpace(proxy.size)
                let viewport = backdrop.flatMap { _ in
                    MapRouteScene(rawValue: workspace.route.mapName).map {
                        MapRouteAtlas.Viewport(scene: $0, bounds: space.bounds, density: space.scale * displayScale)
                    }
                }
                let markers = MapStatueOverlay(statues: showsStatues ? statues : [], size: proxy.size,
                                                scale: space.scale, project: space.imagePosition)
                Canvas { context, _ in
                    // 底图和局部图使用与路线点相同的投影，切换分辨率时不改变坐标。
                    for tile in [backdrop, detail].compactMap({ $0 }) {
                        let origin = space.imagePosition(x: -tile.bounds.minX, y: -tile.bounds.minY)
                        let size = CGSize(width: tile.bounds.width * space.scale, height: tile.bounds.height * space.scale)
                        context.draw(Image(decorative: tile.image, scale: 1).interpolation(.high),
                                     in: CGRect(origin: origin, size: size))
                    }
                    // 路线编号与当前位置始终位于神像上方。
                    markers.draw(in: &context)
                    var path = Path()
                    for (index, point) in workspace.route.points.enumerated() {
                        let location = space.imagePosition(x: point.x, y: point.y)
                        if index == 0 { path.move(to: location) }
                        else { path.addLine(to: location) }
                    }
                    context.stroke(path, with: .color(.accentColor), lineWidth: 2.6)
                    for (index, point) in workspace.route.points.enumerated() {
                        let location = space.imagePosition(x: point.x, y: point.y)
                        let selected = point.id == workspace.selectedPoint
                        let rect = CGRect(x: location.x - 9, y: location.y - 9, width: 18, height: 18)
                        context.fill(Path(ellipseIn: rect), with: .color(selected ? .accentColor : Color(nsColor: .windowBackgroundColor)))
                        context.stroke(Path(ellipseIn: rect), with: .color(.accentColor), lineWidth: 1.4)
                        context.draw(Text("\(index + 1)").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(selected ? Color.white : .primary), at: location)
                    }
                    if let position = workspace.mapPosition {
                        let dot = space.imagePosition(x: position.x, y: position.y)
                        let dotRect = CGRect(x: dot.x - 4, y: dot.y - 4, width: 8, height: 8)
                        context.fill(Path(ellipseIn: dotRect), with: .color(.green))
                        context.stroke(Path(ellipseIn: dotRect), with: .color(.white), lineWidth: 1)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if showsStatues, let statueHint {
                        Text(statueHint)
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                            .padding(8)
                            .allowsHitTesting(false)
                    }
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): statueHint = markers.hint(at: point)
                    case .ended: statueHint = nil
                    }
                }
                .onChange(of: viewport) { _, _ in statueHint = nil }
                .task(id: viewport) {
                    guard let viewport else { return }
                    // 滚动、连续缩放和拖动时合并请求，取消的旧视口不能覆盖新图。
                    do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
                    let tile = await atlas.detail(viewport)
                    guard !Task.isCancelled else { return }
                    detail = tile
                }
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 5)
                    .updating($translation) { value, offset, _ in offset = value.translation }
                    .onEnded { value in
                        let base = plotSpace(proxy.size, offset: .zero)
                        panCenter = CGPoint(x: base.center.x + value.translation.width / base.scale,
                                            y: base.center.y + value.translation.height / base.scale)
                    })
                .gesture(SpatialTapGesture(count: 2).onEnded { event in
                    let point = space.gamePosition(event.location)
                    workspace.addPoint(x: point.x, y: point.y)
                }.exclusively(before: SpatialTapGesture().onEnded { event in
                    select(at: event.location, in: space)
                }))
                .accessibilityLabel("路线地图")
                .accessibilityHint("拖动查看地图，双击添加路径点。可在下方路径点表中添加或编辑坐标。")
            }
            .frame(height: 285)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .onChange(of: showsStatues) { _, _ in statueHint = nil }
        .onChange(of: showsWholeMap) { _, _ in
            zoom = 1
            panCenter = nil
        }
        .onChange(of: workspace.selectedPoint) { _, _ in panCenter = nil }
        .task(id: workspace.route.mapName) {
            statues = []
            statueHint = nil
            backdrop = nil
            detail = nil
            panCenter = nil
            zoom = 1
            showsWholeMap = false
            guard let scene = MapRouteScene(rawValue: workspace.route.mapName) else { return }
            let destinations = await Task.detached {
                (try? MapTeleportCatalog.load().statuesOfTheSeven(on: scene)) ?? []
            }.value
            guard !Task.isCancelled else { return }
            statues = destinations
            let overview = await atlas.overview(scene)
            guard !Task.isCancelled else { return }
            backdrop = overview
            showsWholeMap = workspace.route.points.isEmpty && overview != nil
        }
    }

    private func select(at location: CGPoint, in space: PlotSpace) {
        let nearest = workspace.route.points.map { point in
            let image = space.imagePosition(x: point.x, y: point.y)
            return (point.id, hypot(location.x - image.x, location.y - image.y))
        }.min { $0.1 < $1.1 }
        if let nearest, nearest.1 <= 20 { workspace.selectedPoint = nearest.0 }
    }

    private func plotSpace(_ size: CGSize, offset: CGSize? = nil) -> PlotSpace {
        let xs = workspace.route.points.map(\.x).filter(\.isFinite)
        let ys = workspace.route.points.map(\.y).filter(\.isFinite)
        let xLimits: (Double, Double)
        let yLimits: (Double, Double)
        if let backdrop, showsWholeMap || xs.isEmpty {
            xLimits = (-backdrop.bounds.maxX, -backdrop.bounds.minX)
            yLimits = (-backdrop.bounds.maxY, -backdrop.bounds.minY)
        } else {
            xLimits = (xs.min() ?? -150, xs.max() ?? 150)
            yLimits = (ys.min() ?? -150, ys.max() ?? 150)
        }
        let gameCenter = CGPoint(x: (xLimits.0 + xLimits.1) / 2, y: (yLimits.0 + yLimits.1) / 2)
        let center: CGPoint
        if let panCenter {
            center = panCenter
        } else if zoom > 1, let id = workspace.selectedPoint, let point = workspace.route.points.first(where: { $0.id == id }),
           point.x.isFinite, point.y.isFinite {
            center = CGPoint(x: point.x, y: point.y)
        } else {
            center = gameCenter
        }
        let scale = min(max(size.width - 45, 1) / max(xLimits.1 - xLimits.0, 80),
                        max(size.height - 45, 1) / max(yLimits.1 - yLimits.0, 80)) * zoom
        let delta = offset ?? translation
        let focus = CGPoint(x: center.x + delta.width / scale, y: center.y + delta.height / scale)
        return PlotSpace(size: size, center: focus, scale: scale)
    }

    /// 路线游戏坐标原点和轴向，同定位器保持一致。
    private struct PlotSpace {
        let size: CGSize
        let center: CGPoint
        let scale: Double

        /// 地图图层向右下方递增，对应游戏横纵坐标同时取反。
        var bounds: CGRect {
            CGRect(x: -center.x - size.width / (2 * scale), y: -center.y - size.height / (2 * scale),
                   width: size.width / scale, height: size.height / scale)
        }

        func imagePosition(x: Double, y: Double) -> CGPoint {
            CGPoint(x: size.width / 2 + (center.x - x) * scale, y: size.height / 2 + (center.y - y) * scale)
        }

        func gamePosition(_ position: CGPoint) -> CGPoint {
            CGPoint(x: center.x - (position.x - size.width / 2) / scale,
                    y: center.y - (position.y - size.height / 2) / scale)
        }
    }
}
