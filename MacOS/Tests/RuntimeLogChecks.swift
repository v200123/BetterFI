import SwiftUI

/// 隔离测试本地日志和设置页，不启动主程序、不访问游戏或读写系统剪贴板。
@main
@MainActor
enum RuntimeLogChecks {
    /// 兑换码、窗口信息和用户主目录不得进入可搜索、复制的日志正文。
    private static func checkMessages() {
        let log = RuntimeLog()
        let sample = "仅用于测试的敏感内容"
        for (redeeming, otherWindow) in [(true, false), (false, true), (true, true)] {
            let safe = RuntimeLog.safeStatus(sample, redeeming: redeeming, otherWindow: otherWindow)
            precondition(!safe.isEmpty && !safe.contains(sample))
        }
        precondition(RuntimeLog.safeStatus(sample, redeeming: false, otherWindow: false) == sample)
        log.append(" \t\n ", source: "任务")
        precondition(log.entries.isEmpty)
        log.append("  打开\r\n" + NSHomeDirectory() + "/示例.txt\n", source: "任务")
        log.append("打开 ~/示例.txt", source: "任务")
        precondition(log.entries.count == 1 && log.entries[0].message == "打开 ~/示例.txt")
        log.append("打开 ~/示例.txt", source: "一条龙")
        log.append("打开 ~/示例.txt", source: "任务")
        precondition(log.entries.count == 3, "只合并同来源的相邻重复消息")
        let limit = String(repeating: "测", count: 1024)
        log.append(limit, source: "任务")
        log.append(limit + "超出上限", source: "任务")
        precondition(log.entries.suffix(2).map(\.message) == [limit, limit + "…"])
    }

    /// 同一毫秒按写入顺序倒排，暂停后的查询与复制仅使用冻结的记录。
    private static func checkResults() {
        let log = RuntimeLog()
        let date = Date(timeIntervalSince1970: 100.125)
        log.append("准备 RT", source: "自动战斗", at: date)
        log.append("开始执行", source: "一条龙", at: date)
        log.append("释放 RT", source: "自动战斗", at: date)
        let snapshot = log.entries
        let time = snapshot[0].time
        precondition(time.range(of: #"^\d{2}:\d{2}:\d{2}\.125$"#, options: .regularExpression) != nil)
        precondition(Set(snapshot.map(\.id)).count == 3)
        log.append("新消息 RT", source: "自动战斗")
        let rows = RuntimeLog.results(in: snapshot, matching: "  rt\n")
        precondition(rows == [snapshot[2], snapshot[0]])
        precondition(rows == RuntimeLog.results(in: snapshot, matching: "战斗"))
        precondition(RuntimeLog.results(in: snapshot, matching: "新消息").isEmpty)
        precondition(RuntimeLog.results(in: snapshot, matching: time) == Array(snapshot.reversed()))
        precondition(RuntimeLog.results(in: snapshot, matching: "  ") == Array(snapshot.reversed()))
        precondition(rows[0].line == "\(time) [自动战斗] 释放 RT")
        precondition(rows.map(\.line).joined(separator: "\n") == "\(time) [自动战斗] 释放 RT\n\(time) [自动战斗] 准备 RT")
        precondition(RuntimeLog.results(in: log.entries, matching: "RT").count == 3)
    }

    /// 满容量后只淘汰最旧的记录，清空后不复用旧行的标识。
    private static func checkCapacity() {
        let log = RuntimeLog()
        for index in 1...503 { log.append("记录 \(index)", source: "BetterFI") }
        let snapshot = log.entries
        precondition(snapshot.count == 500 && snapshot.first?.message == "记录 4")
        precondition(snapshot.last?.message == "记录 503")
        log.clear()
        precondition(log.entries.isEmpty)
        log.append("记录 503", source: "BetterFI")
        precondition(log.entries.count == 1 && log.entries[0].id > snapshot[499].id)
        precondition(snapshot.count == 500 && snapshot.first?.message == "记录 4")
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
        if !log.entries.isEmpty {
            let list = views.compactMap { $0 as? NSScrollView }.first!
            let listRect = list.convert(list.bounds, to: host)
            precondition(host.bounds.contains(listRect) && listRect.height > 120)
            precondition(!inputRect.intersects(listRect))
        }
    }

    /// 同一套控件覆盖常规页、空日志和写满容量时的明暗布局。
    static func main() {
        checkMessages()
        checkResults()
        checkCapacity()
        checkNavigation()
        FluentTheme.registerFonts()
        let full = RuntimeLog()
        for index in 1...499 { full.append("状态 \(index)", source: "一条龙") }
        full.append(String(repeating: "横向调整镜头", count: 200), source: "自动战斗")
        for width: CGFloat in [380, 592, 840] {
            for dark in [false, true] {
                checkLayout(log: full, tab: 0, dark: dark, width: width)
                checkLayout(log: RuntimeLog(), tab: 1, dark: dark, width: width)
                checkLayout(log: full, tab: 1, dark: dark, width: width)
            }
        }
        print("运行日志脱敏、去重、限长、500 条容量、查询与复制、暂停快照、清空及设置导航和布局检查通过。")
    }
}
