import Foundation
import Security

/// 外部访问的两种存储都保存相同的随机字节，对外提供无填充的 Base64URL 令牌。
struct ExternalAccessToken {
    /// 仅保存用户选择的存储方式，沿用旧偏好时默认使用钥匙串。
    static let localStorageKey = "BetterFI.ExternalAccess.LocalToken"
    /// 主程序和七圣独立版本按应用标识隔离。
    private let service: String
    /// 选择私有文件后，启动、复制和重置均只访问这个文件。
    let file: ExternalAccessTokenFile

    /// 创建存储描述，不读取令牌，也不访问钥匙串。
    init(identifier: String? = Bundle.main.bundleIdentifier, support: URL = .applicationSupportDirectory) throws {
        guard let identifier, !identifier.isEmpty else { throw TokenError.missingIdentifier }
        service = "\(identifier).external-access"
        file = ExternalAccessTokenFile(directory: support.appending(path: service, directoryHint: .isDirectory))
    }

    /// 重置前先生成随机值，写入成功后才把新令牌交给外部服务。
    func value(local: Bool, rotate: Bool = false) throws -> String {
        if rotate {
            let secret = try Self.randomSecret()
            if local { try file.write(secret) }
            else { try updateKeychain(secret) }
            return Self.encode(secret)
        }
        if local { return Self.encode(try file.read()) }
        if let secret = try readKeychain() { return Self.encode(secret) }
        let secret = try Self.randomSecret()
        try add(secret)
        return Self.encode(secret)
    }

    /// 仅在用户切换存储时迁移，保持原有客户端配置有效。首次使用可直接创建私有文件。
    func move(toLocal local: Bool) throws -> String {
        let secret: Data
        if local {
            secret = try readKeychain() ?? Self.randomSecret()
            try file.write(secret)
        } else {
            secret = try file.read()
            try updateKeychain(secret)
            try file.remove()
        }
        return Self.encode(secret)
    }

    /// 兼容已安装版本的登录钥匙串条目。
    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "bearer-token"
        ]
    }

    /// 仅在条目确实不存在时创建。拒绝访问、钥匙串锁定等错误不会替换已有令牌。
    private func readKeychain() throws -> Data? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw TokenError.keychain(status) }
        guard let secret = result as? Data, secret.count == ExternalAccessTokenFile.byteCount else {
            throw TokenError.invalidData
        }
        return secret
    }

    /// 原地更新凭据，写入失败时保留旧值。首次操作即为重置时允许创建条目。
    private func updateKeychain(_ secret: Data) throws {
        let update = [kSecValueData as String: secret]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            try add(secret)
        } else if status != errSecSuccess {
            throw TokenError.keychain(status)
        }
    }

    /// 存储时只将随机字节写入钥匙串的机密数据字段。
    private func add(_ secret: Data) throws {
        var item = query
        item[kSecValueData as String] = secret
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw TokenError.keychain(status) }
    }

    /// 随机源失败时直接报错，禁止将缓冲区初值作为凭据。
    private static func randomSecret() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: ExternalAccessTokenFile.byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw TokenError.randomSource }
        return Data(bytes)
    }

    /// 去掉 Base64 填充并替换两个 URL 保留字符。
    private static func encode(_ secret: Data) -> String {
        secret.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// 生成可粘贴到 Codex config.toml 的 Streamable HTTP 配置。
    static func codexConfig(url: String, token: String) -> String {
        """
        [mcp_servers.betterfi]
        url = \(quoted(url))
        http_headers = { Authorization = \(quoted("Bearer " + token)) }
        """
    }

    /// 生成使用 mcpServers 和自定义请求头的客户端配置。
    static func jsonConfig(url: String, token: String) -> String {
        """
        {
          "mcpServers": {
            "betterfi": {
              "type": "http",
              "url": \(quoted(url)),
              "headers": { "Authorization": \(quoted("Bearer " + token)) }
            }
          }
        }
        """
    }

    /// 固定格式的本机地址和令牌可共用 JSON 字符串转义，TOML 不接受转义的正斜杠。
    private static func quoted(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(value) else { return "\"\"" }
        return String(decoding: data, as: UTF8.self)
    }

    /// 错误只包含操作提示和系统状态码，避免把令牌或请求头带到日志中。
    private enum TokenError: LocalizedError {
        case missingIdentifier, randomSource, invalidData, keychain(OSStatus)

        /// 提供给设置页和复制操作的失败提示。
        var errorDescription: String? {
            switch self {
            case .missingIdentifier: return "缺少应用标识，无法访问外部服务令牌。"
            case .randomSource: return "无法生成安全随机令牌，请稍后重试。"
            case .invalidData: return "钥匙串中的访问令牌无效，请重置令牌。"
            case let .keychain(status): return "无法访问钥匙串中的外部服务令牌（\(status)）。"
            }
        }
    }
}
