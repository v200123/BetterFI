/// 键鼠和手柄共用的邀约分支规则。保留原选项，供调用方按自己的输入方式确认。
enum AutoHangoutRoute {
    /// 去掉 OCR 容易漏读的空白与标点，和原版的结局关键词使用同一匹配规则。
    static func normalize(_ text: String) -> String {
        text.filter { !$0.isWhitespace && !$0.isPunctuation }
    }

    /// 手柄切换焦点时，动画中残存的单个笔画可能被识别成一个字和杂符号。
    /// 完整的单字回复仍可选择，混入杂符号时至少需要两个有效字符。
    static func isReadable(_ text: String) -> Bool {
        let label = normalize(text)
        let letters = label.filter { $0.isLetter || $0.isNumber }
        return letters.count >= 2 || (letters.count == 1 && letters == label)
    }

    /// 仅识别手柄操作栏中的跳过动作，排除自动播放和确认提示。
    static func hasSkipPrompt(_ text: String) -> Bool {
        let label = normalize(text).lowercased()
        // 小尺寸下末尾的半浊音可能缺失，要求相邻的自动播放文字同时出现。
        return ["跳过", "跳過", "skip", "スキップ"].contains(where: label.contains)
            || (label.contains("スキッ") && label.contains("オート"))
    }

    /// 优先匹配当前结局的关键词。selected 仅表示该分支曾被体验过，与当前手柄焦点无关。
    static func choose<Option>(from options: [Option], keywords: [String],
                               text: (Option) -> String, selected: (Option) -> Bool,
                               top: (Option) -> Int) -> Option? {
        let rules = keywords.map(normalize).filter { !$0.isEmpty }
        let matches = options.flatMap { option in
            let label = normalize(text(option))
            return rules.filter { label.contains($0) }.map { (option: option, exact: label == $0, length: $0.count) }
        }

        // 完全匹配优先，其次选更长的关键词，同分时选位置更靠上的一条。
        let target = matches.min { lhs, rhs in
            if lhs.exact != rhs.exact { return lhs.exact }
            if lhs.length != rhs.length { return lhs.length > rhs.length }
            return top(lhs.option) < top(rhs.option)
        }

        // 未指定结局或未命中时，依次尝试首个未体验分支和列表第一条。
        return target?.option ?? options.first { !selected($0) } ?? options.first
    }
}
