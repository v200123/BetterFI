import AppKit
import Observation

/// 保存资源筛选，并在设置与游戏浮窗之间提供同一套点位。
@MainActor
@Observable
final class MapMaskModel {
    private static let prefix = "MapMask."
    private let api = MapMaskAPI()
    private let defaults = UserDefaults.standard

    /// 本次会话的手动导航与资源点开关相互独立，退出后不恢复路线。
    var navigation: MapRouteNavigation?
    /// 即使没有订阅资源点，路线也需要实时投影。
    var hasOverlay: Bool { enabled || navigation != nil }
    /// 无可见内容时无需为地图单独维持截图流，点位加载完成后再参与取帧。
    var hasMapContent: Bool { navigation != nil || (enabled && (!points.isEmpty || needsMiniMapHUD)) }
    /// 默认节省 CPU 与常驻内存。关闭后保留原有追踪频率和全图索引。
    var lowLoad = UserDefaults.standard.object(forKey: "MapMask.LowLoad") as? Bool ?? true {
        didSet { defaults.set(lowLoad, forKey: Self.prefix + "LowLoad") }
    }

    var enabled = UserDefaults.standard.bool(forKey: "MapMask.Enabled") {
        didSet { defaults.set(enabled, forKey: Self.prefix + "Enabled") }
    }
    var miniMapEnabled = UserDefaults.standard.bool(forKey: "MapMask.MiniMapEnabled") {
        didSet { defaults.set(miniMapEnabled, forKey: Self.prefix + "MiniMapEnabled") }
    }
    /// 方位字单独启用，未订阅任何点位时也能显示。
    var compassEnabled = UserDefaults.standard.bool(forKey: "MapMask.CompassEnabled") {
        didSet { defaults.set(compassEnabled, forKey: Self.prefix + "CompassEnabled") }
    }
    /// 选窗仅在本次运行有效，重启后不自动采集其他应用。
    let guideSource = GuideMapSource()
    /// 暂停主播标记时保留本次框选，避免恢复时重新校准。
    var guideEnabled = false
    /// 只报告最近一次采集或定位状态，不写入配置与日志。
    var guideStatus: String?
    /// 保留本次运行中最后一次有效画面的识别结果，切回设置页时仍可查看。
    var lastRecognitionStatus: String?
    /// 是否需要在主界面检测小地图圆框，无需资源点投影。
    var needsMiniMapHUD: Bool { compassEnabled || (guideEnabled && guideSource.isConfigured) }

    private(set) var source = MapMaskAPI.Source(rawValue: UserDefaults.standard.string(forKey: "MapMask.Source") ?? "") ?? .miyoushe
    private(set) var language = MapMaskAPI.Language(rawValue: UserDefaults.standard.string(forKey: "MapMask.Language") ?? "") ?? .english

    private(set) var categories: [MapMaskAPI.Label] = []
    private(set) var selected = Set<Int>()
    private(set) var hidden = Set<Int>()
    private(set) var points: [MapMaskAPI.Point] = []
    private(set) var waypointCorrections: [Int: MapTeleportCatalog.Destination] = [:]
    private(set) var labels: [Int: MapMaskAPI.Label] = [:]
    private(set) var icons: [Int: NSImage] = [:]
    private(set) var loading = false
    private(set) var issue: String?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var iconTask: Task<Void, Never>?

    var dataset: MapMaskAPI.Dataset { .init(source: source, language: language) }

    init() { restoreSelection() }

    func setSource(_ value: MapMaskAPI.Source) {
        guard value != source else { return }
        source = value
        defaults.set(value.rawValue, forKey: Self.prefix + "Source")
        resetDataset()
    }

    func setLanguage(_ value: MapMaskAPI.Language) {
        guard value != language else { return }
        language = value
        defaults.set(value.rawValue, forKey: Self.prefix + "Language")
        if source == .hoyolab { resetDataset() }
    }

    func loadIfNeeded(includeCatalog: Bool = false) {
        guard loadTask == nil, categories.isEmpty || issue != nil,
              includeCatalog || !selected.isEmpty else { return }
        reload()
    }

    func setSelected(_ value: Bool, label: Int) {
        if value { selected.insert(label) }
        else { selected.remove(label) }
        defaults.set(selected.sorted(), forKey: key("Selected"))
        points.removeAll { !selected.contains($0.labelId) }
        reload()
    }

    func hide(_ id: Int) {
        hidden.insert(id)
        defaults.set(hidden.sorted(), forKey: key("Hidden"))
    }

    func showHidden() {
        hidden.removeAll()
        defaults.removeObject(forKey: key("Hidden"))
    }

    func detail(for point: Int) async throws -> MapMaskAPI.Detail {
        try await api.detail(for: dataset, point: point)
    }

    func reload() {
        loadTask?.cancel()
        let dataset = dataset
        let selection = selected
        loading = true
        issue = nil
        loadTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    loading = false
                    loadTask = nil
                }
            }
            do {
                let tree = try await api.labels(for: dataset)
                try Task.checkCancellation()
                categories = tree
                let groups = tree.filter { $0.orderedChildren.contains(where: { selection.contains($0.id) }) }
                var pointByID: [Int: MapMaskAPI.Point] = [:]
                var labelByID: [Int: MapMaskAPI.Label] = [:]
                for parent in groups {
                    for label in parent.orderedChildren where selection.contains(label.id) {
                        labelByID[label.id] = label
                    }
                    let result = try await api.points(for: dataset, parent: parent.id)
                    try Task.checkCancellation()
                    for point in result where selection.contains(point.labelId) {
                        pointByID[point.id] = point
                    }
                }
                let loaded = pointByID.values.sorted { $0.id < $1.id }
                let corrections = await api.waypointCorrections(for: loaded)
                try Task.checkCancellation()
                waypointCorrections = corrections
                points = loaded
                labels = labelByID
                loadIcons(labelByID)
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func loadIcons(_ labels: [Int: MapMaskAPI.Label]) {
        iconTask?.cancel()
        let missing = labels.values.filter { icons[$0.id] == nil }
        iconTask = Task { [weak self, api] in
            for label in missing {
                guard !Task.isCancelled else { return }
                guard let url = label.iconURL, let data = await api.icon(url), !Task.isCancelled else { continue }
                self?.icons[label.id] = NSImage(data: data)
            }
        }
    }

    private func resetDataset() {
        iconTask?.cancel()
        categories = []
        points = []
        waypointCorrections = [:]
        labels = [:]
        icons = [:]
        restoreSelection()
        reload()
    }

    private func key(_ suffix: String) -> String { Self.prefix + dataset.storageKey + "." + suffix }

    private func restoreSelection() {
        selected = Set(defaults.array(forKey: key("Selected")) as? [Int] ?? [MapMaskAPI.Point.waypointLabelID])
        hidden = Set(defaults.array(forKey: key("Hidden")) as? [Int] ?? [])
    }
}
