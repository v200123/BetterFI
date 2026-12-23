import Foundation

/// 读取原版 snake_case 路线 JSON，并把编辑后的字段合并回原始结构。
struct MapRoute: Sendable {
    private var fields: [String: MapRouteValue]
    private var info: [String: MapRouteValue]
    var points: [MapRoutePoint]

    init() {
        fields = [:]
        info = ["name": .string("未命名路线"), "type": .string("collect"),
                "map_name": .string("Teyvat"), "map_match_method": .string("TemplateMatch")]
        points = []
    }

    init(data: Data) throws {
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        fields = try decoder.decode([String: MapRouteValue].self, from: data)
        guard let positions = fields.removeValue(forKey: "positions")?.array else {
            throw MapRouteError("路线文件缺少 positions 数组。")
        }
        info = fields.removeValue(forKey: "info")?.object ?? [:]
        points = try positions.enumerated().map { index, position in
            guard let object = position.object else {
                throw MapRouteError("第 \(index + 1) 个路线点格式错误。")
            }
            return MapRoutePoint(fields: object)
        }
        try validateCoordinates()
    }

    var name: String {
        get { info["name"]?.string ?? "未命名路线" }
        set { info["name"] = .string(newValue) }
    }

    var mapName: String {
        get { info["map_name"]?.string ?? MapRouteScene.teyvat.rawValue }
        set { info["map_name"] = .string(newValue) }
    }

    var matchingMethod: String {
        get {
            // 仓库内部分旧路线用空字符串表示默认匹配方式。
            let value = info["map_match_method"]?.string ?? ""
            return value.isEmpty ? "TemplateMatch" : value
        }
        set { info["map_match_method"] = .string(newValue) }
    }

    var config: [String: MapRouteValue] { fields["config"]?.object ?? [:] }

    /// 路线与本机设置均允许时才在移动途中和目标点拾取。
    func autoPickEnabled(_ preference: Bool) -> Bool {
        preference && config["realtime_triggers"]?.object?["AutoPick"] != .bool(false)
    }

    /// 写入前验证坐标，避免将编辑器中的无效数字写回原文件。
    func encoded() throws -> Data {
        try validateCoordinates()
        var output = fields
        output["info"] = .object(info)
        output["positions"] = .array(points.map { .object($0.fields) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(output)
    }

    private func validateCoordinates() throws {
        if let index = points.firstIndex(where: { !$0.x.isFinite || !$0.y.isFinite }) {
            throw MapRouteError("第 \(index + 1) 个路线点的坐标无效。")
        }
    }
}
