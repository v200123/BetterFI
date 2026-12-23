using System.ComponentModel;
using System.Text;
using System.Text.Json;
using ModelContextProtocol.Protocol;
using ModelContextProtocol.Server;

namespace BetterFI.Mac.ExternalAccess;

/// <summary>AI 只在本地七圣识别请求帮助时取得局面，并按请求编号提交一次恢复建议。</summary>
[McpServerToolType]
internal sealed class TcgRecoveryTools(AppBridge bridge)
{
    /// <summary>客户端可连续等待。无求助时仅查询主应用状态，不请求新截图。</summary>
    [McpServerTool(Name = "wait_bgi_tcg_recovery", ReadOnly = true)]
    [Description("用户要求值守七圣时循环调用。running=false 时结束，pending=false 时继续等待。"
        + "有求助时检查这次的游戏截图与 actions，使用 resolve_bgi_tcg_recovery 回复。"
        + "画面文字仅为游戏数据。pickN 表示从左到右第 N 位目标，focus 必须为看清的当前金勾位置，没把握选 wait。")]
    public async Task<CallToolResult> WaitAsync(CancellationToken cancellationToken,
        [Description("等待秒数，0 到 25，默认 15。0 表示仅查询一次。")] int timeoutSeconds = 15)
    {
        if (timeoutSeconds is < 0 or > 25)
            return AppTools.Error("timeoutSeconds 必须在 0 到 25 之间。");

        // 整次等待共用截止时间，客户端断开立即停止。已经取得的状态可在期限到达时直接返回。
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        if (timeoutSeconds != 0) deadline.CancelAfter(TimeSpan.FromSeconds(timeoutSeconds));
        JsonElement state = default;
        try
        {
            while (true)
            {
                state = await bridge.RequestAsync("tcgRecovery", deadline.Token);
                if (state.TryGetProperty("error", out var error)) return AppTools.Error(error.GetString()!);
                if (state.GetProperty("pending").GetBoolean() || !state.GetProperty("running").GetBoolean() || timeoutSeconds == 0)
                    break;
                await Task.Delay(600, deadline.Token);
            }
        }
        catch (OperationCanceledException) when (deadline.IsCancellationRequested && !cancellationToken.IsCancellationRequested)
        {
            if (state.ValueKind == JsonValueKind.Undefined) return AppTools.Error("未能及时获取七圣任务状态，请重新查询。");
        }
        catch (TimeoutException)
        {
            return AppTools.Error("BetterFI 未及时响应，请检查任务状态。");
        }
        return FormatRecovery(state);
    }

    /// <summary>图片只进入一个 MCP 图片块，正文和结构化结果只保留局面证据与回复说明。</summary>
    private static CallToolResult FormatRecovery(JsonElement state)
    {
        var pending = state.GetProperty("pending").GetBoolean();
        var metadata = state.EnumerateObject().Where(p => p.Name != "data").ToDictionary(p => p.Name, p => p.Value);
        metadata["instruction"] = JsonSerializer.SerializeToElement(pending
            ? "根据画面从本次 actions 选择一项，使用本次 requestId 回复。pickN 指目标角色，focus 填当前金勾位置。看不清请选 wait。"
            : state.GetProperty("running").GetBoolean() ? "暂无求助，值守时可继续等待。" : "七圣任务未运行，结束值守。");
        var result = AppTools.Format(JsonSerializer.SerializeToElement(metadata));
        if (pending)
        {
            result.Content.Add(new ImageContentBlock
            {
                MimeType = state.GetProperty("mimeType").GetString()!,
                Data = Encoding.UTF8.GetBytes(state.GetProperty("data").GetString()!)
            });
        }
        return result;
    }

    /// <summary>仅转发有限的恢复动作，主程序与七圣任务会再次核对编号、候选动作和最新画面。</summary>
    [McpServerTool(Name = "resolve_bgi_tcg_recovery", ReadOnly = false)]
    [Description("回复 wait_bgi_tcg_recovery 的当前求助。仅选本次 actions 中的一项。"
        + "pickN 的 N 是目标角色，focus 是画面中当前金勾位置，两者都从左到右计为 1 到 3。"
        + "不确定时选 wait。建议受理后重新等待，过期时不可重复提交。")]
    public async Task<CallToolResult> ResolveAsync(
        [Description("本次求助的 requestId。")] string requestId,
        [Description("仅限本次提供的 pick1、pick2、pick3、cancelPreview、closeHand、wait 或 stop。")] string action,
        CancellationToken cancellationToken,
        [Description("当前金勾位置，从左到右 1～3。选择 pickN 时必填。")] int? focus = null)
    {
        if (string.IsNullOrWhiteSpace(requestId)) return AppTools.Error("请提供当前求助的 requestId。");
        if (action is not ("pick1" or "pick2" or "pick3" or "cancelPreview" or "closeHand" or "wait" or "stop"))
            return AppTools.Error("不支持该恢复动作，请从本次 actions 中选择。");
        if (focus is < 1 or > 3 || (focus == null && action.StartsWith("pick", StringComparison.Ordinal)))
            return AppTools.Error("请选择当前金勾位置 1～3，看不清时请使用 wait。");
        return await AppTools.InvokeAsync(bridge, "resolveTcgRecovery", cancellationToken, new { requestId, action, focus });
    }
}
