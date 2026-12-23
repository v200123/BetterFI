using System.Text.Json.Serialization;
using BetterGenshinImpact.Service.Notification.Converter;
using BetterGenshinImpact.Service.Notification.Model.Enum;
using SixLabors.ImageSharp;
using SixLabors.ImageSharp.PixelFormats;

namespace BetterGenshinImpact.Service.Notification.Model;

/// <summary>与桌面版一致的通知载荷，发送由独立进程调度，无需 WPF 任务上下文。</summary>
public sealed class BaseNotificationData
{
    /// <summary>用于订阅的事件标识。</summary>
    public required string Event { get; init; }

    /// <summary>任务结果。</summary>
    [JsonConverter(typeof(JsonStringEnumConverter))]
    public NotificationEventResult Result { get; init; }

    /// <summary>事件发生时的本地时间。</summary>
    [JsonConverter(typeof(DateTimeJsonConverter))]
    public DateTime Timestamp { get; init; } = DateTime.Now;

    /// <summary>仅接收应用已遮挡 UID 的游戏截图。</summary>
    [JsonIgnore]
    public Image<Rgb24>? Screenshot { get; init; }

    /// <summary>显示给接收人的正文。</summary>
    public required string Message { get; init; }

    /// <summary>保留 Webhook 的附加数据字段。</summary>
    public object? Data { get; init; }
}
