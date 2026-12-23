using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using BetterGenshinImpact.GameTask.AutoGeniusInvokation.Model;

namespace BetterFI.Mac.Recognition;

/// <summary>只读解析原版七圣策略，按首轮八骰预算给出出战位和重投时保留的元素。</summary>
internal sealed class TcgStrategy
{
    /// <summary>原版的技能编号从右往左。指定元素消耗可以用万能骰代付，总费用已包含任意骰和脚本增减。</summary>
    internal sealed record Command(string Name, int CharacterIndex, int SkillIndex, string Element, int SpecificCost, int Cost)
    {
        /// 默认角色卡中从右数第一项的爆发费用。手写消耗没有充能数据，不能推断爆发可用。
        internal Fee? Burst { get; init; }
    }

    /// <summary>技能未应用脚本增减前的指定元素数量、总耗骰和独立的充能条件。</summary>
    internal readonly record struct Fee(int Specific, int Total, int Energy = 0);

    /// <summary>首条行动使用的角色名，保留脚本中的别名。</summary>
    public string FirstCharacter { get; }

    /// <summary>脚本声明的出战位，按从左到右 1～3 编号。</summary>
    public int FirstCharacterIndex { get; }

    /// <summary>与骰子素材一致的元素名称，首项始终为万能骰。</summary>
    public IReadOnlyList<string> KeepElements { get; }

    /// <summary>已校验的完整指令。各对局单独维护执行进度，单帧预览仍只输出三项首轮信息。</summary>
    [JsonIgnore]
    internal IReadOnlyList<Command> Commands { get; }

    /// <summary>仅对声明保底普攻且角色、战技和费用匹配的新手卡组规划连击，原版策略保持指令顺序。</summary>
    [JsonIgnore]
    internal bool AllowNormalFallback { get; }

    /// <summary>保存首轮判定和后续回合的指令，不持有画面或游戏输入对象。</summary>
    private TcgStrategy(List<Command> commands, bool allowNormalFallback)
    {
        Commands = commands.AsReadOnly();
        AllowNormalFallback = allowNormalFallback && commands.All(c =>
            c is { SkillIndex: 2, Cost: 3, SpecificCost: 3 } && (c.CharacterIndex, c.Name, c.Element) is
                (1, "迪卢克", "pyro") or (2, "凯亚", "cryo") or (3, "砂糖", "anemo")) &&
            commands.Select(c => c.CharacterIndex).Distinct().Count() == 3;
        FirstCharacter = commands[0].Name;
        FirstCharacterIndex = commands[0].CharacterIndex;
        KeepElements = PredictElements(Commands, FirstCharacterIndex);
    }

    /// <summary>读取角色定义和完整行动列表。超出首轮预算的行动仍须通过语法和技能编号检查。</summary>
    public static TcgStrategy Load(string cardsPath, string scriptPath)
    {
        var characters = new Dictionary<string, (int Index, string Element, Dictionary<int, Fee> Costs)>();
        var actions = new List<Command>();
        var allowNormalFallback = false;
        var stage = "";
        var lineNumber = 0;
        using var cards = JsonDocument.Parse(File.ReadAllBytes(cardsPath));
        foreach (var raw in File.ReadLines(scriptPath))
        {
            lineNumber++;
            var line = raw.Trim();
            // 用原版可忽略的注释声明新手卡组的保底动作，不依赖策略文件名。
            if (line == "// @normal-fallback")
                allowNormalFallback = true;
            if (line is "" or "---" || line.StartsWith("//", StringComparison.Ordinal))
                continue;
            if ((line == "角色定义:" && stage == "") ||
                (line == "策略定义:" && stage == "角色定义:" && characters.Count == 3))
            {
                stage = line;
                continue;
            }

            // 支持显式写出技能消耗和引用默认卡牌两种原版格式。
            if (stage == "角色定义:")
            {
                var entry = Regex.Match(line, @"^角色([1-3])\s*=\s*([^|{}]+?)(?:\|([全冰水火雷草风岩])(?:元素)?\{([^{}]+)\})?$");
                if (!entry.Success)
                    throw new InvalidDataException($"第 {lineNumber} 行角色定义错误，需要三个不同的角色位。");
                var index = int.Parse(entry.Groups[1].Value);
                var name = entry.Groups[2].Value.Trim();
                if (name.Length == 0 || characters.ContainsKey(name) || characters.Values.Any(c => c.Index == index))
                    throw new InvalidDataException($"第 {lineNumber} 行角色名或编号重复或为空。");
                var (element, costs) = entry.Groups[3].Success
                    ? (entry.Groups[3].Value.ChineseToElementalType().ToLowerString(), ParseCosts(entry.Groups[4].Value, lineNumber))
                    : DefaultCard(cards.RootElement, cardsPath, name);
                characters.Add(name, (index, element, costs));
                continue;
            }

            // 与 ScriptParser 一致，正数增加消耗，负数减少消耗，单次实际支出不低于零。
            var action = Regex.Match(line, @"^(.+?)\s+使用\s+技能([1-4])(?:\s+骰子(增加|减少)([0-9]+))?$");
            var actor = action.Groups[1].Value;
            if (stage != "策略定义:" || !action.Success || !characters.TryGetValue(actor, out var character)
                || !int.TryParse(action.Groups[2].Value, out var skillIndex)
                || !character.Costs.TryGetValue(skillIndex, out var cost))
                throw new InvalidDataException($"第 {lineNumber} 行策略格式、角色名或技能编号错误。");
            var delta = 0;
            if (action.Groups[4].Success && !int.TryParse(action.Groups[4].Value, out delta))
                throw new InvalidDataException($"第 {lineNumber} 行骰子增减数值超出范围。");
            var total = (int)Math.Clamp((long)cost.Total + (action.Groups[3].Value == "减少" ? -delta : delta), 0, int.MaxValue);
            actions.Add(new Command(actor, character.Index, skillIndex, character.Element, Math.Min(cost.Specific, total), total)
            {
                Burst = character.Costs.TryGetValue(1, out var burst) && burst.Energy > 0 ? burst : null
            });
        }
        if (actions.Count == 0)
            throw new InvalidDataException("七圣策略需要定义三个角色和至少一条有效行动。");

        return new TcgStrategy(actions, allowNormalFallback);
    }

    /// <summary>参考 Duel.PredictionDiceType，首轮从首条指令的角色开始，之后从实际出战位置开始。</summary>
    internal static IReadOnlyList<string> PredictElements(IEnumerable<Command> actions, int activeIndex)
    {
        // 先扣切人费，再判断能否支付技能。忽略无法在八骰预算内打出的后续指令。
        var remaining = 8L;
        var keep = new List<string> { ElementalType.Omni.ToLowerString() };
        foreach (var command in actions)
        {
            if (command.CharacterIndex != activeIndex)
                remaining--;
            remaining -= command.Cost;
            if (remaining < 0)
                break;
            activeIndex = command.CharacterIndex;
            if (!keep.Contains(command.Element))
                keep.Add(command.Element);
        }
        return keep.AsReadOnly();
    }

    /// <summary>解析手写技能编号和总耗骰数，包含加号后的任意元素费用。</summary>
    private static Dictionary<int, Fee> ParseCosts(string definitions, int lineNumber)
    {
        var costs = new Dictionary<int, Fee>();
        foreach (var text in definitions.Split(',', StringSplitOptions.TrimEntries))
        {
            var skill = Regex.Match(text, @"^技能([1-5])消耗=([0-9])[全冰水火雷草风岩]骰子(?:\+([0-9])任意)?$");
            if (!skill.Success)
                throw new InvalidDataException($"第 {lineNumber} 行技能消耗格式错误。");
            var specific = int.Parse(skill.Groups[2].Value);
            var total = specific + (skill.Groups[3].Success ? int.Parse(skill.Groups[3].Value) : 0);
            if (!costs.TryAdd(int.Parse(skill.Groups[1].Value), new Fee(specific, total)))
                throw new InvalidDataException($"第 {lineNumber} 行技能编号重复。");
        }
        return costs;
    }

    /// <summary>复用角色卡数据和原版角色别名。主动技能从右往左编号，充能不计入耗骰数。</summary>
    private static (string Element, Dictionary<int, Fee> Costs) DefaultCard(JsonElement cards, string cardsPath, string name)
    {
        var card = cards.EnumerateArray().FirstOrDefault(c => c.GetProperty("name").GetString() == name);
        if (card.ValueKind == JsonValueKind.Undefined)
        {
            // 打包时别名表与角色卡同目录，源码回放直接使用 AutoFight 的原始文件。
            var root = Path.GetDirectoryName(Path.GetFullPath(cardsPath))!;
            var aliasesPath = Path.Combine(root, "combat_avatar.json");
            if (!File.Exists(aliasesPath))
                aliasesPath = Path.Combine(root, "../../AutoFight/Assets/combat_avatar.json");
            if (!File.Exists(aliasesPath))
                throw new InvalidDataException($"找不到角色「{name}」的卡牌或别名表。");
            using var aliases = JsonDocument.Parse(File.ReadAllBytes(aliasesPath));
            var avatar = aliases.RootElement.EnumerateArray().FirstOrDefault(a =>
                a.GetProperty("alias").EnumerateArray().Any(alias => alias.GetString() == name));
            if (avatar.ValueKind != JsonValueKind.Undefined)
                card = cards.EnumerateArray().FirstOrDefault(c => c.GetProperty("name").GetString() == avatar.GetProperty("name").GetString());
        }
        if (card.ValueKind == JsonValueKind.Undefined)
            throw new InvalidDataException($"未找到「{name}」的默认角色卡，请手写技能消耗。");

        var element = card.GetProperty("element").GetString()!.Replace("元素", "").ChineseToElementalType();
        var costs = new Dictionary<int, Fee>();
        foreach (var skill in card.GetProperty("skills").EnumerateArray().Reverse())
        {
            if (skill.GetProperty("skillTag").EnumerateArray().Any(tag => tag.GetString() == "被动技能"))
                continue;
            var costsInCard = skill.GetProperty("cost").EnumerateArray();
            var energy = costsInCard.Where(c => c.GetProperty("nameEn").GetString() == "energy").Sum(c => c.GetProperty("count").GetInt32());
            var dice = costsInCard.Where(c => c.GetProperty("nameEn").GetString() != "energy").ToArray();
            var aligned = dice.Where(c => c.GetProperty("nameEn").GetString() != "unaligned_element").ToArray();
            if (aligned.Length != 1)
                throw new InvalidDataException($"「{name}」的技能元素费用不唯一，请手写技能消耗。");
            costs.Add(costs.Count + 1, new Fee(aligned[0].GetProperty("count").GetInt32(), dice.Sum(c => c.GetProperty("count").GetInt32()), energy));
        }
        return (element.ToLowerString(), costs);
    }
}
