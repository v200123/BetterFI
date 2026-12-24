import SwiftUI

/// 设置页共用页签，日志和原版设置各自滚动，切换时无需打开新窗口。
struct RuntimeLogSettings<Settings: View>: View {
    /// 当前应用的任务记录。
    let log: RuntimeLog
    /// 页签由窗口会话保存，离开设置再返回时沿用上次选择。
    @Binding var selection: Int
    /// 与原版设置共用颜色和字体。
    let theme: FluentTheme
    /// 原有设置内容按需加载。
    @ViewBuilder let settings: () -> Settings

    /// 将页签固定在滚动区域上方。
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FluentTabBar(titles: ["常规设置", "运行日志"], selectedIndex: selection, theme: theme,
                         style: .compact) { selection = $0 }
                .padding(.horizontal, 20).padding(.top, 12)
            if selection == 1 {
                RuntimeLogViewer(log: log, theme: theme).padding(20)
            } else {
                settings()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// 直接查看和复制本次运行的任务消息。暂停只保留当前快照，后台任务照常记录。
private struct RuntimeLogViewer: View {
    /// 会话记录独立于本页生命周期。
    let log: RuntimeLog
    /// 日志表头、行和状态提示沿用应用主题。
    let theme: FluentTheme
    /// 同时搜索时间、来源和正文。
    @State private var query = ""
    /// 暂停时使用的只读副本，恢复后直接显示最新记录。
    @State private var snapshot: [RuntimeLog.Entry]?
    /// 清空前要求确认，防止误删正在排查的消息。
    @State private var confirmingClear = false
    /// 在页内显示复制结果，不将复制操作写回任务日志。
    @State private var copyNotice: String?

    /// 按当前快照一次性生成列表与复制用的记录。
    var body: some View {
        let entries = snapshot ?? log.entries
        let rows = RuntimeLog.results(in: entries, matching: query)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TextField("搜索时间、来源或内容", text: $query)
                    .modifier(FluentFieldStyle())
                    .accessibilityLabel("搜索运行日志")
                Button {
                    snapshot = snapshot == nil ? log.entries : nil
                } label: {
                    Label(snapshot == nil ? "暂停刷新" : "继续刷新", systemImage: snapshot == nil ? "pause" : "play")
                }
                .help("只暂停列表更新，后台继续记录")
                Button {
                    copy(rows.map(\.line).joined(separator: "\n"))
                } label: {
                    Label("复制结果", systemImage: "doc.on.doc")
                }
                .disabled(rows.isEmpty)
                .help("按当前显示顺序复制全部匹配的日志")
                Button { confirmingClear = true } label: { Image(systemName: "trash") }
                    .disabled(entries.isEmpty)
                    .accessibilityLabel("清空全部运行日志")
                    .help("清空本次运行日志")
            }
            .buttonStyle(FluentButtonStyle())
            .font(fluentFont(13))

            HStack(spacing: 6) {
                Circle().fill(snapshot == nil ? theme.accent : theme.caution).frame(width: 7, height: 7)
                Text(snapshot == nil ? "实时更新" : "已暂停刷新")
                Text("·  \(rows.count) 条")
                Spacer(minLength: 4)
                if let copyNotice {
                    Text(copyNotice).foregroundStyle(theme.accent)
                } else {
                    Text("本次启动后最近 \(RuntimeLog.capacity) 条，最新在前")
                }
            }
            .font(fluentFont(12)).foregroundStyle(theme.secondary)

            // 表头固定，长消息在正文列换行。无结果时保持工具栏和搜索框可用。
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("时间").frame(width: 94, alignment: .leading)
                    Text("来源").frame(width: 72, alignment: .leading)
                    Text("消息").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(fluentFont(12, .semibold)).foregroundStyle(theme.secondary)
                .padding(.horizontal, 14).padding(.vertical, 10).background(theme.controlAlt)
                Divider()
                if rows.isEmpty {
                    ContentUnavailableView(entries.isEmpty ? "暂无运行日志" : "没有匹配的日志",
                                           systemImage: entries.isEmpty ? "doc.text" : "magnifyingglass",
                                           description: Text(entries.isEmpty ? "启动任务后，进度和提示会显示在这里。" : "请换个关键词，或清除搜索内容。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    FluentScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { entry in
                                row(entry)
                                Divider()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(query)
                }
            }
            .background(FluentCardBackground(theme: theme))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(theme.stroke) }
        }
        .confirmationDialog("清空本次运行的全部日志？", isPresented: $confirmingClear) {
            Button("清空全部日志", role: .destructive) {
                log.clear()
                snapshot = nil
                copyNotice = nil
            }
        } message: {
            Text("包括未显示的日志。清空后无法恢复，任务会继续运行。")
        }
        .task(id: copyNotice) {
            guard copyNotice != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copyNotice = nil
        }
    }

    /// 日志行按原文显示，可选择部分文字或通过右键菜单复制整行。
    private func row(_ entry: RuntimeLog.Entry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(entry.time).font(.system(size: 12, design: .monospaced)).foregroundStyle(theme.secondary)
                .frame(width: 94, alignment: .leading)
            Text(entry.source).font(fluentFont(12, .medium)).foregroundStyle(theme.accent)
                .frame(width: 72, alignment: .leading)
            Text(verbatim: entry.message).font(fluentFont(13)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .contentShape(Rectangle())
        .contextMenu { Button("复制此条日志") { copy(entry.line) } }
    }

    /// 仅响应用户的复制操作，不读剪贴板。
    private func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        copyNotice = pasteboard.setString(text, forType: .string) ? "已复制到剪贴板" : "复制失败，请重试"
    }
}
