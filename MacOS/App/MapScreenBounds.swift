import CoreGraphics

/// 截图四边对应的游戏坐标，原版游戏坐标轴与屏幕坐标轴相反。
struct MapScreenBounds: Decodable, Sendable {
    let left: Double
    let right: Double
    let top: Double
    let bottom: Double

    func project(x: Double, y: Double) -> CGPoint? {
        guard left.isFinite, right.isFinite, top.isFinite, bottom.isFinite, left > right, top > bottom else { return nil }
        return CGPoint(x: (left - x) / (left - right), y: (top - y) / (top - bottom))
    }

    /// 保留 PlayCover 的边缘留白，并跳过左上角任务列表和地图控件覆盖的位置。
    static func canSelect(_ point: CGPoint, in frame: CGSize) -> Bool {
        let scale = min(frame.width / 1920, 1)
        return (0.13...0.82).contains(point.x) && (0.13...0.86).contains(point.y)
            && (point.x * frame.width >= 360 * scale || point.y * frame.height >= 430 * scale)
    }

    /// 保留目标拖动距离，将起点和终点分置于中心两侧，整条轨迹避开左上菜单与右侧分层按钮。
    static func dragToCenter(_ target: CGPoint) -> (start: CGPoint, end: CGPoint) {
        let dx = min(max(0.5 - target.x, -0.34), 0.34) / 2
        let dy = min(max(0.5 - target.y, -0.33), 0.33) / 2
        return (CGPoint(x: 0.5 - dx, y: 0.5 - dy), CGPoint(x: 0.5 + dx, y: 0.5 + dy))
    }
}
