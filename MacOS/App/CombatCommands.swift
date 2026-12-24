import Foundation

/// 独立任务的文本与条件策略解析器。路线内联指令保留原有的手柄兼容语法。
enum CombatCommands {
    /// 按出战角色、指定槽位或队伍中的角色名出招。
    enum Target: Equatable, Sendable {
        case current
        case slot(Int)
        case avatar(String)
    }

    /// 已校验的游戏动作以及仅适用于键鼠的输入事件。
    enum Action: Equatable, Sendable {
        case skill(hold: Duration, cooldown: SkillCooldown, longPress: Bool = false)
        case burst(Duration)
        case attack(Duration)
        case charge(Duration)
        case wait(Duration)
        case movement(String, Duration)
        case jump(Duration)
        case dash(Duration)
        case ready
        case check
        case press(CombatInput)
        case down(CombatInput)
        case up(CombatInput)
        case moveBy(x: Int32, y: Int32)
        case scroll(Int32)
        case atTime(Duration)
        case cursor(x: Double, y: Double)
        case recordedMovement(x: Int32, y: Int32, heading: Int?)
    }

    /// 按原计划发键、冷却中跳过或等待冷却结束。
    enum SkillCooldown: Sendable {
        case none, skip, wait
    }

    /// 一条动作绑定到固定目标，可限定执行轮次。
    struct Command: Equatable, Sendable {
        /// 执行动作的角色。
        let target: Target
        /// 已转换为秒和键码的指令参数。
        let action: Action
        /// 空集合表示每轮都执行。
        let rounds: [ClosedRange<Int>]

        /// 检查当前轮次是否命中任一分支。
        func runs(in round: Int) -> Bool {
            rounds.isEmpty || rounds.contains { $0.contains(round) }
        }
    }

    /// Windows 的分支以 | 切分，括号内的逗号属于指令参数。
    static func parse(_ script: String, defaultTarget: Target = .current) throws -> [Command] {
        let normalized = script.replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: "，", with: ",")
        var result = [Command]()
        for rawLine in normalized.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("//"), !line.hasPrefix("#") else { continue }
            for rawBlock in line.split(whereSeparator: { $0 == ";" || $0 == "；" }) {
                let block = rawBlock.trimmingCharacters(in: .whitespaces)
                guard !block.isEmpty else { continue }
                do {
                    try appendBlock(block, defaultTarget: defaultTarget, to: &result)
                } catch {
                    throw MapRouteError("战斗策略「\(block.prefix(96))」 · \(error.localizedDescription)")
                }
            }
        }
        guard !result.isEmpty else { throw MapRouteError("战斗策略为空。") }
        return result
    }

    /// 解析分号分隔的角色段落，各分支独立处理回合条件。
    private static func appendBlock(_ block: String, defaultTarget: Target, to result: inout [Command]) throws {
        let tokens = block.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        let target: Target
        let operations: String
        // 无角色前缀的指令可能在逗号或括号附近包含空格。
        if tokens.count == 2,
           !tokens[0].contains(where: { "(),|".contains($0) }),
           !tokens[1].hasPrefix("("), !tokens[1].hasPrefix(","), !tokens[1].hasPrefix("|") {
            target = try parseTarget(String(tokens[0]))
            operations = String(tokens[1])
        } else {
            target = defaultTarget
            operations = block
        }

        for branch in operations.split(separator: "|") {
            var rounds: [ClosedRange<Int>] = []
            for (index, token) in try splitOperations(branch).enumerated() {
                let (method, args) = try parseOperation(token)
                if method == "round" {
                    guard index == 0, !args.isEmpty else { throw MapRouteError("round 必须写在当前分支开头并指定回合。") }
                    rounds = try args.map(parseRound)
                } else {
                    result.append(Command(target: target, action: try action(method, args), rounds: rounds))
                }
            }
        }
    }

    /// 空前缀使用当前角色。数字一律解释为队伍槽位。
    static func parseTarget(_ name: String) throws -> Target {
        guard !name.isEmpty, name != "当前角色" else { return .current }
        if let slot = Int(name) {
            guard (1...4).contains(slot) else { throw MapRouteError("队伍槽位必须在 1～4 之间。") }
            return .slot(slot)
        }
        return .avatar(name)
    }

    /// 只在括号外按逗号分隔，保留多参数动作。
    private static func splitOperations(_ text: Substring) throws -> [Substring] {
        var parts = [Substring]()
        var start = text.startIndex
        var inArguments = false
        for index in text.indices {
            switch (text[index], inArguments) {
            case ("(", false): inArguments = true
            case (")", true): inArguments = false
            case ("(", true), (")", false): throw MapRouteError("指令括号不匹配。")
            case (",", false):
                parts.append(text[start..<index])
                start = text.index(after: index)
            default: break
            }
        }
        guard !inArguments else { throw MapRouteError("指令括号未闭合。") }
        parts.append(text[start...])
        return parts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// 提取动作名和参数，统一为小写后查表。
    private static func parseOperation(_ token: Substring) throws -> (String, [String]) {
        let text = token.trimmingCharacters(in: .whitespaces)
        guard let start = text.firstIndex(of: "(") else { return (text.lowercased(), []) }
        guard text.last == ")" else { throw MapRouteError("括号后有额外内容。") }
        let name = text[..<start].trimmingCharacters(in: .whitespaces).lowercased()
        let values = text[text.index(after: start)..<text.index(before: text.endIndex)]
        let args = values.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }
        return (name, args == [""] ? [] : args)
    }

    /// 单个回合与连续范围均转换为闭区间。
    private static func parseRound(_ text: String) throws -> ClosedRange<Int> {
        let values = text.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...2).contains(values.count),
              let start = Int(values[0].trimmingCharacters(in: .whitespaces)),
              let end = Int(values[values.count - 1].trimmingCharacters(in: .whitespaces)),
              start > 0, start <= end else { throw MapRouteError("无效回合范围「\(text)」。") }
        return start...end
    }

    /// 检查参数类型和时间上限，拒绝未知命令。
    private static func action(_ name: String, _ args: [String]) throws -> Action {
        /// 附上原始指令名，方便在编辑器中定位错误。
        func invalid() -> MapRouteError { MapRouteError("战斗指令「\(name)」的参数无效。") }
        /// 按秒读取有限时长。
        func seconds(_ value: String) throws -> Duration {
            guard let number = Double(value), number.isFinite, (0...120).contains(number) else { throw invalid() }
            return .seconds(number)
        }
        /// 允许省略时长的动作使用各自默认值。
        func duration(_ fallback: Duration) throws -> Duration {
            guard args.count <= 1 else { throw invalid() }
            return try args.first.map(seconds) ?? fallback
        }

        switch name {
        case "e", "skill", "战技":
            if args.count == 1, let value = Double(args[0]), value.isFinite {
                return .skill(hold: try seconds(args[0]), cooldown: .none)
            }
            guard args.allSatisfy({ ["hold", "wait", "fast"].contains($0) }),
                  Set(args).count == args.count, !(args.contains("wait") && args.contains("fast")) else {
                throw invalid()
            }
            let cooldown: SkillCooldown = args.contains("wait") ? .wait : args.contains("fast") ? .skip : .none
            let longPress = args.contains("hold")
            return .skill(hold: .milliseconds(longPress ? 800 : 90), cooldown: cooldown, longPress: longPress)
        case "q", "burst", "爆发": return .burst(try duration(.milliseconds(90)))
        case "attack", "普攻", "普通攻击": return .attack(try duration(.zero))
        case "charge", "重击": return .charge(try duration(.seconds(1)))
        case "wait", "after", "等待": return .wait(try duration(.seconds(1)))
        case "jump", "j", "跳跃": return .jump(try duration(.milliseconds(90)))
        case "dash", "冲刺": return .dash(try duration(.milliseconds(200)))
        case "w", "a", "s", "d": return .movement(name, try duration(.milliseconds(120)))
        case "walk", "行走":
            guard args.count == 2, !args[0].isEmpty, args[0].allSatisfy({ "wasd".contains($0) }) else { throw invalid() }
            return .movement(args[0], try seconds(args[1]))
        case "check", "检测", "ready", "完成":
            guard args.isEmpty else { throw invalid() }
            return ["check", "检测"].contains(name) ? .check : .ready
        case "keydown", "keyup", "keypress", "mousedown", "mouseup", "click":
            let input: CombatInput?
            if ["mousedown", "mouseup", "click"].contains(name) {
                guard args.count <= 1 else { throw invalid() }
                input = CombatInput.mouse(named: args.first ?? "left")
            } else {
                guard args.count == 1 else { throw invalid() }
                input = CombatInput(named: args[0])
            }
            guard let input else { throw invalid() }
            if name.hasSuffix("down") { return .down(input) }
            if name.hasSuffix("up") { return .up(input) }
            return .press(input)
        case "moveby":
            guard args.count == 2, let x = Int32(args[0]), let y = Int32(args[1]) else { throw invalid() }
            return .moveBy(x: x, y: y)
        case "scroll", "verticalscroll":
            guard args.count == 1, let count = Int32(args[0]) else { throw invalid() }
            return .scroll(count)
        default:
            throw MapRouteError("未知战斗指令「\(name)」。")
        }
    }
}
