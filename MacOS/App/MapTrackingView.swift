import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 地图追踪入口，支持导入、地图选点、录制、编辑、导出和执行。
struct MapTrackingView: View {
    let model: GameProbeModel
    @State private var showsSettings = false
    @State private var isImporting = false
    /// 仅在手动打开后创建视频分析会话。
    @State private var learnsVideo = false
    /// 编辑器和地图追踪首页共用同一个仓库。
    @State private var showsRepository = false

    var body: some View {
        @Bindable var maps = model.maps
        BetterFIPageLayout(title: "地图追踪") {
            HStack {
                Button("新建路线", systemImage: "plus", action: maps.newRoute)
                Button("脚本仓库", systemImage: "archivebox") { showsRepository = true }
                Button("导入 JSON", systemImage: "square.and.arrow.down") { isImporting = true }
                Button("导出 JSON", systemImage: "square.and.arrow.up", action: export)
                    .disabled(maps.route.points.isEmpty)
                Spacer()
                Button("运行设置", systemImage: "gearshape") { showsSettings = true }
            }
            .disabled(!model.canStartMapTask)
            HStack(spacing: 12) {
                TextField("路线名称", text: $maps.route.name)
                    .modifier(FluentFieldStyle())
                Picker("地图", selection: $maps.route.mapName) {
                    if MapRouteScene(rawValue: maps.route.mapName) == nil { Text(maps.route.mapName).tag(maps.route.mapName) }
                    ForEach(MapRouteScene.allCases) { scene in Text(scene.title).tag(scene.rawValue) }
                }
                Picker("匹配", selection: $maps.route.matchingMethod) {
                    if !["TemplateMatch", "SIFT"].contains(maps.route.matchingMethod) {
                        Text(maps.route.matchingMethod).tag(maps.route.matchingMethod)
                    }
                    Text("模板匹配").tag("TemplateMatch")
                    Text("SIFT").tag("SIFT")
                }
            }
            .disabled(!model.canStartMapTask)

            HStack {
                Button("手动导航", systemImage: "location.north.line") {
                    do { try model.startNavigation(maps.route) }
                    catch { model.showMapError(error) }
                }
                .disabled(!model.canStartMapTask || maps.route.points.isEmpty)
                Button("视频路线学习", systemImage: "film") { learnsVideo = true }
                    .disabled(!model.canStartMapTask)
                Text("在大小地图显示路线，自己控制角色。").font(.callout).foregroundStyle(.secondary)
            }
            MapNavigationControls(model: model)
            MapRoutePlot(workspace: maps)
                .disabled(model.hasExclusiveTask)

            HStack {
                Button("读取当前位置", systemImage: "location.viewfinder") { model.locateRoutePoint(append: false) }
                    .disabled(model.hasExclusiveTask)
                if maps.isRecording {
                    Button("再录一点", systemImage: "plus.circle") { model.locateRoutePoint(append: true) }
                        .disabled(model.hasExclusiveTask)
                    Button("结束录制", systemImage: "stop.circle", action: model.stopRouteRecording)
                } else {
                    Button("开始录制", systemImage: "record.circle", action: model.beginRouteRecording)
                        .disabled(model.hasExclusiveTask)
                }
                Spacer()
                if maps.route.points.isEmpty {
                    Text("请先导入路线或添加路径点。").foregroundStyle(.secondary)
                } else if maps.isRecording {
                    Text("结束录制后可运行。").foregroundStyle(.secondary)
                } else if model.hasExclusiveTask {
                    Text("请等待当前任务结束。").foregroundStyle(.secondary)
                } else if model.isAutoPicking {
                    Text("运行期间会暂停实时拾取。").foregroundStyle(.secondary)
                }
                Button("运行路线", systemImage: "play.fill") { model.startRoute(maps.route) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canStartMapTask || maps.route.points.isEmpty)
            }
            if maps.isRecording {
                Text("在原神内按 Control–Option–R 添加路径点。").foregroundStyle(.secondary)
            }

            if let message = maps.executionMessage {
                Text(message).font(.callout).lineLimit(3).textSelection(.enabled)
            }
            MapRoutePointList(workspace: maps)
                .disabled(model.hasExclusiveTask)
        }
        .sheet(isPresented: $learnsVideo) { VideoRouteLearningView(model: model) }
        .sheet(isPresented: $showsRepository) {
            MapRouteRepositoryView(model: model, imported: maps.appendGroup)
        }
        .sheet(isPresented: $showsSettings) {
            MapRouteSettingsView(options: $maps.options) {
                do { try maps.saveOptions() } catch { model.showMapError(error) }
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            do {
                if let file = try result.get().first { try maps.open(file) }
            } catch { model.showMapError(error) }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        let route = model.maps.route
        panel.nameFieldStringValue = route.name + ".json"
        panel.directoryURL = model.maps.editingFile?.deletingLastPathComponent() ?? MapRouteLibrary.routes
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try MapRouteLibrary.save(route, to: url) } catch { model.showMapError(error) }
        }
    }
}
