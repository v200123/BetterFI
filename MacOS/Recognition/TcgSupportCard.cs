using BetterFI.Mac.Recognition.GameTask.I18n;
using static BetterFI.Mac.Recognition.GameTask.I18n.GameTextKeys.Hand;

namespace BetterFI.Mac.Recognition;

/// 只收录无需指定角色、召唤物或再做选择的支援牌和事件牌。费用为常规耗骰数。
internal sealed record TcgSupportCard(string Key, int Cost, bool SameElement = false)
{
    /// 除两张事件牌外，出牌前还需确认支援区有空位。
    private bool NeedsSlot => Key is not (Strategize or Companion);

    /// 转骰能提升本轮攻击时，允许越过其他可打牌继续寻找此牌。
    internal bool ConvertsDice => Key == Companion;

    /// 游戏牌名与识别时使用的标题一致。
    internal string Name => GameTextService.Instance.Get(Key, "zh-Hans");

    /// 不使用子串或近似匹配，避免把名字相近的装备、天赋或料理当作辅助牌。
    private static readonly TcgSupportCard[] Cards =
    [
        new(JadeChamber, 0), new(Liben, 0), new(Chang, 0), new(Timmie, 0), new(Vanarana, 0),
        new(Katherine, 1), new(LiuSu, 1), new(Seelie, 1), new(LiyueHarbor, 2, true),
        new(WangshuInn, 2, true), new(Cathedral, 2, true), new(Parametric, 2), new(Tian, 2),
        new(Paimon, 3, true), new(Strategize, 1), new(Companion, 2)
    ];

    /// 允许 OCR 把全角叹号识别为半角，不省略标点或补齐缺字。
    public static TcgSupportCard? Find(string title) =>
        Cards.FirstOrDefault(card => card.Name == title.Replace('!', '！'));

    /// 新手卡组先给整轮攻击留出指定元素，再以剩余骰子核对总数和同色费用。
    public bool CanPlay(IReadOnlyList<TcgDiceVision.Die> dice, int handSize, bool hasSpace,
        TcgDuelPlan.Step step, TcgStrategy.Command? planned)
    {
        if (NeedsSlot && !hasSpace || Key == Strategize && handSize >= 10 || dice.Count < Cost)
            return false;
        if (Cost == 0)
            return true;

        // 新手卡组比较转骰前后可打出的攻击组合，其余脚本只补本次技能的元素缺口。
        if (ConvertsDice)
        {
            if (step.Budget is { } budget)
                return budget.CanConvert;
            if (planned == null || dice.Count < planned.Cost)
                return false;
            var matching = dice.Count(d => d.Element == planned.Element || d.Element == "omni");
            return dice.Count - matching >= 2 && planned.SpecificCost - matching is 1 or 2;
        }

        // 剩余骰子能连续支付两次同一角色的三骰攻击时，别为辅助牌少打一次。
        var reserve = step.Budget?.Cost ?? step.Cost;
        if (step.Budget == null && step.Kind is "normal" or "skill" && step.Cost == 3 && dice.Count >= 6)
            reserve = 6;
        if (dice.Count - Cost < reserve)
            return false;
        var pool = dice.Select(d => d.Element).ToList();
        if (planned != null)
        {
            var specific = step.Budget?.SpecificCost ??
                (step.Kind == "skill" ? planned.SpecificCost : step.Kind == "normal" && step.Cost == 3 ? 1 : 0);
            // 优先扣掉本色骰，万能骰留给可能需要凑同色的辅助牌。
            for (var i = 0; i < specific; i++)
                if (!pool.Remove(planned.Element) && !pool.Remove("omni"))
                    return false;
        }
        if (!SameElement)
            return true;
        var omni = pool.Count(e => e == "omni");
        return omni >= Cost || pool.Where(e => e != "omni").GroupBy(e => e).Any(group => group.Count() + omni >= Cost);
    }
}
