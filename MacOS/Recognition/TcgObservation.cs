using System.Text.Json;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>逐步出牌的一帧证据。只有画面状态，不含策略、按键建议或识别出的原始文字。</summary>
/// <param name="Phase">当前阶段。缺少可操作证据时保留只读阶段或返回 unknown。</param>
/// <param name="Dice">重投时按先上后下排列，行动时按右侧骰栏从上到下排列。</param>
/// <param name="ActiveIndex">出战卡位，角色均从左到右以 1 起算。</param>
/// <param name="Defeated">已确认阵亡的卡位。</param>
/// <param name="CharacterFocus">角色上的唯一金勾。</param>
/// <param name="SkillFocus">技能白圈或支付栏菱形，从右到左以 1 起算。</param>
/// <param name="HandFocus">展开手牌的焦点横坐标，按高 1080 归一化。</param>
/// <param name="FocusedDie">白色四角指示的重投骰子编号。</param>
/// <param name="Selected">重投时已选中的骰子编号，左上为 1。</param>
/// <param name="CanEndRound">仅在我方行动栏与左侧独立回合按钮同时可见时成立。</param>
/// <param name="CancelButton">由实际文字位置核对的 A/B 取消面键。</param>
internal sealed record TcgObservation(string Phase, string[] Dice, int? ActiveIndex, int[] Defeated,
    int? CharacterFocus, int? SkillFocus, int? HandFocus, int? FocusedDie, int[] Selected,
    bool CanEndRound, string? CancelButton)
{
    /// <summary>复用自动任务的输入格式和模板缓存，每张图独立判定，不创建对局状态机。</summary>
    internal static int Run(string assets)
    {
        Cv2.SetNumThreads(2);
        using var vision = new TcgVision(assets);
        using var handVision = new TcgHandVision();
        return TcgDuelSession.ReadFrames((frame, _) =>
        {
            var hand = handVision.Read(frame, null, observe: true);
            var state = hand.Expanded ? vision.RecognizeExpandedHand(frame) : vision.Recognize(frame, observe: true);
            var pad = vision.ReadPad(frame, state, observe: true);
            var current = Describe(state, pad, hand);
            Console.WriteLine(JsonSerializer.Serialize(current, JsonSerializerOptions.Web));
            Console.Out.Flush();
        });
    }

    /// <summary>仅输出本帧对应阶段的焦点。被浮层遮住的底层控件不能作为可操作依据。</summary>
    internal static TcgObservation Describe(TcgVision.Result state, TcgPadVision.State pad, TcgHandVision.View hand)
    {
        var phase = Classify(state, pad, hand);
        var skill = phase switch
        {
            "skillPayment" => pad.PaymentSkill,
            "skillPreview" => pad.Preview?.Skill,
            "myAction" => pad.SkillFocus,
            _ => null
        };
        var cancel = phase switch
        {
            "myAction" => pad.EndButton,
            "expandedHand" => hand.ReturnButton,
            "skillPreview" => pad.Preview?.CancelButton,
            "skillPayment" or "cardPayment" or "elementalTuning" or "target" or
                "characterSwitch" or "artifactTarget" or "diceLack" => hand.CancelButton,
            _ => null
        };
        var markers = phase == "roll" ? state.RollMarkers : null;
        return new(phase, state.Dice.Select(die => die.Element).ToArray(),
            state.Cards.FirstOrDefault(c => c.Active && !c.Defeated)?.Index,
            state.Cards.Where(c => c.Defeated).Select(c => c.Index).ToArray(),
            phase is "characterPick" or "characterTakenOut" or "characterSwitch" or "artifactTarget" or "target"
                ? pad.CharacterFocus : null,
            skill, phase == "expandedHand" ? hand.Focus : null, markers?.FocusedDie, markers?.Selected ?? [],
            phase == "myAction" && pad.HasTurnButton, cancel);
    }

    /// <summary>先排除结算和冲突，再核对选人、支付及行动提示。普通确认框不代表进入七圣。</summary>
    private static string Classify(TcgVision.Result state, TcgPadVision.State pad, TcgHandVision.View hand)
    {
        if (state.Phase is "victory" or "defeat" or "exitPrompt" or "conflict")
            return state.Phase;

        // 强制替补可能发生在对手行动或回合结算中。必须核对三张牌、阵亡位置和专用选人栏。
        if (TcgDuelSession.IsReplacement(state, pad, hand))
            return "characterTakenOut";
        if (state.Phase is "opponentAction" or "opponentFirst" or "endPhase" or "rollStart" or "partialRoll")
            return state.Phase;
        if (state.Phase == "initialHand")
            return pad.CanConfirmHand ? "initialHand" : "unknown";
        if (state.Phase == "roll")
            return pad.CanConfirmRoll || state.RollMarkers?.FocusedDie != null ? "roll" : "partialRoll";
        if (state.Phase is "unknown" or "characterPick" && state.Cards.Count == 3 &&
            state.Cards.All(c => !c.Active && !c.Defeated) && (pad.HasPickPrompt || pad.CanPick))
            return "characterPick";

        // 手牌完全展开后会盖住下方卡框。此分支已经核对三项操作文字与我方正在行动提示。
        if (state.Phase == "expandedHand" && hand.Expanded && pad.PaymentSkill == null)
            return "expandedHand";
        if (state.Phase is "elementalTuning" or "characterSwitch" or "artifactTarget" or "diceLack")
            return state.Phase;
        var board = state.Cards.Count == 3 || state.Dice.Count > 0;
        // 装备页可同时遮挡角色边框与行动骰。中央选目标横幅与手柄 Y 打出手牌必须各自成立。
        if (state.Phase == "target" && hand.Panel == "cardPayment")
            return "target";
        if (state.Phase is "target" or "cardPayment")
            return (board || state.Phase == "cardPayment") && hand.CancelButton != null ? state.Phase : "unknown";
        if (state.Phase is not ("unknown" or "myAction" or "confirmOnly"))
            return "unknown";

        // 四面键和肩键之间的技能菱形可在棋盘变暗时独立确认支付。仅有文字时还要看到角色卡。
        if (pad.PaymentSkill != null && !pad.HasTurnButton && hand.Panel is null or "skillPayment")
            return "skillPayment";
        // 调和和打出手牌有专用操作文字。双列支付骰及灰暗卡框不能按普通棋盘读数。
        if (hand.CancelButton != null && (hand.Panel is "cardPayment" or "elementalTuning" ||
            hand.Panel == "skillPayment" && board))
            return hand.Panel;
        // 骰子不足的技能预览会遮住棋盘。只允许取消，不能按有选骰入口的支付页处理。
        if (state.Phase is "myAction" or "unknown" && pad.Preview != null && !pad.HasTurnButton)
            return "skillPreview";
        // 动画保留沙漏或技能圈，但会隐藏左侧回合键。技能已选中时也可长按结束。
        if (state.Phase == "myAction" && pad.HasTurnButton && hand.CancelButton == null &&
            (pad.ActionReady || pad.SkillFocus.HasValue))
            return "myAction";
        return "unknown";
    }
}
