import Foundation

/// 隔离验证方案保存、调度组顺序和取消信号。不创建游戏会话或发送输入。
@main @MainActor
enum OneDragonChecks {
    /// 真实配置文件只写入本次测试临时目录。
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = MapDispatchGroup(name: "甲", entries: [.init(file: "a.json", repeats: 2), .init(file: "skip.json", enabled: false)])
        let second = MapDispatchGroup(name: "乙", entries: [.init(file: "b.json")])
        let groups = [first, second]
        let a = OneDragonFlow.Step(first)
        let b = OneDragonFlow.Step(second)
        var other = OneDragonFlow.Step(MapDispatchGroup(name: "已停用"))
        other.enabled = false
        let initial = OneDragonFlow(directory: root)
        precondition((try? initial.prepare(groups: groups)) == nil)
        initial.edit { $0.steps = [a, other, b] }
        initial.namePlan("新方案", create: true, copy: true)
        initial.edit { $0.steps.swapAt(0, 2) }

        // 重新创建会话，检查选择、顺序、组改名和被移除的组。
        let flow = OneDragonFlow(directory: root)
        precondition(flow.current.name == "新方案" && flow.current.steps == [b, other, a])
        var renamed = first
        renamed.name = "甲改名"
        let empty = MapDispatchGroup(id: second.id, name: "已清空")
        precondition((try? flow.prepare(groups: [first, empty])) == nil)
        precondition((try? flow.prepare(groups: [first])) == nil)
        precondition((try? flow.prepare(groups: groups, from: other.id)) == nil)
        let tail = try flow.prepare(groups: [renamed], from: a.id)
        precondition(tail.count == 1 && tail[0].group.name == renamed.name)
        precondition(tail[0].group.entries == [first.entries[0]] && first.entries.count == 2)
        precondition((try? flow.prepare(groups: groups)) == nil)
        flow.edit { $0.steps = [] }
        precondition(flow.current.steps.count == 3)
        flow.finish(cancelled: true)
        var recorded: [UUID] = []
        let list = try flow.prepare(groups: groups)
        try await flow.execute(list) { group in
            recorded.append(group.id)
        }
        precondition(recorded == [second.id, first.id] && flow.results.count == 2)
        flow.finish(cancelled: false)

        // 首项失败时按配置决定是否继续，取消不受该策略影响。
        for allow in [false, true] {
            flow.edit { $0.continueOnError = allow }
            let tasks = try flow.prepare(groups: groups)
            recorded.removeAll()
            do {
                try await flow.execute(tasks) { group in
                    recorded.append(group.id)
                    if group.id == second.id { throw MapRouteError("离线模拟失败") }
                }
                precondition(allow)
            } catch is MapRouteError { precondition(!allow) }
            precondition(recorded.count == (allow ? 2 : 1) && flow.results[b.id]?.contains("失败") == true)
            flow.finish(cancelled: false)
        }
        // 组间暂停必须等当前组完成，继续后只执行剩余组，取消后不再启动下一组。
        for cancel in [false, true] {
            let tasks = try flow.prepare(groups: groups)
            let task = Task { @MainActor in
                try await flow.execute(tasks) { group in
                    if group.id == second.id { flow.togglePause() }
                }
            }
            while !flow.waiting { await Task.yield() }
            precondition(flow.results[b.id] != nil && flow.results[a.id] == nil)
            if cancel { task.cancel() } else { flow.togglePause() }
            do { try await task.value; precondition(!cancel) }
            catch is CancellationError { precondition(cancel) }
            precondition((flow.results[a.id] == nil) == cancel)
            flow.finish(cancelled: cancel)
            precondition(!flow.running && !flow.waiting && !flow.pauseRequested)
        }
        // 批量追加保留勾选顺序，一个组可在同一方案中执行多次。
        flow.edit { $0.steps = [] }
        flow.append([second, first, second])
        let repeated = try flow.prepare(groups: groups)
        precondition(repeated.map { $0.group.id } == [second.id, first.id, second.id])
        precondition(repeated[0].id != repeated[2].id)
        flow.finish(cancelled: false)
        flow.removePlan()
        precondition(flow.current.steps == [a, other, b])
        let file = root.appending(path: "OneDragonPlans.json")
        let broken = Data("invalid".utf8)
        try broken.write(to: file)
        let guarded = OneDragonFlow(directory: root)
        guarded.edit { $0.steps = [] }
        let unchanged = try Data(contentsOf: file)
        precondition(guarded.loadError != nil && unchanged == broken)
        print("一条龙配置、起点、排序、停用、缺失组、异常策略、暂停、取消及损坏保护检查通过。")
    }
}
