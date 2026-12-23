import Foundation

/// 原版内置传送点，用于将录制坐标吸附到游戏中的实际地图标记。
struct MapTeleportCatalog: Decodable {
    struct Scene: Decodable {
        let mapName: String
        let description: String
        let points: [Destination]
    }

    struct Destination: Decodable, Sendable {
        let name: String
        let country: String
        let type: String
        let position: [Double]
        let tranPosition: [Double]?
        /// 原始地名从大区域到子区域排列，旧版清单可能缺失。
        var areas: [String]? = nil

        var x: Double { position[2] }
        var y: Double { position[0] }
    }

    let data: [Scene]

    static func load() throws -> Self {
        guard let url = Bundle.main.url(forResource: "TeleportPoints", withExtension: "json") else {
            throw MapRouteError("找不到传送点数据。")
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    /// 神像图标使用地图标记坐标。新月神像也属于 Goddess，按名称单独区分。
    func statuesOfTheSeven(on scene: MapRouteScene) -> [Destination] {
        guard let map = data.first(where: { $0.mapName == scene.rawValue }) else { return [] }
        return map.points.filter {
            $0.type == "Goddess" && $0.name.hasPrefix("七天神像") &&
            $0.position.count >= 3 && $0.x.isFinite && $0.y.isFinite
        }
    }

    func nearest(to point: MapRoutePoint, on scene: MapRouteScene, type: String? = nil) -> (Scene, Destination)? {
        guard let sceneData = data.first(where: { $0.mapName == scene.rawValue }),
              let closest = sceneData.points.filter({ $0.position.count >= 3 && (type == nil || $0.type == type) }).min(by: {
                  hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y)
              }) else { return nil }
        return (sceneData, closest)
    }

    func waypointCorrections(for points: [MapMaskAPI.Point]) -> [Int: Destination] {
        let web = points.filter { $0.labelId == MapMaskAPI.Point.waypointLabelID }
        guard !web.isEmpty, let scene = data.first(where: { $0.mapName == MapRouteScene.teyvat.rawValue }) else { return [:] }
        let native = scene.points.filter { $0.type == "TeleportWaypoint" && $0.position.count >= 3 && $0.x.isFinite && $0.y.isFinite }
        var result: [Int: Destination] = [:]
        for point in web {
            guard let match = Self.uniqueNearby(in: native, distance: { hypot($0.x - point.x, $0.y - point.y) }),
                  let reverse = Self.uniqueNearby(in: web, distance: { hypot($0.x - match.x, $0.y - match.y) }),
                  reverse.id == point.id else { continue }
            result[point.id] = match
        }
        return result
    }

    /// 校准只接受 32 米内的双向最近点，离第二候选不足 12 米时保留原坐标。
    private static func uniqueNearby<T>(in candidates: [T], distance: (T) -> Double) -> T? {
        var closest: T?
        var best = Double.infinity
        var second = Double.infinity
        for candidate in candidates {
            let gap = distance(candidate)
            if gap < best {
                second = best
                best = gap
                closest = candidate
            } else {
                second = min(second, gap)
            }
        }
        return best <= 32 && second - best >= 12 ? closest : nil
    }
}
