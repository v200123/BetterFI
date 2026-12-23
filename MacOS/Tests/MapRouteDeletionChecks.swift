import Foundation

/// 使用临时路线和模拟废纸篓，所有读写都限定在测试目录中。
@main
enum MapRouteDeletionChecks {
    /// 生成嵌套同名文件、混合调度项，并注入文件移动和持久化失败。
    static func main() throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let root = base.appending(path: "AutoPathing", directoryHint: .isDirectory)
        let bin = base.appending(path: "Trash", directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: base) }

        /// 创建只属于本次测试的路线文件。
        func make(_ path: String) throws -> URL {
            let file = root.appending(path: path)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(#"{"positions":[{"x":1,"y":2}]}"#.utf8).write(to: file)
            return file
        }

        /// 模拟系统给废纸篓中的同名文件分配独立位置。
        func move(_ url: URL) throws -> URL {
            let dest = bin.appending(path: UUID().uuidString)
            try manager.moveItem(at: url, to: dest)
            return dest
        }

        try manager.createDirectory(at: bin, withIntermediateDirectories: true)
        let a = try make("甲/路线.json")
        let b = try make("乙/路线.json")
        let c = try make("丙.json")
        let nested = MapDispatchGroup.Entry(file: "甲\\路线.json", enabled: false)
        let duplicate = MapDispatchGroup.Entry(file: "甲/路线.json", repeats: 3)
        let script = MapDispatchGroup.Entry(file: "甲/路线.json", kind: .script)
        let other = MapDispatchGroup.Entry(file: "乙/路线.json")
        let groups = [MapDispatchGroup(name: "一", entries: [nested, other, duplicate, script]),
                      MapDispatchGroup(name: "二", entries: [duplicate])]
        let plan = try MapRouteDeletion(files: [a, c, a], groups: groups, directory: root)
        precondition(plan.items.count == 2 && plan.items[0].groupNames == ["一", "二"])
        precondition(plan.targets(includingReferenced: false).map(\.id) == [c])

        // 路线库外文件、符号链接和非 JSON 文件不能进入确认列表。
        let link = root.appending(path: "链接.json")
        try manager.createSymbolicLink(at: link, withDestinationURL: a)
        let outside = base.appending(path: "其他.json")
        try Data().write(to: outside)
        for url in [link, outside, try make("说明.txt")] {
            precondition((try? MapRouteDeletion(files: [url], groups: groups, directory: root)) == nil)
        }

        // 弹窗打开后新增的引用必须重新确认。
        var changed = groups
        changed[0].entries.append(.init(file: "丙.json"))
        let stale = try? plan.apply(groups: changed, includingReferenced: true, trash: move) { _ in
            preconditionFailure("不应覆盖变更后的调度器")
        }
        precondition(stale == nil && manager.fileExists(atPath: c.path))

        // 批量移动中断或保存调度器失败时，移动过的文件都应回到原位。
        for failDuringMove in [true, false] {
            let result = try? plan.apply(groups: groups, includingReferenced: true, trash: { url in
                if failDuringMove && url == c { throw CocoaError(.fileWriteNoPermission) }
                return try move(url)
            }, save: { _ in throw CocoaError(.fileWriteOutOfSpace) })
            precondition(result == nil && manager.fileExists(atPath: a.path) && manager.fileExists(atPath: c.path))
        }

        // 未授权移除引用时只删除未使用的路线，不写配置。
        let unreferenced = try plan.apply(groups: groups, includingReferenced: false, trash: move) { _ in
            preconditionFailure("跳过引用时不应写配置")
        }
        precondition(unreferenced == [c] && !manager.fileExists(atPath: c.path))
        let single = try MapRouteDeletion(files: [a], groups: groups, directory: root)
        var saved = groups
        let removed = try single.apply(groups: groups, includingReferenced: true, trash: move) { saved = $0 }
        precondition(removed == [a] && !manager.fileExists(atPath: a.path) && manager.fileExists(atPath: b.path))
        precondition(saved[0].entries == [other, script] && saved[1].entries.isEmpty)
        precondition(saved.map(\.id) == groups.map(\.id))
        print("删除检查通过，覆盖单条、批量、同名、停用及重复引用、路径限制、确认失效与失败恢复。")
    }
}
