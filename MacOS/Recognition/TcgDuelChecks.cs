namespace BetterFI.Mac.Recognition;

/// <summary>用连续的合成识别结果验证手柄决策。只检查按键意图，不启动截图、手柄或游戏进程。</summary>
internal static class TcgDuelChecks
{
    /// <summary>以新手卡组回放一轮，另测中途接管及错误支付目标。用动作码断言，允许界面文案独立调整。</summary>
    public static void Run(TcgStrategy starter)
    {
        var session = new TcgDuelSession(starter);
        var blank = new TcgVision.Result(1920, 1080, "unknown", [], [], [], null, null, null);
        var hidden = new TcgPadVision.State(null, null, false, false, false, false);
        var turn = hidden with { HasTurnButton = true };
        var ready = turn with { ActionReady = true };
        var payment = hidden with { PaymentSkill = 2 };
        var confirmEnd = hidden with { CanConfirmEnd = true };
        var number = 0;

        // 单帧不发键。提示消失时打断复核，提示恢复后需要新的连续两帧。
        var hand = blank with { Phase = "initialHand" };
        var accept = hidden with { CanConfirmHand = true };
        Check(hand, accept, "wait");
        Check(hand, hidden, "wait");
        Check(hand, accept, "wait", "Y", "wait");
        var pick = blank with { Phase = "characterPick", Cards = Cards(0) };
        Check(pick, hidden with { CanPick = true, CharacterFocus = 2 }, "wait", "left");
        Check(pick, hidden with { CanPick = true, CharacterFocus = 1 }, "wait", "Y");

        // 目标只重投第 4、7 枚。第 3 枚已误选，先去掉它，再下移至第 7 枚。第 4 枚无需触碰。
        var roll = blank with
        {
            Phase = "roll",
            Dice = Dice("omni", "pyro", "pyro", "hydro", "pyro", "pyro", "cryo", "pyro")
        };
        var rolling = hidden with { CanConfirmRoll = true };
        Check(roll with { RollMarkers = new TcgRollMarkers(2, [3, 4], null) }, rolling, "wait", "wait");
        Check(roll with { RollMarkers = new TcgRollMarkers(2, [3, 4], [3, 7]) }, rolling, "wait", "right");
        var third = roll with { RollMarkers = new TcgRollMarkers(3, [3, 4], [3, 7]) };
        Check(third, rolling, "wait", "select", "wait");
        Check(roll with { RollMarkers = new TcgRollMarkers(null, [3, 4], [3, 7]) }, rolling, "wait");
        Check(third, rolling, "wait", "wait");
        Check(roll with { RollMarkers = new TcgRollMarkers(3, [4], [7]) }, rolling, "wait", "down");
        Check(roll with { RollMarkers = new TcgRollMarkers(7, [4], [7]) }, rolling, "wait", "select");
        Check(roll with { RollMarkers = new TcgRollMarkers(7, [4, 7], []) }, rolling, "wait", "Y", "wait");

        // 技能从右向左编号。打开技能栏并确认焦点，不能在旧画面重发按键或跳过支付预览。
        var board = blank with
        {
            Phase = "myAction", Cards = Cards(1),
            Dice = Dice("pyro", "pyro", "pyro", "pyro", "pyro", "hydro", "anemo", "geo")
        };
        var normal = turn with { SkillFocus = 3 };
        var skill = turn with { SkillFocus = 2 };
        Check(board, ready with { HasTurnButton = false }, "wait", "wait");
        Check(board, ready, "wait", "RB");
        Check(board, normal, "wait", "right");
        Check(blank, hidden, "wait");
        Check(board, normal, "wait", "wait");
        Check(board, skill with { HasTurnButton = false }, "wait", "wait");
        Check(board, skill, "wait", "select");
        Check(blank, payment, "wait", "Y", "wait");
        Check(board with { Dice = [] }, ready, "wait", "wait");
        Check(board, ready, "wait", "wait");

        // 已支付三骰，剩两枚火。下一次行动采用保底普攻，继续独立核对第 3 个技能。
        var remaining = board with { Dice = Dice("pyro", "pyro", "hydro", "anemo", "geo") };
        Check(remaining with { Phase = "opponentAction" }, ready, "wait", "wait");
        Check(remaining, ready, "wait", "RB");
        Check(remaining, skill, "wait", "left");
        Check(remaining, normal, "wait", "select");
        var normalPayment = hidden with { PaymentSkill = 3 };
        Check(blank, normalPayment, "wait", "Y");

        // 结束回合必须具备沙漏按钮和确认框。确认后即使短暂回到旧棋盘也不能再发键。
        var empty = board with { Dice = Dice("hydro", "anemo") };
        var end = ready with { CanEndRound = true };
        Check(empty, ready, "wait", "wait");
        Check(empty, skill with { HasTurnButton = false }, "wait", "wait");
        Check(blank, confirmEnd, "wait", "wait");
        Check(empty, end with { HasTurnButton = false }, "wait", "wait");
        Check(empty, end, "wait", "cancel");
        Check(blank, confirmEnd, "wait", "select", "wait");
        Check(empty, end, "wait", "wait");
        Check(empty with { Phase = "opponentAction" }, end, "wait", "wait");
        Check(empty, skill, "wait", "cancel", "wait");
        Check(blank with { Phase = "victory" }, ready, "stop");

        // 中途接管不明支付先返回。再次打开后，若预览技能与计划不一致，应停止支付。
        session = new TcgDuelSession(starter);
        Check(blank, payment, "wait", "cancel", "wait");
        Check(blank, hidden, "wait");
        Check(blank, payment, "wait", "wait");
        Check(board, ready, "wait", "RB");
        Check(board, skill, "wait", "select");
        Check(blank, hidden with { PaymentSkill = 3 }, "stop");

        // 两键详情中没有支付提示。先中断一次复核，再持续四帧，只允许一次短按取消。
        var preview = hidden with { Preview = new TcgPadVision.SkillPreview(3, "B") };
        var fallback = board with { Dice = Dice("omni", "cryo", "pyro", "hydro", "hydro", "electro", "electro", "dendro") };
        session = new TcgDuelSession(starter);
        Check(fallback, normal, "wait", "select");
        Check(fallback, preview, "wait", "wait", "wait");
        Check(fallback, hidden, "wait");
        Check(fallback, preview, "wait", "wait", "wait");
        var back = session.Next(fallback, preview);
        if (back is not { Key: "cancel", ExpectedButton: "B", Hold: 70 })
            throw new InvalidOperationException("技能详情应只短按一次画面上的取消键。");
        Check(fallback, preview, "wait", "wait");
        Check(fallback, ready, "wait", "RB");
        Check(fallback, normal, "wait", "select");
        Check(fallback, preview, "wait", "wait", "wait", "wait", "wait");
        // 重试时出现真的支付界面，仍要核对原技能。提交后不能被残留的技能详情打断。
        Check(blank, normalPayment, "wait", "Y", "wait", "wait");
        Check(fallback, preview, "wait", "wait", "wait", "wait");

        // 第一击已确认，原来的八骰棋盘和技能焦点反复出现也不能重发。只少两枚仍不足以证明已支付。
        Check(fallback, ready, "wait", "wait");
        Check(fallback, normal, "wait", "wait");
        Check(fallback with { Dice = fallback.Dice.Take(6).ToList() }, ready, "wait", "wait");

        // 实扣一火和两枚杂骰，剩下的万能骰足以再打一击。第二次普攻须重新打开技能栏、选中并支付。
        var afterFirst = fallback with { Dice = Dice("omni", "cryo", "electro", "electro", "dendro") };
        // 一次漏识别后又恢复八骰，不能误判付款成功。
        Check(afterFirst, ready, "wait");
        Check(fallback, ready, "wait", "wait");
        Check(afterFirst, ready, "wait", "wait", "RB");
        Check(afterFirst, normal, "wait", "select");
        Check(blank, normalPayment, "wait", "Y", "wait");
        Check(afterFirst, ready, "wait", "wait");
        Check(afterFirst with { Dice = Dice("cryo", "dendro") }, end, "wait", "wait", "cancel");

        // 迪卢克满三点充能且有四火四杂，应从战技向右移到第一个技能。满能量只出现一帧时不得选中。
        var uncharged = board with { Dice = Dice("pyro", "pyro", "pyro", "pyro", "hydro", "anemo", "geo", "cryo") };
        var charged = uncharged with { Cards = Cards(1) };
        charged.Cards[0] = charged.Cards[0] with { FullEnergy = 3 };
        var burst = turn with { SkillFocus = 1 };
        var burstPayment = hidden with { PaymentSkill = 1 };
        session = new TcgDuelSession(starter);
        Check(charged, ready, "wait", "RB");
        Check(charged, skill, "wait", "right");
        Check(charged, burst, "wait");
        Check(uncharged, burst, "wait");
        Check(charged, burst, "wait", "select");
        Check(blank, burstPayment, "wait", "Y", "wait");

        // 即使第一帧支付提示是爆发，第二帧变成战技也必须停止，不能沿用上一帧的确认。
        session = new TcgDuelSession(starter);
        Check(charged, burst, "wait", "select");
        Check(blank, burstPayment, "wait");
        Check(blank, payment, "stop");

        // 最后一击正好花完骰子。接管空骰栏不能结束，对方行动和没有操作栏的过场不计入复核。
        var exact = board with { Dice = Dice("pyro", "omni", "pyro") };
        var spent = exact with { Dice = [] };
        session = new TcgDuelSession(starter);
        Check(spent, end, "wait", "wait", "wait", "wait");
        Check(exact, skill, "wait", "select");
        Check(blank, payment, "wait", "Y");
        Check(spent with { Phase = "opponentAction" }, end, "wait", "wait", "wait", "wait");
        Check(spent, end, "wait", "wait", "wait");
        Check(spent, hidden, "wait");
        Check(spent, end, "wait", "wait", "wait", "cancel", "wait");
        Check(blank, confirmEnd, "wait", "select", "wait");

        // 同一击后若直接看到了下一轮完整投骰，不能继续等上轮未捕捉到的空骰栏。
        session = new TcgDuelSession(starter);
        Check(exact, skill, "wait", "select");
        Check(blank, payment, "wait", "Y");
        Check(roll with { RollMarkers = new TcgRollMarkers(7, [4, 7], []) }, rolling, "wait", "Y", "wait");

        // 从两键详情中途接管，换了确认键也按实际画面核对。缺失卡位、骰子或出现冲突时不操作。
        session = new TcgDuelSession(starter);
        var swapped = hidden with { Preview = new TcgPadVision.SkillPreview(3, "A") };
        Check(fallback with { Phase = "opponentAction" }, preview, "wait", "wait", "wait", "wait");
        Check(fallback with { Cards = [] }, preview, "wait", "wait", "wait", "wait");
        Check(fallback with { Dice = [] }, preview, "wait", "wait", "wait", "wait");
        Check(fallback, preview with { PaymentSkill = 3 }, "wait", "wait", "wait", "wait");
        Check(fallback, preview, "wait", "wait", "wait");
        Check(fallback, swapped, "wait", "wait", "wait");
        if (session.Next(fallback, swapped) is not { Key: "cancel", ExpectedButton: "A", Hold: 70 })
            throw new InvalidOperationException("交换 A/B 后实际取消键应为 A。");
        Check(fallback, ready, "wait", "RB");
        Check(fallback with { Phase = "opponentAction" }, hidden, "wait");
        Check(fallback, preview, "wait", "wait", "wait", "cancel");

        // 真实手柄选人页可能只有 X/Y 操作栏和金色对勾，不一定命中桌面版的阶段图标。
        var opening = pick with { Phase = "unknown" };
        var first = hidden with { CanPick = true, CharacterFocus = 1 };
        session = new TcgDuelSession(starter);
        Check(opening, first, "wait", "Y", "wait", "wait", "wait", "Y", "wait", "wait", "wait", "wait", "wait");

        // 三张卡、焦点、阶段或提示有任何变化都要撤销补试，回到原画面也不能重复提交。
        foreach (var (changed, pad) in new[]
        {
            (opening, hidden),
            (opening, first with { CharacterFocus = 2 }),
            (opening with { Cards = Cards(1) }, first),
            (opening with { Cards = Cards(0).Take(2).ToList() }, first),
            (opening with { Phase = "opponentAction" }, first)
        })
        {
            session = new TcgDuelSession(starter);
            Check(opening, first, "wait", "Y", "wait", "wait", "wait");
            Check(changed, pad, "wait");
            Check(opening, first, "wait", "wait", "wait", "wait", "wait");
        }

        // 长按结束后直接出现阵亡选人。手柄画面可能只认出底层沙漏，不能继续等待结束提示。
        var fallen = pick with { Phase = "characterTakenOut", Cards = Cards(0) };
        fallen.Cards[0] = fallen.Cards[0] with { Defeated = true };
        var second = first with { CharacterFocus = 2 };
        var thirdPick = first with { CharacterFocus = 3 };
        var kaeya = board with { Cards = Cards(2), Dice = Dice("cryo", "cryo", "omni") };
        kaeya.Cards[0] = fallen.Cards[0];
        session = new TcgDuelSession(starter);
        Check(empty, end, "wait", "cancel");
        Check(fallen with { Phase = "myAction" }, thirdPick, "wait", "left", "wait");
        Check(fallen with { Phase = "unknown" }, second, "wait", "Y");
        Check(kaeya, ready, "wait", "RB");
        Check(kaeya, skill, "wait", "select");

        // 技能支付后还没看到扣骰就要换人。换人后仍需看清剩余骰子，不能重复支付旧技能。
        session = new TcgDuelSession(starter);
        Check(board, skill, "wait", "select");
        Check(blank, payment, "wait", "Y");
        Check(fallen, second, "wait", "Y", "wait");
        Check(kaeya, ready, "wait", "wait", "RB");

        // 最后一击恰好耗尽行动骰。替补后四帧完整空骰棋盘才可以结束回合。
        session = new TcgDuelSession(starter);
        Check(exact, skill, "wait", "select");
        Check(blank, payment, "wait", "Y");
        Check(spent with { Phase = "opponentAction" }, hidden, "wait");
        Check(fallen, second, "wait", "Y");
        Check(kaeya with { Dice = [] }, end, "wait", "wait", "wait", "cancel");

        // 替补后没有再看到行动栏就进入投骰。保留冰和万能骰，不能再给阵亡的迪卢克留火骰。
        var iceRoll = roll with { RollMarkers = new TcgRollMarkers(2, [2, 3, 4, 5, 6, 8], []) };
        session = new TcgDuelSession(starter);
        Check(fallen, second, "wait", "Y", "wait", "wait", "wait", "Y", "wait", "wait", "wait", "wait");
        Check(iceRoll, rolling, "wait", "Y", "wait");

        // 通用模式没有新手卡组的技能预算，已支付的普攻也不能挡住替补或下一轮投骰。
        session = new TcgDuelSession(null);
        Check(exact, normal, "wait", "select");
        Check(blank, normalPayment, "wait", "Y");
        Check(fallen with { Phase = "endPhase" }, second, "wait", "Y");
        Check(iceRoll, rolling, "wait", "Y");

        // 真实出战位可能由游戏自动指定。在对方回合看到唯一幸存的砂糖后按风元素规划。
        var survivor = kaeya with { Phase = "opponentAction", Cards = Cards(3) };
        survivor.Cards[0] = fallen.Cards[0];
        survivor.Cards[1] = survivor.Cards[1] with { Defeated = true };
        session = new TcgDuelSession(starter);
        Check(survivor, hidden, "wait", "wait");
        Check(roll with { RollMarkers = new TcgRollMarkers(2, [2, 3, 4, 5, 6, 7, 8], []) }, rolling, "wait", "Y");

        // 若游戏仍要求手动确认唯一幸存者，须重新识别本次勾选，不能使用阵亡前的技能详情。
        session = new TcgDuelSession(starter);
        Check(kaeya, skill, "wait", "select");
        var lastPick = survivor with { Cards = [survivor.Cards[0], survivor.Cards[1], survivor.Cards[2] with { Active = false }] };
        Check(lastPick, thirdPick, "wait", "Y");
        Check(survivor with { Phase = "myAction", Dice = Dice("anemo", "anemo", "omni") }, ready, "wait", "RB");

        // 只有完整且无歧义的替补选择才可确认。死亡位置、焦点或提示中断均要重新复核。
        session = new TcgDuelSession(starter);
        foreach (var phase in new[] { "characterSwitch", "artifactTarget", "conflict", "elementalTuning" })
            Check(fallen with { Phase = phase }, second, "wait", "wait");
        Check(kaeya, second, "wait", "wait");
        Check(fallen, first, "wait", "wait");
        Check(fallen, second with { PaymentSkill = 2 }, "wait", "wait");
        Check(fallen, second, "wait");
        Check(fallen with { Cards = fallen.Cards.Take(2).ToList() }, second, "wait");
        Check(fallen, second, "wait");
        Check(fallen, hidden, "wait");
        Check(fallen, second, "wait", "Y", "wait");
        Check(blank, hidden, "wait");
        Check(fallen, second, "wait", "wait", "wait", "wait", "wait");
        Check(fallen with { Phase = "defeat" }, second, "stop");
        Check(fallen with { Cards = fallen.Cards.Select(card => card with { Defeated = true }).ToList() }, hidden, "stop");

        Console.WriteLine($"七圣手柄离线检查通过，{number} 帧，覆盖支付、回合结束、阵亡替补与重新投骰。");

        // 每项只推进一帧，丢帧和误识别应保留上次已发动作的保护状态。
        void Check(TcgVision.Result frame, TcgPadVision.State pad, params string[] expected)
        {
            foreach (var key in expected)
            {
                number++;
                var actual = session.Next(frame, pad).Key;
                if (actual != key)
                    throw new InvalidOperationException($"七圣手柄第 {number} 帧（{frame.Phase}）预期 {key}，实际 {actual}。");
            }
        }
    }

    /// <summary>三张角色卡按位置排列，零表示尚未出战。</summary>
    private static List<TcgCardVision.Card> Cards(int active) => Enumerable.Range(1, 3).Select(index =>
        new TcgCardVision.Card(index, 0, 0, 1, 1, false, index == active, false, false)).ToList();

    /// <summary>使用已识别的元素顺序，跳过图像模板匹配。</summary>
    private static List<TcgDiceVision.Die> Dice(params string[] elements) =>
        elements.Select(element => new TcgDiceVision.Die(element, 0, 0, 1)).ToList();
}
