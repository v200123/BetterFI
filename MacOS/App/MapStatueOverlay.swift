import SwiftUI

/// 七天神像图层与路线共享同一投影，绘制和悬停判定使用同一组屏幕坐标。
struct MapStatueOverlay {
    /// 仅保留视野内的地图标记。
    private let markers: [(center: CGPoint, label: String)]
    /// 全图使用小圆点，近看使用带底座的标记。尺寸使用屏幕点。
    private let radius: CGFloat

    /// 跟随路线缩放、平移和选点重算坐标，不依赖底图加载进度。
    init(statues: [MapTeleportCatalog.Destination], size: CGSize, scale: Double,
         project: (Double, Double) -> CGPoint) {
        radius = min(8, max(2.5, scale * 100))
        let visible = CGRect(origin: .zero, size: size).insetBy(dx: -radius, dy: -radius * 2)
        markers = statues.compactMap { statue in
            let center = project(statue.x, statue.y)
            guard visible.contains(center) else { return nil }
            let region = ([statue.country] + (statue.areas ?? [])).filter { !$0.isEmpty }.joined(separator: " · ")
            return (center, region.isEmpty ? statue.name : statue.name + "　" + region)
        }
    }

    /// 远景有多个图标相邻时，优先显示距离指针最近的神像。
    func hint(at point: CGPoint) -> String? {
        var limit = radius + 4
        var label: String?
        for marker in markers {
            let distance = hypot(point.x - marker.center.x, point.y - marker.center.y)
            if distance <= limit {
                label = marker.label
                limit = distance
            }
        }
        return label
    }

    /// 深蓝外沿和白色内圈在雪地与深色水面上均可辨认。
    func draw(in context: inout GraphicsContext) {
        let edge = Color(red: 0.06, green: 0.22, blue: 0.38)
        let cyan = Color(red: 0.04, green: 0.80, blue: 0.98)
        for (center, _) in markers {
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
            let circle = Path(ellipseIn: rect)
            if radius >= 5 {
                var base = Path()
                base.move(to: CGPoint(x: center.x - radius * 0.8, y: center.y + radius * 0.5))
                base.addLine(to: CGPoint(x: center.x, y: center.y + radius * 1.8))
                base.addLine(to: CGPoint(x: center.x + radius * 0.8, y: center.y + radius * 0.5))
                base.closeSubpath()
                context.fill(base, with: .color(edge))
            }
            context.fill(circle, with: .color(cyan))
            context.stroke(circle, with: .color(edge), lineWidth: radius >= 5 ? 2 : 1)
            if radius >= 5 {
                context.stroke(Path(ellipseIn: rect.insetBy(dx: 2, dy: 2)), with: .color(.white), lineWidth: 1.5)
                context.fill(Path(ellipseIn: rect.insetBy(dx: radius * 0.72, dy: radius * 0.72)), with: .color(.white))
            }
        }
    }
}
