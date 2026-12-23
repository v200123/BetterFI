import Foundation

/// 用临时目录和固定测试字节验证文件存储，不读取应用配置或钥匙串。
@main
enum ExternalAccessTokenFileChecks {
    /// 断言失败时允许 defer 清理测试文件，错误中不包含凭据。
    private struct Failure: Error, CustomStringConvertible {
        /// 失败的检查步骤。
        let description: String
    }

    /// 验证文件状态和读回的字节。
    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    /// 操作应抛出错误，避免对损坏文件静默生成新值。
    private static func expectFailure(_ message: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch { return }
        throw Failure(description: message)
    }

    /// 从磁盘读取实际权限，覆盖首次创建和轮换后的新文件。
    private static func checkMode(_ url: URL, _ expected: Int) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        try check(attributes[.posixPermissions] as? Int == expected, "令牌目录或文件权限异常")
    }

    /// 覆盖跨实例读取、轮换、损坏、权限过宽、路径替换和删除。
    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let directory = root.appending(path: "private", directoryHint: .isDirectory)
        let token = directory.appending(path: "bearer-token")
        let store = ExternalAccessTokenFile(directory: directory)
        let original = Data(repeating: 1, count: 32)
        let rotated = Data(repeating: 2, count: 32)

        // 用另一个存储实例模拟下次启动，核对磁盘上只保存原始字节。
        try expectFailure("初次读取不应生成令牌") { _ = try store.read() }
        try store.write(original)
        try checkMode(directory, 0o700)
        try checkMode(token, 0o600)
        try check(try Data(contentsOf: token) == original, "文件格式错误")
        let reopened = ExternalAccessTokenFile(directory: directory)
        try check(try reopened.read() == original, "重新打开时未保留原令牌")
        try store.write(rotated)
        try checkMode(token, 0o600)
        try check(try reopened.read() == rotated, "轮换后仍读到旧值")
        try check(try files.contentsOfDirectory(atPath: directory.path) == ["bearer-token"], "目录中残留了临时文件")

        // 非法写入不覆盖现有数据，直接损坏磁盘内容时读取应失败。
        for length in [31, 33] {
            let invalid = Data(repeating: 3, count: length)
            try expectFailure("写入了长度错误的令牌") { try store.write(invalid) }
            try check(try store.read() == rotated, "失败的写入改变了旧令牌")
            try invalid.write(to: token)
            try expectFailure("读取了损坏的令牌") { _ = try store.read() }
            try store.write(rotated)
        }

        // 即使内容合法，也拒绝从权限过宽的目录或文件中加载令牌。
        try files.setAttributes([.posixPermissions: 0o640], ofItemAtPath: token.path)
        try expectFailure("接受了组可读的令牌") { _ = try store.read() }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: token.path)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        try expectFailure("接受了公开的令牌目录") { _ = try store.read() }
        try expectFailure("在公开目录中写入了令牌") { try store.write(original) }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        // 让链接指向有效测试数据，确保拒绝的原因不是目标不存在。
        let alias = root.appending(path: "alias")
        try files.createSymbolicLink(at: alias, withDestinationURL: directory)
        let linkedStore = ExternalAccessTokenFile(directory: alias)
        try expectFailure("沿目录链接读取了令牌") { _ = try linkedStore.read() }
        try expectFailure("沿目录链接覆盖了令牌") { try linkedStore.write(original) }
        let target = root.appending(path: "target")
        try files.moveItem(at: token, to: target)
        try files.createSymbolicLink(at: token, withDestinationURL: target)
        try expectFailure("沿文件链接读取了令牌") { _ = try store.read() }
        try files.removeItem(at: token)
        try files.linkItem(at: target, to: token)
        try expectFailure("接受了带硬链接的令牌") { _ = try store.read() }
        try files.removeItem(at: target)

        // 删除前确认每个拒绝分支都保留了原值，删除后不得从缓存中恢复。
        try check(try store.read() == rotated, "异常路径改变了原令牌")
        try store.remove()
        try check(!files.fileExists(atPath: token.path), "未删除令牌文件")
        try expectFailure("删除后仍可读取令牌") { _ = try reopened.read() }
        print("外部访问令牌文件的重读、轮换、损坏、权限、链接和删除检查通过。")
    }
}
