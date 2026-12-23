using System.Text.Json;

namespace BetterFI.Mac.ExternalAccess;

/// <summary>部分服务会以 HTTP 200 返回业务拒绝。检查约定状态字段，避免把拒收显示为发送成功。</summary>
internal sealed class NotificationResponseHandler(string channel, HttpMessageHandler inner) : DelegatingHandler(inner)
{
    /// <summary>仅校验已知协议，通用 Webhook 支持空响应和任意内容。</summary>
    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
    {
        var response = await base.SendAsync(request, ct);
        if (!response.IsSuccessStatusCode || channel is not ("DingDing" or "Workweixin" or "Bark" or "ServerChan" or "Telegram"))
            return response;
        try
        {
            using var document = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(ct));
            var root = document.RootElement;
            var accepted = channel switch
            {
                "Telegram" => root.GetProperty("ok").GetBoolean(),
                "DingDing" or "Workweixin" => root.GetProperty("errcode").GetInt32() == 0,
                "Bark" => root.GetProperty("code").GetInt32() == 200,
                _ => root.GetProperty("code").GetInt32() == 0
            };
            if (!accepted) throw new HttpRequestException();
            return response;
        }
        catch
        {
            response.Dispose();
            throw;
        }
    }
}
