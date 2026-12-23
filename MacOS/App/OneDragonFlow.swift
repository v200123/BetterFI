import Foundation
import Observation

/// 本机一条龙方案、任务顺序和本次运行状态。方案只引用调度组，不复制路线和脚本。
@MainActor @Observable
final class OneDragonFlow {
    /// 相同配置组可重复加入，每个步骤分别启用、排序和记录结果。
    struct Step: Identifiable, Codable, Equatable {
        /// 不依赖列表下标，调整顺序后仍能定位正确的起点。
        var id = UUID()
        /// 按调度器标识引用配置组，组改名不会断开关联。
        let groupID: UUID
        /// 仅在原组已删除时用于提示。
        let savedName: String
        /// 不启用的步骤不参与执行及预检。
        var enabled = true

        /// 只保存引用，执行时再从调度器读取任务。
        init(_ group: MapDispatchGroup) {
            groupID = group.id
            savedName = group.name
        }
    }

    /// 本次执行的快照只包含启用的条目，保留类型、顺序和重复次数。
    struct RunItem {
        /// 对应当前方案中的步骤。
        let id: UUID
        /// 组内条目不会因运行时修改设置而变化。
        let group: MapDispatchGroup
    }

    /// 每个方案有独立的顺序、步骤开关和失败策略。
    struct Plan: Identifiable, Codable {
        /// 方案标识。
        var id = UUID()
        /// 用户指定的显示名。
        var name: String
        /// 按界面顺序保存的任务。
        var steps: [Step] = []
        /// 默认在失败后停止，避免下一步在不符合预期的界面继续操作。
        var continueOnError = false
    }

    /// 单文件原子保存方案和上次选择。
    private struct Settings: Codable {
        /// 全部本地方案。
        var plans: [Plan]
        /// 当前使用的方案。
        var selected: UUID
    }

    /// 保存到应用支持目录，与原有路线和调度器文件相互独立。
    private let file: URL
    /// 最近一次加载或成功保存的配置。
    private var settings: Settings
    /// 可供选择的方案。
    var plans: [Plan] { settings.plans }
    /// 读取时已核对选中的方案存在。
    var current: Plan { plans.first { $0.id == settings.selected } ?? plans[0] }
    /// 配置损坏时保留原文件，禁止用默认方案覆盖。
    private(set) var loadError: String?
    /// 执行期间禁止编辑方案或二次启动。
    private(set) var running = false
    /// 当前运行项。
    private(set) var active: UUID?
    /// 只保留本次逐项结果，切换页面不丢失。
    private(set) var results: [UUID: String] = [:]
    /// 页面上的准备、错误和结束摘要。
    var message = ""
    /// 等当前组完成后在下一组之前暂停。
    private(set) var pauseRequested = false
    /// 只有存在下一组时才允许预约暂停。
    private(set) var hasNext = false
    /// 组间暂停时不发送任何输入。
    private(set) var waiting = false

    /// 本机没有配置时建立空方案，首次选择由用户决定。
    init(directory: URL = BetterFIPaths.applicationSupport) {
        file = directory.appending(path: "OneDragonPlans.json")
        let initial = Plan(name: "默认配置")
        settings = Settings(plans: [initial], selected: initial.id)
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                let saved = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: file))
                guard saved.plans.contains(where: { $0.id == saved.selected }),
                      Set(saved.plans.map(\.id)).count == saved.plans.count,
                      saved.plans.allSatisfy({ Set($0.steps.map(\.id)).count == $0.steps.count }) else {
                    throw MapRouteError("方案标识无效。")
                }
                settings = saved
            } catch { loadError = "无法读取 OneDragonPlans.json，已保留原文件。\(error.localizedDescription)" }
        }
    }

    /// 仅在成功写盘后切换当前配置。
    private func save(_ updated: Settings) {
        guard !running, loadError == nil else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: file, options: .atomic)
            settings = updated
            results = [:]
            message = ""
        } catch { message = "配置未保存。\(error.localizedDescription)" }
    }

    /// 切换到已存在的方案。
    func select(_ id: UUID) {
        guard plans.contains(where: { $0.id == id }) else { return }
        save(Settings(plans: plans, selected: id))
    }

    /// 对当前方案进行一次编辑并保存。
    func edit(_ change: (inout Plan) -> Void) {
        var updated = settings
        guard let index = updated.plans.firstIndex(where: { $0.id == settings.selected }) else { return }
        change(&updated.plans[index])
        save(updated)
    }

    /// 新建、复制和重命名均需使用不重复的非空名称。
    func namePlan(_ input: String, create: Bool, copy: Bool) {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !plans.contains(where: { $0.name == name && (create || $0.id != current.id) }) else {
            message = "请填写不重复的配置名称。"
            return
        }
        if create {
            var plan = copy ? current : Plan(name: name)
            plan.id = UUID()
            plan.name = name
            save(Settings(plans: plans + [plan], selected: plan.id))
        } else { edit { $0.name = name } }
    }

    /// 删除方案不影响调度器和本地路线，保留至少一个方案。
    func removePlan() {
        let rest = plans.filter { $0.id != current.id }
        guard let first = rest.first else { return }
        save(Settings(plans: rest, selected: first.id))
    }

    /// 按用户的勾选顺序批量追加，允许跨批次复用同一组。
    func append(_ groups: [MapDispatchGroup]) {
        edit { $0.steps.append(contentsOf: groups.map(Step.init)) }
    }

    /// 一次性检查所有计划运行的组。已删除或没有启用项的组必须先处理。
    func prepare(groups: [MapDispatchGroup], from id: UUID? = nil) throws -> [RunItem] {
        guard !running, loadError == nil else { throw MapRouteError("一条龙正在运行或配置不可用。") }
        let plan = current
        let start = id.flatMap { selected in plan.steps.firstIndex { $0.id == selected && $0.enabled } }
        if id != nil && start == nil { throw MapRouteError("起始任务不存在或已停用。") }
        var items: [RunItem] = []
        for step in plan.steps.dropFirst(start ?? 0) where step.enabled {
            guard var group = groups.first(where: { $0.id == step.groupID }) else {
                throw MapRouteError("配置组「\(step.savedName)」已删除，请重新添加或停用该项。")
            }
            group.entries.removeAll { !$0.enabled }
            guard !group.entries.isEmpty else { throw MapRouteError("「\(group.name)」没有启用项，请先检查调度器。") }
            items.append(RunItem(id: step.id, group: group))
        }
        guard !items.isEmpty else { throw MapRouteError("请先添加并启用配置组。") }
        results = [:]
        message = "正在准备 \(items.count) 个配置组…"
        running = true
        return items
    }

    /// 切换组间暂停，正在执行的路线不会被拦腰打断。
    func togglePause() {
        guard running, hasNext else { return }
        pauseRequested.toggle()
    }

    /// 每次只等待一个组的实际执行结果，取消信号始终优先于失败后继续的设置。
    func execute(_ items: [RunItem], perform: (MapDispatchGroup) async throws -> Void) async throws {
        var failures = 0
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            active = item.id
            hasNext = index + 1 < items.count
            message = "\(index + 1) / \(items.count) · \(item.group.name)"
            do {
                try await perform(item.group)
                try Task.checkCancellation()
                results[item.id] = "已完成"
            } catch is CancellationError {
                message = "已停止一条龙。"
                results[item.id] = "已停止"
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                failures += 1
                results[item.id] = "失败 · " + error.localizedDescription
                guard current.continueOnError else {
                    message += " · " + error.localizedDescription
                    throw error
                }
            }
            if hasNext && pauseRequested {
                active = nil
                waiting = true
                message = "已暂停 · 下一组「\(items[index + 1].group.name)」"
                defer { waiting = false }
                while pauseRequested { try await Task.sleep(for: .milliseconds(150)) }
            }
        }
        message = "一条龙结束 · 共 \(items.count) 组，完成 \(items.count - failures) 组，失败 \(failures) 组。"
    }

    /// 在独占任务释放时清除运行标记，也处理尚未执行第一步就被取消的情况。
    func finish(cancelled: Bool) {
        if cancelled {
            if let active, results[active] == nil { results[active] = "已停止" }
            message = "已停止一条龙。"
        }
        active = nil
        waiting = false
        pauseRequested = false
        hasNext = false
        running = false
    }
}
