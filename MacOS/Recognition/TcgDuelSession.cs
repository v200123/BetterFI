using System.Buffers.Binary;
using System.Text.Encodings.Web;
using System.Text.Json;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>把本局策略分解成单次手柄操作。所有输入都由前台任务进程执行，识别器只返回意图。</summary>
internal sealed partial class TcgDuelSession(TcgStrategy? strategy)
{
    /// <summary>一帧最多一个动作，等待和停止不产生输入。</summary>
    internal sealed record Reply(string Key, string Message, int Hold = 70, string? ExpectedButton = null,
        RecoveryOffer? Recovery = null);

    /// <summary>本局的技能顺序和首轮之后的元素预算。</summary>
    private readonly TcgDuelPlan _plan = new(strategy);
    /// <summary>上帧动作依据。仅连续两次相同才允许操作。</summary>
    private string? _candidate;
    /// <summary>连续看到相同证据的帧数，技能详情需要等支付提示充分展开。</summary>
    private int _candidateFrames;
    /// <summary>同一次行动至多退出一次无支付入口的详情，防止在打开和取消之间循环。</summary>
    private bool _previewReturned;
    /// <summary>已下发的动作及其画面指纹，同一位置不重复选择。</summary>
    private string? _sent;
    /// <summary>首发或替补确认后，仅在阵亡位置和勾选角色连续不变时保留一次补试机会。</summary>
    private (string Evidence, int Frames)? _pickRetry;
    /// <summary>已确认技能或换人后，保留原指令直到棋盘提供执行证据。</summary>
    private TcgDuelPlan.Step? _pending;
    /// <summary>操作前可见骰子数量。</summary>
    private int _before;
    /// 连击只接受连续两帧一致的剩余骰面，避免一次漏识别放行下一击。
    private string? _paidDice;
    /// <summary>打开技能详情时记录的候选指令；详情中的技能编号必须再次与它吻合。</summary>
    private TcgDuelPlan.Step? _inspecting;
    /// <summary>已从沙漏发起结束操作。本状态不允许确认别的弹窗。</summary>
    private bool _ending;

    /// <summary>流式输入与静态回放使用相同状态机。每次启动都创建一局，流中断不自动续局。</summary>
    public static int Run(string assets, string file, string[]? frames = null, bool support = false)
    {
        Cv2.SetNumThreads(2);
        var strategy = file == "-" ? null : TcgStrategy.Load(Path.Combine(assets, "tcg_character_card.json"), file);
        using var vision = new TcgVision(assets);
        using var handVision = support ? new TcgHandVision() : null;
        var session = new TcgDuelSession(strategy);
        var options = new JsonSerializerOptions(JsonSerializerDefaults.Web) { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };
        if (frames != null)
        {
            foreach (var path in frames)
            {
                using var original = TcgVision.LoadScreenshot(path);
                using var small = original.Height > 1080 ? original.Resize(new Size(
                    (int)Math.Round(original.Width * 1080d / original.Height), 1080), interpolation: InterpolationFlags.Area) : null;
                Inspect(small ?? original);
            }
            return 0;
        }

        return ReadFrames(Inspect, acceptRecovery: true);

        // 回放额外打印定位证据，正式任务不记录原图或游戏账号信息。
        void Inspect(Mat frame, RecoveryDecision? decision = null)
        {
            // 手牌详情会同时遮住角色和沙漏。独立确认这一页后只重读右侧行动骰，
            // 不把手牌画面交给投骰、角色和普通技能阶段分类器。
            var hand = handVision?.Read(frame, session._hand?.Selected);
            var state = hand?.Expanded == true ? vision.RecognizeExpandedHand(frame) : vision.Recognize(frame, strategy);
            var pad = vision.ReadPad(frame, state);
            if (state.Phase is not ("myAction" or "unknown" or "confirmOnly" or "expandedHand"))
                hand = null;
            var answer = session.Next(state, pad, hand, decision);
            if (hand?.ReturnButton is { } back && answer.Key is "cancel" or "select")
                answer = answer with { ExpectedButton = answer.Key == "cancel" ? back : back == "A" ? "B" : "A" };
            object result = frames == null ? answer : new { state.Phase, pad, state.RollMarkers, hand, answer };
            Console.WriteLine(JsonSerializer.Serialize(result, options));
            Console.Out.Flush();
        }
    }

    /// <summary>自动策略与逐帧观察共用 BGRA 帧格式。观察器仅接受非零宽度的原始图像。</summary>
    internal static int ReadFrames(Action<Mat, RecoveryDecision?> inspect, bool acceptRecovery = false)
    {
        using var input = Console.OpenStandardInput();
        var header = new byte[8];
        var pixels = Array.Empty<byte>();
        while (input.ReadByte() is var first && first >= 0)
        {
            header[0] = (byte)first;
            input.ReadExactly(header.AsSpan(1));
            // 正常帧以非零宽度开头。建议只能附在一张新的完整画面之前，不能单独推进状态机。
            RecoveryDecision? decision = null;
            if (acceptRecovery && BinaryPrimitives.ReadInt32LittleEndian(header) == 0)
            {
                decision = ReadDecision(input, BinaryPrimitives.ReadInt32LittleEndian(header.AsSpan(4)));
                input.ReadExactly(header);
            }
            var w = BinaryPrimitives.ReadInt32LittleEndian(header);
            var h = BinaryPrimitives.ReadInt32LittleEndian(header.AsSpan(4));
            if (w is < 800 or > 3888 || h is < 450 or > 1080)
                throw new InvalidDataException("七圣窗口尺寸无效。");
            if (pixels.Length != w * h * 4)
                pixels = new byte[w * h * 4];
            input.ReadExactly(pixels);
            using var bgra = Mat.FromPixelData(h, w, MatType.CV_8UC4, pixels);
            using var frame = bgra.CvtColor(ColorConversionCodes.BGRA2BGR);
            inspect(frame, decision);
        }
        return 0;
    }

    /// <summary>必须同时看到当前对局阶段和相应的手柄提示。动画、冲突和鼠标界面均不发键。</summary>
    private Reply NextLocal(TcgVision.Result frame, TcgPadVision.State pad, TcgHandVision.View? hand)
    {
        // 只有本帧再次通过完整的选人判定，才会把复核进度传给下一帧。
        var previousPick = _pickRetry;
        _pickRetry = null;
        var previousDice = _paidDice;
        _paidDice = null;
        if (frame.Phase is "victory" or "exitPrompt" or "defeat")
            return new("stop", frame.Phase == "victory" ? "对局胜利，已停止" : "对局已结束或出现退出提示，已停止");

        // 手柄替补页可能只留下底层沙漏。三张卡齐全、无人出战且有 X/Y 和唯一金勾时才补判。
        if (pad.CanPick && frame.Cards.Count == 3 && frame.Cards.All(card => !card.Active))
        {
            if (frame.Phase is ("unknown" or "characterPick" or "myAction" or "opponentAction" or "endPhase")
                && frame.Cards.Any(card => card.Defeated))
                frame = frame with { Phase = "characterTakenOut" };
            else if (frame.Phase == "unknown")
                frame = frame with { Phase = "characterPick" };
        }

        // 强制换人会暂停技能结算和回合结束。先选人，保留已付款的技能，换人后再核对扣骰或下一轮。
        if (frame.Phase == "characterTakenOut")
        {
            if (pad.HasTurnButton || pad.PaymentSkill.HasValue || pad.Preview != null ||
                hand?.PaymentKey != null || hand?.Expanded == true)
                return Wait("等待阵亡替补画面稳定");
            var replacement = _plan.Next(frame);
            if (replacement.Kind == "stop")
                return new("stop", replacement.Reason);
            if (replacement.Kind != "pick")
                return Wait(replacement.Reason);
            // 兜底仅在相同阵亡位置的选人页保留目标，方向移动后仍须本地重新核对金勾。
            if (_replacementTarget is int target)
                replacement = replacement with { CharacterIndex = target };
            var answer = PickCharacter(frame, pad, replacement, previousPick);
            if (answer.Key == "Y")
                CommitReplacement(replacement);
            return answer;
        }

        // 最后一名存活角色可能自动上场，期间没有选人页或我方行动栏。
        if (frame.Phase is ("opponentAction" or "endPhase" or "myAction") && frame.Cards.Any(card => card.Defeated))
            _plan.ObserveActive(frame.Cards);

        // 手牌与技能详情均可能有四个面键。手牌流程未关完之前，禁止走技能支付或结束回合。
        if (frame.Phase is "roll" or "endPhase" or "opponentAction")
        {
            _hand = null;
            _previewReturned = false;
            if (frame.Phase is "roll" or "endPhase") _searchedHand = false;
        }
        if (frame.Phase == "expandedHand")
        {
            if (hand is not { Expanded: true, CanReturn: true, PaymentKey: null } || pad.PaymentSkill.HasValue)
                return Wait("等待手牌操作提示稳定");
            // 中途启动没有展开前的角色、空位与技能预算。先只收一次牌，再从完整棋盘规划。
            if (_hand == null)
            {
                var resume = Send($"resume-hand:{hand.ReturnButton}", "cancel", "收起已展开的手牌，返回棋盘核对行动");
                if (resume.Key == "cancel") _searchedHand = true;
                return resume;
            }
        }
        if (_hand != null)
            return ContinueHand(frame, pad, hand ?? new(), _hand);
        if (hand?.Focus != null)
            return Wait("请先收起手牌，等待我方行动界面");
        // 技能详情仍有金色沙漏，却没有行动栏。支付已提交或正在结束回合时不能用取消打断。
        if (pad.Preview is { } preview)
        {
            if (frame.Phase != "myAction" || pad.PaymentSkill.HasValue || pad.HasTurnButton ||
                _pending != null || _ending || hand?.PaymentKey != null || frame.Cards.Count != 3 ||
                frame.Cards.Count(card => card.Active && !card.Defeated) != 1 || frame.Dice.Count == 0)
                return Wait("等待技能详情和回合提示一致");
            if (_previewReturned)
                return Wait("已尝试返回一次，若仍只有查看和取消，请手动返回棋盘");
            var active = frame.Cards.Single(card => card.Active && !card.Defeated).Index;
            var dice = string.Join(',', frame.Dice.Select(d => d.Element));
            var back = Send($"preview:{active}:{preview.Skill}:{preview.CancelButton}:{dice}",
                "cancel", "技能详情没有支付提示，返回棋盘重新核对", confirmations: 4);
            if (back.Key == "cancel")
            {
                _previewReturned = true;
                _inspecting = null;
                return back with { ExpectedButton = preview.CancelButton };
            }
            return back;
        }
        if (_pending != null)
        {
            // 最后一击恰好花完全部骰子时，普通规划器会把空骰栏当作遮挡。仅在本局已核对并提交
            // 对应费用、重新看到完整可操作棋盘后才允许结束。中途接管、动画或单帧漏检都不能触发。
            var attack = _pending.Kind is "skill" or "normal";
            if (attack && _before == _pending.Cost && frame.Dice.Count == 0 &&
                frame.Phase is "myAction" or "opponentAction")
            {
                if (frame.Phase != "myAction" || !pad.HasTurnButton ||
                    !(pad.SkillFocus.HasValue || (pad.CanEndRound && pad.ActionReady)) ||
                    frame.Cards.Count != 3 || frame.Cards.Count(c => c.Active && !c.Defeated) != 1 ||
                    pad.PaymentSkill.HasValue || hand?.PaymentKey != null)
                    return Wait("等待最后一击结算和完整行动栏");
                var active = frame.Cards.Single(c => c.Active && !c.Defeated).Index;
                var finish = Send($"spent:{active}:{pad.SkillFocus}", "cancel", "最后一击已用完行动骰，长按结束回合", 1250, 4);
                if (finish.Key == "cancel")
                {
                    _plan.Commit(_pending);
                    _pending = null;
                    _ending = true;
                }
                return finish;
            }
            var switched = _pending.Kind == "switch" && frame.Cards.Any(c => c.Active && c.Index == _pending.CharacterIndex);
            var paid = _pending.Kind != "switch" && frame.Phase is ("myAction" or "opponentAction")
                && (frame.Dice.Count > 0 || (_before == _pending.Cost && pad.HasTurnButton))
                && frame.Dice.Count <= _before - _pending.Cost;
            // 对方也已结束时，结算动画可能直接跨入下一轮投骰。
            var nextRoll = attack && frame is { Phase: "roll", Dice.Count: 8, RollMarkers: not null };
            if (!switched && !paid && frame.Phase != "endPhase" && !nextRoll)
                return Wait("等待动作生效");
            // 扣骰未稳定时保留待结算动作，下一帧若恢复原骰面也不能再次支付。
            if (paid && _pending.Budget != null)
            {
                if (frame.Phase == "myAction" && !pad.HasTurnButton)
                    return Wait("等待技能结算动画结束");
                var remaining = string.Join(',', frame.Dice.Select(d => d.Element));
                if (previousDice != remaining)
                {
                    _paidDice = remaining;
                    return Wait("核对攻击后的剩余骰子");
                }
            }
            _plan.Commit(_pending);
            _previewReturned = false;
            _pending = null;
            _sent = null;
        }
        // 技能支付会暂时遮住常规棋盘。中途接管时先退出详情，重读实际骰子和出战角色。
        if (pad.PaymentSkill is int payment && frame.Phase == "unknown")
        {
            if (_inspecting == null)
                return Send("resume-payment", "cancel", "返回棋盘核对可用骰子");
            if (payment != (_inspecting.SkillIndex ?? 3))
                return new("stop", "技能与策略不符，已停止支付");
            var use = Send($"pay:{payment}", "Y", _inspecting.Kind == "normal" ? "确认使用普通攻击" : $"确认使用第 {payment} 个技能");
            if (use.Key == "Y")
            {
                _pending = _inspecting;
                _inspecting = null;
            }
            return use;
        }
        if (frame.Phase is "opponentAction" or "endPhase" or "roll")
        {
            _inspecting = null;
            _ending = false;
        }
        if (_ending)
            return pad.CanConfirmEnd
                ? Send("end-confirm", "select", "确认结束当前回合")
                : Wait("等待回合结束提示");

        var step = _plan.Next(frame, pad.DiscountedNormal);
        // 战斗动画会保留金色沙漏、技能圈和手牌，但会隐藏左侧的回合操作键。
        if (frame.Phase == "myAction" && !pad.HasTurnButton)
            return Wait("等待行动动画结束");
        // 已选择技能后，只等待详情或支付页，避免在旧棋盘上追着波动的骰面改选技能。
        if (frame.Phase == "myAction" && _inspecting != null)
            return Wait("等待技能详情或支付提示");
        if (hand is { Count: >= 1 and <= 10 } && !_searchedHand && _inspecting == null &&
            frame.Phase == "myAction" && (pad.ActionReady || pad.SkillFocus.HasValue) &&
            step.Kind is "skill" or "normal" or "endRound")
            return OpenHand(frame, hand, step);
        switch (step.Kind)
        {
            case "stop":
                return new("stop", step.Reason);
            case "confirmHand" when pad.CanConfirmHand:
                return Send("hand", "Y", step.Reason);
            case "pick":
                return PickCharacter(frame, pad, step, previousPick);
            case "roll" when pad.CanConfirmRoll && frame.RollMarkers is { FocusedDie: int cursor } markers:
                if (step.Toggle is not { Length: > 0 } toggle)
                {
                    var confirm = Send("roll-confirm", "Y", "确认投骰选择");
                    if (confirm.Key == "Y") _plan.Commit(step);
                    return confirm;
                }
                // 从当前位置找距离最近的差异，单次只走一格。选择后必须看到金色边框改变。
                var position = cursor - 1;
                var index = toggle.Select(n => n - 1).MinBy(i => Math.Abs(i / 4 - position / 4) + Math.Abs(i % 4 - position % 4));
                var evidence = $"dice:{cursor}:{string.Join(',', markers.Selected)}";
                if (index == position)
                    return Send(evidence, "select", $"切换第 {cursor} 枚骰子的重投状态");
                var key = index / 4 != position / 4 ? (index > position ? "down" : "up")
                    : (index > position ? "right" : "left");
                return Send(evidence, key, $"移动至第 {index + 1} 枚骰子");
            case "skill" or "normal" when pad.ActionReady:
                return Send("skills", "RB", $"打开技能栏，{step.Reason}");
            case "skill" or "normal" when pad.SkillFocus is int current:
                var skill = step.SkillIndex ?? 3;
                if (skill != current)
                    return Send($"focus:{current}", skill > current ? "left" : "right", $"选择从右数第 {skill} 个技能");
                // 爆发充能和普攻减费必须在同一出战位连续成立。不能把不同角色或变化前的骰面拼成两帧。
                var paymentDice = string.Join(',', frame.Dice.Select(d => d.Element));
                var inspect = Send($"inspect:{current}:{step.CharacterIndex}:{step.Cost}:{paymentDice}", "select",
                    $"{step.Reason}，核对第 {skill} 个技能的支付提示");
                if (inspect.Key == "select")
                {
                    _inspecting = step;
                    _before = frame.Dice.Count;
                }
                return inspect;
            case "switch":
                return Wait("等待切换角色控件");
            case "endRound":
                // 手柄的结束键独立于技能焦点，短按不会结束。仅在左侧回合提示可见时长按。
                if (pad.SkillFocus.HasValue || (pad.CanEndRound && pad.ActionReady))
                {
                    var end = Send("end", "cancel", "长按结束回合", 1250);
                    if (end.Key == "cancel") _ending = true;
                    return end;
                }
                return Wait("等待可结束回合的手柄提示");
            default:
                return Wait(frame.Phase == "opponentAction" ? "等待对方行动" : "等待稳定的手柄操作画面");
        }
    }

    /// <summary>确认替补只结束原来被打断的操作界面，已付款的技能仍需等待真实扣骰或下一轮。</summary>
    private void CommitReplacement(TcgDuelPlan.Step replacement)
    {
        _ending = false;
        _inspecting = null;
        _previewReturned = false;
        _hand = null;
        // 结算后可能直接投骰，先按确认的替补留骰，棋盘恢复后以实际出战位为准。
        _plan.Commit(replacement);
    }

    /// <summary>首发与替补共用方向选择和确认。延长按下时间，仍停在同一页时只允许额外尝试一次。</summary>
    private Reply PickCharacter(TcgVision.Result frame, TcgPadVision.State pad, TcgDuelPlan.Step step,
        (string Evidence, int Frames)? previous)
    {
        if (!pad.CanPick || pad.CharacterFocus is not int focus || step.CharacterIndex is not int target ||
            !frame.Cards.Any(card => card.Index == focus && !card.Defeated))
            return Wait("等待手柄出战提示和存活角色上的金色对勾");

        // 焦点、目标或阵亡位置变化后必须重新连续确认，不能拼接两次不同的选人画面。
        var defeated = string.Join(',', frame.Cards.Where(card => card.Defeated).Select(card => card.Index));
        var evidence = $"pick:{defeated}:{focus}:{target}";
        if (target != focus)
            return Send(evidence, target < focus ? "left" : "right", $"切至第 {target} 位角色");
        var answer = Send(evidence, "Y", $"确认第 {focus} 位角色出战", 130);
        if (answer.Key == "Y")
        {
            _pickRetry = (evidence, 0);
            return answer;
        }

        // 角色位置、三张卡状态和 X/Y 提示须在四张新画面中连续通过。任何中断都不能重新获得补试机会。
        if (previous is { } pick && pick.Evidence == evidence)
        {
            if (pick.Frames >= 3)
                return new("Y", $"选人画面未变化，补试一次第 {focus} 位角色出战", 200);
            _pickRetry = (evidence, pick.Frames + 1);
            return Wait("等待角色出战生效");
        }
        return _sent == $"{evidence}:Y"
            ? Wait("仍停在出战选择，请检查七圣的手柄 Y 对应键")
            : answer;
    }

    /// <summary>丢帧或过场仅清除候选证据。不能因此再次按下刚发送的同一操作。</summary>
    private Reply Wait(string message)
    {
        _candidate = null;
        return new("wait", message);
    }

    /// <summary>按键前复核画面。相同动作在同一证据下最多发送一次，无响应时保持观察。</summary>
    private Reply Send(string evidence, string key, string message, int hold = 70, int confirmations = 2)
    {
        var token = evidence + ":" + key;
        if (_sent == token)
            return Wait(key == "Y" ? $"已发送 Y，等待画面响应（{message}），请核对手柄 Y 对应键" : "等待画面响应");
        if (_candidate != token)
        {
            _candidate = token;
            _candidateFrames = 0;
        }
        if (++_candidateFrames < confirmations)
            return new("wait", "复核画面");
        _sent = token;
        _candidate = null;
        return new(key, message, hold);
    }
}
