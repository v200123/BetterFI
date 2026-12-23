using System.Text;
using System.Text.Json;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>以合成操作条、卡位与连续识别结果检查 AI 建议的边界，不访问游戏或真实截图。</summary>
internal static class TcgRecoveryChecks
{
    /// <summary>回放阵亡选人、页面变化、动作去重、技能结算、手牌与不明弹窗。</summary>
    internal static void Run(TcgStrategy starter)
    {
        var cards = Enumerable.Range(1, 3).Select(i =>
            new TcgCardVision.Card(i, 450 + 210 * i, 630, 150, 240, i == 1, false, false, false)).ToList();
        var fallen = new TcgVision.Result(1920, 1080, "characterTakenOut", [], [], cards, null, null, null);
        var blank = fallen with { Phase = "unknown", Cards = [] };
        var hidden = new TcgPadVision.State(null, null, false, false, false, false);
        var weak = ReadPick(cards, 2, clear: false);
        var moved = ReadPick(cards, 3, clear: false);
        var strong = ReadPick(cards, 2, clear: true);
        Check(weak.HasPickPrompt && moved.HasPickPrompt && !weak.CanPick && !moved.CanPick &&
            strong is { CharacterFocus: 2, CanPick: true }, "应区分选人提示和明确勾选");
        Check(weak.PickSamples != null && !JsonSerializer.Serialize(weak).Contains("PickSamples"), "卡面均色不得进入协议");
        CheckInput();

        // 没有唯一金勾时，客户端必须补充当前存活位置，目标与操作也必须属于可用列表。
        var session = new TcgDuelSession(starter);
        Check(session.Next(fallen, weak).Recovery == null, "单帧不能提供动作");
        var choice = Offer(session.Next(fallen, weak), "replacement");
        Check(choice is { Focus: null, Defeated: [1], Actions: ["pick2", "pick3"] }, "替补候选含阵亡位或缺失存活位");
        var pick = new TcgDuelSession.RecoveryDecision(choice.Evidence, "pick2", 2);
        foreach (var invalid in new[]
        {
            pick with { Evidence = "无效" }, pick with { Focus = null }, pick with { Focus = 1 }, pick with { Focus = 4 },
            pick with { Action = "pick1" }, pick with { Action = "Y" }, pick with { Action = "endRound" }
        })
            Check(session.Next(fallen, weak, decision: invalid).Key == "wait", "不能接收非法或越权输入");

        // 即使本地均未识别出金色勾，卡片中央变化也会使建议立即失效。回到原画面不复活旧建议。
        Check(session.Next(fallen, moved, decision: pick) is { Key: "wait", Recovery: null }, "金勾移动后误用了旧位置");
        Check(session.Next(fallen, weak, decision: pick).Key == "wait", "未经过再次连续确认就出战");
        var again = Offer(session.Next(fallen, weak), "replacement");
        Check(again.Evidence != choice.Evidence && session.Next(fallen, weak, decision: pick).Key == "wait", "旧建议跨页面复用");
        pick = pick with { Evidence = again.Evidence };
        Check(session.Next(fallen, weak, decision: pick) is { Key: "Y", Hold: 130 }, "未能提交已复核的替补");
        for (var i = 0; i < 8; i++)
            Check(session.Next(fallen, i < 3 ? weak : strong, decision: pick) is { Key: "wait", Recovery: null },
                "原地补试不能重复，恢复金勾后也不得连发");

        // 需要移动时只执行一个方向。到达目标后由原状态机连续确认，不能被旧建议截胡。
        session = new TcgDuelSession(starter);
        session.Next(fallen, weak);
        choice = Offer(session.Next(fallen, weak), "replacement");
        var move = new TcgDuelSession.RecoveryDecision(choice.Evidence, "pick3", 2);
        Check(session.Next(fallen, weak, decision: move).Key == "right", "没有按目标移动一格");
        var third = ReadPick(cards, 3, clear: true);
        Check(session.Next(fallen, third, decision: move).Key == "wait" &&
            session.Next(fallen, third, decision: move).Key == "Y", "移动后没有按新的金勾复核目标");

        // 已有金勾时，先走正常确认和一次本地补试。AI 无权覆写已知焦点。
        session = new TcgDuelSession(starter);
        foreach (var key in new[] { "wait", "Y", "wait", "wait", "wait", "Y", "wait" })
        {
            var local = session.Next(fallen, strong);
            Check(local.Key == key && local.Recovery == null, "干扰了已有的出战和本地补试");
        }
        var known = Offer(session.Next(fallen, strong), "replacement");
        Check(session.Next(fallen, strong, decision: new(known.Evidence, "pick3", 3)).Key == "wait",
            "AI 覆盖已知焦点");
        Check(session.Next(fallen, strong, decision: new(known.Evidence, "pick2")).Key == "Y", "本地补试耗尽后无法确认");

        // 不完整的卡位、支付提示、活跃角色和其他界面不能使用旧指令，也不能获得选人动作。
        foreach (var (frame, pad) in new[]
        {
            (fallen with { Cards = cards.Take(2).ToList() }, weak),
            (fallen with { Cards = [cards[0], cards[1] with { Active = true }, cards[2]] }, weak),
            (fallen with { Cards = [cards[0] with { Defeated = false }, cards[1], cards[2]] }, weak),
            (fallen with { Phase = "conflict" }, weak), (fallen with { Phase = "characterSwitch" }, weak),
            (fallen, hidden), (fallen, weak with { HasTurnButton = true }), (fallen, weak with { PaymentSkill = 2 })
        })
        {
            session = new TcgDuelSession(starter);
            session.Next(fallen, weak);
            var offered = Offer(session.Next(fallen, weak), "replacement");
            for (var i = 0; i < 3; i++)
                Check(session.Next(frame, pad, decision: new(offered.Evidence, "pick2", 2)) is { Key: "wait", Recovery.Actions.Length: 0 }
                    or { Key: "wait", Recovery: null }, "冲突或缺卡时不得选人");
        }

        // 替补页可能只剩底层沙漏。仅在选人操作提示、阵亡和无人出战证据全齐时接受补救。
        foreach (var phase in new[] { "opponentAction", "endPhase" })
        {
            var overlay = fallen with { Phase = phase };
            session = new TcgDuelSession(starter);
            session.Next(overlay, hidden);
            Check(session.Next(overlay, hidden).Recovery == null, "普通结算和对手回合不能求助");
            session.Next(overlay, weak);
            var offered = Offer(session.Next(overlay, weak), "replacement");
            Check(session.Next(overlay, weak, decision: new(offered.Evidence, "pick2", 2)).Key == "Y", "底层沙漏挡住了替补");
        }

        // 已付款的一击在替补后仍须核对空骰棋盘。若误清除了待结算指令，则无法正常结束回合。
        var board = blank with
        {
            Phase = "myAction", Cards = [cards[0] with { Defeated = false, Active = true }, cards[1], cards[2]],
            Dice = Enumerable.Repeat(new TcgDiceVision.Die("pyro", 0, 0, 1), 3).ToList()
        };
        var skill = hidden with { HasTurnButton = true, SkillFocus = 2 };
        var payment = hidden with { PaymentSkill = 2 };
        session = new TcgDuelSession(starter);
        session.Next(board, skill);
        Check(session.Next(board, skill).Key == "select", "未打开技能");
        session.Next(blank, payment);
        Check(session.Next(blank, payment).Key == "Y", "未提交技能支付");
        var blocking = fallen with { Phase = "endPhase" };
        session.Next(blocking, weak);
        var debt = Offer(session.Next(blocking, weak), "replacement");
        Check(session.Next(blocking, weak, decision: new(debt.Evidence, "pick2", 2)).Key == "Y", "结算时无法替补");
        var spent = board with { Cards = [cards[0], cards[1] with { Active = true }, cards[2]], Dice = [] };
        var end = hidden with { ActionReady = true, HasTurnButton = true, CanEndRound = true };
        foreach (var key in new[] { "wait", "wait", "wait", "cancel" })
            Check(session.Next(spent, end).Key == key, "替补时破坏了技能结算");

        // 只有本地已经安全地试过返回，才允许补一次短按，仍然核对原神显示的 A/B 习惯。
        var preview = hidden with { Preview = new TcgPadVision.SkillPreview(2, "B") };
        var hand = new TcgHandVision.View(CanReturn: true, ReturnButton: "A");
        var expanded = blank with { Phase = "expandedHand" };
        session = new TcgDuelSession(starter);
        for (var i = 0; i < 5; i++) session.Next(board, preview);
        var cancel = Offer(session.Next(board, preview), "preview");
        Check(session.Next(board, preview, decision: new(cancel.Evidence, "cancelPreview")) is
            { Key: "cancel", Hold: 70, ExpectedButton: "B" }, "取消详情未保留短按或实际键位");
        session = new TcgDuelSession(starter);
        for (var i = 0; i < 3; i++) session.Next(expanded, hidden, hand);
        var close = Offer(session.Next(expanded, hidden, hand), "hand");
        Check(session.Next(expanded, hidden, hand, new(close.Evidence, "closeHand")) is
            { Key: "cancel", Hold: 70, ExpectedButton: "A" }, "收起手牌未正确复核返回键");

        // 对方行动、自动结算、掷骰和动画无需模型参与。未知画面只供查看。
        session = new TcgDuelSession(starter);
        foreach (var phase in new[] { "opponentAction", "endPhase", "roll", "partialRoll", "rollStart", "myAction" })
            for (var i = 0; i < 3; i++)
                Check(session.Next(blank with { Phase = phase }, hidden).Recovery == null, "正常等待不应请求 AI");
        session.Next(blank, hidden);
        var unknown = Offer(session.Next(blank, hidden), "unknown");
        Check(unknown.Actions.Length == 0 && session.Next(blank, hidden, decision: new(unknown.Evidence, "Y")).Key == "wait",
            "不明界面不能发送按键");
        Check(session.Next(blank with { Phase = "victory" }, hidden, decision: pick).Key == "stop", "对局已结束仍尝试恢复");
        Console.WriteLine("七圣 AI 辅助离线检查通过，覆盖选人、焦点变化、过期指令、重复补试、支付保护和短按返回。");
    }

    /// <summary>构造仅有 X/Y 的真实颜色与尺寸，在两张存活卡片上分别模拟金勾和模糊色块。</summary>
    private static TcgPadVision.State ReadPick(List<TcgCardVision.Card> cards, int selected, bool clear)
    {
        using var frame = new Mat(1080, 1920, MatType.CV_8UC3, Scalar.All(45));
        Cv2.Rectangle(frame, new Rect(1210, 1015, 13, 17), new Scalar(255, 95, 0), -1);
        Cv2.Rectangle(frame, new Rect(1380, 1015, 13, 17), new Scalar(0, 200, 250), -1);
        var card = cards[selected - 1];
        var center = new Point(card.X + card.Width / 2, card.Y + card.Height / 2);
        Cv2.Circle(frame, center, 30, new Scalar(100, 185, 215), -1);
        if (clear) Cv2.Rectangle(frame, new Rect(center.X - 8, center.Y - 8, 16, 16), Scalar.All(255), -1);
        return TcgPadVision.Read(frame, cards);
    }

    /// <summary>拒绝扩展按键、焦点类型错误和未知字段，不吞掉附加信息之后的帧头。</summary>
    private static void CheckInput()
    {
        var valid = new TcgDuelSession.RecoveryDecision("test", "pick2", 2);
        foreach (var (text, expected) in new[]
        {
            ("""{"evidence":"test","action":"pick2","focus":2}""", valid),
            ("""{"evidence":"test","action":"pick2","key":"Y"}""", null),
            ("""{"evidence":"test","action":"pick2","focus":"2"}""", null),
            ("""{"evidence":"test","action":"pick2","focus":2,"focus":3}""", null),
            ("{", null)
        })
        {
            var bytes = Encoding.UTF8.GetBytes(text);
            using var input = new MemoryStream([.. bytes, 42]);
            var decision = TcgDuelSession.ReadDecision(input, bytes.Length);
            Check(input.ReadByte() == 42 && decision == expected, "辅助建议解析或帧边界错误");
        }
    }

    /// <summary>读取一帧已经经过稳定性复核的待处理局面。</summary>
    private static TcgDuelSession.RecoveryOffer Offer(TcgDuelSession.Reply reply, string kind) =>
        reply is { Key: "wait", Recovery: { } offer } && offer.Kind == kind
            ? offer : throw new InvalidOperationException($"缺少七圣辅助局面 {kind}，当前为 {reply.Message}");

    /// <summary>仅报告失败步骤，不输出原始图像或样本。</summary>
    private static void Check(bool valid, string description)
    {
        if (!valid) throw new InvalidOperationException("七圣 AI 辅助检查失败，" + description);
    }
}
