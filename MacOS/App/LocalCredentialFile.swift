import Darwin
import Foundation

/// 用应用专属目录隔离本机凭据。只接受受信任的文件名和指定范围的字节数。
struct LocalCredentialFile {
    /// 当前应用和凭据类型对应的私有目录。
    let directory: URL
    /// 单个文件名，不允许相对路径。
    let name: String
    /// 在分配内存前限制文件大小。
    let sizes: ClosedRange<Int>

    /// 只有确实不存在时返回 nil，损坏及权限错误都必须由用户处理。
    func readIfPresent() throws -> Data? {
        guard let parent = try openDirectory() else { return nil }
        defer { close(parent) }
        let file = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if file < 0 && errno == ENOENT { return nil }
        guard file >= 0 else { throw FileError.unreadable }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o777 == 0o600,
              info.st_nlink == 1, sizes.contains(Int(info.st_size)) else { throw FileError.unreadable }
        var data = Data(count: Int(info.st_size))
        let count = data.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, $0.count) }
        guard count == data.count else { throw FileError.unreadable }
        return data
    }

    /// 必须存在的凭据在丢失时停止操作，避免意外更换接收人或令牌。
    func read() throws -> Data {
        guard let data = try readIfPresent() else { throw FileError.unreadable }
        return data
    }

    /// 在同一私有目录以 0600 创建临时文件，完整落盘再原子替换，失败保留原凭据。
    func write(_ secret: Data, replace: Bool = true) throws {
        guard sizes.contains(secret.count) else { throw FileError.unwritable }
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw FileError.directory }
        guard let parent = try openDirectory() else { throw FileError.directory }
        defer { close(parent) }
        let temporary = ".credential-" + UUID().uuidString
        let file = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard file >= 0 else { throw FileError.unwritable }
        defer {
            close(file)
            unlinkat(parent, temporary, 0)
        }
        let count = secret.withUnsafeBytes { Darwin.write(file, $0.baseAddress, $0.count) }
        // 首次创建时禁止覆盖另一实例刚保存的凭据。
        guard count == secret.count, fsync(file) == 0,
              renameatx_np(parent, temporary, parent, name, replace ? 0 : UInt32(RENAME_EXCL)) == 0
        else { throw FileError.unwritable }
    }

    /// 用户明确清除配置时允许目标已不存在。
    func remove() throws {
        guard let parent = try openDirectory() else { return }
        defer { close(parent) }
        guard unlinkat(parent, name, 0) == 0 || errno == ENOENT else { throw FileError.unwritable }
    }

    /// 不跟随目录链接，也不接管其他账户或权限过宽的目录。
    private func openDirectory() throws -> Int32? {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0)
        else { throw FileError.directory }
        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        if parent < 0 && errno == ENOENT { return nil }
        guard parent >= 0 else { throw FileError.directory }
        var info = stat()
        guard fstat(parent, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & 0o777 == 0o700 else {
            close(parent)
            throw FileError.directory
        }
        return parent
    }

    /// 提示不包含凭据、路径或系统调用参数。
    private enum FileError: LocalizedError {
        case directory, unreadable, unwritable

        /// 设置页显示可恢复方式。
        var errorDescription: String? {
            switch self {
            case .directory: return "无法访问凭据目录，请检查目录所有者和权限（0700）。"
            case .unreadable: return "无法读取本机凭据，请检查文件及权限（0600）。"
            case .unwritable: return "无法更新本机凭据，请检查目录权限和磁盘空间。"
            }
        }
    }
}
