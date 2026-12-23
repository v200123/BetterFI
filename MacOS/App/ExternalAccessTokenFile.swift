import Foundation

/// 仅存放当前应用的 32 字节外部访问令牌。
struct ExternalAccessTokenFile {
    /// 令牌尺寸与服务端使用的 256 位随机值一致。
    static let byteCount = 32
    /// 主程序和独立版本按应用标识隔离，离线检查使用临时目录。
    let directory: URL
    /// 保持既有本机令牌的路径和字节格式。
    var storage: LocalCredentialFile {
        LocalCredentialFile(directory: directory, name: "bearer-token", sizes: Self.byteCount...Self.byteCount)
    }

    /// 缺失或损坏时停止服务。
    func read() throws -> Data { try storage.read() }

    /// 仅在用户明确重置时覆盖原令牌。
    func write(_ secret: Data) throws { try storage.write(secret) }

    /// 删除本机令牌。
    func remove() throws { try storage.remove() }
}
