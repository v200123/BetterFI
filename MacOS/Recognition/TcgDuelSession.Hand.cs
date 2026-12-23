namespace BetterFI.Mac.Recognition;

/// 手柄出牌子流程。与技能共用两帧复核和防重复发键，不消费技能脚本。
internal sealed partial class TcgDuelSession
{
    /// 展开前保存棋盘信息，展开后角色与支援区可能被遮挡。
    private sealed class HandTurn(TcgVision.Result board, TcgHandVision.View entry, TcgDuelPlan.Step step)
    {
        /// 当前手牌总数决定扫描上限。
        public int Count { get; } = entry.Count!.Value;
        /// 展开前确认的支援区空位。
        public bool HasSpace { get; } = entry.HasSpace;
        /// 展开前的元素与数量。
        public List<TcgDiceVision.Die> Dice { get; } = board.Dice;
        /// 当前技能或回合预算。
        public TcgDuelPlan.Step Step { get; } = step;
        /// 已检查的焦点横坐标，用于识别到达边界或绕回起点。
        public List<int> Visited { get; } = [];
        /// 从当前焦点先往右，若触及右边界再向左查漏。
        public bool Backward { get; set; }
        /// 同一张牌闪烁时亮边中心会有少量像素抖动，复核期间沿用第一次观测的位置。
        public int? StableFocus { get; set; }
        /// 只有完整的手牌操作栏持续存在，才累计丢失焦点的帧数。
        public int MissingFocus { get; set; }
        /// 上一次移动前的手牌焦点。
        public int? LastFocus { get; set; }
        /// 同一位置未移动的连续帧数。
        public int Unchanged { get; set; }
        /// 移动次数同时限制长手牌与焦点抖动。
        public int Moves { get; set; }
        /// 寻找转骰牌时保留第一张可安全打出的牌，回到原位置后必须重新识别。
        public (int Focus, TcgSupportCard Card)? Fallback { get; set; }
        /// 已经查完手牌。回退途中不再把路过的卡牌当作新候选。
        public bool Returning { get; set; }
        /// 已发出打牌意图，只能确认同一张牌。
        public TcgSupportCard? Selected { get; set; }
        /// 已发出支付或收起手牌的指令，等待棋盘恢复。
        public bool Closing { get; set; }
        /// 看见过手牌，区分展开延迟与手动返回。
        public bool Opened { get; set; }
    }

    /// 每轮最多检查一次，避免同一手牌在每次攻击前反复展开。
    private bool _searchedHand;
    /// 非空时独占输入，直到重新识别出可行动棋盘。
    private HandTurn? _hand;

    /// 只有两帧同样的手牌数、可用骰、角色位、计划和空位状态才能展开。
    private Reply OpenHand(TcgVision.Result frame, TcgHandVision.View view, TcgDuelPlan.Step step)
    {
        var dice = string.Join(',', frame.Dice.Select(d => d.Element));
        var active = frame.Cards.Single(card => card.Active).Index;
        var open = Send($"hand:{view.Count}:{view.HasSpace}:{active}:{dice}:{step.Kind}:{step.SkillIndex}:{step.Cost}:{step.Budget}",
            "LB", "展开手牌，核对辅助牌和可用骰子");
        if (open.Key == "LB")
        {
            _searchedHand = true;
            _hand = new HandTurn(frame, view, step);
        }
        return open;
    }

    /// 必须先收起牌列再重新规划技能。支付不明时停在提示页，不用 Y 猜测确认。
    private Reply ContinueHand(TcgVision.Result frame, TcgPadVision.State pad, TcgHandVision.View view, HandTurn turn)
    {
        // 最后一张手牌打完后 LB 也会消失，改以棋盘上完整的三个角色位和操作栏确认返回。
        if (view.Focus == null && view.PaymentKey == null && frame.Cards.Count == 3 && frame.Phase == "myAction" &&
            pad.HasTurnButton && (pad.ActionReady || pad.SkillFocus.HasValue))
        {
            if (!turn.Opened && ++turn.Unchanged < 3)
                return Wait("等待展开手牌");
            _hand = null;
            _sent = null;
            return Wait("已回到棋盘，重新核对行动骰与技能");
        }
        if (turn.Closing)
            return Wait("等待辅助牌结算或手牌收起");
        // 费用数字和动画可能持续挡住角标。仅在完整验证的手牌页上退出，不猜测焦点或支付。
        if (frame.Phase == "expandedHand" && view.Focus == null)
        {
            turn.Opened = true;
            if (++turn.MissingFocus >= 3)
                return CloseHand(turn, -1, "手牌焦点持续不可见，收起手牌返回棋盘");
            return Wait("等待手牌焦点稳定");
        }
        turn.MissingFocus = 0;
        if (view.Focus is int position)
        {
            if (turn.StableFocus is not int stable || Math.Abs(stable - position) > 12)
                turn.StableFocus = position;
            view = view with { Focus = turn.StableFocus };
        }
        var acting = frame.Phase is "myAction" or "expandedHand";
        if (turn.Selected != null)
        {
            if (view.Focus == null && view.Card == turn.Selected && view.PaymentKey is "Y" or "select" &&
                pad.PaymentSkill == null && frame.Phase is "myAction" or "unknown" or "confirmOnly")
            {
                var pay = Send($"hand-pay:{turn.Selected.Key}", view.PaymentKey, $"确认打出「{turn.Selected.Name}」");
                if (pay.Key == view.PaymentKey) turn.Closing = true;
                return pay;
            }
            // 零费牌可能直接结算并将光标留在手牌。只允许返回，不重复选牌。
            if (view.Focus.HasValue && view.CanReturn && acting && ++turn.Unchanged >= 3)
                return CloseHand(turn, view.Focus.Value, "收起手牌，核对辅助牌结算");
            return Wait($"等待「{turn.Selected.Name}」结算或出现同名支付提示");
        }

        if (!acting || view.Focus is not int focus || !view.CanReturn)
            return Wait("等待我方手牌焦点及返回提示");
        turn.Opened = true;
        if (!turn.Dice.Select(d => d.Element).SequenceEqual(frame.Dice.Select(d => d.Element)))
            return CloseHand(turn, focus, "行动骰已变化，收起手牌重新计算");

        // 键后必须确认焦点移动。到达右边界仍有遗漏时改向，左边界不再继续。
        if (turn.LastFocus is int last && Math.Abs(last - focus) <= 12)
        {
            if (++turn.Unchanged < 3)
                return Wait("等待手牌焦点移动");
            if (turn.Returning || turn.Backward)
                return CloseHand(turn, focus, "已检查手牌，返回棋盘");
            turn.Backward = true;
            turn.LastFocus = null;
        }
        else
        {
            turn.LastFocus = null;
            turn.Unchanged = 0;
        }

        var seen = turn.Visited.Any(x => Math.Abs(x - focus) <= 12);
        var complete = turn.Visited.Count + (seen ? 0 : 1) >= turn.Count;
        var playable = view.CanPlay && view.Card != null &&
            view.Card.CanPlay(turn.Dice, turn.Count, turn.HasSpace, turn.Step, _plan.PlannedSkill);
        // 只有转骰确实能改善攻击组合时，才越过第一张可用牌。没有伙伴则返回之前的候选。
        var preferConversion = turn.Step.Budget is { CanConvert: true };
        if (!turn.Returning && !seen && playable && view.Card is { } card &&
            (!preferConversion || card.ConvertsDice || (complete && turn.Fallback == null)))
            return SelectCard(turn, focus, card);

        if ((complete || turn.Returning) && turn.Fallback is { } fallback)
        {
            // 回退仅按位置导航，不凭旧记录支付。焦点、可打提示、牌名和费用都要在目标位置复核。
            if (Math.Abs(fallback.Focus - focus) <= 12)
                return playable && view.Card == fallback.Card
                    ? SelectCard(turn, focus, fallback.Card)
                    : CloseHand(turn, focus, "候选手牌已变化，收起手牌");
            if (turn.Moves >= turn.Count * 2 || !seen && turn.Returning)
                return CloseHand(turn, focus, "无法核对候选牌位置，收起手牌");
            var back = Send($"return-card:{focus}:{turn.Moves}:{fallback.Focus}", fallback.Focus < focus ? "left" : "right",
                $"返回核对「{fallback.Card.Name}」");
            if (back.Key is "left" or "right")
            {
                turn.Returning = true;
                turn.LastFocus = focus;
                turn.Unchanged = 0;
                turn.Moves++;
            }
            return back;
        }
        if (complete || turn.Moves >= turn.Count * 2)
            return CloseHand(turn, focus, "没有可安全打出的辅助牌，返回棋盘");
        var move = Send($"hand-move:{focus}:{turn.Moves}:{view.Card?.Key}:{playable}", turn.Backward ? "left" : "right",
            preferConversion ? "查看下一张手牌，优先寻找转骰牌" : "查看下一张手牌");
        if (move.Key is "left" or "right")
        {
            if (!seen && playable && view.Card != null)
                turn.Fallback ??= (focus, view.Card);
            if (!seen) turn.Visited.Add(focus);
            turn.LastFocus = focus;
            turn.Unchanged = 0;
            turn.Moves++;
        }
        return move;
    }

    /// 首选牌和回退牌使用相同的两帧确认，后续只接受同名支付提示。
    private Reply SelectCard(HandTurn turn, int focus, TcgSupportCard card)
    {
        var play = Send($"play:{focus}:{card.Key}", "select", $"打出「{card.Name}」，预计使用 {card.Cost} 枚骰子");
        if (play.Key == "select")
        {
            turn.Selected = card;
            turn.Unchanged = 0;
        }
        return play;
    }

    /// 仅凭已复核的手牌焦点或完整操作栏返回，未知弹窗保持等待。
    private Reply CloseHand(HandTurn turn, int focus, string reason)
    {
        var close = Send($"hand-close:{focus}", "cancel", reason);
        if (close.Key == "cancel") turn.Closing = true;
        return close;
    }
}
