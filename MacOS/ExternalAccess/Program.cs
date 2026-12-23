using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using BetterGenshinImpact.Service.ExternalAccess;
using BetterGenshinImpact.Service.ExternalAccess.Logging;
using BetterGenshinImpact.Service.ExternalAccess.Mcp;
using ModelContextProtocol.AspNetCore;
using ModelContextProtocol.Server;

namespace BetterFI.Mac.ExternalAccess;

/// <summary>仅在 Swift 应用明确启用协议时运行的本机服务。</summary>
internal static class Program
{
    /// <summary>从管道读取配置，成功绑定后通知应用，应用关闭管道时释放端口。</summary>
    public static async Task<int> Main(string[] args)
    {
        // 通知只使用独立子进程的标准输入输出，不开放端口或经过 MCP。
        if (args is ["--notify"])
            return await NotificationWorker.RunAsync();

        using var input = new StreamReader(Console.OpenStandardInput());
        try
        {
            var options = JsonSerializer.Deserialize<AccessOptions>(await input.ReadLineAsync() ?? "", JsonSerializerOptions.Web);
            if (options is not { Port: >= 1024 and <= 65535, Token.Length: 43 } ||
                !(options.McpEnabled || options.HttpEnabled || options.WebSocketEnabled))
            {
                throw new InvalidDataException();
            }

            var logs = new ExternalLogHub();
            var bridge = new AppBridge(options, logs);
            await using var app = CreateHost(options, logs, bridge);
            await app.StartAsync();
            Console.WriteLine("""{"ready":true}""");
            try
            {
                await bridge.ReadAsync(input, app.Lifetime.ApplicationStopping);
            }
            catch (OperationCanceledException) when (app.Lifetime.ApplicationStopping.IsCancellationRequested)
            {
                // 收到应用终止信号。
            }
            finally
            {
                await app.StopAsync(TimeSpan.FromSeconds(1));
            }
            return 0;
        }
        catch (IOException)
        {
            Console.WriteLine("""{"error":"无法监听本机端口，请检查端口是否被占用。"}""");
        }
        catch (Exception)
        {
            // 不回显包含令牌的配置行或内部路径。
            Console.WriteLine("""{"error":"外部访问服务启动或通信失败。"}""");
        }
        return 1;
    }

    /// <summary>只绑定 IPv4 回环地址，按开关注册路由与工具。忽略外部配置文件和环境中的额外监听端点。</summary>
    private static WebApplication CreateHost(AccessOptions options, ExternalLogHub logs, AppBridge bridge)
    {
        var builder = WebApplication.CreateSlimBuilder(new WebApplicationOptions { ContentRootPath = AppContext.BaseDirectory });
        builder.Configuration.Sources.Clear();
        builder.Logging.ClearProviders();
        builder.WebHost.ConfigureKestrel(server =>
        {
            server.Listen(IPAddress.Loopback, options.Port);
            server.AddServerHeader = false;
            server.Limits.MaxRequestBodySize = 1024 * 1024;
            server.Limits.MaxConcurrentConnections = 64;
        });
        if (options.McpEnabled)
        {
            builder.Services.AddSingleton(bridge);
            builder.Services.AddSingleton<IBgiExternalCapabilityService>(bridge);
            var mcp = builder.Services.AddMcpServer(server =>
                {
                    server.ServerInfo = new() { Name = "BetterFI", Version = options.Version };
                })
                .WithHttpTransport(transport => transport.SessionMode = HttpServerSessionMode.Stateless)
                .WithTools<BgiMcpTools>()
                .WithTools<AppTools>();
            if (options.AllowControl) mcp.WithTools<ControlTools>();
            if (options.AllowScreenshot) mcp.WithTools<ScreenshotTools>();
            // 七圣求助和逐步出牌都会返回局面截图并可能触发游戏操作，必须同时拥有两项授权。
            if (options.AllowScreenshot && options.AllowControl) mcp.WithTools<TcgRecoveryTools>().WithTools<TcgStepTools>();
        }

        var app = builder.Build();
        app.UseRouting();
        app.UseLocalAuthentication(options);
        if (options.McpEnabled) app.MapMcp("/mcp");
        if (options.WebSocketEnabled)
        {
            app.UseWebSockets();
            app.MapGet("/ws/v1/logs", new ExternalLogWebSocketHandler(logs).HandleAsync);
        }
        if (options.HttpEnabled)
        {
            var api = app.MapGroup("/api/v1");
            api.MapGet("/health", bridge.GetHealthAsync);
            api.MapGet("/version", bridge.GetVersionAsync);
            api.MapGet("/logs", (int? limit) => bridge.RecentLogs(limit ?? 20));
            foreach (var method in new[] { "status", "tcg", "triggers", "map" })
            {
                api.MapGet("/" + method, (CancellationToken token) => bridge.RequestAsync(method, token));
            }
            if (options.AllowControl)
            {
                api.MapPost("/tasks/stop", async (CancellationToken token) =>
                {
                    var result = await bridge.RequestAsync("stop", token);
                    return Results.Json(result, statusCode: result.TryGetProperty("error", out _) ? 409 : 200);
                });
            }
        }
        return app;
    }

    /// <summary>限制 Host 和浏览器来源，所有已启用协议都在处理正文或升级连接前验证同一密钥。</summary>
    private static void UseLocalAuthentication(this WebApplication app, AccessOptions options)
    {
        var expected = Encoding.UTF8.GetBytes("Bearer " + options.Token);
        var hosts = new[] { $"127.0.0.1:{options.Port}", $"localhost:{options.Port}" };
        app.Use(async (context, next) =>
        {
            var request = context.Request;
            var host = request.Host.Value;
            context.Response.Headers.CacheControl = "no-store";
            if (!hosts.Contains(host, StringComparer.OrdinalIgnoreCase) ||
                (request.Headers.TryGetValue("Origin", out var origin) &&
                 !string.Equals(origin.ToString(), "http://" + host, StringComparison.OrdinalIgnoreCase)))
            {
                context.Response.StatusCode = StatusCodes.Status403Forbidden;
                return;
            }
            if (context.GetEndpoint() == null)
            {
                context.Response.StatusCode = StatusCodes.Status404NotFound;
                return;
            }
            if (!CryptographicOperations.FixedTimeEquals(expected, Encoding.UTF8.GetBytes(request.Headers.Authorization.ToString())))
            {
                context.Response.Headers.WWWAuthenticate = "Bearer";
                context.Response.StatusCode = StatusCodes.Status401Unauthorized;
                return;
            }
            try
            {
                await next(context);
            }
            catch (TimeoutException) when (!context.Response.HasStarted)
            {
                context.Response.StatusCode = StatusCodes.Status504GatewayTimeout;
            }
        });
    }
}
