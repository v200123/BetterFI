import CryptoKit
import Foundation

/// 只从 BetterGI 官方脚本仓库读取地图路线，不加载 JS、战斗文件或仓库里的外部链接。
actor MapRouteRepository {
    /// 地图追踪和调度器共享已解析的目录，磁盘读写和解析均在主线程外执行。
    static let shared = MapRouteRepository()
    /// 仅用于缓存，用户导入的路线仍保存在 AutoPathing。
    private let directory: URL
    /// 离线测试可替换下载入口，正式请求仍使用固定官方地址。
    private let download: @Sendable (String, Int) async throws -> Data
    /// 当前进程内最后一次成功读取的索引。
    private var catalog: Catalog?
    /// 沿用原有的下载大小限制，读取缓存时也检查。
    private static let indexLimit = 20_000_000
    /// 单条路线 JSON 的最大字节数。
    private static let routeLimit = 2_000_000

    /// 系统可回收缓存，重新打开时缺少的内容才会重新下载。
    init(directory: URL = URL.cachesDirectory.appending(path: "BetterFI/MapRouteRepository", directoryHint: .isDirectory),
         download: @escaping @Sendable (String, Int) async throws -> Data = MapRouteRepository.fetch) {
        self.directory = directory
        self.download = download
    }

    /// 标明用户当前浏览的目录来源时间。
    struct Catalog: Sendable {
        /// 已校验的路线清单。
        let items: [Item]
        /// 未写入磁盘时为 nil，界面会提示仅本次可用。
        let savedAt: Date?
    }

    /// 同一路径只保留一个版本，索引中更新时间或版本变化时按需替换。
    private struct CachedRoute: Codable {
        /// 来自官方文件条目的版本和更新时间。
        let revision: String
        /// 保留原始 JSON，取出时再次验证坐标和点数。
        let data: Data
    }

    /// 固定仓库地址，下载路径仅取自 pathing 子树。
    private static let root = URL(string: "https://raw.githubusercontent.com/babalae/bettergi-scripts-list/main/")!

    /// 目录树只解码浏览所需字段。
    private struct Index: Decodable {
        /// 旧条目未标注更新时间时使用索引时间。
        let time: String?
        /// 仓库的顶层分类。
        let indexes: [Node]
    }

    /// 上游目录和文件共享同一结构。
    private struct Node: Decodable {
        /// 单级路径名。
        let name: String
        /// 文件或目录。
        let type: String
        /// 路线作者。
        let author: String?
        /// 上游提供的路线说明。
        let description: String?
        /// 文件版本号。
        let version: String?
        /// 文件最后更新时间。
        let lastUpdated: String?
        /// 目录的下级内容。
        let children: [Node]?
    }

    /// 保留上游目录顺序和完整相对路径，区分不同作者的同名路线。
    struct Item: Identifiable, Sendable {
        /// 相对于 pathing 的文件路径。
        let id: String
        /// 顶层路线分类。
        let category: String
        /// 路线文件名。
        let name: String
        /// 搜索结果中展示的文件夹和作者。
        let detail: String
        /// 仓库说明，只作文字预览。
        let summary: String
        /// 缓存只匹配同一条路线的同一版本。
        let revision: String
    }

    /// 默认只读缓存。手动刷新时先校验新索引，失败不会覆盖现有清单。
    func load(refresh: Bool = false) async throws -> Catalog {
        let file = directory.appending(path: "repo.json")
        if !refresh {
            if let catalog { return catalog }
            if let data = try? Data(contentsOf: file, options: .mappedIfSafe),
               data.count <= Self.indexLimit, let items = try? Self.parse(data) {
                let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                let local = Catalog(items: items, savedAt: date)
                catalog = local
                return local
            }
        }
        let data = try await download("repo.json", Self.indexLimit)
        let items = try Self.parse(data)
        try Task.checkCancellation()
        let updated = Catalog(items: items, savedAt: store(data, at: file) ? .now : nil)
        catalog = updated
        return updated
    }

    /// 缓存写入异常不妨碍本次浏览和导入。
    private func store(_ data: Data, at file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// 递归读取官方路线目录，忽略无效路径及同名重复条目。
    static func parse(_ data: Data) throws -> [Item] {
        let index = try JSONDecoder().decode(Index.self, from: data)
        var result: [Item] = []
        var seen = Set<String>()
        func visit(_ node: Node, parents: [String]) {
            let name = node.name
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
                  !name.contains("\0"), parents.count < 32 else { return }
            if node.type == "directory" {
                for child in node.children ?? [] { visit(child, parents: parents + [name]) }
            } else if node.type == "file", name.lowercased().hasSuffix(".json") {
                let path = (parents + [name]).joined(separator: "/")
                guard seen.insert(path).inserted else { return }
                let detail = [parents.joined(separator: " / "), node.author ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                let revision = [node.version ?? "", node.lastUpdated ?? index.time ?? ""].joined(separator: "\n")
                result.append(Item(id: path, category: parents.first ?? "其他", name: name,
                                   detail: detail, summary: node.description ?? "", revision: revision))
            }
        }
        for node in index.indexes.first(where: { $0.name == "pathing" && $0.type == "directory" })?.children ?? [] {
            visit(node, parents: [])
        }
        guard !result.isEmpty else { throw MapRouteError("仓库索引中没有找到地图路线。") }
        return result
    }

    /// 以相对路径的摘要作文件名，不直接拼接仓库提供的路径。
    func read(_ item: Item) async throws -> MapRoute {
        let key = SHA256.hash(data: Data(item.id.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appending(path: key + ".plist")
        if let bytes = try? Data(contentsOf: file, options: .mappedIfSafe),
           let cached = try? PropertyListDecoder().decode(CachedRoute.self, from: bytes),
           cached.revision == item.revision, cached.data.count <= Self.routeLimit,
           let route = try? Self.validate(cached.data) {
            return route
        }
        let data = try await download("repo/pathing/" + item.id, Self.routeLimit)
        let route = try Self.validate(data)
        try Task.checkCancellation()
        if let bytes = try? PropertyListEncoder().encode(CachedRoute(revision: item.revision, data: data)) {
            _ = store(bytes, at: file)
        }
        return route
    }

    /// 从缓存和网络读取时执行同样的路线校验。
    private static func validate(_ data: Data) throws -> MapRoute {
        let route = try MapRoute(data: data)
        guard route.points.count <= 5000 else { throw MapRouteError("此路线超过 5000 个点，请拆分后导入。") }
        return route
    }

    /// 统一处理网络失败与超大响应，拒绝去往其他主机的结果。
    private static func fetch(_ path: String, limit: Int) async throws -> Data {
        var request = URLRequest(url: root.appending(path: path, directoryHint: .notDirectory))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", http.url?.host == root.host else {
            throw MapRouteError("无法读取官方仓库文件，请刷新索引或检查网络。")
        }
        guard data.count <= limit else { throw MapRouteError("仓库文件过大。") }
        return data
    }
}
