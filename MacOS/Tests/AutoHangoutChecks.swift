import Foundation

/// 与 App/AutoHangoutRoute.swift 单独编译，在仓库根目录运行，也可传入打包后的 hangout.json 路径。
@main
enum AutoHangoutChecks {
    /// 用独立于图像和手柄输入的选项验证分支规则，保留历史选择状态和屏幕纵坐标。
    private typealias Reply = (text: String, selected: Bool, top: Int)

    /// 返回目标文字，以便验证位置相同或选过的选项。
    private static func choose(_ replies: [Reply], _ keywords: [String]) -> String? {
        AutoHangoutRoute.choose(from: replies, keywords: keywords, text: \.text,
                                selected: \.selected, top: \.top)?.text
    }

    /// 读取原版数据并检查结局命中、排序及无匹配时的回退逻辑。
    static func main() throws {
        let path = CommandLine.arguments.dropFirst().first ?? "BetterGenshinImpact/GameTask/AutoSkip/Assets/hangout.json"
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let catalog = try JSONDecoder().decode([String: [String: [String]]].self, from: data)
        precondition(!catalog.isEmpty, "未加载邀约分支表")

        // 原版每条关键词都应在添加标点和换行后，仍然优先于未选过的无关回复。
        var count = 0
        for (character, endings) in catalog {
            for (ending, keywords) in endings {
                for keyword in keywords {
                    let label = "「\(keyword)」\n？"
                    precondition(choose([("无关选项", false, 300), (label, true, 520)], keywords) == label,
                                 "\(character) \(ending) 未命中 \(keyword)")
                    count += 1
                }
            }
        }
        precondition(count > 0, "邀约分支表中没有关键词")

        // 完全匹配高于长词部分匹配，长词高于短词，最后按纵坐标选靠上的回复。
        let rules = ["回来", "继续调 查！"]
        precondition(choose([("继续调查吧", false, 200), ("回，来", true, 400)], rules) == "回，来")
        precondition(choose([("快回来", false, 200), ("继续调查吧", true, 400)], rules) == "继续调查吧")
        precondition(choose([("快回来", false, 400), ("回来吧", true, 200)], rules) == "回来吧")

        // 无关键词或未命中时保持原顺序。全都选过时选第一条，空列表保持无操作。
        let replies: [Reply] = [("甲", true, 300), ("乙", false, 300), ("丙", false, 500)]
        precondition(choose(replies, []) == "乙")
        precondition(choose(replies, [" ！", "不存在"]) == "乙")
        precondition(choose([("甲", true, 300), ("乙", true, 300)], []) == "甲")
        precondition(choose([], ["甲"]) == nil)
        // 画面淡入中的文字碎片不能触发分支回退。合法短回复不受影响。
        precondition(AutoHangoutRoute.isReadable("好！"))
        precondition(!AutoHangoutRoute.isReadable("｜ 手"))
        precondition(!AutoHangoutRoute.isReadable(""))
        // 只有自动播放与确认时不能按跳过键。
        precondition(AutoHangoutRoute.hasSkipPrompt("Y 跳过  X 自动  A 确认"))
        precondition(AutoHangoutRoute.hasSkipPrompt("△ スキッ  □ オート再生停止"))
        precondition(AutoHangoutRoute.hasSkipPrompt("Skip"))
        precondition(!AutoHangoutRoute.hasSkipPrompt("X 自动  A 确认"))
        precondition(!AutoHangoutRoute.hasSkipPrompt("スキッ"))
        print("自动邀约的 \(count) 条关键词、匹配优先级和回退检查通过")
    }
}
