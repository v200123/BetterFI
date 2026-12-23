using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace BetterFI.Mac.Recognition;

/// <summary>本地动作优先。仅对持续受阻的同一局面提供明确的单步选项，AI 不能直接指定按键。</summary>
internal sealed partial class TcgDuelSession
{
    /// <summary>传给任务端的可选操作。无安全输入的未知界面只报告状态。</summary>
    internal sealed record RecoveryOffer(string Kind, string Phase, string Evidence, string[] Actions, int? Focus, int[] Defeated);

    /// <summary>只接受先前已提供的局面编号和动作。Focus 是当前的金勾位置，区别于目标卡位。</summary>
    internal sealed record RecoveryDecision(string Evidence, string Action, int? Focus = null);

    /// <summary>管道只接受与任务进程约定的小写开头字段，不自动转换非整数焦点。</summary>
    private static readonly JsonSerializerOptions DecisionOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        AllowDuplicateProperties = false
    };

    /// <summary>上次稳定性核对的局面和初始卡面分区均色。始终与首帧比较，避免缓慢变化逐帧累积。</summary>
    private (string Fingerprint, byte[]? Samples, RecoveryOffer Offer)? _observed;
    /// <summary>证据变化会分配新的序号，切回同一页时旧建议仍然失效。</summary>
    private int _recoverySequence;
    /// <summary>至少两帧连续一致才发布操作，再用携带建议的新帧复核。</summary>
    private bool _offered;
    /// <summary>同一焦点只补试一次。短暂丢失识别也不重发，直到本地操作或换人焦点变化。</summary>
    private (string Kind, int? Focus, byte[]? Samples)? _attempted;
    /// <summary>方向移动后沿用已确认的目标，实际出战前仍须重新判定选人页。</summary>
    private int? _replacementTarget;
    /// <summary>阵亡位置有变化时撤销此前的移动目标。</summary>
    private int _replacementMask;

    /// <summary>读取有限长度的附加信息。内容错误时只忽略建议，不丢掉后续的完整画面。</summary>
    internal static RecoveryDecision? ReadDecision(Stream input, int size)
    {
        if (size is < 1 or > 1024)
            throw new InvalidDataException("七圣辅助建议长度无效。");
        var data = new byte[size];
        input.ReadExactly(data);
        try
        {
            return JsonSerializer.Deserialize<RecoveryDecision>(data, DecisionOptions);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>每一帧先走普通对局决策，只有它返回等待且没有进行中的本地复核时才考虑补救。</summary>
    internal Reply Next(TcgVision.Result frame, TcgPadVision.State pad, TcgHandVision.View? hand = null,
        RecoveryDecision? decision = null)
    {
        var replacement = IsReplacement(frame, pad, hand);
        var defeatedMask = frame.Cards.Where(c => c.Defeated).Sum(c => 1 << c.Index);
        if (!replacement || _replacementMask != defeatedMask)
            _replacementTarget = null;

        // 底层沙漏可能在强制选人时仍可见。缺少金勾时暂停原有结算，不能因底层回合结束而误记付款。
        // 只修正本地阶段，不伪造 CanPick 或金勾。报告仍保留原始阶段，任何变化都要重新核对。
        var local = NextLocal(replacement ? frame with { Phase = "characterTakenOut" } : frame, pad, hand);
        if (local.Key != "wait") _attempted = null;
        var kind = local.Key == "wait" && _candidate == null && _pickRetry == null
            ? RecoveryKind(frame, pad, hand, replacement) : null;
        if (kind == null || (_attempted is { } attempt && attempt.Kind == kind &&
            (kind != "replacement" || pad.CharacterFocus == attempt.Focus ||
             pad.CharacterFocus == null && !PickChanged(attempt.Samples, pad.PickSamples))))
        {
            _observed = null;
            return local;
        }

        // 仅使用识别出的稳定值。模板分数和卡框坐标有小幅抖动，不能作为局面编号。
        var fingerprint = Convert.ToHexString(SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(new
        {
            kind, frame.Phase, frame.Width, frame.Height, pad,
            cards = frame.Cards.Select(c => new { c.Index, c.Active, c.Defeated, c.Frozen, c.Bubbled, c.FullEnergy }),
            dice = frame.Dice.Select(d => d.Element), signals = frame.Signals.Select(s => s.Name),
            hand?.ReturnButton, card = hand?.Card?.Key, slot = hand?.Focus / 24, hand?.PaymentKey
        })).AsSpan(0, 16));
        if (_observed is not { } previous || previous.Fingerprint != fingerprint ||
            PickChanged(previous.Samples, pad.PickSamples))
        {
            var defeated = frame.Cards.Where(c => c.Defeated).Select(c => c.Index).ToArray();
            string[] actions = kind switch
            {
                "replacement" => frame.Cards.Where(c => !c.Defeated).Select(c => $"pick{c.Index}").ToArray(),
                "preview" => ["cancelPreview"],
                "hand" => ["closeHand"],
                _ => []
            };
            var offer = new RecoveryOffer(kind, frame.Phase, $"{++_recoverySequence}-{fingerprint}", actions,
                pad.CharacterFocus, defeated);
            _observed = (fingerprint, pad.PickSamples, offer);
            _offered = false;
            return local;
        }

        // 一条建议最多转换为一个动作。过期、未知或越权的建议仍按原状等待。
        var available = previous.Offer;
        if (_offered && decision != null && decision.Evidence == available.Evidence &&
            available.Actions.Contains(decision.Action) &&
            ApplyRecovery(frame, pad, hand, available, decision, defeatedMask) is { } result)
        {
            _attempted = (kind, pad.CharacterFocus ?? decision.Focus, pad.PickSamples);
            _observed = null;
            return result;
        }
        _offered = true;
        return local with { Recovery = available };
    }

    /// <summary>每个存活角色独立比较。即使金色对勾低于识别阈值，勾选区域发生变化也会取消原建议。</summary>
    private static bool PickChanged(byte[]? before, byte[]? current)
    {
        if (before == null || current == null) return before != current;
        if (before.Length != current.Length) return true;
        for (var offset = 0; offset < before.Length; offset += TcgPadVision.SampleLength)
        {
            var sum = 0;
            for (var i = offset; i < offset + TcgPadVision.SampleLength; i++)
            {
                var diff = before[i] - current[i];
                sum += diff * diff;
            }
            // 每通道均方根差异超过 14 视为位置或画面变化。
            if (sum > 14 * 14 * TcgPadVision.SampleLength) return true;
        }
        return false;
    }

    /// <summary>只允许在有阵亡、无人出战、卡位齐全且仅有选人操作提示的界面补充缺失的金勾。</summary>
    internal static bool IsReplacement(TcgVision.Result frame, TcgPadVision.State pad, TcgHandVision.View? hand) =>
        frame.Phase is "characterTakenOut" or "characterPick" or "unknown" or "myAction" or "opponentAction" or "endPhase" &&
        frame.Cards is [{ Index: 1 }, { Index: 2 }, { Index: 3 }] &&
        frame.Cards.All(c => !c.Active) && frame.Cards.Count(c => c.Defeated) is 1 or 2 &&
        (pad.HasPickPrompt || pad.CanPick && pad.CharacterFocus.HasValue) &&
        (pad.CharacterFocus == null || frame.Cards.Any(c => c.Index == pad.CharacterFocus && !c.Defeated)) &&
        !pad.HasTurnButton && !pad.CanConfirmEnd && !pad.CanEndRound && !pad.ActionReady && pad.SkillFocus == null &&
        !pad.CanConfirmHand && !pad.CanConfirmRoll && pad.PaymentSkill == null && pad.Preview == null &&
        hand?.PaymentKey == null && hand?.Expanded != true && hand?.Focus == null;

    /// <summary>复核手柄取消键和页面类型。对手行动、投骰、正常动画和支付过程不进入 AI 路径。</summary>
    private string? RecoveryKind(TcgVision.Result frame, TcgPadVision.State pad, TcgHandVision.View? hand,
        bool replacement)
    {
        if (replacement) return "replacement";
        if (pad.PaymentSkill.HasValue || hand?.PaymentKey != null || pad.CanConfirmEnd || pad.CanConfirmRoll ||
            pad.CanConfirmHand || _ending || _pending != null)
            return null;
        if (!pad.HasTurnButton && !pad.CanPick && !pad.HasPickPrompt && !pad.CanEndRound &&
            !pad.ActionReady && pad.SkillFocus == null)
        {
            if (frame.Phase == "myAction" && _previewReturned && _hand == null && hand?.Focus == null &&
                pad.Preview is { CancelButton: "A" or "B" } && frame.Dice.Count > 0 &&
                frame.Cards.Count == 3 && frame.Cards.Count(c => c.Active && !c.Defeated) == 1)
                return "preview";
            if (frame.Phase == "expandedHand" && hand is { Expanded: true, CanReturn: true } &&
                (_hand == null || _hand is { Closing: true, Selected: null }) && _searchedHand && pad.Preview == null)
                return "hand";
        }

        // 不明弹窗可以交给客户端查看，不提供可能触发支付、调和或结束回合的动作。
        return frame.Phase is "unknown" or "confirmOnly" or "conflict" or "characterTakenOut" or "diceLack"
            or "elementalTuning" or "artifactTarget" or "characterSwitch" || frame.Phase == "myAction" && pad.HasTurnButton
            ? "unknown" : null;
    }

    /// <summary>从本帧已验证的选项生成短按。AI 不得覆盖本地金勾、取消键、按键时长或已支付的技能。</summary>
    private Reply? ApplyRecovery(TcgVision.Result frame, TcgPadVision.State pad, TcgHandVision.View? hand,
        RecoveryOffer offer, RecoveryDecision decision, int defeatedMask)
    {
        if (offer.Kind == "preview" && decision.Focus == null)
        {
            _inspecting = null;
            return new("cancel", "AI 辅助：退出未关闭的技能详情", ExpectedButton: pad.Preview!.CancelButton);
        }
        if (offer.Kind == "hand" && decision.Focus == null)
        {
            if (_hand != null) _hand.Closing = true;
            return new("cancel", "AI 辅助：收起未关闭的手牌", ExpectedButton: hand!.ReturnButton);
        }
        if (offer.Kind != "replacement" || (pad.CharacterFocus ?? decision.Focus) is not int focus ||
            decision.Focus.HasValue && decision.Focus != focus || !frame.Cards.Any(c => c.Index == focus && !c.Defeated))
            return null;

        var target = decision.Action[^1] - '0';
        var step = _plan.Next(frame with { Phase = "characterTakenOut" });
        if (step.Kind != "pick") return null;
        _replacementTarget = target;
        _replacementMask = defeatedMask;
        var key = target == focus ? "Y" : target < focus ? "left" : "right";
        // 与本地选人共用去重依据。下一帧重新看清金勾时不可重复确认。
        _sent = $"pick:{string.Join(',', offer.Defeated)}:{focus}:{target}:{key}";
        if (key != "Y")
            return new(key, $"AI 辅助：向第 {target} 位存活角色移动一格");
        CommitReplacement(step with { CharacterIndex = target });
        return new("Y", $"AI 辅助：确认第 {target} 位角色替补出战", 130);
    }
}
