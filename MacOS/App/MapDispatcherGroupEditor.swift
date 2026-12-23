import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 组内任务支持启用、执行次数、顺序编辑和从选中项开始运行。
struct MapDispatcherGroupEditor: View {
    @Binding var group: MapDispatchGroup
    let model: GameProbeModel
    @State private var selected: UUID?
    @State private var importsRoutes = false

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                TextField("配置组名称", text: $group.name)
                    .modifier(FluentFieldStyle())
                ForEach($group.entries) { $entry in
                    HStack {
                        Toggle(isOn: $entry.enabled) {
                            Label(URL(fileURLWithPath: entry.file).lastPathComponent,
                                  systemImage: entry.kind == .route ? "map" : "doc.text")
                                .lineLimit(1)
                        }
                        Spacer()
                        if entry.kind == .route {
                            Button("导航", systemImage: "location.north.line") { model.navigateFile(entry.file) }
                                .help("在大小地图上显示此路线，不执行任务")
                        }
                        Stepper("\(entry.repeats) 次", value: $entry.repeats, in: 1...99)
                        Button {
                            selected = entry.id
                        } label: {
                            Image(systemName: selected == entry.id ? "largecircle.fill.circle" : "circle")
                        }
                        .accessibilityLabel("选择\(URL(fileURLWithPath: entry.file).lastPathComponent)")
                    }
                }
                HStack {
                    Button("添加路线", systemImage: "map") { importsRoutes = true }
                    Button("添加脚本", systemImage: "doc.text", action: chooseScript)
                    Spacer()
                    Button("上移选中项", systemImage: "arrow.up") { move(-1) }.disabled(!canMove(-1))
                    Button("下移选中项", systemImage: "arrow.down") { move(1) }.disabled(!canMove(1))
                    Button("移除选中项", systemImage: "minus.circle", action: remove)
                        .disabled(selected == nil)
                }
                HStack {
                    Spacer()
                    Button("从选中项运行") { model.startMapGroup(group, from: selected) }
                        .disabled(selected == nil)
                    Button("运行配置组", systemImage: "play.fill") { model.startMapGroup(group) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!group.entries.contains(where: \.enabled))
                }
            }
            .padding(8)
            .disabled(!model.canStartMapTask)
        } label: {
            Text("组内任务")
        }
        .fileImporter(isPresented: $importsRoutes, allowedContentTypes: [.json], allowsMultipleSelection: true) { result in
            do {
                for url in try result.get() { try addRoute(url) }
            } catch { model.showMapError(error) }
        }
    }

    private var index: Int? { group.entries.firstIndex { $0.id == selected } }

    private func canMove(_ offset: Int) -> Bool {
        guard let index else { return false }
        return group.entries.indices.contains(index + offset)
    }

    private func move(_ offset: Int) {
        guard let index, canMove(offset) else { return }
        group.entries.swapAt(index, index + offset)
    }

    private func remove() {
        guard let index else { return }
        group.entries.remove(at: index)
        selected = group.entries.dropFirst(index).first?.id ?? group.entries.last?.id
    }

    private func addRoute(_ url: URL) throws {
        let route = try MapRouteLibrary.read(url)
        let relative = try MapRouteLibrary.importRoute(route, named: url.lastPathComponent)
        let entry = MapDispatchGroup.Entry(file: relative)
        group.entries.append(entry)
        selected = entry.id
    }

    private func chooseScript() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.javaScript]
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let entry = MapDispatchGroup.Entry(file: url.path, kind: .script)
            group.entries.append(entry)
            selected = entry.id
        }
    }
}
