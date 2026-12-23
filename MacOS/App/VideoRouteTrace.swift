import Foundation

/// 用连续定位确认移动，切镜头或长时间丢失时保留独立路段。只记录坐标和时间。
struct VideoRouteTrace {
    /// 视频时间和游戏平面坐标。朝向的置信度不能用作定位精度。
    struct Fix {
        /// 相对视频起点的秒数。
        let time: Double
        /// 本机地图匹配出的世界位置。
        let point: CGPoint

        /// 允许奔跑、滑翔及少量定位抖动，避免剪辑后直接跨越地图。
        func follows(_ previous: Fix) -> Bool {
            let elapsed = time - previous.time
            return elapsed > 0 && elapsed <= 1.6 && distance(previous) <= 4 + 35 * elapsed
        }

        /// 计算世界坐标平面距离。
        func distance(_ other: Fix) -> Double { hypot(point.x - other.point.x, point.y - other.point.y) }
    }

    /// 总采样帧数，含未能定位的帧。
    private(set) var samples = 0
    /// 获得有效坐标的帧数，不能等同于正确率。
    private(set) var matched = 0
    /// 已确认的路段，保留方向变化和首尾位置。
    private(set) var segments: [[Fix]] = []
    /// 尚在采集的路段，至少连续命中三帧才成立。
    private(set) var current: [Fix] = []
    /// 首帧或跳点需等待后两帧复核，孤立误匹配不会加入路线。
    private var pending: [Fix] = []
    /// 连续丢失后主动重启全图搜索。
    private(set) var misses = 0

    /// 返回供界面显示的最近一段，避免长视频反复重绘全部历史点位。
    var preview: [Fix] { current.isEmpty ? segments.last ?? [] : current }

    /// 对时间连续、空间接近的样本优先续接。一次错误跳点不会切断原有轨迹。
    mutating func append(_ position: MapPlayerPosition?, at time: Double) {
        samples += 1
        guard let position, time.isFinite, position.x.isFinite, position.y.isFinite else {
            misses += 1
            pending.removeAll()
            return
        }
        matched += 1
        misses = 0
        let fix = Fix(time: time, point: CGPoint(x: position.x, y: position.y))
        if let last = current.last, fix.follows(last) {
            pending.removeAll()
            extend(fix)
            return
        }
        if let last = pending.last, !fix.follows(last) { pending.removeAll() }
        pending.append(fix)
        guard pending.count == 3 else { return }
        closeSegment()
        current = [pending[0], pending[1]]
        extend(pending[2])
        pending.removeAll()
    }

    /// 保留首点和移动中的末点，静止画面不重复堆积。直路约每 8 米留一点，弯道更密。
    private mutating func extend(_ fix: Fix) {
        let last = current[current.count - 1]
        let anchor = current[current.count - 2]
        let dx = fix.point.x - anchor.point.x, dy = fix.point.y - anchor.point.y
        let length = hypot(dx, dy)
        let t = min(1, max(0, ((last.point.x - anchor.point.x) * dx + (last.point.y - anchor.point.y) * dy) / max(0.001, length * length)))
        let turn = hypot(last.point.x - anchor.point.x - t * dx, last.point.y - anchor.point.y - t * dy)
        if last.distance(anchor) >= 2 && (turn >= 1.2 || length >= 8) && fix.distance(last) >= 0.05 {
            current.append(fix)
        } else {
            current[current.count - 1] = fix
        }
    }

    /// 去掉静止片段和重复尾点；空白或加载画面不会生成伪造传送坐标。
    private mutating func closeSegment() {
        guard let first = current.first else { return }
        if current.count > 2, let end = current.last, end.distance(current[current.count - 2]) < 0.8 {
            current.removeLast()
        }
        if current.contains(where: { $0.distance(first) >= 3 }) { segments.append(current) }
        current.removeAll()
    }

    /// 手动结束和自然播放结束走同一条收尾路径。
    mutating func finish() {
        closeSegment()
        pending.removeAll()
    }

    /// 仅生成普通步行路线；剪辑之间不猜测锚点，也不从视频推断按键。
    func route(at index: Int, name: String) -> MapRoute {
        var route = MapRoute()
        route.name = name + (segments.count > 1 ? " · \(index + 1)" : "")
        let fixes = segments[index]
        route.points = fixes.enumerated().map { i, fix in
            MapRoutePoint(fields: ["id": .integer(Int64(i + 1)), "x": .number(fix.point.x), "y": .number(fix.point.y),
                                   "type": .string(i == fixes.count - 1 ? "target" : "path"), "move_mode": .string("walk")])
        }
        return route
    }
}
