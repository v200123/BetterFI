using System.Text.Json.Serialization;

namespace BetterFI.Mac.Recognition;

/// <summary>一局七圣的决策状态。输入层负责确认稳定画面和操作结果，此处只规划下一步，不发按键。</summary>
internal sealed class TcgDuelPlan(TcgStrategy? strategy)
{
    /// <summary>角色和技能从 1 开始编号。重投给出目标序号和当前仍需切换的序号，等待时没有动作参数。</summary>
    internal sealed record Step(string Kind, string Reason, int? CharacterIndex = null, int? SkillIndex = null,
        int Cost = 0, int[]? Reroll = null, int[]? Toggle = null)
    {
        /// <summary>仅内部引用本次动作的原始指令。相同角色连续使用同一技能时，重复确认也只移除一条。</summary>
        [JsonIgnore]
        internal TcgStrategy.Command? Command { get; init; }

        /// 仅新手卡组为整轮攻击预留费用，支援牌与技能共用同一份计算结果。
        [JsonIgnore]
        internal TcgAttackBudget? Budget { get; init; }
    }

    /// <summary>从只读脚本复制本局队列，空值表示未选卡组的通用模式。</summary>
    private readonly List<TcgStrategy.Command>? _remaining = strategy?.Commands.ToList();

    /// <summary>完整卡框可见时更新，投骰阶段沿用最近已知的阵亡位置。</summary>
    private readonly HashSet<int> _defeated = [];

    /// <summary>用于下一轮预算的出战角色。行动阶段始终重新读取实际出战位。</summary>
    private int _activeIndex = strategy?.FirstCharacterIndex ?? 1;

    /// 保底普攻或结束回合前仍可通过手牌补足的策略技能，只有当前出战位匹配时才有值。
    public TcgStrategy.Command? PlannedSkill { get; private set; }

    /// <summary>即使在对方行动或结算期间，也用完整棋盘上唯一的存活出战位校正下轮投骰预算。</summary>
    public void ObserveActive(List<TcgCardVision.Card> cards)
    {
        if (cards is not [{ Index: 1 }, { Index: 2 }, { Index: 3 }] ||
            cards.Count(card => card.Active && !card.Defeated) != 1)
            return;
        _activeIndex = cards.Single(card => card.Active && !card.Defeated).Index;
        UpdateDefeated(cards);
    }

    /// <summary>按当前三张卡的标记更新阵亡位置，保留冻结和水泡角色的指令。</summary>
    private void UpdateDefeated(List<TcgCardVision.Card> cards)
    {
        _defeated.Clear();
        foreach (var card in cards.Where(card => card.Defeated))
            _defeated.Add(card.Index);
    }

    /// <summary>识别器需传入所选策略以区分已确认的投骰标记和模糊边框。过场、对手回合和未知提示都等待。</summary>
    public Step Next(TcgVision.Result frame, bool discountedNormal = false)
    {
        PlannedSkill = null;
        switch (frame.Phase)
        {
            case "initialHand":
                return new Step("confirmHand", "保留起始手牌");
            case "roll":
                return Roll(frame);
            case "victory" or "defeat" or "exitPrompt":
                return new Step("stop", "已到达对局结果或退出提示");
            case "characterPick" or "characterTakenOut" or "myAction":
                break;
            default:
                return new Step("wait", "等待可确认的操作界面");
        }

        // 缺卡框时不套用上一帧。阵亡替补和主动换人不能相互替代。
        var cards = frame.Cards;
        if (cards.Count != 3 || cards[0].Index != 1 || cards[1].Index != 2 || cards[2].Index != 3)
            return new Step("wait", "等待我方三个完整角色位");
        if (frame.Phase == "characterPick")
        {
            if (cards.Any(card => card.Defeated || card.Active))
                return new Step("wait", "首发界面出现出战或阵亡标记");
            return new Step("pick", "选择首发角色", strategy?.FirstCharacterIndex ?? 1);
        }

        // 每轮保留暂时冻结、水泡角色的指令，待状态解除后再执行。阵亡角色不参与下轮投骰预算。
        UpdateDefeated(cards);
        var next = _remaining?.FirstOrDefault(action => CanAct(cards[action.CharacterIndex - 1]));
        if (frame.Phase == "characterTakenOut")
        {
            if (_defeated.Count == 0)
                return new Step("wait", "未找到明确的阵亡角色");
            var replacement = next?.CharacterIndex ?? cards.FirstOrDefault(CanAct)?.Index
                ?? cards.FirstOrDefault(card => !card.Defeated)?.Index;
            return replacement.HasValue
                ? new Step("pick", "选择阵亡替补", replacement)
                : new Step("stop", "没有可替补角色");
        }

        var active = cards.Where(card => card.Active).ToArray();
        if (active.Length != 1 || active[0].Defeated)
            return new Step("wait", "等待唯一的存活出战角色");
        _activeIndex = active[0].Index;
        if (frame.Dice.Count == 0)
            return new Step("wait", "无行动骰可见，等待动画结束");

        // 通用模式没有角色元素资料，只按普通攻击的常规费用尝试，由输入层复核游戏是否允许使用。
        if (_remaining == null)
            return CanAct(active[0]) && frame.Dice.Count >= 3
                ? new Step("normal", "尝试当前出战角色的普通攻击", _activeIndex, Cost: 3)
                : new Step("endRound", "出战角色受限或不足三枚行动骰");
        // 新手卡组被超载等效果强制切人时，按实际出战位衔接战技，不强行切回残血角色。
        if (strategy?.AllowNormalFallback == true)
        {
            if (!CanAct(active[0]))
                return new Step("endRound", "当前角色被冻结或困在水泡中，无法攻击");
            PlannedSkill = _remaining.First(action => action.CharacterIndex == _activeIndex);
            var matching = frame.Dice.Count(die => die.Element == PlannedSkill.Element || die.Element == "omni");
            var budget = TcgAttackBudget.Plan(PlannedSkill, frame.Dice.Count, matching, active[0].FullEnergy, discountedNormal);
            return StarterAttack(PlannedSkill, budget) with { Budget = budget };
        }
        if (next == null)
            return _remaining.Any(action => !_defeated.Contains(action.CharacterIndex))
                ? new Step("endRound", "策略角色暂时无法行动")
                : new Step("stop", "策略已执行完毕或剩余角色都已阵亡");

        // 原版切人单独消耗一枚骰子。切换后还要再次确认实际出战位和剩余骰子，不能提前消耗技能指令。
        if (next.CharacterIndex != _activeIndex)
            return new Step("switch", "切换至策略角色", next.CharacterIndex, Cost: 1);
        PlannedSkill = next;
        var aligned = frame.Dice.Count(die => die.Element == next.Element || die.Element == "omni");
        if (frame.Dice.Count < next.Cost || aligned < next.SpecificCost)
            return new Step("endRound", "行动骰总数或指定元素不足");
        return new Step("skill", "使用策略技能", next.CharacterIndex, next.SkillIndex, next.Cost) { Command = next };
    }

    /// 只安排已知可以支付的第一击。技能按从右往左编号，支付页还要独立确认相同位置。
    private static Step StarterAttack(TcgStrategy.Command skill, TcgAttackBudget budget)
    {
        if (budget.BurstCost > 0)
            return new Step("skill", $"{skill.Name}充能已满，使用元素爆发", skill.CharacterIndex, 1, budget.BurstCost);
        // 艾琳等已生效的减费只在角色和费用数字均匹配时计入。先兑现本次普攻减费。
        if (budget.Discounted)
            return new Step("normal", "使用减费后的普通攻击", skill.CharacterIndex, Cost: 2);
        if (budget.Skills > 0)
            return new Step("skill", $"使用{skill.Name}的元素战技", skill.CharacterIndex, skill.SkillIndex, skill.Cost)
                { Command = skill };
        // 三名角色的普攻均消耗一枚对应元素加两枚任意骰。结算后以实际剩余骰子决定是否再出手。
        if (budget.Normals > 0)
            return new Step("normal", budget.Normals > 1 ? "先普攻，为后续攻击保留元素骰" : "使用普通攻击",
                skill.CharacterIndex, Cost: 3);
        return new Step("endRound", "行动骰总数或指定元素不足");
    }

    /// <summary>只在输入层已确认成功后提交。未命中、取消、失败及重复截图均不会消耗指令。</summary>
    public void Commit(Step step)
    {
        if (step.Kind is "pick" or "switch" && step.CharacterIndex is int index)
            _activeIndex = index;
        // 新手卡组按角色复用战技，长局不会因某个角色的脚本行用完而停在主动切人步骤。
        if (step.Kind == "skill" && step.Command != null && strategy?.AllowNormalFallback != true)
            _remaining?.RemoveAll(action => ReferenceEquals(action, step.Command));
    }

    /// <summary>根据未执行的技能重新计算本轮保留元素。始终以画面上的实际金色选中框求差集。</summary>
    private Step Roll(TcgVision.Result frame)
    {
        if (frame.Dice.Count != 8)
            return new Step("wait", "等待完整的八枚骰子");
        if (_remaining == null)
            return new Step("roll", "通用模式保留当前投骰选择", Reroll: frame.RollMarkers?.Selected, Toggle: []);
        if (frame.RollMarkers is not { Toggle: not null } markers)
            return new Step("wait", "无法核对已选重投状态");
        var pending = _remaining.Where(action => !_defeated.Contains(action.CharacterIndex) &&
            (strategy?.AllowNormalFallback != true || action.CharacterIndex == _activeIndex)).ToArray();
        if (pending.Length == 0)
            return new Step("stop", "没有可执行的后续指令");
        var keep = TcgStrategy.PredictElements(pending, _activeIndex);
        var reroll = Enumerable.Range(1, 8).Where(index => !keep.Contains(frame.Dice[index - 1].Element)).ToArray();
        var toggle = Enumerable.Range(1, 8).Where(index => markers.Selected.Contains(index) != reroll.Contains(index)).ToArray();
        return new Step("roll", "根据本轮剩余指令核对重投选择", Reroll: reroll, Toggle: toggle);
    }

    /// <summary>跳过阵亡、冻结和水泡中的角色。</summary>
    private static bool CanAct(TcgCardVision.Card card) => !card.Defeated && !card.Frozen && !card.Bubbled;
}
