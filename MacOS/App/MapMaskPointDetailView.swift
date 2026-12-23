import SwiftUI

/// 多个图标互相遮挡时，先选定具体点位再打开详情或执行隐藏。
struct MapMaskPointPicker: View {
    /// 同类点位通过互动地图的编号区分。
    struct Choice: Identifiable {
        /// 对应地图服务的点位编号。
        let id: Int
        /// 点位所属的采集物或锚点名称。
        let name: String
    }

    /// 按当前绘制层级从上到下排列的候选项。
    let choices: [Choice]
    /// 右键对应隐藏，左键对应查看。
    let hide: Bool
    /// 明确选择后只操作这一个点位。
    let choose: (Int) -> Void
    /// 取消本次选择。
    let close: () -> Void

    /// 在遮罩浮窗内限制长列表的高度。
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(hide ? "选择要隐藏的点位" : "选择要查看的点位").font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("取消选择")
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(choices) { item in
                        Button { choose(item.id) } label: {
                            HStack {
                                Text(item.name).lineLimit(1)
                                Spacer()
                                Text("#\(String(item.id))").monospacedDigit().foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
    }
}

/// 只在主动点选标记后请求单个点位的说明。
struct MapMaskPointDetailView: View {
    let model: MapMaskModel
    let id: Int
    let name: String
    let close: () -> Void
    @State private var detail: MapMaskAPI.Detail?
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(name).font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("关闭点位详情")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let detail {
                        let content = detail.content?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        Text(content.isEmpty ? "暂无描述" : content)
                            .textSelection(.enabled)
                        if let image = detail.imageURL {
                            Link("打开点位图片", destination: image)
                        }
                        ForEach(Array((detail.urlList ?? []).enumerated()), id: \.offset) { item in
                            if let url = item.element.destination {
                                Link(item.element.text.flatMap { $0.isEmpty ? nil : $0 } ?? "查看攻略", destination: url)
                            }
                        }
                    } else if let issue {
                        Text(issue).foregroundStyle(.secondary)
                    } else {
                        ProgressView("正在加载点位详情…")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("隐藏此点位") { model.hide(id); close() }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
        .task {
            do { detail = try await model.detail(for: id) }
            catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}
