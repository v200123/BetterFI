import Foundation

/// 只从 BetterGI 官方脚本仓库读取地图路线，不加载 JS、战斗文件或仓库里的外部链接。
enum MapRouteRepository {
    /// 固定仓库地址，下载路径仅取自 pathing 子树。
    private static let root = URL(string: "https://raw.githubusercontent.com/babalae/bettergi-scripts-list/main/")!

    /// 目录树只解码浏览所需字段。
    private struct Index: Decodable {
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
    }

    /// 只在用户打开仓库时请求索引。
    static func load() async throws -> [Item] {
        try parse(try await fetch("repo.json", limit: 20_000_000))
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
                result.append(Item(id: path, category: parents.first ?? "其他", name: name,
                                   detail: detail, summary: node.description ?? ""))
            }
        }
        for node in index.indexes.first(where: { $0.name == "pathing" && $0.type == "directory" })?.children ?? [] {
            visit(node, parents: [])
        }
        guard !result.isEmpty else { throw MapRouteError("仓库索引中没有找到地图路线。") }
        return result
    }

    /// 按用户选择下载正文，不在本地执行或保存未经检查的内容。
    static func read(_ item: Item) async throws -> MapRoute {
        let data = try await fetch("repo/pathing/" + item.id, limit: 2_000_000)
        let route = try MapRoute(data: data)
        guard route.points.count <= 5000 else { throw MapRouteError("此路线超过 5000 个点，请拆分后导入。") }
        return route
    }

    /// 统一处理网络失败与超大响应，拒绝去往其他主机的结果。
    private static func fetch(_ path: String, limit: Int) async throws -> Data {
        var request = URLRequest(url: root.appending(path: path, directoryHint: .notDirectory))
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", http.url?.host == root.host else {
            throw MapRouteError("无法读取官方仓库文件，请刷新索引或检查网络。")
        }
        guard data.count <= limit else { throw MapRouteError("仓库文件过大。") }
        return data
    }
}
