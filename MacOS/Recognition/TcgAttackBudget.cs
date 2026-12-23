namespace BetterFI.Mac.Recognition;

/// 新手卡组在当前骰面能支付的攻击组合。每次只执行第一步，下一击要重新读盘。
internal readonly record struct TcgAttackBudget(int BurstCost, int Skills, int Normals, bool Discounted)
{
    /// 攻击合计花费。画面只证明这一次普攻减费，后续普攻按常规费用计算。
    public int Cost => BurstCost + 3 * (Skills + Normals) - (Discounted ? 1 : 0);

    /// 所需的本色和万能骰总数，减费仅抵消普攻的一枚本色骰。
    public int SpecificCost => BurstCost + 3 * Skills + Normals - (Discounted ? 1 : 0);

    /// 能用两枚杂骰换出更强的攻击组合时，优先在手牌中找「最好的伙伴！」。
    public bool CanConvert { get; init; }

    /// 根据出战位、可见充能和减费比较当前组合与转骰后的组合，不预测下次摸牌或回骰。
    public static TcgAttackBudget Plan(TcgStrategy.Command skill, int total, int aligned, int? fullEnergy, bool discountedNormal)
    {
        // 迪卢克和砂糖满充能时优先开大。当前不主动换人，凯亚不为依赖换人的效果牺牲战技。
        var burstCost = skill.CharacterIndex != 2 && skill.Burst is { } burst && burst.Energy == fullEnergy &&
                        burst.Total == burst.Specific ? burst.Total : 0;
        var discount = skill.CharacterIndex == 1 && discountedNormal;
        var current = Best(aligned);
        return current with { CanConvert = total - aligned >= 2 && Best(aligned + 2) != current };

        // 固定战技次数后，剩余骰子全部用于能负担的普攻。先比较攻击次数，再优先战技。
        // 砂糖两次普攻的基础伤害低于一次战技，优先保留战技和强制换人的效果。
        TcgAttackBudget Best(int matching)
        {
            var spend = matching >= burstCost ? burstCost : 0;
            var best = new TcgAttackBudget(spend, 0, 0, false);
            for (var skills = (matching - spend) / 3; skills >= 0; skills--)
            {
                var used = spend + 3 * skills;
                var saved = discount ? 1 : 0;
                var normals = Math.Min((total - used + saved) / 3, matching - used + saved);
                if (skills + normals > best.Skills + best.Normals)
                    best = new TcgAttackBudget(spend, skills, normals, discount && normals > 0);
                if (skill.CharacterIndex == 3)
                    break;
            }
            return best;
        }
    }
}
