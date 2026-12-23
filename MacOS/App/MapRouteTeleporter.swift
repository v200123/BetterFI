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
