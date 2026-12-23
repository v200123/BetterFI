using BetterFI.Mac.Recognition.GameTask.I18n;
using static BetterFI.Mac.Recognition.GameTask.I18n.GameTextKeys.Hand;

namespace BetterFI.Mac.Recognition;

/// 辅助牌按键意图回放。只构造识别结果，不连接游戏或访问输入设备。
internal static class TcgSupportChecks
{
    /// 校验骰子预算、手牌焦点变化、同名付款、回合限制和恢复技能队列。
    public static void Run(TcgStrategy starter)
    {
        var free = Card(Liben);
        var draw = Card(Strategize);
        var harbor = Card(LiyueHarbor);
        var change = Card(Companion);
        var cards = Enumerable.Range(1, 3).Select(i =>
            new TcgCardVision.Card(i, 0, 0, 1, 1, false, i == 1, false, false)).ToList();
        var board = new TcgVision.Result(1920, 1080, "myAction", [],
            Dice("pyro", "pyro", "pyro", "hydro", "hydro"), cards, null, null, null);
        if (new TcgDuelPlan(starter).Next(board).Kind != "skill" || TcgSupportCard.Find(free.Name + "X") != null)
            throw new InvalidOperationException("辅助牌的初始战技或牌名检查失败。");

        // 同一副骰面先规划技能，再校验支援槽、手牌上限和支付费用。
        CheckCard(harbor, board.Dice, true);
        CheckCard(harbor, Dice("pyro", "pyro", "pyro", "cryo", "hydro"), false);
        CheckCard(draw, Dice("pyro", "omni", "pyro"), false);
        CheckCard(draw, board.Dice, false, handSize: 10);
        CheckCard(draw, board.Dice, true, handSize: 9, hasSpace: false);
        CheckCard(free, board.Dice, false, hasSpace: false);

        // 没有火骰时伙伴能救回一次普攻，已有一至两枚火或万能骰时能升级为战技。事件牌不需要支援槽。
        CheckCard(change, Dice("cryo", "hydro", "geo"), true, hasSpace: false);
        CheckCard(change, Dice("pyro", "hydro", "geo"), true, hasSpace: false);
        CheckCard(change, Dice("pyro", "omni", "cryo", "hydro", "geo", "anemo"), true);

        // 六骰时，火与万能骰合计从三枚补到五枚可多接普攻，从四枚补到六枚可打两次战技。
        // 五骰无法追加攻击，六枚火或万能骰已经够用，均不浪费伙伴。
        CheckCard(change, Dice("pyro", "pyro", "pyro", "cryo", "hydro", "geo"), true);
        var fourFire = Dice("pyro", "pyro", "pyro", "pyro", "hydro", "geo");
        CheckCard(change, fourFire, true);
        CheckCard(change, board.Dice, false);
        CheckCard(change, Dice("pyro", "pyro", "pyro", "pyro", "pyro", "omni", "hydro", "geo"), false);

        // 五火中至少四火留给战技和普攻，剩下的一火三杂不能支付璃月港口的同色费用。
        CheckCard(harbor, Dice("pyro", "pyro", "pyro", "pyro", "pyro", "hydro", "cryo", "geo"), false);
        // 先留火骰给攻击，剩下的万能骰可以与任一杂骰凑齐同色费用。
        CheckCard(harbor, Dice("pyro", "pyro", "pyro", "pyro", "omni", "hydro", "cryo", "geo"), true);
        var eightDice = Dice("pyro", "pyro", "pyro", "pyro", "hydro", "hydro", "cryo", "geo");
        CheckCard(harbor, eightDice, true);
        CheckCard(draw, fourFire, false);

        // 普攻减费后有机会打三次，不能为了不限色的两费支援少打一次。
        var parametric = Card(Parametric);
        CheckCard(parametric, eightDice, true);
        CheckCard(parametric, eightDice, false, discountedNormal: true);

        var hidden = new TcgPadVision.State(null, null, false, false, false, false);
        var ready = hidden with { ActionReady = true, HasTurnButton = true };
        var entry = new TcgHandVision.View(Count: 2, HasSpace: true);
        var panel = board with { Cards = [] };
        var first = new TcgHandVision.View(Focus: 780, CanPlay: true, CanReturn: true);
        var second = first with { Focus = 960, Card = harbor };
        var pay = new TcgHandVision.View(Card: harbor, PaymentKey: "Y");
        var session = new TcgDuelSession(starter);
        var frames = 0;

        // 不能在对方回合或动画中展开。焦点切换后需重新确认，旧画面不会重复出牌。
        Check(board with { Phase = "opponentAction" }, ready, entry, "wait", "wait");
        Check(board, hidden, entry, "wait", "wait");
        Check(board, ready, entry, "wait", "LB", "wait");
        Check(panel, hidden, first, "wait", "right", "wait");
        Check(panel, hidden, second, "wait");
        Check(panel, hidden, second with { Card = free }, "wait");
        Check(panel, hidden, second, "wait", "select", "wait");
        Check(panel, hidden, pay with { Card = draw }, "wait", "wait");
        Check(panel with { Phase = "elementalTuning" }, hidden, pay, "wait", "wait");
        Check(panel, hidden with { PaymentSkill = 2 }, pay, "wait", "wait");
        Check(panel, hidden, pay, "wait", "Y", "wait");
        var after = board with { Dice = Dice("pyro", "pyro", "pyro") };
        Check(after, ready, entry with { Count = 1 }, "wait", "wait", "RB");
        Check(after, hidden with { HasTurnButton = true, SkillFocus = 2 }, entry, "wait", "select");

        // 能把原本的普攻改为战技，且付款使用的是页面实际提示。手牌打空时也能回到棋盘。
        var mixed = board with { Dice = Dice("pyro", "hydro", "geo") };
        session = new TcgDuelSession(starter);
        Check(mixed, ready, entry with { Count = 1 }, "wait", "LB");
        Check(mixed with { Cards = [] }, hidden, first with { Card = change }, "wait", "select");
        Check(mixed with { Cards = [] }, hidden, pay with { Card = change, PaymentKey = "select" }, "wait", "select", "wait");
        var converted = board with { Dice = Dice("pyro", "omni", "omni") };
        Check(converted, ready, new(), "wait", "wait", "RB");
        Check(converted, hidden with { HasTurnButton = true, SkillFocus = 2 }, new(), "wait", "select");

        // 四火六骰本已能用战技，仍应越过零费牌找伙伴，以便连续使用两次战技。
        var upgrade = board with { Dice = fourFire };
        var upgradePanel = upgrade with { Cards = [], Phase = "expandedHand" };
        var candidate = first with { Card = free, ReturnButton = "B" };
        var next = second with { Card = change, ReturnButton = "B" };
        session = new TcgDuelSession(starter);
        Check(upgrade, ready, entry, "wait", "LB");
        Check(upgradePanel, hidden, candidate, "wait", "right");
        Check(upgradePanel, hidden, next, "wait", "select");
        Check(upgrade with { Cards = [] }, hidden, pay with { Card = free }, "wait", "wait");
        Check(upgrade with { Cards = [] }, hidden, pay with { Card = change }, "wait", "Y", "wait");

        // 没找到伙伴就回到首张。焦点轻微抖动可接受，同一位置换成另一张可打的零费牌必须取消。
        foreach (var changed in new[] { false, true })
        {
            session = new TcgDuelSession(starter);
            Check(upgrade, ready, entry, "wait", "LB");
            Check(upgradePanel, hidden, candidate, "wait", "right");
            Check(upgradePanel, hidden, next with { Card = null, CanPlay = false }, "wait", "left");
            var returned = candidate with { Focus = 779, Card = changed ? Card(JadeChamber) : free };
            Check(upgradePanel, hidden, returned, "wait", changed ? "cancel" : "select");
        }

        // 空位不足或没有可用牌，核对焦点后返回。右端不动时可以向左查漏。
        session = new TcgDuelSession(null);
        Check(board, ready, entry with { HasSpace = false }, "wait", "LB");
        Check(panel, hidden, second, "wait", "right", "wait", "wait", "wait", "left");
        Check(panel, hidden, first with { Card = free }, "wait", "cancel", "wait");
        Check(board, ready, entry, "wait", "wait", "RB");
        Check(board with { Phase = "endPhase" }, hidden, new(), "wait");
        Check(board, ready, entry, "wait", "LB");
        Check(panel, hidden, first with { Card = free }, "wait", "select");
        Check(board, ready, entry, "wait", "wait", "RB");

        // 手柄展开页会遮住沙漏和角色，焦点亮边的中心可能相差一两个像素。
        var expanded = panel with { Phase = "expandedHand" };
        var focused = first with { ReturnButton = "B", Focus = 720 };
        var blurred = focused with { Focus = null, CanPlay = false };
        session = new TcgDuelSession(starter);
        Check(board, ready, entry, "wait", "LB");
        Check(expanded, hidden, focused, "wait");
        Check(expanded, hidden, focused with { Focus = 719 }, "right");
        Check(expanded, hidden, second with { ReturnButton = "B" }, "wait", "select");
        Check(expanded, hidden, blurred, "wait");
        Check(panel, hidden, pay, "wait", "Y");
        Check(after, ready, entry, "wait", "wait", "RB");

        // 展开中断后重新启动：缺少回合预算时先返回一次。无面键依据、冲突支付和过场均不可发送。
        session = new TcgDuelSession(starter);
        Check(expanded, hidden, first, "wait", "wait");
        Check(expanded, hidden with { PaymentSkill = 1 }, focused, "wait", "wait");
        Check(expanded, hidden, focused with { PaymentKey = "Y" }, "wait", "wait");
        Check(expanded, hidden, focused, "wait");
        Check(panel with { Phase = "unknown" }, hidden, first, "wait");
        Check(expanded, hidden, blurred, "wait");
        Check(expanded, hidden, focused, "cancel", "wait", "wait");
        Check(board, ready, entry, "wait", "RB");
        Check(board with { Phase = "endPhase" }, hidden, new(), "wait");
        Check(board, ready, entry, "wait", "LB");

        // 持续看不清焦点时，只能凭多帧完整的我方操作栏返回，不能确认任何手牌。
        Check(expanded, hidden, blurred, "wait", "wait", "wait", "cancel", "wait");
        Check(board, ready, entry, "wait", "wait", "RB");

        // 没有 LB 和禁用辅助牌时保持原有流程。费用有变化不能沿用旧预算。
        session = new TcgDuelSession(starter);
        Check(board, ready, null, "wait", "RB");
        session = new TcgDuelSession(starter);
        Check(board, ready, entry, "wait", "LB");
        Check(panel with { Dice = [] }, hidden, second, "wait", "cancel");
        Check(board with { Phase = "victory" }, hidden, new(), "stop");
        Console.WriteLine($"辅助牌离线检查通过，{frames} 帧，覆盖连击预算、同色费用、转骰优先、回退复核、独立支付、收起和技能恢复。");

        // 每个样例单独规划，避免把另一帧的技能、减费状态或保留预算带入当前骰面。
        void CheckCard(TcgSupportCard card, List<TcgDiceVision.Die> dice, bool expected,
            int handSize = 4, bool hasSpace = true, bool discountedNormal = false)
        {
            var plan = new TcgDuelPlan(starter);
            var step = plan.Next(board with { Dice = dice }, discountedNormal);
            var actual = card.CanPlay(dice, handSize, hasSpace, step, plan.PlannedSkill);
            if (actual != expected)
                throw new InvalidOperationException($"「{card.Name}」在 {string.Join(',', dice.Select(d => d.Element))} " +
                    $"普攻减费={discountedNormal}、手牌={handSize}、支援空位={hasSpace} 时，预期可出={expected}，实际={actual}。");
        }

        // 用本局状态机逐帧检查，不依赖面向用户的提示文案。
        void Check(TcgVision.Result frame, TcgPadVision.State pad, TcgHandVision.View? view, params string[] expected)
        {
            foreach (var key in expected)
            {
                frames++;
                var actual = session.Next(frame, pad, view);
                if (actual.Key != key)
                    throw new InvalidOperationException($"辅助牌第 {frames} 帧预期 {key}，实际 {actual.Key}，{actual.Message}");
            }
        }
    }

    /// 从正式词表读取测试牌名，缺少资源时构建失败。
    private static TcgSupportCard Card(string key) => TcgSupportCard.Find(GameTextService.Instance.Get(key, "zh-Hans"))
        ?? throw new InvalidOperationException($"七圣辅助牌缺少定义 {key}。");

    /// 合成有序骰面供费用检查使用。
    private static List<TcgDiceVision.Die> Dice(params string[] elements) =>
        elements.Select(element => new TcgDiceVision.Die(element, 0, 0, 1)).ToList();
}
