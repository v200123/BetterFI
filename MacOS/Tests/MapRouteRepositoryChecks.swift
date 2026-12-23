import Foundation

/// 用隔离的本地目录和模拟下载器验证仓库，不连接网络或游戏。
@main
enum MapRouteRepositoryChecks {
    /// 记录索引请求与正文请求，逐次返回预设结果。
    private actor Requests {
        /// 按请求顺序提供测试数据，用完后模拟断网。
        private var responses: [Data]
        /// 保留每一次实际请求的相对路径。
        private var paths: [String] = []

        /// 以 UTF-8 原文创建模拟响应。
        init(_ responses: [String]) {
            self.responses = responses.map { Data($0.utf8) }
        }

        /// 没有下一条响应时仍记录请求，避免漏掉隐式联网。
        func fetch(_ path: String) throws -> Data {
            paths.append(path)
            guard !responses.isEmpty else { throw URLError(.notConnectedToInternet) }
            return responses.removeFirst()
        }

        /// 核对实际请求顺序和次数。
        func verify(_ expected: [String]) {
            precondition(paths == expected, "实际请求 \(paths)，预期 \(expected)")
        }
    }

    /// 缓存按条目更新时间失效，刷新失败不覆盖已验证的内容。
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let index = #"{"indexes":[{"type":"directory","name":"pathing","children":[{"type":"file","name":"样例.json","version":"1.0","lastUpdated":"first"}]}]}"#
        let newer = index.replacingOccurrences(of: "first", with: "second")
        let route = #"{"positions":[{"x":1,"y":2}]}"#
        let updated = #"{"positions":[{"x":3,"y":4}]}"#
        let file = "repo/pathing/样例.json"
        let requests = Requests([index, route, index, newer, updated, "{}"])
        let repo = MapRouteRepository(directory: dir) { path, _ in try await requests.fetch(path) }

        // 重开仓库、重复查看同一条路线均不重新请求。
        let first = try await repo.load()
        precondition(first.savedAt != nil && first.items.count == 1)
        _ = try await repo.read(first.items[0])
        let reopened = try await repo.load()
        _ = try await repo.read(reopened.items[0])
        await requests.verify(["repo.json", file])

        // 刷新只请求索引，变动的正文留到实际使用时才重新下载。
        let same = try await repo.load(refresh: true)
        _ = try await repo.read(same.items[0])
        let changed = try await repo.load(refresh: true)
        await requests.verify(["repo.json", file, "repo.json", "repo.json"])
        let newRoute = try await repo.read(changed.items[0])
        precondition(newRoute.points.first?.x == 3)
        let invalid = try? await repo.load(refresh: true)
        precondition(invalid == nil)
        await requests.verify(["repo.json", file, "repo.json", "repo.json", file, "repo.json"])

        // 新实例模拟重启。断网仍可浏览、读取，主动刷新失败后继续使用缓存。
        let offline = Requests([])
        let local = MapRouteRepository(directory: dir) { path, _ in try await offline.fetch(path) }
        let cached = try await local.load()
        let cachedRoute = try await local.read(cached.items[0])
        precondition(cachedRoute.points.first?.x == 3)
        await offline.verify([])
        let failed = try? await local.load(refresh: true)
        precondition(failed == nil)
        _ = try await local.load()
        await offline.verify(["repo.json"])

        // 损坏的索引和正文只重取对应文件，不能复用无效的地图数据。
        for url in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            try Data("invalid".utf8).write(to: url)
        }
        let repair = Requests([index, route])
        let repaired = MapRouteRepository(directory: dir) { path, _ in try await repair.fetch(path) }
        let restored = try await repaired.load()
        _ = try await repaired.read(restored.items[0])
        await repair.verify(["repo.json", file])
        print("仓库缓存检查通过，覆盖重开、断网、刷新失败、按版本更新和损坏恢复。")
    }
}
