import Darwin
import Foundation
import SQLite3

/// 本机日志存储。只有串行队列访问连接，确保跨日清理、写入和快照查询按提交顺序执行。
final class RuntimeLogStore: @unchecked Sendable {
    /// 存储目录独立于截图和外部服务。
    private let directory: URL
    /// 避免把磁盘访问放到实时任务所在的主线程上。
    private let queue = DispatchQueue(label: "BetterFI.RuntimeLog", qos: .utility)
    /// 首次读写时创建，之后复用同一连接。
    private var connection: OpaquePointer?

    /// 错误消息不包含 SQL、用户路径或日志正文。
    private enum Failure: String, LocalizedError {
        case open = "无法打开本机运行日志，请检查应用数据目录的权限和磁盘空间。"
        case write = "部分运行日志未能保存，请检查磁盘空间和写入权限。"
        case read = "读取运行日志失败，请检查本机日志数据库。"
        case remove = "未能清理运行日志，请检查本机日志数据库的写入权限。"

        /// 在设置页直接展示可操作的提示。
        var errorDescription: String? { rawValue }
    }

    /// 创建时不触碰磁盘，便于使用独立临时目录检查。
    init(directory: URL) { self.directory = directory }

    deinit { sqlite3_close(connection) }

    /// 使用仅当前用户可访问的目录，按日期和插入序号建立索引。
    private func database() throws -> OpaquePointer {
        if let connection { return connection }
        let files = FileManager.default
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            let info = try files.attributesOfItem(atPath: directory.path)
            guard info[.type] as? FileAttributeType == .typeDirectory,
                  info[.ownerAccountID] as? Int == Int(geteuid()),
                  let mode = info[.posixPermissions] as? Int, mode & 0o077 == 0 else { throw Failure.open }
        } catch { throw Failure.open }

        // Foundation 会将 /private/var 简写为 /var。只解析父目录，数据库文件自身不允许跟随链接。
        guard let resolved = realpath(directory.path, nil) else { throw Failure.open }
        defer { free(resolved) }
        let path = String(cString: resolved) + "/messages.sqlite3"
        let file = open(path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if file >= 0 { close(file) }
        else if errno != EEXIST { throw Failure.open }
        var opened: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(path, &opened, flags, nil) == SQLITE_OK, let db = opened else {
            sqlite3_close(opened)
            throw Failure.open
        }
        sqlite3_busy_timeout(db, 1500)
        // WAL 避免逐条重写数据库。过期清理后回收空页，不让文件按运行天数无限增大。
        let schema = """
        PRAGMA auto_vacuum=FULL;
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        PRAGMA secure_delete=ON;
        CREATE TABLE IF NOT EXISTS messages(
            id INTEGER PRIMARY KEY AUTOINCREMENT, day TEXT NOT NULL,
            time TEXT NOT NULL, source TEXT NOT NULL, message TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS by_day ON messages(day, id);
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw Failure.open
        }
        connection = db
        return db
    }

    /// 所有日志正文、日期及查询条件都作为参数绑定，百分号等字符按原文处理。
    private func statement<T>(_ sql: String, values: [String], failure: Failure = .read,
                              _ body: (OpaquePointer) throws -> T) throws -> T {
        let db = try database()
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let stmt = prepared else {
            throw failure
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            guard sqlite3_bind_text(stmt, Int32(index + 1), value, Int32(value.utf8.count), transient) == SQLITE_OK
            else { throw failure }
        }
        return try body(stmt)
    }

    /// 追加或删除操作只有在整条语句执行成功后才算完成。
    private func execute(_ sql: String, values: [String], failure: Failure) throws {
        try statement(sql, values: values, failure: failure) { stmt in
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure }
        }
    }

    /// 写入和清理无需阻塞调用方，只在失败时通知设置页。
    private func enqueue(_ sql: String, values: [String], failure: Failure,
                         onError: @escaping @MainActor @Sendable (String) -> Void) {
        queue.async {
            do { try self.execute(sql, values: values, failure: failure) }
            catch { Task { @MainActor in onError(error.localizedDescription) } }
        }
    }

    /// 保存已经脱敏并折叠重复项的单条日志。
    func append(day: String, time: String, source: String, message: String,
                onError: @escaping @MainActor @Sendable (String) -> Void) {
        enqueue("INSERT INTO messages(day, time, source, message) VALUES(?,?,?,?)",
                values: [day, time, source, message], failure: .write, onError: onError)
    }

    /// 日期为固定宽度的本地年月日，边界日期当天全部保留。
    func prune(before day: String, onError: @escaping @MainActor @Sendable (String) -> Void) {
        enqueue("DELETE FROM messages WHERE day < ?", values: [day], failure: .remove, onError: onError)
    }

    /// 按顺序读取，避免挂起主线程或在主线程解码整天的数据。
    private func perform<T: Sendable>(_ action: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: action)) }
        }
    }

    /// 查询当前日期的最高序号和匹配总数。
    private func scalar(_ sql: String, values: [String]) throws -> Int64 {
        try statement(sql, values: values) { stmt in
            guard sqlite3_step(stmt) == SQLITE_ROW else { throw Failure.read }
            return sqlite3_column_int64(stmt, 0)
        }
    }

    /// 正文和复制文本使用相同的匹配条件，未搜索时直接使用日期索引。
    private func filter(day: String, query: String, through: Int64) -> (sql: String, values: [String]) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sql = " FROM messages WHERE day = ? AND id <= ?"
        let values = [day, String(through)]
        if term.isEmpty { return (sql, values) }
        return (sql + " AND instr(lower(time || ' [' || source || '] ' || message), lower(?)) > 0",
                values + [term])
    }

    /// 逐行读取结果，复制大批量文本时不构造整日的视图数组。
    private func read(_ filter: (sql: String, values: [String]), index: Int? = nil,
                      consume: (RuntimeLog.Entry) -> Void) throws {
        var sql = "SELECT id, time, source, message" + filter.sql + " ORDER BY id DESC"
        var values = filter.values
        if let index {
            sql += " LIMIT ? OFFSET ?"
            values += [String(RuntimeLog.pageSize), String(index * RuntimeLog.pageSize)]
        }
        try statement(sql, values: values) { stmt in
            /// 读回绑定过的 UTF-8 文本。
            func text(_ column: Int32) -> String {
                let bytes = sqlite3_column_text(stmt, column)
                let count = Int(sqlite3_column_bytes(stmt, column))
                return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
            }
            while true {
                switch sqlite3_step(stmt) {
                case SQLITE_ROW:
                    consume(RuntimeLog.Entry(id: sqlite3_column_int64(stmt, 0), time: text(1),
                                             source: text(2), message: text(3)))
                case SQLITE_DONE: return
                default: throw Failure.read
                }
            }
        }
    }

    /// 空查询和文字搜索都按同一序号固定快照，新增记录不会令翻页时重复或漏行。
    func page(day: String, query: String, index: Int, through: Int64?) async throws -> RuntimeLog.Page {
        try await perform {
            let end = try through ?? self.scalar("SELECT max(id) FROM messages WHERE day = ?", values: [day])
            let filter = self.filter(day: day, query: query, through: end)
            let count = Int(try self.scalar("SELECT count(*)" + filter.sql, values: filter.values))
            var rows: [RuntimeLog.Entry] = []
            if index >= 0 && index <= count / RuntimeLog.pageSize {
                try self.read(filter, index: index) { rows.append($0) }
            }
            return RuntimeLog.Page(rows: rows, total: count, through: end)
        }
    }

    /// 全量复制所选日期的匹配消息，不受界面分页大小限制。
    func copyText(day: String, query: String, through: Int64) async throws -> String {
        try await perform {
            var result = ""
            try self.read(self.filter(day: day, query: query, through: through)) { row in
                if !result.isEmpty { result.append("\n") }
                result.append(row.line)
            }
            return result
        }
    }

    /// 只删除用户确认的那个日期。
    func clear(day: String) async throws {
        try await perform { try self.execute("DELETE FROM messages WHERE day = ?", values: [day], failure: .remove) }
    }

    /// 退出前等待串行队列处理完已经入队的消息。
    func flush() { queue.sync {} }
}
