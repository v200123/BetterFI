using System.Collections.Concurrent;
using System.Text.Json;
using BetterGenshinImpact.Service.ExternalAccess;
using BetterGenshinImpact.Service.ExternalAccess.Logging;
using BetterGenshinImpact.Service.ExternalAccess.Models;
using Serilog.Events;

namespace BetterFI.Mac.ExternalAccess;

/// <summary>应用通过匿名管道提供一次性的启动参数，令牌不出现在命令行、环境变量或日志。</summary>
internal sealed record AccessOptions(
    int Port, bool HttpEnabled, bool WebSocketEnabled, bool McpEnabled, bool AllowControl,
    bool AllowScreenshot, string Token, int ProcessId, DateTimeOffset StartedAtUtc, string Version);

/// <summary>在主应用和协议层之间传递有编号的请求与响应。游戏操作只在主应用执行。</summary>
internal sealed class AppBridge(AccessOptions options, ExternalLogHub logs) : IBgiExternalCapabilityService
{
    /// <summary>允许多个客户端并发查询，不假定截图和普通查询按发送顺序返回。</summary>
    private readonly ConcurrentDictionary<long, TaskCompletionSource<JsonElement>> _pending = new();

    /// <summary>子进程内单调递增的消息序号。</summary>
    private long _sequence;

    /// <summary>返回 Swift 主进程的信息，重启服务不重置运行时间。</summary>
    public Task<BgiHealthDto> GetHealthAsync(CancellationToken cancellationToken) => Task.FromResult(new BgiHealthDto
    {
        Status = "healthy",
        InstanceRole = "Primary",
        ProcessId = options.ProcessId,
        StartedAtUtc = options.StartedAtUtc,
        UptimeSeconds = Math.Max(0, (long)(DateTimeOffset.UtcNow - options.StartedAtUtc).TotalSeconds)
    });

    /// <summary>报告应用包版本和对外 API 版本。</summary>
    public Task<BgiVersionDto> GetVersionAsync(CancellationToken cancellationToken) => Task.FromResult(new BgiVersionDto
    {
        Product = "BetterFI", Version = options.Version, ApiVersion = "v1"
    });

    /// <summary>仅读取本次服务启动后已有的有界快照。</summary>
    public IReadOnlyList<ExternalLogEvent> RecentLogs(int limit)
    {
        var subscription = logs.Subscribe(LogEventLevel.Verbose);
        try
        {
            return subscription.Snapshot.TakeLast(Math.Clamp(limit, 1, 200)).ToArray();
        }
        finally
        {
            logs.Unsubscribe(subscription.Id);
        }
    }

    /// <summary>标准输出专用于单行 JSON。取消或超时后丢弃迟到的响应，不自动重试控制指令。</summary>
    public async Task<JsonElement> RequestAsync(string method, CancellationToken cancellationToken, object? arguments = null)
    {
        cancellationToken.ThrowIfCancellationRequested();
        var id = Interlocked.Increment(ref _sequence);
        var completion = new TaskCompletionSource<JsonElement>(TaskCreationOptions.RunContinuationsAsynchronously);
        _pending[id] = completion;
        try
        {
            Console.WriteLine(JsonSerializer.Serialize(new { id, method, arguments }));
            return await completion.Task.WaitAsync(TimeSpan.FromSeconds(10), cancellationToken);
        }
        finally
        {
            _pending.TryRemove(id, out _);
        }
    }

    /// <summary>单读者分发日志和请求结果，父进程退出导致的 EOF 同时结束服务。</summary>
    public async Task ReadAsync(StreamReader input, CancellationToken cancellationToken)
    {
        try
        {
            while (await input.ReadLineAsync(cancellationToken) is { } line)
            {
                using var message = JsonDocument.Parse(line);
                var root = message.RootElement;
                if (root.TryGetProperty("log", out var log))
                {
                    logs.Publish(DateTimeOffset.UtcNow, LogEventLevel.Information, root.GetProperty("source").GetString(),
                        log.GetString() ?? "", null, "Primary");
                }
                else if (_pending.TryGetValue(root.GetProperty("id").GetInt64(), out var request))
                {
                    request.TrySetResult(root.GetProperty("result").Clone());
                }
            }
        }
        finally
        {
            foreach (var request in _pending.Values)
            {
                request.TrySetCanceled();
            }
        }
    }
}
