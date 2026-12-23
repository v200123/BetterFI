global using AppWebProxy = System.Net.IWebProxy;
using Microsoft.Extensions.Logging.Abstractions;

namespace BetterGenshinImpact
{
    /// <summary>共享机器人代码的最小运行环境，不创建桌面窗口、不输出登录或收件人信息。</summary>
    internal static class App
    {
        /// <summary>使用系统网络设置，命名客户端之间不共享请求头。</summary>
        private static readonly ServiceProvider Services = new ServiceCollection().AddHttpClient().BuildServiceProvider();

        /// <summary>提供机器人绑定和会话轮询依赖的 HTTP 工厂。</summary>
        public static T? GetService<T>() where T : class => Services.GetService<T>();

        /// <summary>屏蔽第三方返回的可能带凭据的错误。</summary>
        public static ILogger<T> GetLogger<T>() => NullLogger<T>.Instance;
    }
}

namespace BetterGenshinImpact.Service.Notifier
{
    /// <summary>一个通知进程只处理一个微信账号，游标只经管道与钥匙串交换。</summary>
    internal static class WechatClawbotSessionStore
    {
        /// <summary>本次发送期间的上下文和增量游标。</summary>
        private static (string Token, string Cursor) _session;

        /// <summary>获取来自钥匙串的初始上下文。</summary>
        public static Task<(string Token, string Cursor)> LoadAsync(string botToken) => Task.FromResult(_session);

        /// <summary>暂存轮询后的最新状态，由主应用在发送完成后保存。</summary>
        public static Task SaveAsync(string botToken, string? contextToken, string? getUpdatesBuf)
        {
            _session = (contextToken ?? "", getUpdatesBuf ?? "");
            return Task.CompletedTask;
        }
    }
}
