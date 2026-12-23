import SwiftUI

/// macOS 一条龙页面。任务和进度由主模型保存，离开页面不会结束流程。
struct OneDragonPage: View {
    /// 共用任务调度和当前游戏窗口。
    let model: GameProbeModel
    /// 打开本机配置组编辑器。
    let openGroups: () -> Void
    /// 当前方案及本轮进度。
    private var flow: OneDragonFlow { model.oneDragon }
    /// 待确认的配置操作。
    @State private var editTitle = ""
    /// 配置名输入框。
    @State private var name = ""
    /// 弹出名称编辑框。
    @State private var editing = false
    /// 删除前明确确认，保留调度器原始配置。
    @State private var deleting = false
    /// 多选弹窗关闭前不修改已保存的方案。
    @State private var choosing = false
    /// 配置损坏或运行期间不允许改动任务。
    private var locked: Bool { flow.running || flow.loadError != nil }

    var body: some View {
        let plan = flow.current
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("一条龙").font(.title2.bold())
                Picker("配置", selection: Binding(get: { flow.current.id }, set: flow.select)) {
                    ForEach(flow.plans) { Text($0.name).tag($0.id) }
                }.labelsHidden().frame(maxWidth: 195).disabled(locked)
                Menu {
                    Button("新增配置") { prompt("新增配置", value: "") }
                    Button("复制配置") { prompt("复制配置", value: plan.name + " 副本") }
                    Button("重命名") { prompt("重命名", value: plan.name) }
                    Divider()
                    Button("删除配置…", role: .destructive) { deleting = true }.disabled(flow.plans.count < 2)
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().disabled(locked).accessibilityLabel("管理配置")
                Spacer()
                if flow.running {
                    if flow.hasNext {
                        Button(flow.waiting ? "继续" : (flow.pauseRequested ? "取消暂停" : "本组后暂停"),
                               action: flow.togglePause)
                    }
                    Button("停止", systemImage: "stop.fill", action: model.stopOneDragon)
                } else {
                    Button("启动", systemImage: "play.fill") { model.startOneDragon() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canStartMapTask || flow.loadError != nil || !plan.steps.contains(where: \.enabled))
                }
            }
            HStack {
                Text("任务列表").font(.headline)
                Text("\(plan.steps.filter(\.enabled).count) / \(plan.steps.count) 已启用").foregroundStyle(.secondary)
                Spacer()
                Button("管理配置组", action: openGroups).disabled(!model.canStartMapTask)
                Button("添加配置组", systemImage: "plus") {
                    if model.maps.groups.isEmpty { openGroups() } else { choosing = true }
                }.disabled(locked || !model.canStartMapTask)
            }
            if plan.steps.isEmpty {
                ContentUnavailableView("尚未添加任务", systemImage: "list.bullet.rectangle",
                    description: Text("点「添加配置组」按勾选顺序加入任务，启动后从上到下逐组执行。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                FluentScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(plan.steps.enumerated()), id: \.element.id) { index, step in
                            row(step, index: index)
                        }
                    }
                }
            }
            Toggle("配置组失败后继续下一组", isOn: Binding(get: { flow.current.continueOnError },
                set: { value in flow.edit { $0.continueOnError = value } }))
                .toggleStyle(.checkbox).disabled(locked)
                .help("关闭时遇到失败就停止，主动取消始终停止。")
            VStack(alignment: .leading, spacing: 4) {
                if let error = flow.loadError {
                    Text(error).foregroundStyle(.orange)
                } else if flow.message.isEmpty {
                    Text(model.musicStartBlockReason ?? "配置自动保存。组内沿用调度器的启用项、执行顺序和重复次数。")
                        .foregroundStyle(.secondary)
                } else {
                    Text(flow.message).fontWeight(.medium)
                    if flow.running && !flow.waiting { Text(model.status).foregroundStyle(.secondary) }
                }
            }
            .font(.callout).lineLimit(4).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .sheet(isPresented: $choosing) {
            OneDragonGroupPicker(groups: model.maps.groups, append: flow.append)
        }
        .alert(editTitle, isPresented: $editing) {
            TextField("配置名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") { flow.namePlan(name, create: editTitle != "重命名", copy: editTitle == "复制配置") }
        }
        .alert("删除「\(plan.name)」？", isPresented: $deleting) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { flow.removePlan() }
        } message: { Text("仅删除此一条龙配置。调度器配置组和路线文件会保留。") }
    }

    /// 配置名称编辑只在确定后提交。
    private func prompt(_ title: String, value: String) {
        editTitle = title
        name = value
        editing = true
    }

    /// 单项状态、起点和排序均以步骤标识为准。
    private func row(_ step: OneDragonFlow.Step, index: Int) -> some View {
        let active = flow.active == step.id
        let group = model.maps.groups.first { $0.id == step.groupID }
        let title = group?.name ?? step.savedName + "（已移除）"
        let enabled = group?.entries.filter(\.enabled).count ?? 0
        let detail = group == nil ? "请重新添加或停用此项。" : "已启用 \(enabled) / \(group?.entries.count ?? 0) 项"
        return HStack(spacing: 10) {
            Toggle(title, isOn: Binding(get: { step.enabled }, set: { enabled in
                flow.edit { plan in
                    guard let position = plan.steps.firstIndex(where: { $0.id == step.id }) else { return }
                    plan.steps[position].enabled = enabled
                }
            })).toggleStyle(.checkbox).labelsHidden().disabled(locked)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(index + 1). \(title)").fontWeight(.medium).lineLimit(2)
                Text(flow.results[step.id] ?? detail)
                    .font(.callout).foregroundColor(enabled == 0 ? .orange : .secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if active { ProgressView().controlSize(.small) }
            if !flow.running {
                Button { move(step, by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0 || locked).help("上移")
                Button { move(step, by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index + 1 == flow.current.steps.count || locked).help("下移")
                Menu {
                    Button("从此执行") { model.startOneDragon(from: step.id) }
                        .disabled(!model.canStartMapTask || !step.enabled)
                    Button("移除此项", role: .destructive) { remove(step) }
                } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).fixedSize().disabled(locked).accessibilityLabel("任务操作")
            }
        }
        .padding(12)
        .background(active ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 8))
        .contextMenu {
            Button("从此执行") { model.startOneDragon(from: step.id) }
                .disabled(!model.canStartMapTask || locked || !step.enabled)
            Button("移除此项", role: .destructive) { remove(step) }.disabled(locked)
        }
    }

    /// 移动时使用实时下标，避免快速连续点击越界。
    private func move(_ step: OneDragonFlow.Step, by offset: Int) {
        flow.edit { plan in
            guard let i = plan.steps.firstIndex(where: { $0.id == step.id }),
                  plan.steps.indices.contains(i + offset) else { return }
            plan.steps.swapAt(i, i + offset)
        }
    }

    /// 仅从当前方案移除该步骤。
    private func remove(_ step: OneDragonFlow.Step) {
        flow.edit { $0.steps.removeAll { $0.id == step.id } }
    }
}

/// 把勾选序号显示在组名旁边，确认后按序追加到当前方案。
private struct OneDragonGroupPicker: View {
    /// 调度器中现有的配置组。
    let groups: [MapDispatchGroup]
    /// 用户确认后一次性保存。
    let append: ([MapDispatchGroup]) -> Void
    /// 关闭选择窗口。
    @Environment(\.dismiss) private var dismiss
    /// 用数组保留勾选顺序，取消后重新勾选会排到末尾。
    @State private var order: [UUID] = []

    var body: some View {
        let available = groups.filter { $0.entries.contains(where: \.enabled) }
        VStack(alignment: .leading, spacing: 12) {
            Text("添加配置组").font(.title2.bold())
            Text("按勾选顺序执行。灰色的组没有启用项，请先在「管理配置组」中设置。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List(groups) { group in
                let count = group.entries.filter(\.enabled).count
                HStack {
                    Toggle(group.name, isOn: Binding(get: { order.contains(group.id) }, set: { selected in
                        order.removeAll { $0 == group.id }
                        if selected { order.append(group.id) }
                    })).toggleStyle(.checkbox).disabled(count == 0)
                    Spacer()
                    if let index = order.firstIndex(of: group.id) {
                        Text("第 \(index + 1) 组").foregroundStyle(Color.accentColor)
                    }
                    Text("\(count) 项").foregroundStyle(.secondary)
                }.padding(.vertical, 4)
            }
            HStack {
                Button("全选") {
                    order.append(contentsOf: available.map(\.id).filter { !order.contains($0) })
                }.disabled(available.count == order.count)
                Button("清空") { order = [] }.disabled(order.isEmpty)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("添加（\(order.count)）") {
                    append(order.compactMap { id in available.first { $0.id == id } })
                    dismiss()
                }.buttonStyle(.borderedProminent).disabled(order.isEmpty)
            }
        }.padding(20).frame(width: 480, height: 395)
    }
}
