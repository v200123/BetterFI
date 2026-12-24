import Foundation
import Observation

/// 整个应用会话共用的任务日志。独立于截图器、遮罩和外部访问服务，退出进程后自动释放。
@MainActor @Observable
final class RuntimeLog {
    /// 限制长期运行时保留的消息数，滚动淘汰最旧的一条。
    static let capacity = 500

    /// 可以直接用于列表显示、搜索和复制的本地消息。
    struct Entry: Identifiable, Equatable {
        /// 使用递增序号区分同一毫秒的多条消息。
        let id: Int
        /// 按本机时区记录到毫秒，便于核对短时间内的操作顺序。
        let time: String
        /// 记录消息产生时正在执行的任务。
        let source: String
        /// 只保留已处理的界面文本。
        let message: String

        /// 单条和批量复制共用相同格式。
        var line: String { "\(time) [\(source)] \(message)" }
    }

    /// 只在写入时生成时间文本，避免刷新列表时反复格式化全部记录。
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    /// 按产生顺序存放，连续相同状态只记录一次。
    private(set) var entries: [Entry] = []
    /// 清空列表后仍然保持唯一，避免新行复用旧的选中状态。
    @ObservationIgnored private var nextID = 0

    /// 在消息进入本地日志或外部服务之前，排除兑换码和其他应用的窗口信息。
    static func safeStatus(_ message: String, redeeming: Bool, otherWindow: Bool) -> String {
        if redeeming { return "兑换任务状态已更新。" }
        if otherWindow { return "当前连接的是非游戏窗口。" }
        return message
    }

    /// 限制脚本输出长度，去掉换行和用户主目录，避免单条消息伪装成多条日志。
    func append(_ message: String, source: String, at date: Date = .now) {
        let prefix = message.prefix(1025)
        let text = prefix.prefix(1024).split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: NSHomeDirectory() + "/", with: "~/")
        guard !text.isEmpty else { return }
        let body = prefix.count > 1024 ? text + "…" : text
        guard entries.last?.source != source || entries.last?.message != body else { return }
        nextID += 1
        if entries.count == Self.capacity { entries.removeFirst() }
        entries.append(Entry(id: nextID, time: Self.clock.string(from: date), source: source, message: body))
    }

    /// 暂停时只筛选屏幕上的快照，复制结果与可见列表顺序相同。
    static func results(in entries: [Entry], matching query: String) -> [Entry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return Array(entries.reversed()) }
        return entries.reversed().filter { $0.line.localizedCaseInsensitiveContains(term) }
    }

    /// 只清除设置页的会话记录，不影响游戏状态、遮罩及外部服务。
    func clear() { entries.removeAll(keepingCapacity: true) }
}
