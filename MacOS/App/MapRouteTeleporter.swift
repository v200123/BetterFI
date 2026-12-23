import Carbon.HIToolbox
import CoreGraphics

/// 根据大地图的识别坐标移动地图、选择传送点并核验落地位置。
@MainActor
final class MapRouteTeleporter {
    private let game: MapGameSession
    private let worker: MapRecognitionWorker
    private let scene: MapRouteScene
    private let reader = MapTextReader()

    init(game: MapGameSession, worker: MapRecognitionWorker, scene: MapRouteScene) {
        self.game = game
        self.worker = worker
        self.scene = scene
    }

    /// 普通传送吸附到最近的标记；force_tp 使用路线给出的准确坐标。
    func teleport(to point: MapRoutePoint, only type: String? = nil) async throws -> MapPlayerPosition {
        let catalog = try MapTeleportCatalog.load()
        guard let (sceneData, anchor) = catalog.nearest(to: point, on: scene, type: type) else {
            throw MapRouteError("该场景缺少可用的传送点。")
        }
        let force = point.action == "force_tp"
        let target = MapRoutePoint(x: force ? point.x : anchor.x, y: force ? point.y : anchor.y)

        var frame = try await game.capture()
        var ui = try await inspect(frame)
        if !ui.isMapOpen {
            try await game.key(kVK_ANSI_M)
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(220))
                frame = try await game.capture()
                ui = try await inspect(frame)
                if ui.isMapOpen { break }
            }
        }
        guard ui.isMapOpen else { throw MapRouteError("打开大地图失败。") }

        if let ground = ui.ground {
            try await game.click(ground.location)
            try await Task.sleep(for: .milliseconds(420))
            frame = try await game.capture()
        }

        let area = scene == .teyvat ? [anchor.country].filter { !$0.isEmpty } : [scene.title, sceneData.description]
        var location: CGPoint?
        var switchedCountry = area.isEmpty
        for attempt in 0..<14 {
            try Task.checkCancellation()
            let bounds = try await worker.recognize(MapScreenBounds?.self, command: .mapBounds, image: frame)
            if let projected = bounds?.project(x: target.x, y: target.y) {
                if MapScreenBounds.canSelect(projected, in: CGSize(width: frame.width, height: frame.height)) {
                    location = projected
                    break
                }
                if !switchedCountry && max(abs(projected.x - 0.5), abs(projected.y - 0.5)) > 1.4 {
                    try await switchArea(area, on: frame)
                    switchedCountry = true
                } else {
                    let drag = MapScreenBounds.dragToCenter(projected)
                    try await game.drag(from: drag.start, to: drag.end)
                }
            } else if !switchedCountry {
                try await switchArea(area, on: frame)
                switchedCountry = true
            } else {
                try game.zoom(attempt.isMultiple(of: 3) ? 2 : -1)
            }
            try await Task.sleep(for: .milliseconds(330))
            frame = try await game.capture()
        }
        guard let location else { throw MapRouteError("无法识别大地图上的传送点「\(anchor.name)」。") }

        try await game.click(location)
        try await Task.sleep(for: .milliseconds(300))
        for attempt in 0..<10 {
            frame = try await game.capture()
            ui = try await inspect(frame)
            if let button = ui.teleport {
                try await game.click(button.location)
                return try await waitForArrival(near: target)
            }
            if attempt == 0, let entry = try await reader.find([anchor.name], in: frame,
                region: CGRect(x: 0.55, y: 0.14, width: 0.45, height: 0.78)) {
                try await game.click(entry.location)
            }
            try await Task.sleep(for: .milliseconds(220))
        }
        throw MapRouteError("没有识别到「\(anchor.name)」的传送确认按钮。")
    }

    /// 手柄模式仅观察画面，不在手柄界面发送 M 或模拟鼠标拖动。
    func waitForManualArrival(at point: MapRoutePoint, report: (String) -> Void) async throws -> MapPlayerPosition {
        let catalog = try MapTeleportCatalog.load()
        let anchor = catalog.nearest(to: point, on: scene)?.1
        let target = Self.landingPoint(for: point, anchor: anchor)
        let label = point.fields["point_ext_params"]?.object?["description"]?.string ?? "路线传送点"
        let coordinates = String(format: "X %.0f、Y %.0f", target.x, target.y)
        let deadline = ContinuousClock.now + .seconds(90)
        var previous: MapPlayerPosition?
        var detail = "等待小地图定位"
        report("\(label) · 落地点 \(coordinates) · 请手动传送，90 秒内确认位置后继续。")
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(550))
            let frame = try await game.capture()
            // 地图和加载画面可能包含相同地形。连续两帧识别到有效朝向和稳定落点才继续。
            guard try await !inspect(frame).isMapOpen,
                  let position = try await worker.recognize(MapPlayerPosition?.self,
                      command: previous == nil ? .relocate : .locate, image: frame) else {
                previous = nil
                continue
            }
            let distance = position.distance(to: target)
            if distance > 12 || position.confidence < 0.2 {
                let next = distance > 12
                    ? String(format: "距落地点约 %.0f 米，请手动传送到目标锚点", distance)
                    : "已接近落地点，无法确认朝向，请锁定小地图方向"
                if next != detail {
                    detail = next
                    report("\(label) · \(coordinates) · \(detail)。")
                }
                previous = nil
                continue
            }
            if let previous, hypot(position.x - previous.x, position.y - previous.y) <= 3 { return position }
            previous = position
            detail = "已进入落点范围，等待第二帧确认"
            report("\(label) · \(detail)。")
        }
        throw MapRouteError("等待传送超时。\(label) · \(coordinates) · \(detail)。")
    }

    /// 内置坐标按 Y、高度、X 存储。仅在靠近该图标时使用校正，保留自定义精确位置。
    static func landingPoint(for point: MapRoutePoint, anchor: MapTeleportCatalog.Destination?) -> MapRoutePoint {
        guard let anchor, hypot(anchor.x - point.x, anchor.y - point.y) <= 12,
              let location = anchor.tranPosition, location.count >= 3 else { return point }
        return MapRoutePoint(x: location[2], y: location[0])
    }

    private func switchArea(_ names: [String], on frame: CGImage) async throws {
        let scale = min(Double(frame.width) / 1920, 1)
        let button = CGPoint(x: 1 - 160 * scale / Double(frame.width), y: 1 - 60 * scale / Double(frame.height))
        try await game.click(button)
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(150))
            let screenshot = try await game.capture()
            if let entry = try await reader.find(names, in: screenshot, region: CGRect(x: 0.50, y: 0.04, width: 0.50, height: 0.93)) {
                try await game.click(entry.location)
                try await Task.sleep(for: .milliseconds(500))
                return
            }
        }
        throw MapRouteError("地图区域列表中找不到「\(names.first ?? scene.title)」。")
    }

    private func waitForArrival(near target: MapRoutePoint) async throws -> MapPlayerPosition {
        let deadline = ContinuousClock.now + .seconds(55)
        var shouldReset = true
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(480))
            let frame = try await game.capture()
            if try await inspect(frame).isMapOpen { continue }
            let command: MapRecognitionWorker.Command = shouldReset ? .relocate : .locate
            if let position = try await worker.recognize(MapPlayerPosition?.self, command: command, image: frame),
               position.distance(to: target) <= 135 {
                return position
            }
            shouldReset = false
        }
        throw MapRouteError("无法确认传送完成或落地位置偏离目标。")
    }

    private func inspect(_ image: CGImage) async throws -> MapTeleportInterface {
        try await worker.recognize(MapTeleportInterface.self, command: .interface, image: image)
    }
}
