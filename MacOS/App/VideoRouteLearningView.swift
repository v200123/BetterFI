import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 在地图追踪内选择本地文件或播放窗口，预览并保存提瓦特移动轨迹。
struct VideoRouteLearningView: View {
    /// 保存和导航复用主窗口的路线库。
    let model: GameProbeModel
    /// 退出时释放采样来源。
    @Environment(\.dismiss) private var dismiss
    /// 每次打开均使用独立学习会话。
    @State private var session = VideoRouteLearner()
    /// 仅点选视频窗口时请求系统窗口列表。
    @State private var pickingWindow = false
    /// 保存后的反馈与重复提交保护。
    @State private var saved = false
    /// 结果页仅展示选定路段，采样中只显示最近一段。
    private var fixes: [VideoRouteTrace.Fix] {
        let trace = session.trace
        return !session.running && trace.segments.indices.contains(session.selected)
            ? trace.segments[session.selected] : trace.preview
    }
    /// 只在结果已整理时允许导出。
    private var hasResults: Bool { !session.running && !session.trace.segments.isEmpty }
    /// 路线名称同时用于创建本机文件。
    private var title: String {
        let value = session.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "视频路线" : String(value.prefix(64))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("视频路线学习").font(.title2.bold())
                Spacer()
                Label("本机识别 · 提瓦特", systemImage: "desktopcomputer").foregroundStyle(.secondary)
                Button("关闭") { dismiss() }.disabled(session.running).keyboardShortcut(.cancelAction)
            }
            HStack {
                Button("本地视频", systemImage: "film", action: chooseMovie)
                Button("框选播放窗口", systemImage: "macwindow") { pickingWindow = true }
                Spacer()
                Picker("采样", selection: $session.rate) {
                    ForEach([2, 3, 5, 8], id: \.self) { Text("每秒 \($0) 帧").tag($0) }
                }.frame(width: 165)
            }
            .disabled(session.running || session.loading)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(session.movie == nil ? "视频小地图" : "框选小地图").font(.headline)
                    source
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    if let movie = session.movie { timeline(movie).disabled(session.running || session.loading) }
                    else {
                        Text(session.window.isConfigured ? "窗口采样使用实际经过时间，请保持原速播放。" : "支持 MP4、MOV、M4V，或浏览器中播放的攻略。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("轨迹预览").font(.headline)
                    VideoRoutePlot(fixes: fixes)
                    if hasResults {
                        Picker("路段", selection: $session.selected) {
                            ForEach(session.trace.segments.indices, id: \.self) { index in
                                let segment = session.trace.segments[index]
                                Text("\(index + 1) · \(Int(segment.first?.time ?? 0))–\(Int(segment.last?.time ?? 0)) 秒").tag(index)
                            }
                        }
                    }
                    Text("匹配 \(session.trace.matched) / \(session.trace.samples) 帧  ·  本段 \(fixes.count) 点")
                        .font(.callout).monospacedDigit()
                    Text("匹配率不代表定位精度。绿点为起点，黄点为终点。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.frame(width: 245)
            }
            if session.running {
                if session.movie != nil {
                    ProgressView(value: max(0, session.elapsed - session.start), total: session.end - session.start)
                } else {
                    Text("已采集 \(Int(session.elapsed)) 秒").monospacedDigit()
                }
            }
            Text(session.message).font(.callout).lineLimit(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Divider()
            HStack {
                TextField("路线名称", text: $session.name).textFieldStyle(.roundedBorder)
                    .disabled(saved || session.running)
                if session.running {
                    Button("结束并整理", action: session.stop)
                } else {
                    Button(hasResults ? "重新学习" : "开始学习") {
                        saved = false
                        session.begin()
                    }
                    .disabled(!session.ready)
                    if hasResults {
                        Button("导出本段", action: export)
                        Button("导航本段", action: navigate)
                        Button(saved ? "已保存" : "保存全部到调度器", action: save)
                            .buttonStyle(.borderedProminent).disabled(saved)
                    }
                }
            }.disabled(session.loading)
            Text("仅提取移动坐标，不上传视频或保存截图。传送、战斗、攀爬和拾取需自行操作，建议先手动导航复核。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20).frame(width: 820, height: 600)
        .interactiveDismissDisabled(session.running)
        .sheet(isPresented: $pickingWindow) { GuideMapPicker(source: session.window) }
        .onChange(of: session.window.revision) {
            if session.window.isConfigured { saved = false; session.useWindow() }
        }
        .onDisappear { session.stop() }
    }

    /// 学习时只显示送往识别进程的小地图，完整图只用于用户框选。
    @ViewBuilder private var source: some View {
        if session.loading {
            ProgressView()
        } else if session.running, let tile = session.tile {
            Image(decorative: tile, scale: 1).resizable().scaledToFit().padding(8)
        } else if let preview = session.preview {
            GuideMapPicker.canvas(preview, selection: $session.area).allowsHitTesting(!session.running)
        } else if session.window.isConfigured {
            VStack {
                Image(systemName: "macwindow").font(.largeTitle)
                Text(session.window.title).lineLimit(2)
                Text("已框选播放窗口").foregroundStyle(.secondary)
            }.padding()
        } else {
            ContentUnavailableView("选择攻略视频", systemImage: "film",
                description: Text("让小地图保持朝北，沿圆框对角拖动选区。"))
        }
    }

    /// 拖动预览条选择片头后的清晰画面，分析范围可以只包含一段路线。
    private func timeline(_ movie: VideoRouteMovie) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("预览 \(Int(session.previewTime)) 秒").monospacedDigit()
                Slider(value: $session.previewTime, in: 0...max(0.01, movie.duration - 0.1)) { editing in
                    if !editing { Task { await session.seek() } }
                }
            }
            HStack {
                Text("起止秒数")
                TextField("开始", value: $session.start, format: .number.precision(.fractionLength(0...2)))
                Text("至")
                TextField("结束", value: $session.end, format: .number.precision(.fractionLength(0...2)))
                Text("共 \(Int(movie.duration.rounded(.up))) 秒")
            }.textFieldStyle(.roundedBorder)
            Text(session.area.width < 64 ? "沿小地图圆框拖出正方形，至少 64 × 64 像素。" : "已框选 \(Int(session.area.width)) 像素 · 可重新拖动调整")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// 文件选择不触发系统录屏授权。
    private func chooseMovie() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .init(filenameExtension: "m4v") ?? .movie]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await session.open(url)
            if session.trace.samples == 0 { saved = false }
        }
    }

    /// 每段单独保存，避免把未知跳转解释为可自动执行的传送。
    private func save() {
        do {
            try model.maps.saveLearnedRoutes(session.trace, name: title)
            saved = true
            session.message = "已保存到调度器「视频 · \(title)」。分段路线默认不参与自动执行，可在每条路线旁点「导航」。"
        } catch { session.message = error.localizedDescription }
    }

    /// 直接预览当前段的导航，不替换编辑中的路线。
    private func navigate() {
        do {
            try model.startNavigation(session.trace.route(at: session.selected, name: title))
            dismiss()
        } catch { session.message = error.localizedDescription }
    }

    /// 单段导出为普通 BGI 地图路线。
    private func export() {
        let route = session.trace.route(at: session.selected, name: title)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = route.name + ".json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try MapRouteLibrary.save(route, to: url); session.message = "已导出所选路段。" }
        catch { session.message = error.localizedDescription }
    }
}

/// 以游戏世界坐标等比例绘制单段轨迹，独立路段之间不连线。
private struct VideoRoutePlot: View {
    /// 已确认的坐标序列。
    let fixes: [VideoRouteTrace.Fix]

    var body: some View {
        Canvas { context, size in
            guard let first = fixes.first, let last = fixes.last else { return }
            let xs = fixes.map(\.point.x), ys = fixes.map(\.point.y)
            let x0 = xs.min()!, x1 = xs.max()!, y0 = ys.min()!, y1 = ys.max()!
            let scale = min((size.width - 34) / max(5, x1 - x0), (size.height - 34) / max(5, y1 - y0))
            func location(_ fix: VideoRouteTrace.Fix) -> CGPoint {
                CGPoint(x: size.width / 2 + ((x1 + x0) / 2 - fix.point.x) * scale,
                        y: size.height / 2 + ((y1 + y0) / 2 - fix.point.y) * scale)
            }
            var path = Path()
            path.move(to: location(first))
            for fix in fixes.dropFirst() { path.addLine(to: location(fix)) }
            context.stroke(path, with: .color(.cyan), style: .init(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            for (fix, color) in [(first, Color.green), (last, .yellow)] {
                let point = location(fix)
                context.fill(Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)), with: .color(color))
            }
        }
        .background(Color(red: 0.06, green: 0.12, blue: 0.17), in: RoundedRectangle(cornerRadius: 8))
        .overlay { if fixes.isEmpty { Text("等待连续定位").foregroundStyle(.white.opacity(0.8)) } }
    }
}
