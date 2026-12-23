import Foundation
import Security

/// 本机文件保存随机字节，对外提供无填充的 Base64URL 令牌。
struct ExternalAccessToken {
    /// 兼容旧版本机模式，已生成过令牌时文件丢失不能静默换新。
    static let localStorageKey = "BetterFI.ExternalAccess.LocalToken"
    /// 服务器启动、复制和重置均只访问这个文件。
    let file: ExternalAccessTokenFile

    /// 主程序和七圣独立版本按应用标识隔离。
    init(identifier: String? = Bundle.main.bundleIdentifier, support: URL = .applicationSupportDirectory) throws {
        guard let identifier, !identifier.isEmpty else { throw TokenError.missingIdentifier }
        file = ExternalAccessTokenFile(directory: support.appending(path: "\(identifier).external-access", directoryHint: .isDirectory))
    }

    /// 首次使用可创建令牌，重置前先生成随机值，写入成功后才交给外部服务。
    func value(rotate: Bool = false, defaults: UserDefaults = .standard) throws -> String {
        let secret: Data
        if rotate {
            secret = try Self.randomSecret()
            try file.write(secret)
        } else if defaults.bool(forKey: Self.localStorageKey) {
            secret = try file.read()
        } else if let existing = try file.storage.readIfPresent() {
            secret = existing
        } else {
            secret = try Self.randomSecret()
            try file.storage.write(secret, replace: false)
        }
        if !defaults.bool(forKey: Self.localStorageKey) {
            defaults.set(true, forKey: Self.localStorageKey)
        }
        return Self.encode(secret)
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

    /// 错误只包含操作提示，避免把令牌或请求头带到日志中。
    private enum TokenError: LocalizedError {
        case missingIdentifier, randomSource

        /// 提供给设置页和复制操作的失败提示。
        var errorDescription: String? {
            switch self {
            case .missingIdentifier: return "缺少应用标识，无法访问外部服务令牌。"
            case .randomSource: return "无法生成安全随机令牌，请稍后重试。"
            }
        }
    }
}
