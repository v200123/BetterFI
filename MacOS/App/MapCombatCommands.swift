import Foundation

/// 解析原版 combat_script 中可由当前角色或指定队伍槽位执行的基础指令。
enum MapCombatCommands {
    /// 角色由当前槽位或 1～4 指定，指令时长使用原版秒单位。
    struct Command {
        let slot: Int?
        let name: String
        let seconds: Double?

        /// 上游从第 0 毫秒开始，每 200 毫秒发送一次普攻，包含恰好到达的终点。
        var attackCount: Int { 1 + Int(((seconds ?? 0) * 1000).rounded()) / 200 }
    }

    /// 只翻译明确定义的键位。成对按下、等待、松开合并为一次有时限的按压。
    private static func mapControllerKeys(_ text: String) -> String {
        let paired = #"(?i)\bkeydown\(\s*(?:vk_)?([wasdeq])\s*\)\s*,\s*wait\(\s*([0-9]+(?:\.[0-9]+)?)\s*\)\s*,\s*keyup\(\s*(?:vk_)?\1\s*\)"#
        return text.replacingOccurrences(of: paired, with: "$1($2)", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\bkeypress\(\s*(?:vk_)?([wasdeq])\s*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\bkeypress\(\s*(?:vk_)?space\s*\)"#, with: "jump", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\bkeypress\(\s*(?:vk_)?(?:lshift|shift)\s*\)"#, with: "dash", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\bkeypress\(\s*(?:vk_)?f\s*\)"#, with: "keypress(f)", options: .regularExpression)
    }

    /// 解析后只允许语义动作，未知键位或未配对的按键一律拒绝。
    static func parse(_ script: String, controller: Bool = false) throws -> [Command] {
        let separators = CharacterSet.newlines.union(CharacterSet(charactersIn: ";；"))
        let normalized = script.replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: "，", with: ",")
        var result = [Command]()
        let pattern = #"^\s*(attack|普攻|普通攻击|charge|重击|skill|e|战技|burst|q|爆发|wait|after|等待|jump|j|跳跃|dash|冲刺|w|a|s|d)\s*(?:\(\s*([0-9]+(?:\.[0-9]+)?|hold)?\s*\))?\s*$"#
        let regex = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        for line in normalized.components(separatedBy: separators) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("//") || trimmed.hasPrefix("#") { continue }
            let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            let slot = parts.first.flatMap { Int($0) }.flatMap { (1...4).contains($0) ? $0 : nil }
            let hasPrefix = parts.count == 2 && (slot != nil || parts[0] == "当前角色")
            let operations = hasPrefix ? String(parts[1]) : trimmed
            let mapped = controller ? mapControllerKeys(operations) : operations
            for operation in mapped.split(separator: ",") {
                let methodText = String(operation)
                if controller && methodText.trimmingCharacters(in: .whitespaces) == "keypress(f)" {
                    result.append(Command(slot: slot, name: "keypress(f)", seconds: nil))
                    continue
                }
                guard let match = regex.firstMatch(in: methodText, range: NSRange(methodText.startIndex..., in: methodText)),
                      let method = Range(match.range(at: 1), in: methodText) else {
                    throw MapRouteError("macOS 暂无法执行战斗指令「\(trimmed)」。")
                }
                let name = methodText[method].lowercased()
                let argument = Range(match.range(at: 2), in: methodText).map { String(methodText[$0]).lowercased() }
                let duration = argument == "hold" && ["e", "skill", "战技"].contains(name) ? 0.8 : argument.flatMap(Double.init)
                guard (duration ?? 0) <= 30, argument == nil || duration != nil else {
                    throw MapRouteError("战斗指令时长或参数不受支持。")
                }
                result.append(Command(slot: slot, name: name, seconds: duration))
            }
        }
        guard !result.isEmpty else { throw MapRouteError("战斗策略为空。") }
        return result
    }
}
