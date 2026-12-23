import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 管理可持久化的路线配置组，按指定顺序运行路线和 JS 项目。
struct MapDispatcherView: View {
    let model: GameProbeModel
    @State private var groupID: UUID?
    /// 仓库仅在用户打开后加载索引。
    @State private var showsRepository = false

    var body: some View {
        @Bindable var maps = model.maps
        BetterFIPageLayout(title: "调度器") {
            HStack {
                Picker("配置组", selection: $groupID) {
                    if maps.groups.isEmpty { Text("尚无配置组").tag(nil as UUID?) }
                    ForEach(maps.groups) { group in Text(group.name).tag(Optional(group.id)) }
                }
                Button("脚本仓库", systemImage: "square.and.arrow.down") { showsRepository = true }
                Button("新建组", systemImage: "plus", action: addGroup)
                if let groupID, let index = maps.groups.firstIndex(where: { $0.id == groupID }) {
                    Button("复制组", systemImage: "plus.square.on.square") { duplicate(index) }
                    Button("移除组", systemImage: "minus.circle") { remove(index) }
                }
            }
            .disabled(!model.canStartMapTask)
            MapNavigationControls(model: model)
            if let message = maps.executionMessage {
                Text(message).font(.callout).lineLimit(3).textSelection(.enabled)
            }
            if let groupID, let index = maps.groups.firstIndex(where: { $0.id == groupID }) {
                MapDispatcherGroupEditor(group: $maps.groups[index], model: model)
                    .id(groupID)
            } else {
                ContentUnavailableView("尚无路线配置组", systemImage: "rectangle.3.group",
                                       description: Text("新建配置组后，可以把路线 JSON 和调用路线的 JS 脚本放在同一组运行。"))
            }
        }
        .sheet(isPresented: $showsRepository) {
            MapRouteRepositoryView(model: model) { group in
                maps.groups.append(group)
                groupID = group.id
            }
        }
        .onAppear { if groupID == nil { groupID = maps.groups.first?.id } }
        .onChange(of: maps.groups) { _, _ in
            do { try maps.saveGroups() } catch { model.showMapError(error) }
        }
    }

    private func addGroup() {
        let group = MapDispatchGroup(name: "路线配置组 \(model.maps.groups.count + 1)")
        model.maps.groups.append(group)
        groupID = group.id
    }

    private func duplicate(_ index: Int) {
        var value = model.maps.groups[index]
        value.id = UUID()
        value.name += " 副本"
        model.maps.groups.append(value)
        groupID = value.id
    }

    private func remove(_ index: Int) {
        model.maps.groups.remove(at: index)
        groupID = model.maps.groups.first?.id
    }
}
