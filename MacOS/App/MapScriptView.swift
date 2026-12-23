import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 地图路线脚本入口，运行本机 JavaScript 文件或 manifest.json 脚本包。
struct MapScriptView: View {
    let model: GameProbeModel
    @State private var script: URL?

    var body: some View {
        BetterFIPageLayout(title: "JS 脚本") {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    Text("选择调用 pathingScript 的 JavaScript 文件，或包含 manifest.json 的脚本目录。")
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("选择脚本", systemImage: "folder", action: chooseScript)
                        Text(script?.lastPathComponent ?? "尚未选择脚本")
                            .textSelection(.enabled)
                            .lineLimit(1)
                        Spacer()
                        Button("运行脚本", systemImage: "play.fill", action: run)
                            .buttonStyle(.borderedProminent)
                            .disabled(script == nil)
                    }
                    Button("打开用户路线目录", systemImage: "folder", action: openRoutes)
                    if let message = model.maps.executionMessage {
                        Text(message).font(.callout).lineLimit(2).textSelection(.enabled)
                    }
                }
                .padding(8)
                .disabled(!model.canStartMapTask)
            } label: {
                Text("地图追踪脚本")
            }
        }
    }

    private func chooseScript() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.javaScript]
        panel.allowsMultipleSelection = false
        panel.begin { response in if response == .OK { script = panel.url } }
    }

    private func run() {
        if let script { model.startMapScript(script) }
    }

    private func openRoutes() {
        do {
            try FileManager.default.createDirectory(at: MapRouteLibrary.routes, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([MapRouteLibrary.routes])
        } catch { model.showMapError(error) }
    }
}
