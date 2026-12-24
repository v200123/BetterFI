import Foundation

/// 读取原版文本策略目录并按当前队伍匹配，保留用户文件、子目录和内置示例的优先级。
enum CombatStrategyLibrary {
    /// 保留原版自动匹配策略的持久化名称。
    static let automatic = "根据队伍自动选择"
    /// 本机自定义战斗策略目录。
    static let directory = BetterFIPaths.applicationSupport.appending(path: "AutoFight", directoryHint: .isDirectory)
    /// 键鼠录制与战斗策略使用不同的文件夹。
    static let recordingsDirectory = BetterFIPaths.applicationSupport.appending(path: "KeyMouseScript", directoryHint: .isDirectory)
    /// 随应用打包的上游文本示例。
    private static var bundled: URL? { Bundle.main.resourceURL?.appending(path: "CombatStrategies", directoryHint: .isDirectory) }

    /// 全目录或限定子目录的匹配模式。
    static func isAutomatic(_ reference: String) -> Bool {
        reference == automatic || reference.hasPrefix("auto:")
    }

    /// 启动前冻结的一份策略，执行期间不再读取文件。
    struct Strategy: Sendable {
        /// 界面和运行日志显示的名称。
        let title: String
        /// 文本动作或键鼠录制的回放序列。
        let commands: [CombatCommands.Command]
        /// 条件 JSON 保留每一项的判断条件。
        let conditional: ConditionalCombatStrategy?
        /// 键鼠录制单独控制时间和镜头。
        let recording: Bool

        /// 组合显示名和解析后的执行内容。
        init(title: String, commands: [CombatCommands.Command], conditional: ConditionalCombatStrategy? = nil,
             recording: Bool = false) {
            self.title = title
            self.commands = commands
            self.conditional = conditional
            self.recording = recording
        }

        /// 参与队伍匹配的角色名，数字槽位不推断角色身份。
        var names: Set<String> {
            Set(commands.compactMap {
                guard case .avatar(let name) = $0.target else { return nil }
                return name
            })
        }
    }

    /// 选择器使用稳定引用保存选中项。
    struct Entry: Identifiable {
        /// 策略相对路径或自动匹配范围。
        let reference: String
        /// 隐藏扩展名后的列表标题。
        let title: String
        /// 以引用区分不同子目录的同名文件。
        var id: String { reference }
    }

    /// 列出可选策略及其自动匹配范围。
    static func entries() -> [Entry] {
        let files = catalog()
        let scopes = Set(files.keys.filter { $0.lowercased().hasSuffix(".txt") }.flatMap { name in
            let components = name.split(separator: "/").dropLast()
            return components.indices.map { components[...$0].joined(separator: "/") }
        })
        return [Entry(reference: automatic, title: "按队伍匹配")]
            + scopes.sorted().map { Entry(reference: "auto:" + $0, title: "按队伍匹配 · " + $0) }
            + files.keys.sorted().map { key in
                let path = (key as NSString).deletingPathExtension
                let title = key.hasPrefix("keymouse:") ? "键鼠录制 · " + path.dropFirst(9) : path
                return Entry(reference: key, title: title)
            }
    }

    /// 按原版规则先比匹配人数，再优先涉及角色较少的文件。同分保留目录排序的首项。
    static func select(_ strategies: [Strategy], for party: Set<String>) throws -> Strategy {
        let scores = strategies.map { party.intersection($0.names).count }
        guard let first = strategies.indices.filter({ scores[$0] > 0 }).max(by: { lhs, rhs in
            if scores[lhs] != scores[rhs] { return scores[lhs] < scores[rhs] }
            return strategies[lhs].names.count > strategies[rhs].names.count
        }) else {
            throw MapRouteError("没有找到与当前队伍匹配的文本战斗策略。")
        }
        return strategies[first]
    }

    /// 单个文件严格报错，自动匹配时忽略无法解析的候选。
    static func candidates(for reference: String) throws -> [Strategy] {
        let key = reference.replacingOccurrences(of: "\\", with: "/")
        if key.hasPrefix("/") { return [try load(URL(fileURLWithPath: key))] }
        let files = catalog()
        if key == automatic || key.hasPrefix("auto:") {
            let scope = key == automatic ? "" : String(key.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let candidates = files.keys.sorted().filter {
                $0.lowercased().hasSuffix(".txt") && (scope.isEmpty || $0.hasPrefix(scope + "/"))
            }.compactMap { name in
                files[name].flatMap { try? load($0) }
            }
            guard !candidates.isEmpty else { throw MapRouteError("未找到可匹配的文本策略，请打开策略文件夹添加 TXT，或直接选择文件。") }
            return candidates
        }
        guard let file = files[key] ?? files[key + ".json"] ?? files[key + ".txt"] else {
            throw MapRouteError("找不到战斗策略「\(reference)」。")
        }
        return [try load(file)]
    }

    /// 按文件格式分派到文本、条件策略或键鼠录制解析器。
    private static func load(_ file: URL) throws -> Strategy {
        if file.pathExtension.lowercased() == "json" {
            let title = file.deletingPathExtension().lastPathComponent
            let data = try Data(contentsOf: file)
            let decoder = JSONDecoder()
            decoder.allowsJSON5 = true
            if (try decoder.decode(StrategyKind.self, from: data)).isRecording {
                let recording = try decoder.decode(CombatRecording.self, from: data)
                return Strategy(title: recording.info?.name.flatMap { $0.isEmpty ? nil : $0 } ?? title,
                                commands: try recording.commands(), recording: true)
            }
            let conditional = try ConditionalCombatStrategy(data: data, fallbackTitle: title)
            return Strategy(title: conditional.title, commands: [], conditional: conditional)
        }
        guard file.pathExtension.lowercased() == "txt" else { throw MapRouteError("请选择文本战斗策略。") }
        return Strategy(title: file.deletingPathExtension().lastPathComponent,
                        commands: try normalized(CombatCommands.parse(String(contentsOf: file, encoding: .utf8))))
    }

    /// 先读取 JSON 顶层标记判断是否为录制。
    private struct StrategyKind: Decodable {
        /// 含录制事件字段时使用录制格式。
        let isRecording: Bool

        /// 原版录制事件列表的字段名。
        private enum CodingKeys: String, CodingKey { case macroEvents }

        /// 不需要将完整事件列表反序列化两次。
        init(from decoder: Decoder) throws {
            isRecording = try decoder.container(keyedBy: CodingKeys.self).contains(.macroEvents)
        }
    }

    /// 将别名统一为角色表中的标准名，避免按简称切错角色。
    static func normalized(_ commands: [CombatCommands.Command]) throws -> [CombatCommands.Command] {
        try commands.map { command in
            guard case .avatar(let name) = command.target else { return command }
            guard let avatar = avatar(named: name) else { throw MapRouteError("未知战斗角色「\(name)」。") }
            return .init(target: .avatar(avatar.name), action: command.action, rounds: command.rounds)
        }
    }

    /// 从随包角色表读取冷却时间和动作特性。
    struct Avatar: Decodable, Sendable {
        /// 角色标准名。
        let name: String
        /// 英文或模型使用的角色标识。
        let nameEn: String
        /// 原版支持的简称。
        let alias: [String]?
        /// 点按战技的基础冷却秒数。
        let skillCD: Double?
        /// 长按战技的基础冷却秒数。
        let skillHoldCD: Double?
        /// 用于判断伤害类型的元素属性。
        let elementalType: String?
        /// 普通攻击是否带有元素属性。
        let normalAttack: Bool?
        /// 元素战技的伤害类型标记。
        let elementalSkill: Bool?
    }

    /// 手动配置和策略允许使用别名。
    static func avatar(named name: String) -> Avatar? {
        avatarsByName[name.lowercased()]
    }

    /// 游戏界面的识别文字优先按标准名称匹配。
    static func avatar(recognizedName text: String) -> Avatar? {
        let simplified = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
        let key = hudName(simplified)
        if let avatar = avatarsByHUDName[key] { return avatar }
        // 原版角色表用部分英文名作别名，例如琴的模型名称 Qin 与游戏名称 Jean 不同。
        guard key.count >= 3, key.allSatisfy(\.isASCII),
              let alternate = avatarsByName[key], alternate.nameEn != "Unknown" else { return nil }
        return alternate
    }

    /// 去掉界面识别中混入的标点和空白。
    private static func hudName(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    /// 界面识别专用的中英文索引。
    private static let avatarsByHUDName: [String: Avatar] = {
        var names: [String: Avatar] = [:]
        for avatar in avatarsByName.values where avatar.nameEn != "Unknown" {
            names[hudName(avatar.name)] = avatar
            names[hudName(avatar.nameEn)] = avatar
        }
        return names
    }()

    /// 已知角色名去重后用于选择列表。
    static var routeAvatarNames: [String] { Set(avatarsByName.values.map(\.name)).sorted() }

    /// 复用冷却提示的角色资源，只读取一次。
    private static let avatarsByName: [String: Avatar] = {
        guard let file = Bundle.main.resourceURL?.appending(path: "SkillCooldown/combat_avatar.json"),
              let data = try? Data(contentsOf: file),
              let avatars = try? JSONDecoder().decode([Avatar].self, from: data) else { return [:] }
        var names: [String: Avatar] = [:]
        for avatar in avatars {
            for key in [avatar.name, avatar.nameEn] + (avatar.alias ?? []) {
                names[key.lowercased()] = avatar
            }
        }
        return names
    }()

    /// 用户文件覆盖随包同名策略，跳过隐藏项及符号链接。
    private static func catalog() -> [String: URL] {
        var files: [String: URL] = [:]
        for root in [bundled, directory, recordingsDirectory].compactMap({ $0 }) {
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
            guard let children = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                               options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let file as URL in children {
                guard ["txt", "json"].contains(file.pathExtension.lowercased()),
                      let attributes = try? file.resourceValues(forKeys: keys), attributes.isRegularFile == true,
                      attributes.isSymbolicLink != true else { continue }
                // 枚举器可能将 /var 展开为 /private/var，按实际遍历深度保留相对目录和完整文件名。
                var relative = file.pathComponents.suffix(children.level).joined(separator: "/")
                if root == recordingsDirectory {
                    guard file.pathExtension.lowercased() == "json" else { continue }
                    relative = "keymouse:" + relative
                }
                files[relative] = file
            }
        }
        return files
    }
}
