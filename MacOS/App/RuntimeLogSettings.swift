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

/// 按本机自然日浏览日志。暂停和翻页只固定本次读取范围，任务仍继续写入。
private struct RuntimeLogViewer: View {
    /// 一次读取的全部条件。消息增长不会改变任务标识，避免频繁更新时重复取消查询。
    private struct Request: Hashable {
        /// 当前查看的自然日。
        let day: String
        /// 在当天所有消息中查找，不限当前页。
        let query: String
        /// 从零开始的页码。
        let index: Int
        /// 暂停或翻页时可见的最后一条消息。
        let through: Int64?
        /// 用户重试或清空后即使条件相同也要重新查询。
        let attempt: Int
    }

    /// 清理前记住明确的操作范围，确认期间跨午夜也不会误删另一天。
    private enum Removal {
        /// 清空指定日期。
        case day(String)
        /// 缩短保留时间。
        case shorten(Int)
    }

    /// 所有任务共用的日志源。
    let log: RuntimeLog
    /// 日志表头、行和状态提示沿用应用主题。
    let theme: FluentTheme
    /// 未选历史日期时跟随本机日期，暂停时固定到当前日期。
    @State private var pinnedDay: String?
    /// 同时搜索时间、来源和正文。
    @State private var query = ""
    /// 当前结果页。
    @State private var index = 0
    /// 暂停和翻阅旧页时固定查询上限。
    @State private var through: Int64?
    /// 显式刷新次数。
    @State private var attempt = 0
    /// 将数据和查询条件一起保存，避免换日或搜索时短暂显示上一页。
    @State private var loaded: (request: Request, page: RuntimeLog.Page)?
    /// 清空或缩短保留期前要求确认。
    @State private var removal: Removal?
    /// 整日复制采用点击时的上限。
    @State private var copyingThrough: Int64?
    /// 在页内显示复制结果，不将复制操作写回任务日志。
    @State private var copyNotice: String?
    /// 读取、复制或删除失败时提供可见提示。
    @State private var failure: String?

    /// 过期的日期不能继续作为操作目标。
    private var day: String {
        if let pinnedDay, log.days.contains(pinnedDay) { return pinnedDay }
        return log.today
    }

    /// 用于驱动异步查询和防止迟到结果覆盖新选择。
    private var request: Request {
        Request(day: day, query: query, index: index, through: through, attempt: attempt)
    }

    /// 切换日期或检索时重启读取，只有今天的首页需要持续刷新。
    var body: some View {
        let key = request
        let page = loaded?.request == key ? loaded?.page : nil
        VStack(alignment: .leading, spacing: 10) {
            dateControls
            toolbar(page)
            status(page)
            if let error = failure ?? log.errorMessage {
                HStack {
                    Text(verbatim: error).lineLimit(2).help(error).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button("重试") {
                        failure = nil
                        log.retryStorage()
                        attempt += 1
                    }
                }
                .foregroundStyle(theme.caution).font(fluentFont(12))
            }
            table(page)
        }
        .onChange(of: log.days) {
            if let pinnedDay, !log.days.contains(pinnedDay) { select(log.today) }
        }
        .onChange(of: key) {
            copyingThrough = nil
            copyNotice = nil
            failure = nil
        }
        .task(id: key) { await refresh(key) }
        .task(id: copyingThrough) {
            guard let limit = copyingThrough else { return }
            do {
                let text = try await log.copyText(day: key.day, query: key.query, through: limit)
                guard !Task.isCancelled, key == request else { return }
                copy(text)
            } catch {
                guard !Task.isCancelled, key == request else { return }
                failure = error.localizedDescription
            }
            copyingThrough = nil
        }
        .task(id: copyNotice) {
            guard copyNotice != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copyNotice = nil
        }
        .confirmationDialog("确认清理运行日志？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { action in
            switch action {
            case .day(let date):
                Button("清空 \(date) 的日志", role: .destructive) { clear(date) }
            case .shorten(let count):
                Button("仅保留最近 \(count) 天", role: .destructive) { log.setRetentionDays(count) }
            }
        } message: { action in
            switch action {
            case .day(let date):
                Text("将删除 \(date) 的全部日志，包括搜索结果以外的记录。清空后无法恢复，任务会继续运行。")
            case .shorten(let count):
                Text("将保留包括今天在内的最近 \(count) 个自然日。更早的日志会被清理，无法恢复。")
            }
        }
    }

    /// 使用日志源的自然日顺序计算昨天，避免按固定 24 小时回推日期。
    private var dateControls: some View {
        HStack {
            Picker("日志日期", selection: Binding(get: { day }, set: select)) {
                ForEach(log.days, id: \.self) { date in
                    let prefix = date == log.today ? "今天 · " : date == log.days.dropFirst().first ? "昨天 · " : ""
                    Text(verbatim: prefix + date).tag(date)
                }
            }
            .labelsHidden().frame(width: 170)
            Spacer(minLength: 4)
            Picker("保留天数", selection: Binding(get: { log.retentionDays }, set: { count in
                if count < log.retentionDays { removal = .shorten(count) }
                else { log.setRetentionDays(count) }
            })) {
                ForEach(RuntimeLog.choices, id: \.self) { count in
                    Text("保留 \(count) 天").tag(count)
                }
            }
            .labelsHidden().frame(width: 116)
            .help("保留天数按自然日计算，包含今天")
        }
        .pickerStyle(.menu)
    }

    /// 搜索覆盖整天。暂停锁定当前记录，继续刷新时回到今天的第一页。
    private func toolbar(_ page: RuntimeLog.Page?) -> some View {
        HStack(spacing: 8) {
            TextField("搜索时间、来源或内容", text: Binding(get: { query }, set: { query = $0; index = 0 }))
                .modifier(FluentFieldStyle())
                .accessibilityLabel("搜索运行日志")
            if day == log.today {
                Button {
                    if through == nil, let page { freeze(page, at: index) }
                    else { select(log.today) }
                } label: {
                    Label(through == nil ? "暂停刷新" : "继续刷新", systemImage: through == nil ? "pause" : "play")
                        .labelStyle(.iconOnly)
                }
                .disabled(page == nil)
                .help(through == nil ? "暂停刷新，后台继续记录" : "继续刷新并返回最新消息")
            }
            Button { copyingThrough = page?.through } label: {
                Label(copyingThrough == nil ? "复制结果" : "复制中", systemImage: "doc.on.doc")
            }
            .disabled((page?.total ?? 0) == 0 || copyingThrough != nil)
            .help("按显示顺序复制这一天全部匹配的日志，包含其他页")
            Button { removal = .day(day) } label: { Image(systemName: "trash") }
                .disabled(page == nil || (page?.total == 0 && query.isEmpty))
                .accessibilityLabel("清空 \(day) 的日志")
                .help("清空 \(day) 的全部日志")
        }
        .buttonStyle(FluentButtonStyle())
        .font(fluentFont(13))
    }

    /// 分页仅占用一行，消息数量始终指当日全部匹配项。
    private func status(_ page: RuntimeLog.Page?) -> some View {
        HStack(spacing: 6) {
            if let copyNotice {
                Text(copyNotice).foregroundStyle(theme.accent)
            } else {
                if day == log.today {
                    Circle().fill(through == nil ? theme.accent : theme.caution).frame(width: 7, height: 7)
                    Text(through == nil ? "实时更新" : "已暂停刷新")
                } else {
                    Text("历史日志")
                }
                if let page { Text("·  \(page.total) 条") }
            }
            Spacer(minLength: 2)
            if let page, page.total > RuntimeLog.pageSize {
                let last = (page.total - 1) / RuntimeLog.pageSize
                Button { freeze(page, at: index - 1) } label: { Image(systemName: "chevron.left") }
                    .disabled(index == 0).accessibilityLabel("上一页").help("上一页")
                Text("\(index + 1) / \(last + 1)").monospacedDigit()
                Button { freeze(page, at: index + 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(index == last).accessibilityLabel("下一页").help("下一页")
            }
        }
        .buttonStyle(FluentButtonStyle(width: 30, height: 26))
        .font(fluentFont(12)).foregroundStyle(theme.secondary)
        .frame(height: 26)
    }

    /// 表头固定，长消息在正文列换行。无结果时保持工具栏和搜索框可用。
    private func table(_ page: RuntimeLog.Page?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("时间").frame(width: 94, alignment: .leading)
                Text("来源").frame(width: 72, alignment: .leading)
                Text("消息").frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(fluentFont(12, .semibold)).foregroundStyle(theme.secondary)
            .padding(.horizontal, 14).padding(.vertical, 10).background(theme.controlAlt)
            Divider()
            FluentScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(page?.rows ?? []) { entry in
                        row(entry)
                        Divider()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(request)
            .overlay {
                if page == nil {
                    if failure == nil { ProgressView().controlSize(.small) }
                } else if page?.total == 0 {
                    ContentUnavailableView(query.isEmpty ? "当天暂无日志" : "没有匹配的日志",
                                           systemImage: query.isEmpty ? "doc.text" : "magnifyingglass",
                                           description: Text(query.isEmpty ? "请选择其他日期或启动任务。" : "请换个关键词，或清除搜索内容。"))
                }
            }
        }
        .background(FluentCardBackground(theme: theme))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(theme.stroke) }
    }

    /// 用户主动换日和恢复实时刷新都回到首页，保留搜索词方便对照不同日期。
    private func select(_ value: String) {
        pinnedDay = value == log.today ? nil : value
        through = nil
        index = 0
    }

    /// 暂停和翻页沿用屏幕上已显示的序号，新日志不会把旧行推到下一页。
    private func freeze(_ page: RuntimeLog.Page, at target: Int) {
        pinnedDay = day
        through = page.through
        index = target
    }

    /// 读取完成后再等待一秒检查变化。只有新的查询条件可以取消当前读取。
    private func refresh(_ key: Request) async {
        var revision: Int?
        do {
            if !key.query.isEmpty { try await Task.sleep(for: .milliseconds(180)) }
            while !Task.isCancelled && key == request {
                let latest = log.revision
                if latest != revision {
                    let page = try await log.page(day: key.day, query: key.query, index: key.index, through: key.through)
                    guard !Task.isCancelled, key == request else { return }
                    loaded = (key, page)
                    revision = latest
                }
                guard key.day == log.today, key.through == nil else { return }
                try await Task.sleep(for: .seconds(1))
            }
        } catch {
            guard !Task.isCancelled, key == request else { return }
            failure = error.localizedDescription
        }
    }

    /// 只清空用户确认的日期，清理完成后释放已删除的快照。
    private func clear(_ date: String) {
        Task {
            do {
                try await log.clear(day: date)
                if date == day {
                    select(date)
                    attempt += 1
                }
            } catch {
                failure = error.localizedDescription
            }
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
