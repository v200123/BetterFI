import Foundation

/// 删除前冻结路线和调度器引用。只允许操作路线库中的普通 JSON 文件。
struct MapRouteDeletion: Identifiable {
    /// 每次确认都使用新的选择和引用快照。
    let id = UUID()
    /// 保留列表顺序，方便核对同名路线。
    let items: [Item]
    /// 文件移动后路径已失效，预先记录对应的调度器原始路径。
    private let referencedPaths: Set<String>
    /// 当前路线库根目录，测试时使用独立目录。
    private let directory: URL

    /// 一条待确认的路线及引用它的组，同组重复引用仅显示一次组名。
    struct Item: Identifiable, Equatable {
        /// 供列表和文件操作共用的原始 URL。
        let id: URL
        /// 相对于路线库的路径，包含子目录。
        let path: String
        /// 防止确认期间文件被同名新文件替换。
        let fileNumber: UInt64
        /// 识别原地修改的文件。
        let modified: Date?
        /// 包括停用的调度项。
        var groupNames: [String] = []
    }

    /// 按调度器实际使用的路径解析规则核对，不依赖名称或勾选状态。
    init(files: [URL], groups: [MapDispatchGroup], directory: URL = MapRouteLibrary.routes) throws {
        self.directory = directory
        let root = directory.standardizedFileURL
        let prefix = root.path + "/"
        var rows: [Item] = []
        var indices: [String: Int] = [:]
        for file in files {
            let url = file.standardizedFileURL
            let path = url.path
            guard file.isFileURL, path.hasPrefix(prefix), url.pathExtension.lowercased() == "json",
                  url.resolvingSymlinksInPath().path == path,
                  root.resolvingSymlinksInPath().path == root.path else {
                throw MapRouteError("只能删除路线目录中的 JSON 文件，不能删除链接。")
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let number = attributes[.systemFileNumber] as? NSNumber else {
                throw MapRouteError("路线文件不可用，请刷新列表后重试。")
            }
            guard indices[path] == nil else { continue }
            indices[path] = rows.count
            rows.append(Item(id: file, path: String(path.dropFirst(prefix.count)), fileNumber: number.uint64Value,
                             modified: attributes[.modificationDate] as? Date))
        }

        // 调度器可使用反斜杠、嵌套目录或相对路径，JS 项不按路线文件处理。
        var paths = Set<String>()
        for group in groups {
            var matched = Set<Int>()
            for entry in group.entries where entry.kind == .route {
                guard let url = try? MapRouteLibrary.resolve(entry.file, under: root),
                      let index = indices[url.path] else { continue }
                paths.insert(entry.file)
                if matched.insert(index).inserted { rows[index].groupNames.append(group.name) }
            }
        }
        items = rows
        referencedPaths = paths
    }

    /// 默认跳过有引用的路线，仅在用户明确勾选后移除对应调度项。
    func targets(includingReferenced: Bool) -> [Item] {
        includingReferenced ? items : items.filter { $0.groupNames.isEmpty }
    }

    /// 确认时再核对文件与引用。先移到废纸篓，全部成功后才一次性保存配置。
    func apply(groups: [MapDispatchGroup], includingReferenced: Bool,
               trash: (URL) throws -> URL = moveToTrash,
               save: ([MapDispatchGroup]) throws -> Void) throws -> [URL] {
        let current = try Self(files: items.map(\.id), groups: groups, directory: directory)
        guard current.items == items, current.referencedPaths == referencedPaths else {
            throw MapRouteError("路线文件或调度器引用已变化，请重新确认。")
        }
        let selected = targets(includingReferenced: includingReferenced)
        guard !selected.isEmpty else { return [] }
        var moved: [(source: URL, destination: URL)] = []
        do {
            for item in selected {
                moved.append((item.id, try trash(item.id)))
            }
            if includingReferenced && !referencedPaths.isEmpty {
                var updated = groups
                for index in updated.indices {
                    updated[index].entries.removeAll { $0.kind == .route && referencedPaths.contains($0.file) }
                }
                try save(updated)
            }
        } catch {
            // 不覆盖同时出现的同名文件，无法原位恢复时明确告知用户。
            var failed: [String] = []
            for pair in moved.reversed() {
                do { try FileManager.default.moveItem(at: pair.destination, to: pair.source) }
                catch { failed.append(pair.destination.lastPathComponent) }
            }
            if !failed.isEmpty {
                throw MapRouteError("删除失败，部分文件需从废纸篓恢复。\(failed.joined(separator: "、"))")
            }
            throw MapRouteError("删除未完成，已保留路线和配置组。\(error.localizedDescription)")
        }
        return moved.map(\.source)
    }

    /// 使用系统废纸篓并记录实际落点，禁止降级为永久删除。
    private static func moveToTrash(_ file: URL) throws -> URL {
        var destination: NSURL?
        try FileManager.default.trashItem(at: file, resultingItemURL: &destination)
        guard let destination else { throw MapRouteError("请到废纸篓核对 \(file.lastPathComponent)。") }
        return destination as URL
    }
}
