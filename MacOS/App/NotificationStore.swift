import Foundation

/// 只把开关和通道名称保存到偏好设置。空订阅集合沿用桌面端的全部事件约定。
struct NotificationPreferences: Codable, Equatable {
    /// 系统横幅。
    var local = false
    /// 是否允许附加已遮挡 UID 的游戏截图。
    var images = false
    /// 是否接受地图脚本发来的消息。
    var scripts = false
    /// 仅在配置组结束时统计执行次数和耗时。
    var summary = false
    /// 订阅的事件代码。
    var selected = Set<String>()
    /// 已经持久化的通道。
    var saved = Set<String>()
    /// 自动发送的目标，测试不会改变它。
    var enabled = Set<String>()

    /// 同时检查事件筛选与脚本授权。
    func allows(_ code: String) -> Bool {
        (!code.hasPrefix("js.") || scripts) && (selected.isEmpty || selected.contains(code))
    }
}

/// 将凭据访问和界面逻辑分离，离线检查可使用内存存储。
protocol NotificationStorage: Sendable {
    /// 读取指定通道的已保存值。
    func read(_ id: String) async throws -> NotificationFields
    /// 替换或清除指定通道。
    func write(_ values: NotificationFields?, id: String) async throws
}

/// 单独串行访问本机文件，按通道隔离敏感网址、凭据和接收人。
actor NotificationStore: NotificationStorage {
    /// 拒绝访问和解码异常都不能当作空设置覆盖。
    enum Failure: Error { case inaccessible }

    /// 主应用和独立版本使用不同目录，测试时可注入临时目录。
    private let directory: URL?

    /// 仅构建路径，未启用通道时不访问磁盘。
    init(identifier: String? = Bundle.main.bundleIdentifier, support: URL = .applicationSupportDirectory) {
        directory = identifier.flatMap { id in
            guard !id.isEmpty, !id.contains("/") else { return nil }
            return support.appending(path: "\(id).notifications", directoryHint: .isDirectory)
        }
    }

    /// 文件名仅取自内置通道，限制损坏文件的读取大小。
    private func file(_ id: String) throws -> LocalCredentialFile {
        guard let directory, NotificationChannel.all.contains(where: { $0.id == id }) else { throw Failure.inaccessible }
        return LocalCredentialFile(directory: directory, name: "\(id).json", sizes: 1...1_048_576)
    }

    /// 仅在打开已配置的通道或首次自动发送时读取。
    func read(_ id: String) throws -> NotificationFields {
        try JSONDecoder().decode(NotificationFields.self, from: file(id).read())
    }

    /// 明确删除或原子更新，旧配置读取失败时不会从编辑器进入更新分支。
    func write(_ values: NotificationFields?, id: String) throws {
        let target = try file(id)
        guard let values else { return try target.remove() }
        try target.write(JSONEncoder().encode(values))
    }
}

/// 每次推送或账号绑定均拥有独立进程。应用不会在命令行或环境中传入凭据。
@MainActor
final class NotificationDelivery {
    /// 与本次请求配对的子进程。
    private let process = ExternalAccessProcess()

    /// 中间消息为验证码或扫码地址，只有带 success 的响应才是操作结果。
    struct Reply: Decodable {
        /// 是否成功。
        let success: Bool?
        /// 固定的脱敏提示。
        let error: String?
        /// 成功绑定或刷新会话时的增量。
        let values: NotificationFields?
        /// Discord 目标清单只在编辑期间使用。
        let targets: [String: String]?
        /// 用户需要发给机器人的验证码。
        let code: String?
        /// 微信扫码链接。
        let qr: String?
    }

    /// 在 EOF 前接收所有进度，异常退出时不报告成功。
    func run(_ request: [String: any Sendable], progress: @escaping (Reply) -> Void) async -> Reply? {
        guard let executable = Bundle.main.resourceURL?.appending(path: "ExternalAccess/BetterFI.Mac.ExternalAccess") else { return nil }
        return await withCheckedContinuation { continuation in
            var result: Reply?
            process.onMessage = { line in
                guard let reply = try? JSONDecoder().decode(Reply.self, from: line) else { return }
                if reply.success != nil { result = reply } else { progress(reply) }
            }
            process.onExit = { continuation.resume(returning: result) }
            do {
                try process.start(executable: executable, arguments: ["--notify"])
                process.send(request)
            } catch {
                process.onExit = nil
                continuation.resume(returning: nil)
            }
        }
    }

    /// 终止仍在等待验证码或网络响应的操作。
    private(set) var cancelled = false

    /// 取消后忽略已在管道中的返回消息。
    func cancel() { cancelled = true; process.stop() }
}
