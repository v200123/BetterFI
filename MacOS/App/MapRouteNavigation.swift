import Foundation
import Observation

/// 手动导航只读路线坐标，不调用路线执行器、战斗脚本或输入接口。
@MainActor @Observable
final class MapRouteNavigation {
    /// 导航开始时冻结路线，编辑器的后续改动不会改变当前目标。
    let name: String
    /// 大地图显示原始锚点，小地图按实际落地坐标确认到达。
    let points: [MapRoutePoint]
    /// 与原位置一一对应的步行目标及传送落点。
    private let destinations: [MapRoutePoint]
    /// 下一目标的下标，等于点数时已走完。
    private(set) var index = 0
    /// 仅在两次连续定位均靠近同一目标时推进。
    @ObservationIgnored private var approachingAt: ContinuousClock.Instant?
    /// 最近一次投影所得的直线距离，只在小地图上使用。
    @ObservationIgnored private var distance: Double?
    /// 进度只反映是否到过该位置，不推断采集或战斗结果。
    var finished: Bool { index == points.count }
    /// 主窗口及小地图共用进度文案。
    var progress: String {
        guard !finished else { return "已到终点" }
        let point = points[index]
        let action = point.type == "teleport" ? "传送" : point.action == "fight" ? "战斗" : "下一点"
        return "\(action) \(index + 1)/\(points.count)"
    }

    /// 朝向点只提供镜头方向，不能当成需要走到的地点。
    init(route: MapRoute, landing: (MapRoutePoint) -> MapRoutePoint = { $0 }) throws {
        guard route.mapName == MapRouteScene.teyvat.rawValue else {
            throw MapRouteError("手动导航暂时只支持提瓦特地图。")
        }
        let path = route.points.filter { $0.type != "orientation" }
        guard !path.isEmpty else { throw MapRouteError("这条路线没有可导航的位置点。") }
        guard path.allSatisfy({ $0.x.isFinite && $0.y.isFinite && ["path", "target", "teleport"].contains($0.type) })
        else { throw MapRouteError("路线包含无效坐标或未知位置类型。") }
        name = route.name
        points = path
        destinations = path.map { $0.type == "teleport" ? landing($0) : $0 }
    }

    /// 手动切换时也清空到达计数，避免一帧沿用上一点的进度。
    func select(_ target: Int) {
        index = min(points.count, max(0, target))
        distance = nil
        approachingAt = nil
    }

    /// 只接受有效的小地图中心。按序推进，不在回环或传送处跳到更远的路段。
    func update(x: Double, y: Double, at now: ContinuousClock.Instant = .now) {
        guard !finished, x.isFinite, y.isFinite else { approachingAt = nil; return }
        let goal = destinations[index]
        let point = points[index]
        let gap = hypot(x - goal.x, y - goal.y)
        let radius: Double = point.type == "teleport" ? 12 : (point.type == "target" || point.action == "fight" ? 3 : 5)
        distance = gap
        guard gap <= radius else { approachingAt = nil; return }
        guard let since = approachingAt, now - since < .milliseconds(500) else {
            approachingAt = now
            return
        }
        guard now - since >= .milliseconds(50) else { return }
        select(index + 1)
        if !finished { distance = hypot(x - destinations[index].x, y - destinations[index].y) }
    }

    /// 保留圆外的端点，交给画布裁剪穿过视口的线段。只有传送落点会切断上一段。
    func project(in area: CGRect, mini: Bool, using project: (Double, Double) -> CGPoint?) -> RouteDrawing {
        var drawing = RouteDrawing()
        let path = mini ? destinations : points
        var previous: CGPoint?
        let visible = area.insetBy(dx: -10, dy: -10)
        for (i, point) in path.enumerated() {
            guard let unit = project(point.x, point.y), unit.x.isFinite, unit.y.isFinite,
                  abs(unit.x) < 100_000, abs(unit.y) < 100_000 else { previous = nil; continue }
            let p = CGPoint(x: area.minX + unit.x * area.width, y: area.minY + unit.y * area.height)
            if let from = previous, points[i].type != "teleport",
               max(from.x, p.x) >= visible.minX, min(from.x, p.x) <= visible.maxX,
               max(from.y, p.y) >= visible.minY, min(from.y, p.y) <= visible.maxY {
                drawing.segments.append(.init(start: from, end: p, passed: i < index))
            }
            previous = p
            // 起点固定在首个可导航位置，和随进度变化的下一点分别绘制。
            if !mini && i == 0 && area.contains(p) { drawing.start = p }
            if i == index { drawing.next = p }
            if visible.contains(p) && i > index {
                if points[i].type == "teleport" { drawing.teleports.append(p) }
                else if points[i].action == "fight" { drawing.fights.append(p) }
                else if points[i].type == "target" || i == path.count - 1 { drawing.targets.append(p) }
            }
        }
        if mini {
            drawing.caption = progress
            if let distance, distance.isFinite { drawing.caption += String(format: " · %.0f m", distance) }
        }
        return drawing
    }
}

/// 每一帧的投影快照。绘制不修改路线进度，点击区域仍由资源标记独立管理。
struct RouteDrawing {
    /// 有效路线段，两端可以同时位于视口之外。
    struct Segment {
        /// 画布坐标起点。
        let start: CGPoint
        /// 画布坐标终点。
        let end: CGPoint
        /// 已到达终点的线段使用虚线。
        let passed: Bool
    }

    /// 所有穿过当前视野的线段。
    var segments: [Segment] = []
    /// 大地图视野内的路线起点。传送时保留锚点坐标。
    var start: CGPoint?
    /// 下一点未裁剪的位置，离屏时用于计算边缘指针。
    var next: CGPoint?
    /// 普通目标或终点。
    var targets: [CGPoint] = []
    /// 战斗位置。
    var fights: [CGPoint] = []
    /// 手动传送位置。
    var teleports: [CGPoint] = []
    /// 小地图下方的距离和进度提示。
    var caption = ""
}
