import CoreGraphics

/// 将同一套游戏世界坐标投影到大地图和左上角小地图。
enum MapMaskProjection {
    static let fullArea = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// 方位字属于固定的游戏界面。只为文字校准圆框，不平滑地形、资源点或主播的位置。
    struct CompassAnchor {
        /// 当前校准所用的窗口尺寸。拖动窗口时相对坐标不变，缩放时重新取样。
        private var windowSize: CGSize?
        /// 已确认的圆框，按窗口内的逻辑坐标保存。
        private var locked: CGRect?
        /// 初次校准或发现布局改变时的连续观测值。
        private var samples: [CGRect] = []
        /// 等待前几帧校准期间仍需保持遮罩会话。
        var isTracking: Bool { windowSize != nil }

        /// 初次取三帧中位数。锁定后忽略圆边检测的小幅波动，明显变化需连续五帧确认。
        mutating func update(_ area: CGRect, in size: CGSize) -> CGRect? {
            if windowSize != size {
                self = Self()
                windowSize = size
            }
            if let locked, close(area, to: locked) {
                samples.removeAll(keepingCapacity: true)
                return locked
            }
            // 单帧误检或不同方向的大幅跳动不能累积成一次界面调整。
            if locked != nil, let first = samples.first, !close(area, to: first) {
                samples.removeAll(keepingCapacity: true)
            }
            samples.append(area)
            let count = locked == nil ? 3 : 5
            guard samples.count == count else { return locked }

            // 分别校准圆心与直径，排除偶尔选中内圈或外圈带来的偏移。
            func median(_ values: [CGFloat]) -> CGFloat { values.sorted()[count / 2] }
            let x = median(samples.map(\.midX))
            let y = median(samples.map(\.midY))
            let d = median(samples.map { min($0.width, $0.height) })
            let result = CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d)
            samples.removeAll(keepingCapacity: true)
            locked = result
            return result
        }

        /// 同一界面里圆心和半径的误差随显示尺寸缩放，避免静止时在相邻像素间来回切换。
        private func close(_ area: CGRect, to reference: CGRect) -> Bool {
            let diameter = min(reference.width, reference.height)
            let tolerance = max(3, diameter * 0.035)
            return hypot(area.midX - reference.midX, area.midY - reference.midY) <= tolerance
                && abs(min(area.width, area.height) - diameter) <= 2 * tolerance
        }
    }

    /// 把识别在取帧缓冲区中的区域映射到实际窗口，缓冲区留边不占屏幕空间。
    static func windowArea(of area: CGRect, capturedContent: CGRect) -> CGRect {
        CGRect(x: (area.minX - capturedContent.minX) / capturedContent.width,
               y: (area.minY - capturedContent.minY) / capturedContent.height,
               width: area.width / capturedContent.width,
               height: area.height / capturedContent.height)
    }

    struct MiniViewport: Decodable, Sendable {
        struct Vector: Decodable, Sendable {
            let x: Double
            let y: Double
        }

        struct Area: Decodable, Sendable {
            let x: Double
            let y: Double
            let width: Double
            let height: Double

            func inContent(_ content: CGRect) -> CGRect {
                CGRect(x: content.minX + x * content.width, y: content.minY + y * content.height,
                       width: width * content.width, height: height * content.height)
            }
        }

        let center: Vector
        let halfWidth: Vector
        let area: Area

        /// 用识别出的向右半径求逆变换，向下半径是它旋转 90° 后的等长向量。
        func project(x: Double, y: Double) -> CGPoint? {
            let denominator = 2 * (halfWidth.x * halfWidth.x + halfWidth.y * halfWidth.y)
            guard denominator.isFinite, denominator > 0 else { return nil }
            let dx = x - center.x
            let dy = y - center.y
            return CGPoint(x: 0.5 + (dx * halfWidth.x + dy * halfWidth.y) / denominator,
                           y: 0.5 + (dy * halfWidth.x - dx * halfWidth.y) / denominator)
        }
    }

    /// 大地图保留在边缘部分可见的图标，小地图按圆形视口裁剪。
    static func location(_ projected: CGPoint?, in drawingArea: CGRect, circle: Bool, size: CGFloat = 0) -> CGPoint? {
        guard let position = projected, position.x.isFinite, position.y.isFinite else { return nil }
        let point = CGPoint(x: drawingArea.minX + position.x * drawingArea.width,
                            y: drawingArea.minY + position.y * drawingArea.height)
        if circle { return hypot(position.x - 0.5, position.y - 0.5) <= 0.5 ? point : nil }
        let visible = drawingArea.insetBy(dx: -size / 2, dy: -size / 2)
        return (visible.minX...visible.maxX).contains(point.x) && (visible.minY...visible.maxY).contains(point.y) ? point : nil
    }

    /// 在屏幕坐标内命中图标，地图缩放不影响点击范围。
    struct HitCircle {
        /// 图标在浮窗内的中心。
        let center: CGPoint
        /// 扣除描边后的可点击半径。
        let radius: CGFloat

        /// 只接收圆内的点击，圆外的操作穿透给游戏。
        func contains(_ point: CGPoint) -> Bool {
            hypot(center.x - point.x, center.y - point.y) <= radius
        }

        /// 与选中图标的交叠面积超过较小圆一半才需要消歧，兼容不同尺寸的锚点和采集物。
        func overlaps(_ other: HitCircle) -> Bool {
            let d = hypot(center.x - other.center.x, center.y - other.center.y)
            let r = min(radius, other.radius)
            let large = max(radius, other.radius)
            guard r > 0, d < large + r else { return false }
            if d <= large - r { return true }

            // 公共弦将交叠区域分成两个弓形，弦越过圆心时保留有向距离。
            func segment(_ radius: CGFloat, _ offset: CGFloat) -> CGFloat {
                let cosine = min(1, max(-1, offset / radius))
                return radius * radius * (acos(cosine) - cosine * sqrt(1 - cosine * cosine))
            }
            let offset = (d * d + r * r - large * large) / (2 * d)
            return segment(r, offset) + segment(large, d - offset) > .pi * r * r / 2
        }
    }
}
