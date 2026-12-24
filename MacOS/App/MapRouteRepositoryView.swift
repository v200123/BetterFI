import SwiftUI

/// 从官方仓库批量挑选路线，先显示实际手柄兼容结果，再创建独立配置组。
struct MapRouteRepositoryView: View {
    /// 沿用当前运行设置和手柄方案。
    let model: GameProbeModel
    /// 地图页直接保存配置组，调度器沿用原有的选中和保存流程。
    let imported: (MapDispatchGroup) throws -> Void
    /// 关闭仓库时取消尚未完成的网络访问。
    @Environment(\.dismiss) private var dismiss
    /// 完整路线索引。
    @State private var items: [MapRouteRepository.Item] = []
    /// 按仓库目录筛选。
    @State private var category = ""
    /// 支持用空格组合地区、材料和作者。
    @State private var search = ""
    /// 选择状态独立于当前筛选。
    @State private var selected = Set<String>()
    /// 保存通过预检的原始路线，不在确认时重复请求网络。
    @State private var checked: [String: MapRoute] = [:]
    /// 预先显示手动传送所需的起点，避免运行后再切出游戏。
    @State private var starts: [String: String] = [:]
    /// 分别提示每条路线的阻塞点。
    @State private var issues: [String: String] = [:]
    /// 导入前集中展示所选路线和检查结果。
    @State private var reviewing = false
    /// 仅创建自动运行配置组时检查手柄，普通路线可以单独导入。
    @State private var createsGroup = false
    /// 缓存状态独立于下载进度和操作提示。
    @State private var cacheStatus = ""
    /// 网络和导入状态。
    @State private var message = ""
    /// 当前检查的生命周期。
    @State private var checking: Task<Void, Never>?
    /// 刷新索引时触发 SwiftUI 任务重建。
    @State private var reload = 0
    /// 是否正在加载目录。
    @State private var loading = false

    /// 搜索保持原始执行顺序。
    private var filtered: [MapRouteRepository.Item] {
        if reviewing { return items.filter { selected.contains($0.id) } }
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        return items.filter { item in
            (category.isEmpty || item.category == category) && words.allSatisfy { word in
                item.name.localizedCaseInsensitiveContains(word) || item.detail.localizedCaseInsensitiveContains(word)
            }
        }
    }

    /// 复用设置页的真实按键，防止用户把键盘 F 当成拾取。
    private var mapping: String {
        let layout = model.automationLayout
        func label(_ button: PlayCoverGame.EmulatedControllerButton) -> String { button.key(for: layout).name }
        return "\(layout.title) · 移动 WASD · 跳跃 \(label(.south)) · 冲刺 \(label(.rightShoulder)) · 普攻 \(label(.east)) · 拾取 \(label(.west)) · 战技 \(layout.rightTriggerLabel) · 爆发 \(label(.north))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("脚本仓库 · 地图路线").font(.title2.bold())
                Spacer()
                Text(cacheStatus).font(.caption).foregroundStyle(.secondary)
                if loading || checking != nil { ProgressView().controlSize(.small) }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(mapping).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("导入地图追踪和手动导航无需手柄。自动跑图请先检查手柄映射，传送需手动完成。")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            if !reviewing {
                HStack {
                    Picker("分类", selection: $category) {
                        Text("全部").tag("")
                        ForEach(Set(items.map(\.category)).sorted(), id: \.self) { Text($0).tag($0) }
                    }.frame(width: 165)
                    TextField("搜索路线、地区或作者", text: $search).textFieldStyle(.roundedBorder)
                    Button("刷新") { reload += 1 }.disabled(loading || checking != nil)
                        .help("联网更新索引。日常打开优先使用本地缓存，路线变更后按需重新下载。")
                }
            }
            let visible = filtered
            List(visible) { item in
                HStack(alignment: .top, spacing: 10) {
                    if !reviewing {
                        Toggle("选择", isOn: Binding(get: { selected.contains(item.id) }, set: {
                            if $0 { selected.insert(item.id) } else { selected.remove(item.id) }
                        })).toggleStyle(.checkbox).labelsHidden().disabled(checking != nil)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        if let issue = issues[item.id] {
                            Text(issue).foregroundStyle(.orange).textSelection(.enabled)
                        } else if let route = checked[item.id] {
                            if let start = starts[item.id] { Text(start).font(.callout).textSelection(.enabled) }
                            let tp = route.points.filter { $0.type == "teleport" }.count
                            let fights = route.points.filter { $0.action == "fight" }.count
                            Label("可导入 · \(route.points.count) 点 · 手动传送 \(tp) 次 · 战斗 \(fights) 处", systemImage: "checkmark.circle")
                                .font(.callout).foregroundStyle(.green)
                        }
                    }
                }.padding(.vertical, 3).help(item.summary)
            }.listStyle(.inset)
            if !message.isEmpty { Text(message).font(.callout).textSelection(.enabled) }
            HStack {
                if reviewing {
                    Button("返回选择") { resetReview() }
                    Spacer()
                    Button(createsGroup ? "导入可用路线并新建组（\(checked.count)）" : "保存到地图追踪（\(checked.count)）") { save() }
                        .buttonStyle(.borderedProminent)
                        .disabled(checking != nil || checked.isEmpty || !model.canStartMapTask)
                } else {
                    Text("共 \(visible.count) 条 · 已选 \(selected.count) 条").foregroundStyle(.secondary)
                    Button("清空选择") { selected.removeAll() }.disabled(selected.isEmpty || checking != nil)
                    Spacer()
                    Button("手动导航", systemImage: "location.north.line") { navigate() }
                        .disabled(loading || checking != nil || selected.count != 1 || !model.canStartMapTask)
                    Button("导入地图追踪") { checkSelection(forGroup: false) }
                        .disabled(loading || checking != nil || selected.isEmpty || !model.canStartMapTask)
                    Button("检查手柄映射") { checkSelection(forGroup: true) }
                        .buttonStyle(.borderedProminent).disabled(loading || checking != nil || selected.isEmpty)
                }
            }
        }
        .padding(20).frame(width: 715, height: 555)
        .task(id: reload) {
            loading = true
            defer { loading = false }
            message = reload == 0 ? "正在读取路线索引…" : "正在刷新官方路线索引…"
            do {
                let catalog = try await MapRouteRepository.shared.load(refresh: reload != 0)
                try Task.checkCancellation()
                items = catalog.items
                if let date = catalog.savedAt {
                    cacheStatus = "本地缓存 · " + date.formatted(date: .abbreviated, time: .shortened)
                } else {
                    cacheStatus = "索引未能保存，仅本次可用"
                }
                if !category.isEmpty, !items.contains(where: { $0.category == category }) { category = "" }
                selected.formIntersection(items.map(\.id))
                message = ""
            } catch {
                guard !Task.isCancelled else { return }
                message = items.isEmpty ? "无法读取路线索引，请检查网络后点击刷新。\(error.localizedDescription)"
                    : "刷新失败，继续使用原有索引。\(error.localizedDescription)"
            }
        }
        .onDisappear { checking?.cancel() }
    }

    /// 只读取单条 JSON，不检查动作键位，不写入配置组，也不执行策略。
    private func navigate() {
        guard selected.count == 1, let item = items.first(where: { selected.contains($0.id) }) else { return }
        message = "正在读取导航路线…"
        checking = Task {
            defer { checking = nil }
            do {
                let route = try await MapRouteRepository.shared.read(item)
                try Task.checkCancellation()
                try model.startNavigation(route)
                dismiss()
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }

    /// 从仓库顺序逐条检查；失败不影响同组选中的其他路线。
    private func checkSelection(forGroup: Bool) {
        let options = model.maps.options
        if forGroup && (options.useController != true || !model.controllerMode.enabled) {
            message = "请先开启首页「手柄模式」及地图追踪 → 运行设置 → 手柄跑图。"
            return
        }
        createsGroup = forGroup
        reviewing = true
        let selection = items.filter { selected.contains($0.id) }
        checking = Task {
            let catalog = try? MapTeleportCatalog.load()
            for (index, item) in selection.enumerated() {
                guard !Task.isCancelled else { return }
                message = "正在检查 \(index + 1) / \(selection.count)"
                do {
                    let route = try await MapRouteRepository.shared.read(item)
                    guard !Task.isCancelled else { return }
                    if forGroup { try model.validateControllerRoute(route, options: options) }
                    if let point = route.points.first, let scene = MapRouteScene(rawValue: route.mapName) {
                        let anchor = point.type == "teleport" ? catalog?.nearest(to: point, on: scene)?.1 : nil
                        let label: String
                        if let anchor, hypot(anchor.x - point.x, anchor.y - point.y) <= 12 {
                            label = [anchor.country, anchor.name].filter { !$0.isEmpty }.joined(separator: " · ")
                        } else {
                            label = scene.title
                        }
                        starts[item.id] = "起点 · \(label) · " + String(format: "X %.0f  Y %.0f", point.x, point.y)
                    }
                    checked[item.id] = route
                } catch {
                    guard !Task.isCancelled else { return }
                    issues[item.id] = error.localizedDescription
                }
            }
            message = "可导入 \(checked.count) 条，未通过 \(issues.count) 条。只会导入通过检查的路线。"
            checking = nil
        }
    }

    /// 放弃当前结果时不产生本机路线文件。
    private func resetReview() {
        checking?.cancel()
        checking = nil
        checked.removeAll()
        starts.removeAll()
        issues.removeAll()
        message = ""
        reviewing = false
    }

    /// 确认后按仓库顺序保存路线，保留已有同名文件和编辑器草稿。
    private func save() {
        let routes = items.filter { checked[$0.id] != nil }
        guard let first = routes.first else { return }
        var group = MapDispatchGroup(name: "手柄 · " + (routes.count == 1 ? String(first.name.dropLast(5)) : "\(first.category)等 \(routes.count) 条"))
        do {
            for item in routes {
                guard let route = checked[item.id] else { continue }
                if createsGroup { try model.validateControllerRoute(route, options: model.maps.options) }
                let path = try MapRouteLibrary.importRoute(route, named: item.name)
                if createsGroup { group.entries.append(.init(file: path)) }
            }
            if createsGroup {
                try imported(group)
            } else {
                model.maps.executionMessage = "已保存 \(routes.count) 条路线，请在地图追踪列表中打开。"
            }
            dismiss()
        } catch { message = error.localizedDescription }
    }
}
