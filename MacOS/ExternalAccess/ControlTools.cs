using System.ComponentModel;
using ModelContextProtocol.Protocol;
using ModelContextProtocol.Server;

namespace BetterFI.Mac.ExternalAccess;

/// <summary>用户打开控制授权后才注册这些工具。执行时 Swift 端再次核验权限和任务状态。</summary>
[McpServerToolType]
internal sealed class ControlTools(AppBridge bridge)
{
    /// <summary>使用当前配置启动任务，不接收文件路径、账号或脚本。</summary>
    [McpServerTool(Name = "start_bgi_task", ReadOnly = false)]
    [Description("启动 BetterFI 任务。enterGame 在原神未运行时启动游戏，仅用触屏点击进门和领取月卡，等待大世界的派蒙入口出现。登录或验证需用户自行操作。"
        + "仅执行一次，不改自动进入偏好。accepted=true 仅表示已受理，请轮询 get_bgi_runtime_status 的 gameEntryState，避免重复启动。"
        + "tcg 使用当前自动策略，AI 逐步出牌请直接用 get_bgi_tcg_board。自动策略需用户在进入大世界后手动开启游戏内手柄模式并进入七圣对局。realtime 恢复已开启的实时触发器。")]
    public async Task<CallToolResult> StartAsync([Description("enterGame、tcg 或 realtime")] string task,
        RequestContext<CallToolRequestParams> context, CancellationToken cancellationToken)
    {
        // SDK 绑定形参时可能忽略多余字段。核对原始参数，避免执行夹带路径或账号的请求。
        if (context.Params?.Arguments is not { Count: 1 } arguments || !arguments.ContainsKey(nameof(task)))
            return AppTools.Error("只接受 task 参数，请勿传入路径、账号或其他指令。");
        if (task is not ("enterGame" or "tcg" or "realtime"))
            return AppTools.Error("任务仅支持 enterGame、tcg 或 realtime。");
        return await AppTools.InvokeAsync(bridge, "start", cancellationToken, new { task });
    }

    /// <summary>请求停止当前任务。</summary>
    [McpServerTool(Name = "stop_bgi_task", ReadOnly = false)]
    [Description("停止 BetterFI 当前任务（包括 enterGame 自动进入游戏）或实时触发器。不会退出游戏或删除配置。")]
    public Task<CallToolResult> StopAsync(CancellationToken cancellationToken) =>
        AppTools.InvokeAsync(bridge, "stop", cancellationToken);

    /// <summary>明确指定目标值，避免重复调用时反向切换。</summary>
    [McpServerTool(Name = "set_bgi_trigger", ReadOnly = false, Idempotent = true)]
    [Description("修改并保存一个实时功能的开关，开启时可能向游戏发送输入。")]
    public Task<CallToolResult> SetTriggerAsync(
        [Description("autoPick、autoStory、quickTeleport、autoEat、mapMask 或 skillCooldown")] string trigger,
        [Description("true 开启，false 关闭")] bool enabled, CancellationToken cancellationToken) =>
        AppTools.InvokeAsync(bridge, "setTrigger", cancellationToken, new { trigger, enabled });
}
