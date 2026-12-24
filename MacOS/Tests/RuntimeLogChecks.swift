import SwiftUI

/// 隔离测试本地日志和设置页，不启动主程序、不访问游戏或读写系统剪贴板。
@main
@MainActor
enum RuntimeLogChecks {
    /// 用本地时间构造跨月和午夜样本，避免测试依赖当前日期或固定 UTC 偏移。
    private static func date(_ month: Int, _ day: Int, hour: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    /// 兑换码、窗口信息和用户主目录不得进入可搜索、复制的日志正文。
    private static func checkMessages(_ log: RuntimeLog) async throws {
        let sample = "仅用于测试的敏感内容"
        for (redeeming, otherWindow) in [(true, false), (false, true), (true, true)] {
            let safe = RuntimeLog.safeStatus(sample, redeeming: redeeming, otherWindow: otherWindow)
            precondition(!safe.isEmpty && !safe.contains(sample))
        }
        precondition(RuntimeLog.safeStatus(sample, redeeming: false, otherWindow: false) == sample)
        let now = date(1, 31)
        log.append(" \t\n ", source: "任务", at: now)
        log.append("  打开\r\n" + NSHomeDirectory() + "/示例.txt\n", source: "任务", at: now)
        log.append("打开 ~/示例.txt", source: "任务", at: now)
        log.append("打开 ~/示例.txt", source: "一条龙", at: now)
        log.append("打开 ~/示例.txt", source: "任务", at: now)
        let limit = String(repeating: "测", count: 1024)
        log.append(limit, source: "任务", at: now)
        log.append(limit + "超出上限", source: "任务", at: now)
        let page = try await log.page(day: log.today)
        precondition(page.total == 5, "忽略空白，只合并同来源的相邻重复消息")
        precondition(page.rows.prefix(2).map(\.message) == [limit + "…", limit])
        precondition(page.rows.suffix(3).map(\.source) == ["任务", "一条龙", "任务"])
        precondition(page.rows.suffix(3).allSatisfy { $0.message == "打开 ~/示例.txt" })
        let text = try await log.copyText(day: log.today, query: "", through: page.through)
        precondition(!text.contains(NSHomeDirectory() + "/") && text.split(separator: "\n").count == 5)
    }

    /// 同一毫秒按写入顺序倒排，暂停后的翻页、查询与复制仅使用冻结的记录。
    private static func checkPages(directory: URL, defaults: UserDefaults) async throws {
        let now = date(1, 31, hour: 23).addingTimeInterval(0.125)
        let log = RuntimeLog(directory: directory, defaults: defaults, now: now)
        let day = log.today
        precondition(RuntimeLog.pageSize == 200 && day == "2026-01-31")
        for index in 1...503 {
            let odd = !index.isMultiple(of: 2)
            log.append(odd ? "释放 RT \(index)" : "执行 \(index)", source: odd ? "自动战斗" : "一条龙", at: now)
        }
        let first = try await log.page(day: day)
        precondition(first.total == 503 && first.rows.count == RuntimeLog.pageSize)
        let time = first.rows[0].time
        precondition(time == "23:00:00.125")
        precondition(first.rows[0].line == "\(time) [自动战斗] 释放 RT 503")

        // 冻结后继续写入，确保新数据不会挤动较早分页或混进复制结果。
        log.append("新消息 RT", source: "自动战斗", at: now)
        let second = try await log.page(day: day, index: 1, through: first.through)
        let third = try await log.page(day: day, index: 2, through: first.through)
        precondition(second.total == 503 && second.rows.count == 200 && third.rows.count == 103)
        let rows = first.rows + second.rows + third.rows
        precondition(Set(rows.map(\.id)).count == 503)
        precondition(rows.map(\.message) == (1...503).reversed().map { $0.isMultiple(of: 2) ? "执行 \($0)" : "释放 RT \($0)" })
        let matching = rows.filter { $0.source == "自动战斗" }
        let matches = try await log.page(day: day, query: "  rt\n", through: first.through)
        let rest = try await log.page(day: day, query: "战斗", index: 1, through: first.through)
        precondition(matches.total == 252 && rest.total == 252 && matches.rows + rest.rows == matching)
        let copied = try await log.copyText(day: day, query: "rt", through: first.through)
        precondition(copied == matching.map(\.line).joined(separator: "\n"))
        let all = try await log.copyText(day: day, query: "  ", through: first.through)
        precondition(all == rows.map(\.line).joined(separator: "\n"))
        let current = try await log.page(day: day, query: time)
        precondition(current.total == 504 && current.rows.first?.message == "新消息 RT")

        // 同日重新打开后，首尾记录及顺序应当与保存时一致。
        let reopened = RuntimeLog(directory: directory, defaults: defaults, now: now)
        let restored = try await reopened.page(day: day)
        let last = try await reopened.page(day: day, index: 2)
        precondition(restored.total == 504 && restored.rows == current.rows)
        precondition(last.rows.last == rows.last && reopened.errorMessage == nil)
    }

    /// 跨午夜时即使首条消息与昨天相同，也要保留。缩短保留期和自然日推进都应清理旧日期。
    private static func checkDays(directory: URL, defaults: UserDefaults) async throws {
        let log = RuntimeLog(directory: directory, defaults: defaults, now: date(1, 29))
        precondition(RuntimeLog.choices == [1, 3, 7, 14, 30] && log.retentionDays == 7)
        for day in 29...31 {
            log.append("运行中", source: "一条龙", at: date(1, day, hour: 23))
        }
        let before = log.revision
        log.append("运行中", source: "一条龙", at: date(2, 1))
        let first = try await log.page(day: log.today)
        precondition(log.today == "2026-02-01" && log.revision != before && first.total == 1)
        precondition(log.days.count == 7 && log.days.last == "2026-01-26")
        let lastJanuary = try await log.page(day: "2026-01-31")
        precondition(lastJanuary.total == 1 && lastJanuary.rows[0].time == "23:00:00.000")
        log.setRetentionDays(3)
        let expired = try await log.page(day: "2026-01-29")
        precondition(expired.total == 0)
        precondition(log.days == ["2026-02-01", "2026-01-31", "2026-01-30"])

        // 没有新消息时也能在午夜滚动日期，保留天数包含当天。
        log.updateDay(at: date(2, 2))
        let empty = try await log.page(day: log.today)
        precondition(log.today == "2026-02-02" && empty.total == 0)
        precondition(log.days == ["2026-02-02", "2026-02-01", "2026-01-31"])
        let reopened = RuntimeLog(directory: directory, defaults: defaults, now: date(2, 2))
        precondition(reopened.retentionDays == 3)
        reopened.setRetentionDays(30)
        let retained = try await reopened.page(day: "2026-01-31")
        let pruned = try await reopened.page(day: "2026-01-30")
        precondition(retained.rows == lastJanuary.rows && pruned.total == 0 && reopened.days.count == 30)

        // 单独清除历史日期不得影响相邻日期。清空今天后再次写入相同消息仍应成功。
        try await reopened.clear(day: "2026-02-01")
        let cleared = try await reopened.page(day: "2026-02-01")
        let older = try await reopened.page(day: "2026-01-31")
        precondition(cleared.total == 0 && older.rows == retained.rows)
        reopened.append("新任务", source: "自动战斗", at: date(2, 2))
        try await reopened.clear(day: reopened.today)
        let today = try await reopened.page(day: reopened.today)
        precondition(today.total == 0 && reopened.today == "2026-02-02")
        reopened.append("新任务", source: "自动战斗", at: date(2, 2, hour: 1))
        let written = try await reopened.page(day: reopened.today)
        precondition(written.total == 1 && written.rows.first?.message == "新任务")
        // 模拟应用退出后隔天启动，在读取时验证旧消息确实已删除。
        reopened.setRetentionDays(3)
        reopened.flush()
        let final = RuntimeLog(directory: directory, defaults: defaults, now: date(2, 3))
        let stale = try await final.page(day: "2026-01-31")
        let deleted = try await final.page(day: "2026-02-01")
        let kept = try await final.page(day: "2026-02-02")
        precondition(stale.total == 0 && deleted.total == 0 && kept.rows == written.rows && final.errorMessage == nil)
    }

    /// 从包内实际导航读取设置目的页，确认常规内容仍来自原来的设置文档。
    private static func checkNavigation() {
        let navigation = WindowsViews.document("MainNavigation")!
        let settings = navigation.property("FooterMenuItems")!.content.filter {
            XamlElement.display($0["Content"]) == "设置"
        }
        precondition(settings.count == 1)
        let target = XamlElement.markup(settings[0]["TargetPageType"])!.value.split(separator: ":").last!
        precondition(target == "CommonSettingsPage")
        let page = WindowsViews.document("View/Pages/\(target)")!
        precondition(page.first("ControllerSettingsControl") != nil && page.first("ExternalAccessControl") != nil)
    }

    /// 查询实际布局中的原生搜索框及滚动区域，不创建窗口或激活测试进程。
    private static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// 两个页签分别布局，确保长消息不会撑宽搜索框或将列表挤出可用区域。
    private static func checkLayout(log: RuntimeLog, tab: Int, dark: Bool, width: CGFloat) {
        let theme = FluentTheme(dark: dark)
        let page = RuntimeLogSettings(log: log, selection: .constant(tab), theme: theme) {
            Text("常规设置")
        }
        .font(fluentFont()).foregroundStyle(theme.text)
        .frame(width: width, height: 460)
        .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: page)
        host.frame = CGRect(x: 0, y: 0, width: width, height: 460)
        host.layoutSubtreeIfNeeded()
        let views = descendants(of: host)
        let fields = views.compactMap { $0 as? NSTextField }
        if tab == 0 {
            precondition(fields.isEmpty)
            return
        }
        let input = fields.first!
        let inputRect = input.convert(input.bounds, to: host)
        precondition(host.bounds.contains(inputRect) && inputRect.width > 80)
        // 无窗口的宿主可能尚未触发异步读页，实际挂载列表时再校验其边界。
        if let list = views.compactMap({ $0 as? NSScrollView }).first {
            let listRect = list.convert(list.bounds, to: host)
            precondition(host.bounds.contains(listRect) && listRect.height > 120)
            precondition(!inputRect.intersects(listRect))
        }
    }

    /// 临时目录和偏好域只供本次检查，常规页、空日志和分页日志均覆盖明暗布局。
    static func main() async throws {
        let domain = "BetterFI.RuntimeLogChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        let root = FileManager.default.temporaryDirectory.appending(path: domain)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: root)
        }
        try await checkMessages(RuntimeLog(directory: root.appending(path: "messages"), defaults: defaults, now: date(1, 31)))
        try await checkPages(directory: root.appending(path: "pages"), defaults: defaults)
        try await checkDays(directory: root.appending(path: "days"), defaults: defaults)
        checkNavigation()
        FluentTheme.registerFonts()
        let now = Date.now
        let empty = RuntimeLog(directory: root.appending(path: "empty"), defaults: defaults, now: now)
        let full = RuntimeLog(directory: root.appending(path: "full"), defaults: defaults, now: now)
        for index in 1...500 { full.append("状态 \(index)", source: "一条龙", at: now) }
        full.append(String(repeating: "横向调整镜头", count: 200), source: "自动战斗", at: now)
        _ = try await full.page(day: full.today)
        for width: CGFloat in [380, 592, 840] {
            for dark in [false, true] {
                checkLayout(log: full, tab: 0, dark: dark, width: width)
                checkLayout(log: empty, tab: 1, dark: dark, width: width)
                checkLayout(log: full, tab: 1, dark: dark, width: width)
            }
        }
        print("运行日志脱敏、去重、限长、跨页查询和复制、暂停快照、重新打开、跨月、过期清理、按日清除及设置导航和布局检查通过。")
    }
}
