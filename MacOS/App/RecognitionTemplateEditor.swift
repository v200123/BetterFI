import SwiftUI
import UniformTypeIdentifiers

/// 设置页和游戏截图入口共用的本地模板工具，关闭窗口即可释放原图。
@MainActor
final class RecognitionTemplateEditor: NSObject, NSWindowDelegate {
    /// 每张图独立编辑，重新选图不覆盖尚未导出的选区。
    private var windows: [NSWindow] = []

    /// 直接按原图像素解码，避免 Retina 逻辑点影响选区。
    func chooseImage(in folder: URL? = nil) {
        let panel = NSOpenPanel()
        if let folder, FileManager.default.fileExists(atPath: folder.path) { panel.directoryURL = folder }
        panel.title = "选择模板制作参考图片"
        panel.allowedContentTypes = [.png, .jpeg, .bmp, .webP, .tiff, .heic]
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                let alert = NSAlert()
                alert.messageText = "无法读取这张图片"
                alert.informativeText = "请重新选择可读取的截图。"
                alert.runModal()
                return
            }
            self?.open(image, name: url.deletingPathExtension().lastPathComponent)
        }
    }

    /// 创建使用系统明暗主题的独立窗口，允许调整大小和全屏框选。
    func open(_ image: CGImage, name: String) {
        let view = RecognitionTemplateView(asset: .init(image: image, name: name))
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 660),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        window.title = "Recognition 模板素材制作 · \(name)"
        window.backgroundColor = .windowBackgroundColor
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 720, height: 440)
        window.contentView = host
        window.delegate = self
        windows.append(window)
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// 只移除被关闭的编辑窗口。
    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow { windows.removeAll { $0 === window } }
    }
}

/// 图片等比适配左侧画布，右侧以原始像素预览并导出。
struct RecognitionTemplateView: View {
    /// 当前图片的模板草稿。
    @State var asset: RecognitionTemplateAsset
    /// 选中后拖动只改变搜索框。
    @State private var drawingSearch = false
    /// 选择目录或写入失败的提示。
    @State private var exportError: String?

    /// 保持图片和参数面板独立布局，小窗口可上下滚动参数。
    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack {
                    Picker("框选", selection: $drawingSearch) {
                        Text("模板选区").tag(false)
                        Text("搜索区域").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 210)
                    Spacer()
                    Text("\(asset.image.width) × \(asset.image.height) px").monospacedDigit()
                }
                canvas
                Text(drawingSearch ? "拖动绘制橙色搜索框，宽高应能容纳模板。" : "拖动绘制蓝色模板框，重新拖动可更换选区。")
                    .foregroundStyle(.secondary)
            }
            .padding(18)
            Divider()
            ScrollView { inspector.padding(18) }
                .frame(width: 286)
                .background(.regularMaterial)
        }
        .frame(minWidth: 720, minHeight: 440)
        .alert("无法导出模板", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("好") { exportError = nil }
        } message: { Text(exportError ?? "") }
    }

    /// 手势附着到图片本身，黑边、窗口位置和屏幕缩放均不参与坐标换算。
    private var canvas: some View {
        GeometryReader { proxy in
            let fit = min(proxy.size.width / asset.bounds.width, proxy.size.height / asset.bounds.height)
            let size = CGSize(width: asset.bounds.width * fit, height: asset.bounds.height * fit)
            Image(decorative: asset.image, scale: 1).resizable()
                .frame(width: size.width, height: size.height)
                .overlay(alignment: .topLeading) {
                    if let box = asset.effectiveSearch { marker(box, scale: fit, search: true) }
                }
                .overlay(alignment: .topLeading) {
                    if let box = asset.selection { marker(box, scale: fit, search: false) }
                }
                .clipped().contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
                    guard let rect = asset.rectangle(from: drag.startLocation, to: drag.location, canvas: size) else { return }
                    if drawingSearch { asset.search = rect } else { asset.selection = rect }
                })
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
    }

    /// 搜索框用虚线区分，坐标转换始终沿用画布比例。
    private func marker(_ rect: CGRect, scale: CGFloat, search: Bool) -> some View {
        Rectangle()
            .strokeBorder(search ? Color.orange : .cyan, style: StrokeStyle(lineWidth: 2, dash: search ? [5, 3] : []))
            .frame(width: rect.width * scale, height: rect.height * scale)
            .offset(x: rect.minX * scale, y: rect.minY * scale)
            .allowsHitTesting(false)
    }

    /// 显式标注左上原点及宽高，缩放只影响预览。
    private func coordinates(_ rect: CGRect?) -> String {
        guard let rect else { return "未框选" }
        return "X \(Int(rect.minX))   Y \(Int(rect.minY))    \(Int(rect.width)) × \(Int(rect.height)) px"
    }

    /// 自动搜索与原版默认值一致，也支持手动框出准确范围。
    private var inspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("模板预览").font(.headline)
            Group {
                if let rect = asset.selection, let crop = asset.image.cropping(to: rect) {
                    Image(decorative: crop, scale: 1).resizable().interpolation(.none).scaledToFit()
                } else {
                    Text("在左侧框选模板").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity).frame(height: 110)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            Text(coordinates(asset.selection)).monospacedDigit()
            Divider()
            HStack {
                Text("搜索区域").font(.headline)
                Spacer()
                Button("恢复默认") { asset.search = nil; drawingSearch = false }.disabled(asset.search == nil)
            }
            Text(coordinates(asset.effectiveSearch)).monospacedDigit()
            if asset.search == nil {
                Text("默认向模板四周各扩展 10 像素。").font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            Text("模板名称").font(.headline)
            TextField("对象名及文件名", text: $asset.name)
            LabeledContent("匹配阈值") { Text(String(format: "%.2f", asset.threshold)).monospacedDigit() }
            Slider(value: $asset.threshold, in: 0...1, step: 0.01).accessibilityLabel("匹配阈值")
            Text(asset.problem ?? "在所选位置新建同名目录，保存 PNG 和 Recognition.json。")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            Button("导出模板…", action: export)
                .buttonStyle(.borderedProminent).disabled(asset.problem != nil)
        }
    }

    /// 文件夹选择完成后写入完整素材包，并在访达中定位。
    private func export() {
        let panel = NSOpenPanel()
        panel.title = "选择模板导出位置"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            let output = try asset.export(to: folder)
            NSWorkspace.shared.activateFileViewerSelecting([output])
        } catch {
            exportError = error.localizedDescription
        }
    }
}
