using System.ComponentModel;
using ModelContextProtocol.Protocol;
using ModelContextProtocol.Server;

namespace BetterFI.Mac.ExternalAccess;

/// <summary>截图授权独立于状态读取和任务控制，只通过 MCP 传输图像。</summary>
[McpServerToolType]
internal sealed class ScreenshotTools(AppBridge bridge)
{
    /// <summary>按需读取游戏窗口，不复用预览或调试截图。</summary>
    [McpServerTool(Name = "get_bgi_screenshot", ReadOnly = true)]
    [Description("立即读取一次原神游戏窗口，返回图片。可能包含游戏 UID 和聊天信息，请只在需要画面时调用。")]
    public Task<CallToolResult> ScreenshotAsync(CancellationToken cancellationToken) =>
        AppTools.InvokeAsync(bridge, "screenshot", cancellationToken);
}
