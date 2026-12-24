import Foundation
import Observation

/// 应用共用的本机任务日志。按生成消息时的本地自然日归档，不依赖截图器、遮罩或外部服务。
@MainActor @Observable
final class RuntimeLog {
    /// 允许设置的保留天数，包含今天。
    static let choices = [1, 3, 7, 14, 30]
    /// 仅限制每次界面加载的行数，不限制每天保存的消息数。
    nonisolated static let pageSize = 200
    /// 按天保存的偏好键。
    private static let retentionKey = "RuntimeLog.RetentionDays"

    /// 可以直接用于列表显示、搜索和复制的本地消息。
    struct Entry: Identifiable, Equatable, Sendable {
        /// 使用递增序号区分同一毫秒的多条消息。
        let id: Int64
        /// 按本机时区记录到毫秒，便于核对短时间内的操作顺序。
        let time: String
        /// 记录消息产生时正在执行的任务。
        let source: String
        /// 只保留已处理的界面文本。
        let message: String

        /// 单条和批量复制共用相同格式。
        var line: String { "\(time) [\(source)] \(message)" }
    }

    /// 分页结果固定到同一个记录序号，翻页和复制时不受新消息影响。
    struct Page: Sendable {
        /// 本页消息，最新在前。
        let rows: [Entry]
        /// 该日期内全部匹配的消息数。
        let total: Int
        /// 当前快照的最后一条序号，空日期使用零。
        let through: Int64
    }

    /// 日期和时间使用同一个时区，避免跨午夜或切换时区时拆错日期。
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    /// 本机日志数据库，读写均在后台串行执行。
    private let store: RuntimeLogStore
    /// 测试使用独立的偏好域。
    private let defaults: UserDefaults
    /// 当前自然日的参考时间，仅用于调整保留范围。
    @ObservationIgnored private var reference: Date
    /// 同一自然日内的同来源相邻重复消息只记一次。
    @ObservationIgnored private var previous: (source: String, message: String)?
    /// 设置页在有新消息时才刷新。
    private(set) var revision = 0
    /// 读写失败时在设置页提示，不将故障循环写入日志。
    private(set) var errorMessage: String?
    /// 当前保存的自然日数量。
    private(set) var retentionDays: Int
    /// 可浏览的日期，今天排在首位。
    private(set) var days: [String] = []
    /// 使用本机日期的固定格式，保持下拉列表与数据库一致。
    var today: String { days[0] }

    /// 应用重新启动后直接读取已有记录，同时清理超过保留期的历史。
    init(directory: URL = BetterFIPaths.applicationSupport.appending(path: "RuntimeLogs"),
         defaults: UserDefaults = .standard, now: Date = .now) {
        self.defaults = defaults
        store = RuntimeLogStore(directory: directory)
        reference = now
        let saved = defaults.integer(forKey: Self.retentionKey)
        retentionDays = Self.choices.contains(saved) ? saved : 7
        rebuildDays()
    }

    /// 日历加减天数，兼容夏令时导致的一天不足或超过 24 小时。
    private func rebuildDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        days = (0..<retentionDays).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: reference) else { return nil }
            return String(Self.clock.string(from: date).prefix(10))
        }
        if let first = days.last { store.prune(before: first, onError: recordFailure) }
        revision += 1
    }

    /// 跨日、唤醒或进入新的时区时同步日期。正在查看历史的用户仍可查看保留范围内的旧记录。
    func updateDay(at date: Date = .now) {
        guard !Self.clock.string(from: date).hasPrefix(today) else { return }
        reference = date
        previous = nil
        rebuildDays()
    }

    /// 缩短保留期须由界面确认后调用。
    func setRetentionDays(_ count: Int) {
        guard Self.choices.contains(count), retentionDays != count else { return }
        retentionDays = count
        defaults.set(count, forKey: Self.retentionKey)
        rebuildDays()
    }

    /// 在消息进入本地日志或外部服务之前，排除兑换码和其他应用的窗口信息。
    static func safeStatus(_ message: String, redeeming: Bool, otherWindow: Bool) -> String {
        if redeeming { return "兑换任务状态已更新。" }
        if otherWindow { return "当前连接的是非游戏窗口。" }
        return message
    }

    /// 限制脚本输出长度，去掉换行和用户主目录，避免单条消息伪装成多条日志。
    func append(_ message: String, source: String, at date: Date = .now) {
        let timestamp = Self.clock.string(from: date)
        if !timestamp.hasPrefix(today) { updateDay(at: date) }
        let prefix = message.prefix(1025)
        let text = prefix.prefix(1024).split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: NSHomeDirectory() + "/", with: "~/")
        guard !text.isEmpty else { return }
        let body = prefix.count > 1024 ? text + "…" : text
        guard previous?.source != source || previous?.message != body else { return }
        previous = (source, body)
        store.append(day: today, time: String(timestamp.suffix(12)), source: source, message: body, onError: recordFailure)
        revision += 1
    }

    /// 保持查询与写入的提交顺序，使用户打开日志时能看到刚刚完成的任务。
    func page(day: String, query: String = "", index: Int = 0, through: Int64? = nil) async throws -> Page {
        try await store.page(day: day, query: query, index: index, through: through)
    }

    /// 按当前快照复制整天的匹配项，与列表顺序一致。
    func copyText(day: String, query: String, through: Int64) async throws -> String {
        try await store.copyText(day: day, query: query, through: through)
    }

    /// 仅清除指定日期，不影响其他日期、游戏状态、遮罩及外部服务。
    func clear(day: String) async throws {
        if day == today { previous = nil }
        try await store.clear(day: day)
        revision += 1
    }

    /// 失败后允许相同内容再次尝试写入，避免提示触发新的日志。
    private func recordFailure(_ message: String) {
        previous = nil
        errorMessage = message
    }

    /// 手动重试写入检查和过期清理。此前未能保存的消息不会被重复提交。
    func retryStorage() {
        errorMessage = nil
        if let first = days.last { store.prune(before: first, onError: recordFailure) }
    }

    /// 应用正常退出前等待已经提交的写入完成。
    func flush() { store.flush() }
}
