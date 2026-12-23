import Darwin
import Foundation

/// 仅存放当前应用的 32 字节外部访问令牌，用户选择本机文件时使用。
struct ExternalAccessTokenFile {
    /// 令牌尺寸与服务端使用的 256 位随机值一致。
    static let byteCount = 32
    /// 主程序和独立版本按应用标识隔离，离线检查使用临时目录。
    let directory: URL
    /// 固定相对文件名，读写均相对于已验证的目录描述符。
    private let name = "bearer-token"

    /// 缺失或损坏时停止服务，不回退到可能已经失效的钥匙串令牌。
    func read() throws -> Data {
        let parent = try openDirectory()
        defer { close(parent) }
        let file = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard file >= 0 else { throw FileError.unreadable }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o777 == 0o600,
              info.st_nlink == 1, info.st_size == Self.byteCount else { throw FileError.unreadable }
        var data = Data(count: Self.byteCount)
        let count = data.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, $0.count) }
        guard count == Self.byteCount else { throw FileError.unreadable }
        return data
    }

    /// 在同一私有目录以 0600 创建临时文件，完整落盘再原子替换，失败保留原令牌。
    func write(_ secret: Data) throws {
        guard secret.count == Self.byteCount else { throw FileError.unwritable }
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw FileError.directory }
        let parent = try openDirectory()
        defer { close(parent) }
        let temporary = ".token-" + UUID().uuidString
        let file = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard file >= 0 else { throw FileError.unwritable }
        defer {
            close(file)
            unlinkat(parent, temporary, 0)
        }
        let count = secret.withUnsafeBytes { Darwin.write(file, $0.baseAddress, $0.count) }
        guard count == secret.count, fsync(file) == 0,
              renameat(parent, temporary, parent, name) == 0 else { throw FileError.unwritable }
    }

    /// 用户切回钥匙串并写入成功后，才移除本机文件。
    func remove() throws {
        let parent = try openDirectory()
        defer { close(parent) }
        guard unlinkat(parent, name, 0) == 0 else { throw FileError.unwritable }
    }

    /// 不跟随目录链接，也不接管其他账户或权限过宽的目录。
    private func openDirectory() throws -> Int32 {
        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard parent >= 0 else { throw FileError.directory }
        var info = stat()
        guard fstat(parent, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & 0o777 == 0o700 else {
            close(parent)
            throw FileError.directory
        }
        return parent
    }

    /// 提示不包含令牌、路径或系统调用参数。
    private enum FileError: LocalizedError {
        case directory, unreadable, unwritable

        /// 设置页显示可恢复方式。
        var errorDescription: String? {
            switch self {
            case .directory: return "无法访问令牌目录，请检查目录所有者和权限（0700）。"
            case .unreadable: return "无法读取本机令牌，请检查文件权限（0600）或重置令牌。"
            case .unwritable: return "无法更新本机令牌，请检查目录权限和磁盘空间。"
            }
        }
    }
}
