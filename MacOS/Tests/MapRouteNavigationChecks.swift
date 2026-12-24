import Foundation

/// 隔离检查手动路线的进度、投影和传送断线，无需启动游戏或主程序。
@main @MainActor
enum MapRouteNavigationChecks {
    /// 构造两段回折路线，覆盖经过、目标、传送和无位移的朝向点。
    static func main() throws {
        let area = CGRect(x: 20, y: 40, width: 200, height: 200)
        let mini = MapMaskProjection.MiniViewport(center: .init(x: 0, y: 0), halfWidth: .init(x: -100, y: 0),
                                                  area: .init(x: 0, y: 0, width: 1, height: 1))
        var route = MapRoute()
        route.points = [
            .init(x: 110, y: 0), .init(x: -110, y: 0, type: "target"),
            .init(x: -50, y: 1, type: "orientation"), .init(x: 50, y: 20, type: "teleport"),
            .init(x: 10, y: 5, type: "target")
        ]
        let nav = try MapRouteNavigation(route: route) { _ in .init(x: 30, y: 20) }
        precondition(nav.points.count == 4 && nav.index == 0)
        let drawing = nav.project(in: area, mini: true, using: mini.project)
        precondition(drawing.next == CGPoint(x: 10, y: 140) || abs(drawing.next!.x - 10) < 0.001)
        precondition(drawing.segments.count == 2 && drawing.segments.first!.end.x > area.maxX)
        precondition(drawing.teleports.first == CGPoint(x: 90, y: 120))
        // 大地图浏览保持进度，传送标记显示锚点本身而不是落地点。
        let full = nav.project(in: area, mini: false, using: mini.project)
        precondition(nav.index == 0 && full.teleports.first == CGPoint(x: 70, y: 120))
        // 起点中心在视口外时不标记可见的后续点，缩小地图后按新比例投影。
        precondition(full.start == nil)
        let wide = MapMaskProjection.MiniViewport(center: mini.center, halfWidth: .init(x: -200, y: 0), area: mini.area)
        precondition(nav.project(in: area, mini: false, using: wide.project).start == CGPoint(x: 65, y: 140))
        let now = ContinuousClock.now
        nav.update(x: 110, y: 0, at: now)
        nav.update(x: 110, y: 0, at: now + .seconds(2))
        precondition(nav.index == 0)
        nav.update(x: 110, y: 0, at: now + .milliseconds(2100))
        precondition(nav.index == 1)
        // 出现在后续路段不能跳过未到达的目标。
        nav.update(x: 10, y: 5, at: now + .milliseconds(2200))
        nav.update(x: 10, y: 5, at: now + .milliseconds(2300))
        precondition(nav.index == 1)
        nav.select(2)
        let segments = nav.project(in: area, mini: true, using: mini.project).segments
        precondition(segments.first!.passed && !segments.last!.passed)
        nav.update(x: 30, y: 20, at: now + .milliseconds(2400))
        nav.update(x: 30, y: 20, at: now + .milliseconds(2500))
        precondition(nav.index == 3)
        nav.select(20)
        precondition(nav.finished && nav.project(in: area, mini: true, using: mini.project).next == nil)
        nav.select(-1)
        precondition(nav.index == 0)
        // 从第二段开始，跳过前导朝向点。大地图始终标记原始传送锚点，小地图只导航到落点。
        route.points.removeFirst(2)
        let guide = try MapRouteNavigation(route: route) { _ in .init(x: 30, y: 20) }
        let anchor = CGPoint(x: 70, y: 120)
        let landing = guide.project(in: area, mini: true, using: mini.project)
        precondition(landing.start == nil && landing.next == CGPoint(x: 90, y: 120))
        precondition(guide.project(in: area, mini: false, using: mini.project).start == anchor)
        guide.select(1)
        let advanced = guide.project(in: area, mini: false, using: mini.project)
        precondition(advanced.start == anchor && advanced.next == CGPoint(x: 110, y: 135))
        guide.select(guide.points.count)
        precondition(guide.project(in: area, mini: false, using: mini.project).start == anchor)
        route.mapName = "TheChasm"
        precondition((try? MapRouteNavigation(route: route)) == nil)
        precondition((try? MapRouteNavigation(route: MapRoute())) == nil)
        // 逐点模拟本机已有路线，动作全部忽略，朝向点不参与进度。
        for file in CommandLine.arguments.dropFirst() {
            let sample = try MapRoute(data: Data(contentsOf: URL(fileURLWithPath: file)))
            let guide = try MapRouteNavigation(route: sample)
            for (i, point) in guide.points.enumerated() {
                guide.update(x: point.x, y: point.y, at: now + .milliseconds(i * 300))
                guide.update(x: point.x, y: point.y, at: now + .milliseconds(i * 300 + 100))
                precondition(guide.index == i + 1)
            }
            precondition(guide.finished)
            print(sample.name, sample.points.count, "→", guide.index)
        }
        print("路线起点、导航进度、断线、重定位、视口边缘和手动跳点检查通过")
    }
}
