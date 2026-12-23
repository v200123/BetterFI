import SwiftUI

/// 通过一次静态预览框选小地图，确认前不替换正在使用的来源。
struct GuideMapPicker: View {
    /// 与地图遮罩共用的本次会话来源。
    let source: GuideMapSource
    /// 结束当前设置单。
    @Environment(\.dismiss) private var dismiss
    /// 当前桌面可供选择的非游戏窗口。
    @State private var windows: [PlayCoverGame.WindowTarget] = []
    /// 首次打开时不自动截取其他应用。
    @State private var windowID: CGWindowID?
    /// 选窗和手动刷新都会取消上次预览请求。
    @State private var request = 0
    /// 仅设置单持有选定窗口的完整预览。
    @State private var preview: (window: GuideMapSource.Window, image: CGImage)?
    /// 拖动选区使用原图像素坐标。
    @State private var area = CGRect.zero
    /// 加载中显示进度。
    @State private var loading = true
    /// 提示失效的窗口或采集权限。
    @State private var issue: String?

    /// 预览和放大图共用选区，避免保存过小的小地图。
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("框选主播小地图").font(fluentFont(19, .semibold))
            HStack {
                Picker("视频窗口", selection: $windowID) {
                    Text("选择浏览器或播放器窗口").tag(CGWindowID?.none)
                    ForEach(windows) { window in
                        Text("\(window.applicationName) · \(window.title)").tag(Optional(window.id))
                    }
                }
                .lineLimit(1)
                .onChange(of: windowID) { request += 1 }
                Button("刷新") { request += 1 }
            }
            .disabled(loading)

            Text("在预览中沿小地图的外框对角拖动，让圆圈贴合地图边缘。可重新拖动调整。")
                .foregroundStyle(.secondary)
            ZStack {
                if loading {
                    ProgressView()
                } else if let preview {
                    Self.canvas(preview.image, selection: $area)
                } else {
                    Text(issue ?? "请选择当前桌面上正在播放攻略的窗口。")
                        .multilineTextAlignment(.center).padding()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quaternary, in: .rect(cornerRadius: 8))
            HStack {
                if area.isEmpty {
                    Text("请保持视频窗口大小和播放器布局不变，切勿最小化。")
                } else if area.width < 64 {
                    Text("选区过小，请放大视频后刷新，至少需要 64 × 64 像素。")
                } else {
                    Text("选区 \(Int(area.width)) × \(Int(area.height)) 像素").monospacedDigit()
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("使用此选区") {
                    guard let preview else { return }
                    source.configure(window: preview.window, area: area,
                                     pixels: CGSize(width: preview.image.width, height: preview.image.height))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(area.width < 64 || preview == nil || loading)
            }
        }
        .font(fluentFont()).buttonStyle(.bordered)
        .padding(20).frame(width: 804, height: 568)
        .background { FluentWindowMaterial(role: .content) }
        .task(id: request) { await reload() }
    }

    /// 只在选窗或刷新时枚举，切换选择后不沿用上一张截图的坐标。
    private func reload() async {
        loading = true
        preview = nil
        area = .zero
        issue = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
            let list = try await PlayCoverGame.availableWindows().filter { !$0.isGame }
            try Task.checkCancellation()
            windows = list
            guard let target = list.first(where: { $0.id == windowID }) else {
                if list.isEmpty { issue = "没有可用的视频窗口，请将浏览器或播放器移到当前桌面后刷新。" }
                windowID = nil
                return
            }
            let window = try await GuideMapSource.Window(target)
            try Task.checkCancellation()
            let image = try await window.capture()
            preview = (window, image)
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }

    /// 手势挂在图像上，不计入等比缩放留下的空白。放大图固定在选区另一侧。
    static func canvas(_ image: CGImage, selection: Binding<CGRect>) -> some View {
        let area = selection.wrappedValue
        return GeometryReader { proxy in
            let pixels = CGSize(width: image.width, height: image.height)
            let scale = min(proxy.size.width / pixels.width, proxy.size.height / pixels.height)
            Image(decorative: image, scale: 1).resizable()
                .frame(width: pixels.width * scale, height: pixels.height * scale)
                .overlay(alignment: .topLeading) {
                    if !area.isEmpty {
                        Circle().strokeBorder(.cyan, lineWidth: 2)
                            .frame(width: area.width * scale, height: area.height * scale)
                            .offset(x: area.minX * scale, y: area.minY * scale)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
                    selection.wrappedValue = Self.square(from: drag.startLocation, to: drag.location, scale: scale, pixels: pixels)
                })
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                .overlay(alignment: area.midX < pixels.width / 2 ? .bottomTrailing : .bottomLeading) {
                    if !area.isEmpty, let crop = image.cropping(to: area) {
                        Image(decorative: crop, scale: 1).resizable()
                            .frame(width: 144, height: 144)
                            .overlay { Circle().strokeBorder(.cyan, lineWidth: 1) }
                            .border(.white).shadow(radius: 3)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    /// 四个方向均可框选，以按下点为角，正方形始终在原图像素边界内。
    static func square(from start: CGPoint, to end: CGPoint, scale: CGFloat, pixels: CGSize) -> CGRect {
        guard scale > 0 else { return .zero }
        let x = max(0, min(pixels.width, (start.x / scale).rounded()))
        let y = max(0, min(pixels.height, (start.y / scale).rounded()))
        let dx = end.x - start.x
        let dy = end.y - start.y
        let side = min((max(abs(dx), abs(dy)) / scale).rounded(),
                       dx < 0 ? x : pixels.width - x, dy < 0 ? y : pixels.height - y)
        return CGRect(x: dx < 0 ? x - side : x, y: dy < 0 ? y - side : y, width: side, height: side)
    }
}
