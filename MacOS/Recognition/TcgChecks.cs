using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>从发布包读取原版资源，在内存中构造可重复的七圣场景，不依赖游戏或录屏权限。</summary>
internal static class TcgChecks
{
    /// <summary>覆盖首轮预算、遮挡、冲突、阶段切换及不同画幅。所有场景共用同一个识别器。</summary>
    public static void Run(string assets)
    {
        Cv2.SetNumThreads(2);
        TcgHandGeometryChecks.Run();
        TcgObservationChecks.Run();
        TcgEnergyChecks.Run(assets);
        var directory = Path.Combine(assets, "1920x1080");
        var cards = Path.Combine(assets, "tcg_character_card.json");
        var strategies = Directory.GetFiles(Path.Combine(assets, "Strategies"), "*.txt")
            .ToDictionary(path => Path.GetFileNameWithoutExtension(path), path => TcgStrategy.Load(cards, path));
        var standard = strategies.Single(pair => pair.Key.StartsWith("1.", StringComparison.Ordinal)).Value;
        var recommended = strategies.Single(pair => pair.Key.StartsWith("8.", StringComparison.Ordinal)).Value;
        if (strategies.Count < 9 || recommended.FirstCharacterIndex != 1 || recommended.FirstCharacter != "雷神"
            || !recommended.KeepElements.SequenceEqual(["omni", "electro"])
            || !standard.KeepElements.SequenceEqual(["omni", "hydro", "anemo"]))
            throw new InvalidOperationException("七圣首发角色或投掷保留元素与首轮策略不符。");
        TcgCardVision.SelfTest(directory);

        using var vision = new TcgVision(assets);
        using var frame = new Mat(1080, 1920, MatType.CV_8UC3, Scalar.All(48));
        string[] elements = ["omni", "electro", "cryo", "geo", "pyro", "anemo", "dendro", "hydro"];
        var count = 0;
        Check("unknown");
        Place("确定", 930, 904);
        Check("confirmOnly");

        // 普通卡牌列表或缺一张牌的画面不能当作初始换牌。手柄与触屏的标题文字可以不同。
        frame.SetTo(Scalar.All(48));
        for (var i = 0; i < 5; i++)
            Cv2.Rectangle(frame, new Rect(278 + i * 290, 355, 204, 350), Scalar.All(235), 3);
        Check("unknown");
        Cv2.PutText(frame, "Start", new Point(810, 190), HersheyFonts.HersheySimplex, 2, Scalar.All(240), 4);
        Check("initialHand");
        Cv2.Rectangle(frame, new Rect(1420, 340, 240, 380), Scalar.All(48), -1);
        Check("unknown");
        frame.SetTo(Scalar.All(48));
        Place("确定", 930, 904);

        // 先放七骰，再补足第八颗。重投采用从左到右、从上到下的序号。
        for (var i = 0; i < 7; i++)
            Place("roll_" + elements[i], 500 + i % 4 * 280, 350 + i / 4 * 320, "dice");
        Check("partialRoll");
        Place("roll_hydro", 1340, 670, "dice");
        var roll = Check("roll");
        if (!roll.Dice.Select(d => d.Element).SequenceEqual(elements) || roll.Reroll is not [3, 4, 5, 6, 7, 8])
            throw new InvalidOperationException("七圣投掷骰子顺序或推荐策略的重投序号错误。");
        CheckDuelPlan(strategies, recommended, roll);
        using (var smaller = frame.Resize(new Size(1280, 720), interpolation: InterpolationFlags.Area))
            if (Check("roll", smaller).Reroll is not [3, 4, 5, 6, 7, 8])
                throw new InvalidOperationException("七圣缩放后出现误判。");
        // 没有选择策略时仍可读骰子，绝不自动套用推荐卡组。
        if (vision.Recognize(frame) is not { Phase: "roll", Opening: null, Reroll: null })
            throw new InvalidOperationException("未选择策略时不应生成七圣重投建议。");
        // 将上排一颗移到下排，仍有八颗，但不能据此给出重投建议。
        Cv2.Rectangle(frame, new Rect(500, 350, 65, 60), Scalar.All(48), -1);
        Place("roll_omni", 230, 670, "dice");
        Check("partialRoll");

        // 初始出战标志只在右下区域有效。缺少角色卡时不得补全首发建议。
        frame.SetTo(Scalar.All(48));
        Place("出战角色", 250, 250);
        Check("unknown");
        Place("出战角色", 1550, 910);
        if (Check("characterPick").Opening != null)
            throw new InvalidOperationException("七圣缺少三张卡时应隐藏首发建议。");
        foreach (var x in new[] { 667, 877, 1088 })
            Cv2.Rectangle(frame, new Rect(x, 632, 165, 282), new Scalar(218, 250, 248), 3);
        if (Check("characterPick").Opening?.FirstCharacterIndex != 1)
            throw new InvalidOperationException("七圣完整卡框应允许显示首发建议。");

        // 手柄替补页可能只识别到金色沙漏。1 号阵亡、2 号已勾选，缺少 Y 时不能确认。
        frame.SetTo(Scalar.All(48));
        Place("回合结束", 65, 500);
        foreach (var x in new[] { 667, 877, 1088 })
            Cv2.Rectangle(frame, new Rect(x, 632, 165, 282), new Scalar(218, 250, 248), 3);
        Place("角色被打败", 727, 731);
        Cv2.Circle(frame, new Point(959, 773), 45, new Scalar(80, 190, 245), -1);
        Cv2.Line(frame, 933, 773, 952, 791, Scalar.All(255), 8);
        Cv2.Line(frame, 952, 791, 985, 755, Scalar.All(255), 8);
        Cv2.PutText(frame, "X", new Point(1490, 1035), HersheyFonts.HersheySimplex, 0.8, new Scalar(240, 150, 60), 2);
        var session = new TcgDuelSession(null);
        CheckReplacement("wait", "wait");
        Cv2.PutText(frame, "Y", new Point(1680, 1035), HersheyFonts.HersheySimplex, 0.8, new Scalar(70, 205, 248), 2);
        CheckReplacement("wait", "Y");

        // 16:10 窗口的蓝色与金色沙漏不能混淆，角色阵亡提示覆盖我方行动。
        using var wide = new Mat(1080, 1728, MatType.CV_8UC3, Scalar.All(48));
        Place("回合结束", 65, 500, target: wide);
        for (var i = 0; i < elements.Length; i++)
            Place("action_" + elements[i], 1630, 230 + i * 57, "dice", wide);
        if (!Check("myAction", wide).Dice.Select(d => d.Element).SequenceEqual(elements))
            throw new InvalidOperationException("七圣行动骰的种类或数量不符。");
        using (var gray = wide.CvtColor(ColorConversionCodes.BGR2GRAY))
        using (var faded = gray.CvtColor(ColorConversionCodes.GRAY2BGR))
            Check("unknown", faded);
        Place("角色死亡", 690, 420, target: wide);
        Check("characterTakenOut", wide);
        frame.SetTo(Scalar.All(48));
        Place("对方行动中", 65, 500);
        Check("opponentAction");
        Place("回合结束", 65, 650);
        Check("conflict");
        foreach (var (name, phase, x, y) in new[] { ("回合结算阶段", "endPhase", 60, 420),
            ("元素调和", "elementalTuning", 960, 910), ("元素骰子不足", "diceLack", 1380, 740),
            ("退出挑战", "exitPrompt", 650, 920) })
        {
            frame.SetTo(Scalar.All(48));
            Place(name, x, y);
            Check(phase);
        }
        Console.WriteLine($"七圣离线检查通过，{strategies.Count} 份策略、{count} 组界面，覆盖骰子、卡框、异常状态、冲突和逐步决策。");

        // 每帧重新识别棋盘和手柄提示，验证缺失阵亡横幅时仍需连续两帧确认替补。
        void CheckReplacement(params string[] keys)
        {
            foreach (var key in keys)
            {
                var state = Check("myAction");
                var reply = session.Next(state, vision.ReadPad(frame, state));
                if (reply.Key != key)
                    throw new InvalidOperationException($"七圣手柄替补预期 {key}，实际 {reply.Key}（{reply.Message}）。");
            }
        }

        // 逐帧核对分类，额外确保上一帧的建议不残留到下一帧。
        TcgVision.Result Check(string expected, Mat? source = null)
        {
            var result = vision.Recognize(source ?? frame, recommended);
            if (result.Phase != expected || (expected != "roll" && result.Reroll != null)
                || (expected is not ("roll" or "characterPick") && result.Opening != null))
                throw new InvalidOperationException($"七圣第 {count + 1} 帧预期 {expected}，实际 {result.Phase}，命中 " +
                    string.Join(", ", result.Signals.Select(s => s.Name)) + $"，骰子 {result.Dice.Count} 颗。");
            count++;
            return result;
        }

        // 用仓库中的真实模板布置独立信号，不向测试代码暴露判定器内部状态。
        void Place(string name, int x, int y, string group = "other", Mat? target = null)
        {
            using var image = Cv2.ImRead(Path.Combine(directory, group, name + ".png"), ImreadModes.Color);
            using var region = new Mat(target ?? frame, new Rect(x, y, image.Width, image.Height));
            image.CopyTo(region);
        }
    }

    /// <summary>用独立构造的已识别局面验证指令生效与否，不创建游戏窗口或发送输入。</summary>
    private static void CheckDuelPlan(Dictionary<string, TcgStrategy> strategies, TcgStrategy recommended, TcgVision.Result roll)
    {
        // 主动切人、重复读帧和重复确认均不能跳过指令。逐条走完所有原版策略，覆盖非一号首发和四技能角色。
        var pick = Board(0) with { Phase = "characterPick" };
        foreach (var strategy in strategies.Values)
        {
            var plan = new TcgDuelPlan(strategy);
            var first = plan.Next(pick);
            if (first.Kind != "pick" || first.CharacterIndex != strategy.FirstCharacterIndex)
                throw new InvalidOperationException("七圣未按首条策略指令选择出战角色。");
            plan.Commit(first);
            var active = strategy.FirstCharacterIndex;
            // 新手卡组的三组战技是可复用的角色规则，强制换人及长局另测，不按有限脚本耗尽。
            if (strategy.AllowNormalFallback)
            {
                foreach (var command in strategy.Commands)
                {
                    var currentBoard = Board(command.CharacterIndex, "omni", "omni", "omni");
                    var use = plan.Next(currentBoard);
                    if (use is not { Kind: "skill", SkillIndex: 2, Cost: 3 } || use.CharacterIndex != command.CharacterIndex ||
                        !ReferenceEquals(use.Command, plan.Next(currentBoard).Command))
                        throw new InvalidOperationException("新手卡组未按实际出战位复用战技。");
                    plan.Commit(use);
                    plan.Commit(use);
                }
                if (plan.Next(Board(1, "pyro", "pyro", "pyro")) is not { Kind: "skill", CharacterIndex: 1 })
                    throw new InvalidOperationException("新手卡组长局仍应能回到迪卢克继续攻击。");
                continue;
            }
            foreach (var command in strategy.Commands)
            {
                if (command.CharacterIndex != active)
                {
                    var change = plan.Next(Board(active, "omni"));
                    if (change is not { Kind: "switch", Cost: 1 } || change.CharacterIndex != command.CharacterIndex)
                        throw new InvalidOperationException($"七圣主动切人目标或费用错误。首发 {strategy.FirstCharacter}，第 {active} 位切至 {command.CharacterIndex}，实际 {change.Kind} {change.CharacterIndex}。");
                    plan.Commit(change);
                    active = command.CharacterIndex;
                }
                var board = Board(active, "omni", "omni", "omni", "omni", "omni");
                var step = plan.Next(board);
                if (step.Kind != "skill" || step.SkillIndex != command.SkillIndex || step.Cost != command.Cost
                    || !ReferenceEquals(step.Command, command) || !ReferenceEquals(plan.Next(board).Command, command))
                    throw new InvalidOperationException("七圣技能顺序、费用或重复读帧检查未通过。");
                plan.Commit(step);
                plan.Commit(step);
            }
            if (plan.Next(Board(active, "omni")).Kind != "stop")
                throw new InvalidOperationException("七圣全部指令完成后应停止。");
        }

        // 8 号策略第一轮普攻加战技，次轮保留雷和草。已选金框和白色焦点独立计算。
        var marked = roll with { RollMarkers = new TcgRollMarkers(6, [3, 7], []) };
        var scripted = new TcgDuelPlan(recommended);
        if (scripted.Next(marked) is not { Kind: "roll", Reroll: [3, 4, 5, 6, 7, 8], Toggle: [4, 5, 6, 8] }
            || scripted.Next(marked with { RollMarkers = new TcgRollMarkers(6, [], null) }).Kind != "wait")
            throw new InvalidOperationException("七圣首轮重投差集或模糊选择保护错误。");
        var attack = scripted.Next(Board(1, "pyro", "electro", "geo"));
        if (attack is not { Kind: "skill", SkillIndex: 3, Cost: 3 })
            throw new InvalidOperationException("七圣推荐卡组的普攻须允许两枚任意元素骰。");
        scripted.Commit(attack);
        if (scripted.Next(Board(1, "electro", "omni", "geo")).Kind != "endRound")
            throw new InvalidOperationException("七圣战技缺少指定元素时不得盲目提交。");
        var skill = scripted.Next(Board(1, "electro", "omni", "electro"));
        if (skill is not { Kind: "skill", SkillIndex: 2 })
            throw new InvalidOperationException("七圣万能骰应能代付指定元素。");
        scripted.Commit(skill);
        if (scripted.Next(marked) is not { Reroll: [3, 4, 5, 6, 8], Toggle: [4, 5, 6, 7, 8] })
            throw new InvalidOperationException("七圣后续投骰未使用剩余指令。");

        // 无卡组模式只尝试实测出战角色的普攻。缺失行动骰、对方行动及信息不完整时应等待。
        var generic = new TcgDuelPlan(null);
        var current = Board(2, "hydro", "anemo", "cryo");
        if (generic.Next(pick) is not { Kind: "pick", CharacterIndex: 1 }
            || generic.Next(marked) is not { Kind: "roll", Toggle: [] }
            || generic.Next(current) is not { Kind: "normal", CharacterIndex: 2, Cost: 3 }
            || generic.Next(Board(2, "omni", "omni")).Kind != "endRound"
            || generic.Next(Board(2)).Kind != "wait"
            || generic.Next(current with { Cards = [] }).Kind != "wait"
            || generic.Next(current with { Phase = "opponentAction" }).Kind != "wait"
            || generic.Next(current with { Phase = "partialRoll" }).Kind != "wait"
            || generic.Next(current with { Phase = "victory" }).Kind != "stop")
            throw new InvalidOperationException("七圣通用模式的行动条件或结束保护错误。");

        // 本地新手策略可以单独安装。旧版九份脚本无需此扩展。
        if (strategies.SingleOrDefault(pair => pair.Key.StartsWith("10.", StringComparison.Ordinal)).Value is { } starter)
        {
            TcgDuelChecks.Run(starter);
            TcgRecoveryChecks.Run(starter);
            TcgSupportChecks.Run(starter);
            CheckAttacks(starter);
            var novice = new TcgDuelPlan(starter);
            var mixed = Board(1, "pyro", "anemo", "cryo");
            var fallback = novice.Next(mixed);
            if (!starter.KeepElements.SequenceEqual(["omni", "pyro"]) || starter.FirstCharacterIndex != 1
                || fallback is not { Kind: "normal", CharacterIndex: 1, Cost: 3 }
                || novice.Next(Board(1, "geo", "geo", "geo")).Kind != "endRound")
                throw new InvalidOperationException("七圣新手卡组的首发、保留元素或普攻保底错误。");
            novice.Commit(fallback);
            if (novice.Next(mixed).Kind != "normal" ||
                !ReferenceEquals(novice.Next(Board(1, "pyro", "pyro", "omni")).Command, starter.Commands[0]))
                throw new InvalidOperationException("剩余骰子够用时应允许再次普攻，且不可消耗原战技。");
            novice.Commit(novice.Next(marked));
            if (novice.Next(mixed).Kind != "normal")
                throw new InvalidOperationException("下一回合应允许重新使用保底普攻。");
            var defeated = Board(0) with { Phase = "characterTakenOut" };
            defeated.Cards[0] = defeated.Cards[0] with { Defeated = true };
            var replacement = novice.Next(defeated);
            if (replacement is not { Kind: "pick", CharacterIndex: 2 })
                throw new InvalidOperationException("迪卢克阵亡后应改选凯亚。");
            var forced = new TcgDuelPlan(starter);
            if (forced.Next(Board(2, "cryo", "cryo", "omni")) is not { Kind: "skill", CharacterIndex: 2 }
                || forced.Next(Board(1, "geo", "geo"), true) is not { Kind: "normal", Cost: 2 })
                throw new InvalidOperationException("新手卡组被动换人或普攻减费判断错误。");
            novice.Commit(replacement);
            if (novice.Next(marked).Reroll is not [2, 4, 5, 6, 7, 8])
                throw new InvalidOperationException("阵亡后应保留冰元素，不再为迪卢克预留火元素。");
            defeated.Cards[1] = defeated.Cards[1] with { Frozen = true };
            if (novice.Next(defeated) is not { Kind: "pick", CharacterIndex: 3 })
                throw new InvalidOperationException("凯亚冻结后应选择砂糖。");
        }

        // 八骰下逐个验证本色、万能和杂骰的所有数量组合。模拟优先花杂骰，每次结算后重新读盘。
        void CheckAttacks(TcgStrategy starter)
        {
            var cases = 0;
            foreach (var skill in starter.Commands.DistinctBy(c => c.CharacterIndex))
            {
                for (var aligned = 0; aligned <= 8; aligned++)
                for (var omni = 0; omni <= aligned; omni++)
                {
                    var plan = new TcgDuelPlan(starter);
                    var dice = Enumerable.Repeat(skill.Element, aligned - omni).Concat(Enumerable.Repeat("omni", omni))
                        .Concat(Enumerable.Repeat("geo", 8 - aligned)).ToList();
                    // 数字按技能实际位置排列，3 为普攻、2 为战技。砂糖在仅三枚本色时优先打出一次战技。
                    var sequence = aligned switch
                    {
                        0 => "",
                        1 => "3",
                        3 when skill.CharacterIndex == 3 => "2",
                        2 or 3 => "33",
                        4 or 5 => "23",
                        _ => "22"
                    };
                    foreach (var attack in sequence)
                    {
                        var step = plan.Next(Board(skill.CharacterIndex, dice.ToArray()));
                        if (step.Kind != (attack == '2' ? "skill" : "normal") || (step.SkillIndex ?? 3) != attack - '0' || step.Cost != 3)
                            throw new InvalidOperationException($"{skill.Name} 的八骰连击错误，本色及万能共 {aligned}，万能 {omni}，预期 {sequence}。");
                        // 本色和万能在左侧，杂骰在右侧。普攻先扣一枚本色，其余两枚从右边扣。
                        dice.RemoveRange(0, attack == '2' ? 3 : 1);
                        if (attack == '3')
                            dice.RemoveRange(dice.Count - 2, 2);
                        plan.Commit(step);
                    }
                    if (plan.Next(Board(skill.CharacterIndex, dice.ToArray())).Kind != "endRound")
                        throw new InvalidOperationException("已无可用攻击时仍继续消耗骰子。");
                    cases++;
                }
            }

            // 充能必须匹配出战位和实际卡表。凯亚不主动切人，满能量时仍使用战技。
            var charged = new TcgDuelPlan(starter);
            if (charged.Next(Full(1, 2, 4)).SkillIndex != 2 || charged.Next(Full(1, 3, 3)).SkillIndex != 2 ||
                charged.Next(Full(1, 3, 4)) is not { SkillIndex: 1, Cost: 4 } ||
                charged.Next(Full(2, 2, 4)).SkillIndex != 2 ||
                charged.Next(Full(3, 2, 3)) is not { SkillIndex: 1, Cost: 3 } ||
                charged.Next(Full(3, 3, 3)).SkillIndex != 2)
                throw new InvalidOperationException("满充能、角色或爆发费用校验错误。");
            Console.WriteLine($"新手卡组 {cases} 组八骰组合与爆发费用检查通过。");

            // 只为当前角色指定已识别的满能量数量。
            TcgVision.Result Full(int index, int energy, int count)
            {
                var board = Board(index, Enumerable.Repeat("omni", count).ToArray());
                board.Cards[index - 1] = board.Cards[index - 1] with { FullEnergy = energy };
                return board;
            }
        }

        // 用当前投骰帧的分辨率构造三张已定位角色卡，单测仅使用索引、状态和骰面。
        TcgVision.Result Board(int active, params string[] dice) => roll with
        {
            Phase = "myAction",
            Cards = Enumerable.Range(1, 3).Select(index => new TcgCardVision.Card(index, 0, 0, 1, 1,
                false, index == active, false, false)).ToList(),
            Dice = dice.Select(element => new TcgDiceVision.Die(element, 0, 0, 1)).ToList(),
            Opening = null, Reroll = null, RollMarkers = null
        };
    }
}
