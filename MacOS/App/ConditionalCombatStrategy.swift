import Foundation

/// 原版 JSON 策略的动作、条件和附加优先级，按 Windows 顺序展开。
struct ConditionalCombatStrategy: Sendable {
    /// 发送给条件求值器的单轮请求。
    struct Evaluation: Encodable, Sendable {
        /// 当前队伍、可用技能与本次战斗的时间信息。
        struct Snapshot: Encodable, Sendable {
            /// 本轮开始时累计战斗秒数。
            let time: Double
            /// 距离上次战斗结束检测的秒数。
            let sinceCheck: Double
            /// 当前出战角色，未知时留空。
            let active: String?
            /// 本次任务的队伍成员。
            let party: [String]
            /// 识别到爆发就绪的角色。
            let burstReady: [String]
            /// 以角色名为键的战技剩余秒数。
            let skillCooldown: [String: Double]
            /// 识别到低血量提示。
            let lowHealth: Bool
        }

        /// 刚执行完的动作，用于下一轮判断间隔和次数。
        struct Completed: Encodable, Sendable {
            /// 策略声明的动作编号。
            let index: Int
            /// 策略声明的动作名。
            let name: String
            /// 相对战斗开始的完成时间。
            let time: Double
        }

        /// 首轮登记的动作名，后续复用子进程状态。
        let actionNames: [String]?
        /// 按优先级排列的候选条件。
        let choices: [Choice]
        /// 本轮画面与计时状态。
        let state: Snapshot
        /// 上一动作结束后只上报一次。
        let lastAction: Completed?
    }

    /// 一个动作的主条件或附加优先级条件。
    struct Choice: Encodable, Sendable {
        /// 在动作数组中的实际下标。
        let id: Int
        /// 脚本内声明的优先级编号。
        let index: Int
        /// 条件表达式可引用的名称。
        let name: String
        /// 限制此动作可出场的角色。
        let character: String?
        /// 由后台条件求值器解析的表达式。
        let expression: String
    }

    /// 通过角色和条件筛选后要执行的动作。
    struct Action: Sendable {
        /// 原始动作编号。
        let index: Int
        /// 运行状态中展示的动作名。
        let name: String
        /// 角色名、槽位或当前角色。
        let character: String?
        /// 预先解析的指令序列。
        let commands: [CombatCommands.Command]
        /// 是否检查施放并在失败时重试。
        let ensureCast: Bool
    }

    /// 原版条件 JSON 的文件结构，和运行时快照分离。
    private struct File: Decodable {
        /// 文件级名称和开战动作。
        struct Info: Decodable {
            /// 可覆盖文件名的标题。
            let name: String?
            /// 主循环前仅执行一次的文本段。
            let preActions: [String]?
        }
        /// 单个待解析的动作条目。
        struct Node: Decodable {
            /// 动作可用条件。
            struct Condition: Decodable {
                /// 为空时不限制执行。
                let expression: String?
            }
            /// 同一动作在其他优先级上的条件。
            struct Priority: Decodable {
                /// 额外判断表达式。
                let expression: String?
                /// 越小越优先。
                let priority: Int
            }
            /// 缺省按零处理。
            let index: Int?
            /// 可省略的动作标签。
            let name: String?
            /// 未显式指定时使用当前角色。
            let character: String?
            /// 待解析的文本命令。
            let action: String
            /// 默认优先级的条件。
            let condition: Condition?
            /// 同一动作的附加条件。
            let morePriorities: [Priority]?
            /// 是否开启施放核验。
            let ensureCast: Bool?
        }
        /// 文件头信息。
        let info: Info
        /// 主循环动作，至少包含一项。
        let actions: [Node]
    }

    /// 用于状态栏的策略标题。
    let title: String
    /// 开战前按顺序执行的指令。
    let preActions: [[CombatCommands.Command]]
    /// 按文件顺序保存的动作详情。
    let actions: [Action]
    /// 按优先级和声明顺序排序的条件列表。
    let choices: [Choice]

    /// 兼容原版字段首字母大小写，预先展开所有候选条件。
    init(data: Data, fallbackTitle: String) throws {
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        decoder.keyDecodingStrategy = .custom { keys in
            let key = keys.last?.stringValue ?? ""
            guard let first = key.first else { return JSONKey(stringValue: key) }
            return JSONKey(stringValue: first.lowercased() + key.dropFirst())
        }
        let file = try decoder.decode(File.self, from: data)
        guard !file.actions.isEmpty else { throw MapRouteError("JSON 战斗策略中未定义任何动作。") }
        title = file.info.name.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle
        preActions = try (file.info.preActions ?? []).map { try CombatStrategyLibrary.normalized(CombatCommands.parse($0)) }

        var actions: [Action] = []
        var ladder: [(priority: Int, choice: Choice)] = []
        for (id, node) in file.actions.enumerated() {
            let displayName = node.name ?? ""
            let declared = node.character ?? ""
            let target = try CombatCommands.parseTarget(declared)
            let normalized = try CombatStrategyLibrary.normalized(CombatCommands.parse(node.action, defaultTarget: target))
            let character = declared.isEmpty ? nil : CombatStrategyLibrary.avatar(named: declared)?.name ?? declared
            let index = node.index ?? 0
            actions.append(.init(index: index, name: displayName, character: character, commands: normalized,
                                 ensureCast: node.ensureCast ?? false))
            for entry in [(index, node.condition?.expression ?? "")] + (node.morePriorities ?? []).map({ ($0.priority, $0.expression ?? "") }) {
                let choice = Choice(id: id, index: index, name: displayName, character: character, expression: entry.1)
                ladder.append((entry.0, choice))
            }
        }
        self.actions = actions
        choices = ladder.enumerated().sorted {
            if $0.element.priority == $1.element.priority { return $0.offset < $1.offset }
            return $0.element.priority < $1.element.priority
        }.map(\.element.choice)
    }

    /// 保留原字段名，仅统一首字母的大小写。
    private struct JSONKey: CodingKey {
        /// 转换后的属性名。
        let stringValue: String
        /// 只处理文本字段。
        var intValue: Int? { nil }

        /// 保留解码器传入的字段名。
        init(stringValue: String) { self.stringValue = stringValue }
        /// 数组下标无需转换。
        init?(intValue: Int) { return nil }
    }
}
