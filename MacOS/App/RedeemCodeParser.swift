import Foundation

/// 剪贴板监听只接受固定长度的候选码，编辑框另支持非标准长度的活动码。
enum RedeemCodeParser {
    /// 先去掉链接，避免把分享链接中的路径或查询参数当成兑换码。
    private static func withoutLinks(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)(?:https?://|www\.)[^\s<>，。；、]+"#, with: " ", options: .regularExpression)
    }

    /// 按输入顺序保留第一次出现的码。
    private static func unique(_ candidates: [String]) -> [String] {
        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }

    /// 国服活动也会使用整句中文口令。只接受用户单独输入的一行或公开列表的明确字段。
    static func chinesePhrase(_ token: String) -> Bool {
        (4...32).contains(token.count) && token.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) }
    }

    /// 英文码排除纯数字、普通英文单词和非预期的附加字符。
    fileprivate static func code(_ token: String) -> String? {
        guard (4...32).contains(token.utf8.count),
              token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              token.contains(where: \.isLetter) else { return nil }
        let normalized = token.uppercased()
        guard token.contains(where: \.isNumber) || normalized == "GENSHINGIFT"
                || (token.count >= 8 && token == normalized) else { return nil }
        return normalized
    }

    /// 从消息中提取完整的 12 位码，忽略更长的字母数字串。
    static func extract(_ text: String) -> [String] {
        let cleaned = withoutLinks(text)
        let pattern = #"(?<![A-Za-z0-9_])[A-Za-z0-9]{12}(?![A-Za-z0-9_])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let matches = regex.matches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned))
        return unique(matches.compactMap { match in
            guard let range = Range(match.range, in: cleaned) else { return nil }
            return code(String(cleaned[range]))
        })
    }

    /// 逐段处理用户输入。遇到说明文字的段落，退回到严格的混合消息规则。
    static func parse(_ text: String) -> [String] {
        let parts = withoutLinks(text).split { $0.isNewline || ",，;；、".contains($0) }
        return unique(parts.flatMap { part -> [String] in
            let phrase = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if chinesePhrase(phrase) { return [phrase] }
            let tokens = part.split(whereSeparator: \.isWhitespace)
            let codes = tokens.compactMap { code(String($0)) }
            return codes.count == tokens.count ? codes : extract(String(part))
        })
    }
}

/// 使用 Windows 版 FeedWindowViewModel 的公开数据源及服务器划分规则。
enum RedeemCodeFeed {
    /// 每个候选码独立展示、添加，来源文字不进入编辑框。
    struct Entry: Identifiable {
        /// 同一服务器下按码去重。
        var id: String { code }
        /// 已校验、规范化的码。
        let code: String
        /// 原始活动标题和有效期说明。
        let detail: String
        /// 标题以 [国际服] 开头的活动属于国际服。
        let international: Bool
        /// 仅标记数据源给出确切日期且已经过期的活动。
        let expired: Bool
    }

    /// 兼容原版 JSON 的大小写命名，跳过空条目和无效码。
    static func decode(_ data: Data) throws -> [Entry] {
        guard let items = try JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw URLError(.cannotParseResponse)
        }
        var result: [Entry] = []
        var seen = Set<String>()
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(identifier: "Asia/Shanghai")
        date.dateFormat = "yyyy-MM-dd"
        let today = date.string(from: Date())
        for case let item as [String: Any] in items {
            let title = (item["title"] ?? item["Title"]) as? String ?? ""
            let valid = (item["valid"] ?? item["Valid"]) as? String ?? ""
            let detail = [title, valid].filter { !$0.isEmpty }.joined(separator: " · ")
            let international = title.hasPrefix("[国际服]")
            let expired = valid.count == 10 && date.date(from: valid) != nil && valid < today
            guard let codes = (item["codes"] ?? item["Codes"]) as? [Any] else { continue }
            for case let raw as String in codes {
                let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let code = RedeemCodeParser.chinesePhrase(token) ? token : RedeemCodeParser.code(token),
                      seen.insert((international ? "global:" : "cn:") + code).inserted else { continue }
                result.append(Entry(code: code, detail: detail, international: international, expired: expired))
            }
        }
        return result
    }

    /// 仅在点击获取按钮时读取固定的公开地址，不携带编辑框、账号或剪贴板数据。
    static func load() async throws -> [Entry] {
        let url = URL(string: "https://cnb.cool/bettergi/genshin-redeem-code/-/git/raw/main/codes.json")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 12))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try decode(data)
    }
}
