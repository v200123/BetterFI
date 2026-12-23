import Foundation

/// 提供路线脚本直接依赖的原版 genshin 地图、传送和队伍接口。
@MainActor
final class MapScriptGameAPI {
    private struct Arguments: Decodable {
        var scene: String?
        var method: String?
        var x: Double?
        var y: Double?
        var force: Bool?
        var name: String?
        var hour: Int?
        var minute: Int?
    }

    private let game: MapGameSession
    private var worker: MapRecognitionWorker?
    private var settings: (MapRouteScene, String)?
    /// 仅作局部匹配的搜索提示，路线仍须对新截图定位后才能移动。
    private var recentPosition: MapPlayerPosition?

    init(game: MapGameSession) { self.game = game }

    func close() async {
        await worker?.close()
        worker = nil
        settings = nil
        recentPosition = nil
    }

    /// 只借出本次脚本已定位的同一地图、同一匹配方式的识别器。交接后必须重新取帧。
    func routeWorker(for route: MapRoute) -> MapRecognitionWorker? {
        defer { recentPosition = nil }
        guard settings?.0.rawValue == route.mapName, settings?.1 == route.matchingMethod,
              let point = route.points.first, point.type == "target",
              let recentPosition, recentPosition.distance(to: point) <= 1.5 else { return nil }
        return worker
    }

    func execute(_ command: String, json: String) async throws -> String? {
        let arguments = try JSONDecoder().decode(Arguments.self, from: Data(json.utf8))
        guard let scene = MapRouteScene(rawValue: arguments.scene ?? "Teyvat") else {
            throw MapRouteError("无效的脚本地图名称。")
        }
        let method = arguments.method ?? "TemplateMatch"
        guard ["TemplateMatch", "SIFT"].contains(method) else { throw MapRouteError("无效的脚本地图匹配方法。") }
        let worker = await recognizer(scene, method: method)
        // 传送、换队或其他游戏操作都使上一次的位置提示失效。
        recentPosition = nil
        switch command {
        case "game.tp":
            guard let x = arguments.x, let y = arguments.y, x.isFinite, y.isFinite else {
                throw MapRouteError("传送必须提供有效的 X 和 Y 坐标。")
            }
            var point = MapRoutePoint(x: x, y: y, type: "teleport")
            if arguments.force == true { point.action = "force_tp" }
            _ = try await MapRouteTeleporter(game: game, worker: worker, scene: scene).teleport(to: point)
            return nil
        case "game.position":
            let image = try await game.capture()
            let position = try await worker.recognize(MapPlayerPosition?.self, command: .locate, image: image)
            recentPosition = position
            return try coordinates(position.map { ($0.x, $0.y) })
        case "game.bigMap":
            let image = try await game.capture()
            let bounds = try await worker.recognize(MapScreenBounds?.self, command: .mapBounds, image: image)
            return try coordinates(bounds.map { (($0.left + $0.right) / 2, ($0.top + $0.bottom) / 2) })
        case "game.heading":
            let image = try await game.capture()
            let value = try await worker.recognize(Double?.self, command: .heading, image: image)
            return value.map { String($0) } ?? "null"
        case "game.switchParty":
            guard let name = arguments.name, !name.isEmpty else { return "false" }
            do {
                try await MapGameActions(game: game, worker: worker).switchParty(named: name)
                return "true"
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return "false"
            }
        case "game.setTime":
            guard let hour = arguments.hour, let minute = arguments.minute, (0...24).contains(hour),
                  (0...59).contains(minute) else { throw MapRouteError("脚本的游戏时间超出了范围。") }
            try await MapGameActions(game: game, worker: worker).setTime("\(hour):\(minute)")
            return nil
        default:
            throw MapRouteError("无效的 genshin 地图接口。")
        }
    }

    private func recognizer(_ scene: MapRouteScene, method: String) async -> MapRecognitionWorker {
        if let worker, settings?.0 == scene, settings?.1 == method { return worker }
        await close()
        let next = MapRecognitionWorker(scene: scene, method: method)
        worker = next
        settings = (scene, method)
        return next
    }

    private func coordinates(_ values: (Double, Double)?) throws -> String {
        guard let (x, y) = values else { return "null" }
        let data = try JSONEncoder().encode(["X": x, "Y": y, "x": x, "y": y])
        return String(decoding: data, as: UTF8.self)
    }
}
