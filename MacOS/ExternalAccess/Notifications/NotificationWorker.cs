using System.Net.WebSockets;
using System.Text.Json;
using System.Text.Json.Nodes;
using BetterGenshinImpact.Service.Notification;
using BetterGenshinImpact.Service.Notification.Model;
using BetterGenshinImpact.Service.Notification.Model.Enum;
using BetterGenshinImpact.Service.Notifier;
using BetterGenshinImpact.Service.Notifier.Exception;
using BetterGenshinImpact.Service.Notifier.Interface;
using SixLabors.ImageSharp;
using SixLabors.ImageSharp.PixelFormats;

namespace BetterFI.Mac.ExternalAccess;

/// <summary>一次只接收一个通道的一次操作。与外部访问服务共用可执行文件，互不共享端口或凭据。</summary>
internal static class NotificationWorker
{
    /// <summary>唯一允许输出的协议流，不转发共享通知器的控制台日志。</summary>
    private static readonly TextWriter Output = new StreamWriter(Console.OpenStandardOutput()) { AutoFlush = true };

    /// <summary>读取主进程的管道，超时或主进程退出时结束本次操作。</summary>
    public static async Task<int> RunAsync()
    {
        // 先保存原始输出流，再丢弃第三方的自由文本。
        Console.SetOut(TextWriter.Null);
        Console.SetError(TextWriter.Null);
        try
        {
            using var input = new StreamReader(Console.OpenStandardInput());
            var request = JsonNode.Parse(await input.ReadLineAsync() ?? "")!.AsObject();
            var action = request["action"]!.GetValue<string>();
            var channel = request["channel"]!.GetValue<string>();
            var fields = request["values"]!.AsObject();
            var settings = ReadSettings(fields);
            var lookup = channel == "Discord" && action is "guilds" or "channels" or "members";
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(action == "send" || lookup ? 25 : 420));
            var operation = lookup
                ? DiscordTargetsAsync(action, settings.DiscordBotToken, request["guild"]?.GetValue<string>(), timeout.Token)
                : action == "send"
                    ? SendAsync(channel, settings, request, fields, timeout.Token)
                    : BindAsync(channel, action, settings, timeout.Token);
            var disconnected = input.ReadLineAsync();
            if (await Task.WhenAny(operation, disconnected, Task.Delay(Timeout.Infinite, timeout.Token)) == disconnected)
                return 1;
            var values = await operation.WaitAsync(timeout.Token);
            if (lookup) Write(new { success = true, targets = values });
            else Write(new { success = true, values });
            return 0;
        }
        catch (OperationCanceledException) { Write(new { success = false, error = "操作超时，请检查网络或重新绑定。" }); }
        catch (WechatClawbotSessionExpiredException) { Write(new { success = false, error = "微信会话已过期，请重新扫码绑定。" }); }
        catch (Exception)
        {
            // 第三方异常可能包含完整 URL、令牌和响应正文。
            Write(new { success = false, error = "操作失败，请检查地址、凭据、接收人和网络连接。" });
        }
        return 1;
    }

    /// <summary>单行 JSON 传输验证码、变更后的会话或最终结果。</summary>
    private static void Write(object result) => Output.WriteLine(JsonSerializer.Serialize(result));

    /// <summary>表单统一使用字符串，转换为桌面通知器所需的类型。</summary>
    private static NotificationConfig ReadSettings(JsonObject values)
    {
        if (values["TelegramProxyEnabled"] is { } proxy)
            values["TelegramProxyEnabled"] = bool.Parse(proxy.GetValue<string>());
        var config = values.Deserialize<NotificationConfig>(JsonSerializerOptions.Web)!;
        foreach (var key in new[] { "Channels", "Users" })
        {
            if (values["Discord" + key] is not { } ids) continue;
            foreach (var id in ids.GetValue<string>().Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries).Distinct())
            {
                var type = key == "Channels" ? DiscordBotTargetTypes.Channel : DiscordBotTargetTypes.DirectMessage;
                config.DiscordBotTargets.Add(new DiscordBotTarget(type, id, id));
            }
        }
        return config;
    }

    /// <summary>构造本次事件，只有明确开启附图后才有图像字段。</summary>
    private static async Task<object?> SendAsync(string channel, NotificationConfig c, JsonObject request,
        JsonObject fields, CancellationToken ct)
    {
        var jpeg = request["screenshot"]?.GetValue<string>();
        using var screenshot = jpeg == null ? null : Image<Rgb24>.Decode(Convert.FromBase64String(jpeg));
        var data = new BaseNotificationData
        {
            Event = request["event"]!.GetValue<string>(),
            Message = channel == "Email"
                ? System.Net.WebUtility.HtmlEncode(request["message"]!.GetValue<string>())
                : request["message"]!.GetValue<string>(),
            Timestamp = DateTimeOffset.FromUnixTimeSeconds(request["timestamp"]!.GetValue<long>()).LocalDateTime,
            Result = request["success"]!.GetValue<bool>() ? NotificationEventResult.Success : NotificationEventResult.Fail,
            Screenshot = screenshot
        };

        if (channel == "WebSocket")
        {
            // 共享实现会吞掉连接错误。单次发送需让测试按钮反映真实的写入结果。
            using var socket = new ClientWebSocket();
            await socket.ConnectAsync(new Uri(c.WebSocketEndpoint), ct);
            var bytes = JsonSerializer.SerializeToUtf8Bytes(new
            {
                @event = data.Event, result = data.Result.ToString(),
                timestamp = data.Timestamp.ToString("yyyy-MM-dd HH:mm:ss"),
                screenshot = jpeg, message = data.Message, data = data.Data
            });
            await socket.SendAsync(bytes.AsMemory(), WebSocketMessageType.Text, true, ct);
            await socket.CloseOutputAsync(WebSocketCloseStatus.NormalClosure, "", ct);
            return null;
        }

        // 每个通道独立创建客户端，避免复用认证头或将请求体重定向到别的地址。
        var handler = new HttpClientHandler { AllowAutoRedirect = false };
        if (channel == "Telegram" && c.TelegramProxyEnabled) handler.Proxy = new System.Net.WebProxy(c.TelegramProxyUrl);
        using var http = new HttpClient(new NotificationResponseHandler(channel, handler)) { Timeout = TimeSpan.FromSeconds(20) };
        if (channel == "WechatClawbot")
            await WechatClawbotSessionStore.SaveAsync(c.WechatClawbotBotToken, fields["ContextToken"]?.GetValue<string>(), fields["Cursor"]?.GetValue<string>());
        var sender = Create(channel, http, c);
        using var disposable = sender as IDisposable;
        await sender.SendAsync(data);
        if (channel != "WechatClawbot") return null;
        var (token, cursor) = await WechatClawbotSessionStore.LoadAsync(c.WechatClawbotBotToken);
        return new { ContextToken = token, Cursor = cursor };
    }

    /// <summary>仅支持设置页列出的通道，沿用现有推送格式和认证逻辑。</summary>
    private static INotifier Create(string channel, HttpClient http, NotificationConfig c) => channel switch
    {
        "Webhook" => new WebhookNotifier(http, c),
        "Feishu" => new FeishuNotifier(http, c.FeishuWebhookUrl, c.FeishuAppId, c.FeishuAppSecret),
        "OneBot" => new OneBotNotifier(http, c.OneBotEndpoint, c.OneBotUserId, c.OneBotGroupId, c.OneBotToken),
        "Workweixin" => new WorkWeixinNotifier(http, c.WorkweixinWebhookUrl),
        "Email" => new EmailNotifier(c.SmtpServer, c.SmtpPort, c.SmtpUsername, c.SmtpPassword, c.FromEmail, c.FromName, c.ToEmail),
        "Bark" => new BarkNotifier(http, c.BarkDeviceKeys, c.BarkApiEndpoint, c.BarkGroup, c.BarkSound, c.BarkIcon,
            new BarkOptions { Level = c.BarkLevel, IsArchive = c.BarkIsArchive, Ciphertext = c.BarkCiphertext }),
        "DingDing" => new DingDingWebhook(http, c.DingdingWebhookUrl, c.DingDingSecret),
        "Telegram" => new TelegramNotifier(http, c.TelegramBotToken,
            c.TelegramChatId, c.TelegramApiBaseUrl, c.TelegramProxyUrl, c.TelegramProxyEnabled),
        "Xxtui" => new XxtuiNotifier(http, c.XxtuiApiKey, c.XxtuiFrom,
            c.XxtuiChannels.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
                .Select(Enum.Parse<XxtuiChannel>).ToArray()),
        "Discord" when DiscordNotificationModes.IsBot(c.DiscordNotificationMode) =>
            new DiscordBotNotifier(http, c.DiscordBotToken, c.DiscordBotTargets, c.DiscordBotMessageFormat, c.DiscordWebhookImageEncoder),
        "Discord" => new DiscordWebhookNotifier(http, c.DiscordWebhookUrl, c.DiscordWebhookUsername,
            c.DiscordWebhookAvatarUrl, c.DiscordWebhookImageEncoder),
        "ServerChan" => new ServerChanNotifier(http, c.ServerChanSendKey),
        "Meow" => new MeowNotifier(http, c.MeowNickname, c.MeowTitle),
        "Gotify" => new GotifyNotifier(http, c.GotifyUrl, c.GotifyAppToken, c.GotifyNotifyLevel),
        "QQ" => new QqNotifier(http, c.QqAppId, c.QqClientSecret, c.QqOpenId, c.QqGroupOpenId, c.QqMessageFormat),
        "WechatClawbot" => new WechatClawbotNotifier(http, c),
        _ => throw new InvalidDataException()
    };

    /// <summary>目标管理只在用户请求时读取清单，按权限分开获取频道和成员。</summary>
    private static async Task<object?> DiscordTargetsAsync(string action, string token, string? guild, CancellationToken ct)
    {
        using var http = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false });
        var api = new DiscordBotApiClient(http, token);
        if (action == "guilds")
            return (await api.GetGuildsAsync(ct)).ToDictionary(item => item.Id, item => item.Name);
        if (!ulong.TryParse(guild, out var id) || id == 0) throw new InvalidDataException();
        if (action == "channels")
            return (await api.GetGuildChannelsAsync(id.ToString(), ct)).Where(item => DiscordChannelTypes.CanSendMessage(item.Type))
                .ToDictionary(item => item.Id, item => item.Name);
        return (await api.GetGuildMembersAsync(id.ToString(), ct)).ToDictionary(item => item.Id, item => item.DisplayName);
    }

    /// <summary>只在用户点击绑定后建立机器人会话。验证完成前不覆盖现有配置。</summary>
    private static async Task<object?> BindAsync(string channel, string action, NotificationConfig c, CancellationToken ct)
    {
        void Code(string code) => Write(new { code });
        if (channel == "QQ" && action == "bindUser")
            return new { QqOpenId = await QqWebSocketHelper.BindAsync(c.QqAppId, c.QqClientSecret, Code, ct) };
        if (channel == "QQ" && action == "bindGroup")
            return new { QqGroupOpenId = await QqWebSocketHelper.BindGroupAsync(c.QqAppId, c.QqClientSecret, Code, _ => { }, ct) };
        if (channel != "WechatClawbot" || action != "bindWechat") throw new InvalidDataException();

        var login = await WechatClawbotHelper.LoginAsync(qr => Write(new { qr }), ct);
        var binding = await WechatClawbotHelper.BindAsync(login.BotToken, login.BaseUrl, login.UserId, Code, ct);
        return new
        {
            WechatClawbotBotToken = login.BotToken, WechatClawbotBaseUrl = login.BaseUrl,
            WechatClawbotToUserId = binding.ToUserId, binding.ContextToken, Cursor = binding.GetUpdatesBuf
        };
    }
}
