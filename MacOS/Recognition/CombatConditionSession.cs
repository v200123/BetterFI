using System.Text.Json;

namespace BetterFI.Mac.Recognition;

/// <summary>复用同一份 Windows 条件语言，接收一次战斗的画面状态和真实动作执行结果。</summary>
internal sealed class CombatConditionSession
{
    /// <summary>优先级已由调用方展开和排序，动作索引保留原值供历史函数查询。</summary>
    internal sealed record Choice(int Id, int Index, string Name, string? Character, string Expression);

    /// <summary>最近一次执行完成的动作及其完成时刻。</summary>
    internal sealed record Completed(int Index, string Name, double Time);

    /// <summary>供本轮条件求值使用的游戏状态。</summary>
    internal sealed record Snapshot(double Time, double SinceCheck, string? Active, string[] Party,
        string[] BurstReady, Dictionary<string, double> SkillCooldown, bool LowHealth);

    /// <summary>首次请求初始化策略声明，后续请求追加执行记录并计算优先级最高的动作。</summary>
    internal sealed record Request(string[]? ActionNames, Choice[] Choices, Snapshot State, Completed? LastAction);

    /// <summary>Windows/JSON 使用不区分大小写的动作标识。</summary>
    private static readonly JsonSerializerOptions WireFormat = new(JsonSerializerDefaults.Web);

    /// <summary>本场战斗的表达式及执行历史。</summary>
    private CombatConditionProgram? _conditions;

    /// <summary>当前请求快照，由共享求值器的环境委托读取。</summary>
    private Snapshot _state = null!;

    /// <summary>解析快照并返回首个满足条件的候选动作 ID。</summary>
    public int? Choose(ReadOnlySpan<byte> bytes)
    {
        var request = JsonSerializer.Deserialize<Request>(bytes, WireFormat)
            ?? throw new ArgumentException("缺少战斗条件状态。");
        _state = request.State;
        if (request.ActionNames != null)
        {
            if (request.ActionNames.Any(name => !CombatConditionProgram.IsValidActionName(name, request.ActionNames)))
                throw new ArgumentException("战斗策略含无法作为条件标识符的动作名。");
            _conditions = new CombatConditionProgram(request.ActionNames,
                elapsed: () => _state.Time, lastCheck: () => _state.SinceCheck,
                burstReady: name => name == null ? _state.BurstReady.Length > 0
                    : _state.BurstReady.Contains(name, StringComparer.OrdinalIgnoreCase),
                skillReady: name => name != null && ReadCooldown(name) <= 0,
                skillCooldown: ReadCooldown,
                lowHealth: () => _state.LowHealth,
                inParty: name => _state.Party.Contains(name, StringComparer.OrdinalIgnoreCase),
                onField: name => name != null && string.Equals(name, _state.Active, StringComparison.OrdinalIgnoreCase),
                reportError: static (expression, error) => Console.Error.WriteLine($"战斗条件「{expression}」无效：{error.Message}"));
        }

        var conditions = _conditions ?? throw new InvalidOperationException("尚未初始化战斗条件。");
        if (request.LastAction is { } last)
        {
            _state = request.State with { Time = last.Time };
            conditions.UpdateLastExecTime(last.Index, last.Name);
            _state = request.State;
        }

        foreach (var choice in request.Choices)
        {
            if (conditions.Evaluate(choice.Expression, choice.Index, choice.Character, choice.Name))
                return choice.Id;
        }

        return null;
    }

    /// <summary>技能冷却在当前快照中以角色名为键。</summary>
    private double ReadCooldown(string? name) =>
        name != null && _state.SkillCooldown.TryGetValue(name.ToLowerInvariant(), out var time) ? time : 0;

    /// <summary>验证优先级、动作名称历史、战斗状态和新会话的记录隔离。</summary>
    public static void SelfTest()
    {
        var session = new CombatConditionSession();
        var choices = new[]
        {
            new Choice(0, 4, "先手-q", "钟离", "last-exec(3) && q-ready() && onfield() && in-party(钟离)"),
            new Choice(1, 4, "先手-q", "钟离", "count()=1 && since(先手-q)<3 && low-hp() && e-cd()>2"),
            new Choice(2, 8, "普攻", "钟离", "last-check()<1 && t()>1")
        };
        var snapshot = new Snapshot(2, 0.2, "钟离", ["钟离"], ["钟离"], new() { ["钟离"] = 4 }, true);
        byte[] Encode(string[]? names, Snapshot state, Completed? action = null) =>
            JsonSerializer.SerializeToUtf8Bytes(new Request(names, choices, state, action), WireFormat);

        if (session.Choose(Encode(["先手-q", "普攻"], snapshot)) != 0 ||
            session.Choose(Encode(null, snapshot with { Time = 3.5 }, new Completed(4, "先手-q", 2))) != 1 ||
            session.Choose(Encode(null, snapshot with { Time = 5 }, new Completed(4, "先手-q", 4))) != 2 ||
            session.Choose(Encode(["先手-q", "普攻"], snapshot)) != 0)
            throw new InvalidOperationException("JSON 战斗条件或动作执行历史回放失败。");
        Console.WriteLine("JSON 战斗条件、优先级及动作历史自检通过。");
    }
}
