using System.Runtime.CompilerServices;
using BetterFI.Mac.Recognition.GameTask.I18n;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>用独立的帧证据核对逐步出牌界面，避免复用自动策略的等待和按键状态。</summary>
internal static class TcgObservationChecks
{
    /// <summary>验证选人与支付优先级、动画和局外拒绝、两种取消键及各语言结算。</summary>
    internal static void Run()
    {
        var empty = new TcgVision.Result(1920, 1080, "unknown", [], [], [], null, null, null);
        var hidden = new TcgPadVision.State(null, null, false, false, false, false);
        var pick = hidden with { HasPickPrompt = true, CharacterFocus = 2, CanPick = true };
        var cards = Enumerable.Range(1, 3).Select(i =>
            new TcgCardVision.Card(i, 0, 0, 1, 1, false, false, false, false)).ToList();
        var board = empty with { Phase = "myAction", Cards = [cards[0] with { Active = true }, cards[1], cards[2]] };
        var ring = hidden with { SkillFocus = 2, HasTurnButton = true, EndButton = "A" };
        var panel = new TcgHandVision.View { CancelButton = "B" };

        // 带阵亡位的替补优先于对方回合，缺选人提示时仍需等待。
        var fallen = empty with { Phase = "opponentAction", Cards = [cards[0] with { Defeated = true }, cards[1], cards[2]] };
        Check(TcgObservation.Describe(fallen, pick, new()) is
            { Phase: "characterTakenOut", CharacterFocus: 2, Defeated: [1] });
        Check(TcgObservation.Describe(fallen, hidden, new()).Phase == "opponentAction");
        Check(TcgObservation.Describe(empty with { Cards = cards }, pick, new()).Phase == "characterPick");
        Check(TcgObservation.Describe(empty with { Phase = "initialHand" }, hidden with { CanConfirmHand = true }, new()).Phase == "initialHand");
        Check(TcgObservation.Describe(empty with { Phase = "roll", RollMarkers = new(4, [1, 5], null) }, hidden, new())
            is { Phase: "roll", FocusedDie: 4, Selected: [1, 5] });

        // 没有沙漏键的白圈是动画残留。仅凭普通返回提示不能决定是否支付。
        Check(TcgObservation.Describe(board, ring, new()) is
            { Phase: "myAction", ActiveIndex: 1, SkillFocus: 2, CanEndRound: true, CancelButton: "A" });
        Check(TcgObservation.Describe(board, ring with { HasTurnButton = false }, new()) is
            { Phase: "unknown", SkillFocus: null, CanEndRound: false });
        Check(TcgObservation.Describe(empty with { Phase = "confirmOnly" }, hidden, panel).Phase == "unknown");
        Check(TcgObservation.Describe(empty, hidden with { PaymentSkill = 3 }, panel) is
            { Phase: "skillPayment", SkillFocus: 3, CancelButton: "B" });
        Check(TcgObservation.Describe(board, hidden with { Preview = new(1, "A") }, new()) is
            { Phase: "skillPreview", SkillFocus: 1, CancelButton: "A" });
        // 缺骰时遮住棋盘的技能预览仍可退出。保留真实取消键，冲突与对方回合均不放行。
        var preview = hidden with { Preview = new(1, "B") };
        Check(TcgObservation.Describe(empty, preview, new()) is
            { Phase: "skillPreview", SkillFocus: 1, CancelButton: "B", CanEndRound: false });
        foreach (var blocked in new[] { "confirmOnly", "conflict", "opponentAction", "exitPrompt" })
            Check(TcgObservation.Describe(empty with { Phase = blocked }, preview, new()).CancelButton == null);
        Check(TcgObservation.Describe(empty with { Phase = "expandedHand" }, hidden, new(Focus: 940, ReturnButton: "A"))
            is { Phase: "expandedHand", HandFocus: 940, CancelButton: "A" });
        foreach (var phase in new[] { "cardPayment", "elementalTuning" })
            Check(TcgObservation.Describe(empty, hidden, panel with { Panel = phase }).Phase == phase);
        Check(TcgObservation.Describe(board with { Phase = "target" }, hidden, panel).Phase == "target");
        // 模拟法器装备页，金色卡框与支付框会导致普通棋盘识别为空。通用弹窗和单一提示不放行。
        var equipment = empty with { Phase = "target" };
        var playing = new TcgHandVision.View { Panel = "cardPayment" };
        Check(TcgObservation.Describe(equipment, hidden, playing).Phase == "target");
        Check(TcgObservation.Describe(equipment, hidden, panel with { Panel = "cardPayment" }).Phase == "target");
        Check(TcgObservation.Describe(equipment, hidden, new()).Phase == "unknown");
        Check(TcgObservation.Describe(empty with { Phase = "confirmOnly" }, hidden, playing).Phase == "unknown");
        foreach (var phase in new[] { "exitPrompt", "victory", "defeat", "conflict" })
            Check(TcgObservation.Describe(board with { Phase = phase }, ring, new()) is
                { CanEndRound: false, CancelButton: null, SkillFocus: null } result && result.Phase == phase);

        // 使用真实按钮检测，交换后的绿色 A 只对观察器生效，A/B 同时出现视为冲突。
        using var frame = new Mat(1080, 1920, MatType.CV_8UC3, Scalar.All(45));
        Cv2.Rectangle(frame, new Rect(218, 528, 13, 18), new Scalar(55, 225, 120), -1);
        Check(TcgPadVision.ReadEndButton(frame, 1, true) == "A" && TcgPadVision.ReadEndButton(frame, 1, false) == null);
        Cv2.Rectangle(frame, new Rect(270, 528, 13, 18), new Scalar(45, 75, 220), -1);
        Check(TcgPadVision.ReadEndButton(frame, 1, true) == null && TcgPadVision.ReadEndButton(frame, 1, false) == "B");
        foreach (var language in new[] { "zh-Hans", "en", "ja" })
        {
            Check(TcgPhaseText.Outcome(GameTextService.Instance.Get(GameTextKeys.Tcg.Victory, language)) == "victory");
            Check(TcgPhaseText.Outcome(GameTextService.Instance.Get(GameTextKeys.Tcg.Defeat, language)) == "defeat");
        }
        Console.WriteLine("七圣逐帧观察检查通过，覆盖换牌、选人、重投、行动、支付、动画和结算。");

        // 测试只输出断言位置，不输出图片或设备信息。
        static void Check(bool valid, [CallerLineNumber] int line = 0)
        {
            if (!valid) throw new InvalidOperationException($"七圣观察第 {line} 行检查失败。");
        }
    }
}
