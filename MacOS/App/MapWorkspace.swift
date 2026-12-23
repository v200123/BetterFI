import AppKit
import Observation

/// 当前路线草稿、调度器配置和执行记录在切换页面时保持一致。
@MainActor
@Observable
final class MapWorkspace {
    var route = MapRoute()
    /// 在路线页保留最近的执行反馈，避免实时触发器覆盖失败原因和传送提示。
    var executionMessage: String?
    var options: MapRouteOptions
    var groups: [MapDispatchGroup]
    var records: [MapRouteRunRecord]
    var selectedPoint: UUID?
    private(set) var editingFile: URL?
    private(set) var mapPosition: MapPlayerPosition?
    private(set) var isRecording = false
    @ObservationIgnored private var recordingMonitor: Any?

    init() {
        options = Self.load(MapRouteOptions.self, file: "MapRouteOptions.json") ?? MapRouteOptions()
        groups = Self.load([MapDispatchGroup].self, file: "MapDispatchGroups.json") ?? []
        records = Self.load([MapRouteRunRecord].self, file: "MapRouteRuns.json") ?? []
    }

    func newRoute() {
        let scene = route.mapName
        let method = route.matchingMethod
        executionMessage = nil
        route = MapRoute()
        route.mapName = scene
        route.matchingMethod = method
        selectedPoint = nil
        editingFile = nil
    }

    func open(_ url: URL) throws {
        let imported = try MapRouteLibrary.read(url)
        executionMessage = nil
        route = imported
        editingFile = url
        selectedPoint = route.points.first?.id
    }

    func save(_ url: URL) throws {
        try MapRouteLibrary.save(route, to: url)
        editingFile = url
    }

    func record(_ position: MapPlayerPosition, append: Bool) {
        mapPosition = position
        guard append else { return }
        addPoint(x: position.x, y: position.y, type: route.points.isEmpty ? "teleport" : "path")
    }

    func addPoint(x: Double, y: Double, type: String = "path") {
        let point = MapRoutePoint(x: x, y: y, type: type)
        route.points.append(point)
        selectedPoint = point.id
    }

    func beginRecording(capture: @escaping @MainActor () -> Void) {
        isRecording = true
        recordingMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard modifiers == [.control, .option], event.charactersIgnoringModifiers?.lowercased() == "r",
                  !event.isARepeat else { return }
            Task { @MainActor in capture() }
        }
    }

    func stopRecording() {
        isRecording = false
        if let recordingMonitor { NSEvent.removeMonitor(recordingMonitor) }
        recordingMonitor = nil
    }

    /// 路线 CD 使用正文指纹和用户指定的账号标记。
    func coolingDown(_ route: MapRoute, options: MapRouteOptions, now: Date = .now) throws -> Bool {
        guard options.cooldownHours > 0 else { return false }
        let fingerprint = try MapRouteLibrary.key(for: route)
        return records.contains {
            $0.succeeded && $0.fingerprint == fingerprint && $0.account == options.account &&
                now.timeIntervalSince($0.endedAt) < Double(options.cooldownHours) * 3600
        }
    }

    func appendRun(_ route: MapRoute, account: String, succeeded: Bool, detail: String) throws {
        let record = MapRouteRunRecord(fingerprint: try MapRouteLibrary.key(for: route), route: route.name,
                                       account: account, endedAt: .now, succeeded: succeeded, detail: detail)
        records.insert(record, at: 0)
        try Self.write(records, file: "MapRouteRuns.json")
    }

    /// 视频路线只包含坐标。先保存全部路段再发布配置组，避免误触发未核验的自动移动。
    func saveLearnedRoutes(_ trace: VideoRouteTrace, name: String) throws {
        guard !trace.segments.isEmpty else { throw MapRouteError("没有可保存的路段。") }
        var group = MapDispatchGroup(name: "视频 · " + name)
        for index in trace.segments.indices {
            let route = trace.route(at: index, name: name)
            let fileName = route.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
            let file = try MapRouteLibrary.importRoute(route, named: fileName + ".json")
            group.entries.append(.init(file: file, enabled: false))
        }
        try appendGroup(group)
    }

    /// 地图追踪可在调度器未打开时导入配置组，写入成功后再更新界面。
    func appendGroup(_ group: MapDispatchGroup) throws {
        let updated = groups + [group]
        try Self.write(updated, file: "MapDispatchGroups.json")
        groups = updated
    }

    func saveOptions() throws { try Self.write(options, file: "MapRouteOptions.json") }
    func saveGroups() throws { try Self.write(groups, file: "MapDispatchGroups.json") }

    /// 删除前核对磁盘配置，避免覆盖外部修改或误将读取失败的配置视为空组。
    private func checkSavedGroups() throws {
        let url = MapRouteLibrary.root.appending(path: "MapDispatchGroups.json")
        if !FileManager.default.fileExists(atPath: url.path), groups.isEmpty { return }
        guard Self.load([MapDispatchGroup].self, file: "MapDispatchGroups.json") == groups else {
            throw MapRouteError("调度器配置未保存、已被修改或无法读取，请先核对配置组再删除。")
        }
    }

    /// 为单条和批量删除提供统一的引用检查。
    func prepareDeletion(_ files: [URL]) throws -> MapRouteDeletion {
        try checkSavedGroups()
        return try MapRouteDeletion(files: files, groups: groups)
    }

    /// 只有成功写盘后才发布新配置。保留打开的编辑草稿，解除已移走的文件关联。
    func deleteRoutes(_ plan: MapRouteDeletion, includingReferenced: Bool) throws -> [URL] {
        try checkSavedGroups()
        let deleted = try plan.apply(groups: groups, includingReferenced: includingReferenced) { updated in
            try Self.write(updated, file: "MapDispatchGroups.json")
            groups = updated
        }
        if let editingFile, deleted.contains(editingFile) { self.editingFile = nil }
        return deleted
    }

    private static func load<Value: Decodable>(_ type: Value.Type, file: String) -> Value? {
        try? JSONDecoder().decode(type, from: Data(contentsOf: MapRouteLibrary.root.appending(path: file)))
    }

    private static func write<Value: Encodable>(_ value: Value, file: String) throws {
        try FileManager.default.createDirectory(at: MapRouteLibrary.root, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: MapRouteLibrary.root.appending(path: file), options: .atomic)
    }
}
