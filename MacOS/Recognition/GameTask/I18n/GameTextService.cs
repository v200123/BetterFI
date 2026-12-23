using System.Text.Json;

namespace BetterFI.Mac.Recognition.GameTask.I18n;

/// <summary>独立识别进程的游戏文字表，无需加载 Windows 配置容器或 UI 资源。</summary>
internal sealed class GameTextService
{
    /// <summary>每个进程只读取一次随包发布的游戏文字。</summary>
    public static GameTextService Instance { get; } = new();

    /// <summary>按语言保存原始文本，缺少翻译时沿用简体中文。</summary>
    private readonly Dictionary<string, Dictionary<string, string>> _tables = [];

    /// <summary>加载与识别进程一起发布的内置语言。</summary>
    private GameTextService()
    {
        var folder = Path.Combine(AppContext.BaseDirectory, "GameTask", "I18n");
        foreach (var file in Directory.EnumerateFiles(folder, "*.json"))
            _tables[Path.GetFileNameWithoutExtension(file)] =
                JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllBytes(file))
                ?? throw new InvalidDataException("游戏文本表为空。");
    }

    /// <summary>仅使用语言表匹配游戏文字，禁止把未翻译的键名当作识别目标。</summary>
    public string Get(string key, string language) =>
        _tables.TryGetValue(language, out var table) && table.TryGetValue(key, out var text)
            ? text : _tables["zh-Hans"][key];
}
