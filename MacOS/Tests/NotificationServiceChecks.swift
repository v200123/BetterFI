import Foundation

/// 仅与 NotificationChecks.mjs 启动的回环接收端通信，使用隔离偏好、临时目录和虚构凭据。
@main @MainActor
enum NotificationServiceChecks {
    /// 隔离系统用户配置。
    private final class Preferences: UserDefaults {
        /// 最后一次偏好写入。
        var snapshot: Data?
        /// 模拟启动时读取。
        override func data(forKey defaultName: String) -> Data? { snapshot }
        /// 不调用系统的写入方法。
        override func set(_ value: Any?, forKey defaultName: String) { snapshot = value as? Data }
    }

    /// 内存中模拟文件拒绝访问和恢复读取。
    private actor Vault: NotificationStorage {
        /// 各通道保存的数据。
        var entries: [String: NotificationFields] = [:]
        /// 模拟访问被拒绝。
        var locked = false
        /// 切换访问条件。
        func lock(_ state: Bool) { locked = state }
        /// 读取模拟凭据。
        func read(_ id: String) throws -> NotificationFields {
            guard !locked, let values = entries[id] else { throw NotificationStore.Failure.inaccessible }
            return values
        }
        /// 写入或清除模拟凭据。
        func write(_ values: NotificationFields?, id: String) throws {
            guard !locked else { throw NotificationStore.Failure.inaccessible }
            entries[id] = values
        }
    }

    /// 每项检查限制等待时间。
    private static func flush(_ service: NotificationService) async throws {
        for _ in 0..<500 where service.isSending("Webhook") {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(!service.isSending("Webhook") && !service.failed.contains("Webhook"))
    }

    /// 使用真实文件验证通道隔离、权限、失败保护与清除操作。
    private static func checkLocalFiles() async throws {
        let files = FileManager.default
        let support = files.temporaryDirectory
        let identifier = "test.betterfi." + UUID().uuidString
        let directory = support.appending(path: identifier + ".notifications")
        defer { try? files.removeItem(at: directory) }
        let store = NotificationStore(identifier: identifier, support: support)
        let channel = "ServerChan"
        let fixture = ["ServerChanSendKey": "test-only"]
        let second = ["WebhookEndpoint": "http://127.0.0.1/example"]
        try await store.write(fixture, id: channel)
        try await store.write(second, id: "Webhook")
        let reopened = NotificationStore(identifier: identifier, support: support)
        let stored = try await reopened.read(channel)
        precondition(stored == fixture)
        let file = directory.appending(path: channel + ".json")
        let parentMode = try files.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        let mode = try files.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        precondition(parentMode == 0o700 && mode == 0o600)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let exposed = try? await reopened.read(channel)
        precondition(exposed == nil)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let invalid = try? await store.read("../ServerChan")
        precondition(invalid == nil)
        try Data("invalid".utf8).write(to: file)
        let damaged = try? await reopened.read(channel)
        precondition(damaged == nil)
        try await store.write(nil, id: channel)
        try await store.write(nil, id: channel)
        let remaining = try await reopened.read("Webhook")
        precondition(!files.fileExists(atPath: file.path) && remaining == second)
        print("本机通知文件权限、通道隔离、异常读取和清除检查通过")
    }

    /// 模拟保存、读取、试发、事件去重和停止。
    static func main() async throws {
        try await checkLocalFiles()
        let base = CommandLine.arguments[1]
        precondition(URL(string: base)?.host == "127.0.0.1")
        let vault = Vault()
        let defaults = Preferences()
        let channel = NotificationChannel.all.first { $0.id == "Webhook" }!
        let id = channel.id
        let first = NotificationService(defaults: defaults, store: vault)
        precondition(!first.settings.local && !first.settings.images && !first.settings.scripts && first.settings.enabled.isEmpty)
        precondition(Set(NotificationChannel.all.map(\.id)).count == 16)
        for item in NotificationChannel.all {
            precondition(item.error(item.defaults) != nil)
            precondition(Set(item.fields.map(\.id)).count == item.fields.count)
        }
        first.setEnabled(true, id: id)
        precondition(first.settings.enabled.isEmpty)
        first.drafts[id] = ["WebhookEndpoint": "file:///invalid"]
        await first.save(channel)
        precondition(first.failed.contains(id) && first.saved[id] == nil)
        let fields = ["WebhookEndpoint": base + "/saved?test=private", "WebhookSendTo": "recipient"]
        first.drafts[id] = fields
        await first.save(channel)
        first.setEnabled(true, id: id)
        first.settings.selected = ["tcg.end"]
        let snapshot = String(decoding: defaults.snapshot!, as: UTF8.self)
        precondition(!snapshot.contains("private") && !snapshot.contains("recipient"))

        // 冷启动遇到拒绝时不覆写原数据，恢复权限即可使用。
        await vault.lock(true)
        let service = NotificationService(defaults: defaults, store: vault)
        precondition(service.settings == first.settings && service.saved.isEmpty)
        await service.load(channel)
        precondition(service.saved.isEmpty && service.failed.contains(id))
        await vault.lock(false)
        await service.load(channel)
        precondition(service.saved[id] == fields)
        service.drafts[id] = ["WebhookEndpoint": base + "/test"]
        var captures = 0
        service.screenshot = { captures += 1; return nil }
        await service.perform(channel)
        precondition(!service.failed.contains(id) && service.saved[id] == fields)
        service.observeDuel("initialHand")
        service.observeDuel("initialHand")
        service.observeDuel("exitPrompt")
        service.observeDuel("victory")
        service.observeDuel("victory")
        try await flush(service)
        precondition(captures == 0)
        service.settings.images = true
        service.settings.selected = []
        service.post("group.end", "截图不可用")
        try await flush(service)
        precondition(captures == 1 && service.messages[id]?.contains("文字") == true)

        // 脚本授权独立于事件白名单，发送错误和普通消息共用限额。
        service.settings.images = false
        service.script("不应发送", error: false)
        service.settings.scripts = true
        for i in 0..<7 { service.script("消息 \(i)", error: i == 0) }
        try await flush(service)
        service.setEnabled(false, id: id)
        service.post("task.cancel", "不应发送")
        await service.save(channel, clear: true)
        precondition(service.saved[id] == nil && service.settings.saved.isEmpty && service.settings.enabled.isEmpty)
        print("通知配置、凭据隔离、事件筛选、七圣去重和脚本限频检查通过")
    }
}
