import AppKit
import SwiftUI

/// 用固定的合成文本、JSON 和内存视图检查兑换码录入，不访问网络或剪贴板。
@main
@MainActor
struct RedeemCodeInputChecks {
    /// 监听、手动录入和外部候选各有自己的输入边界。
    static func main() throws {
        let first = "TEST1234ABCD"
        let other = "ABCD12345678"
        let mixed = "兑换码：\(first)，另一个为 \(other)！https://example.com/?c=ZZZZ1234ZZZZ \(first)"
        precondition(RedeemCodeParser.extract(mixed) == [first, other])
        precondition(RedeemCodeParser.extract("123456789012 _\(first) \(first)X GENSHINGIFT").isEmpty)
        precondition(RedeemCodeParser.extract("https://example.test/\(first) www.example.test/\(other)").isEmpty)
        precondition(RedeemCodeParser.parse(mixed) == [first, other])
        let manual = " \(first), \(other)  \(first.lowercased())\r\nGENSHINGIFT，ABC123\tabc123"
        precondition(RedeemCodeParser.parse(manual) == [first, other, "GENSHINGIFT", "ABC123"])
        precondition(RedeemCodeParser.parse("genshingift") == ["GENSHINGIFT"])
        precondition(RedeemCodeParser.parse("Here are some announcement notes from today.").isEmpty)
        precondition(RedeemCodeParser.parse("announcement\n123456789012\n一二三\nＡＢＣ１２３").isEmpty)
        precondition(RedeemCodeParser.parse("测试中文口令\n\(first)\n测试中文口令") == ["测试中文口令", first])
        precondition(RedeemCodeParser.extract("测试中文口令").isEmpty)
        precondition(RedeemCodeParser.parse("HTTPS://example.com/\(first)").isEmpty)
        precondition(RedeemCodeParser.parse("兑换码 \(other) 仅用于测试\nGENSHINGIFT") == [other, "GENSHINGIFT"])

        // 国服与国际服可各含同一个码，各服内部独立去重；附带说明不应混入待兑换项。
        let data = Data(#"""
        [
          {"title":"国服测试","valid":"长期","codes":["TEST1234ABCD","test1234abcd",null,"假的1234","https://example.test/ABCD12345678"]},
          {"Title":"[国际服]活动","Codes":["TEST1234ABCD"," GENSHINGIFT ","ABC123 X","012345678901"]},
          {"title":"国服口令","codes":["测试中文口令"],"valid":"2000-01-01"},
          null, {"title":"空白"}
        ]
        """#.utf8)
        let items = try RedeemCodeFeed.decode(data)
        precondition(items.filter { !$0.international }.map(\.code) == [first, "测试中文口令"])
        precondition(items.last?.expired == true && items.first?.expired == false)
        precondition(items.filter(\.international).map(\.code) == [first, "GENSHINGIFT"])
        precondition(items.first?.detail == "国服测试 · 长期")
        precondition((try? RedeemCodeFeed.decode(Data("{}".utf8))) == nil)

        // 不打开窗口，仅在内存中实例化并测量待嵌入的 SwiftUI 卡片。
        _ = NSApplication.shared
        for width: CGFloat in [440, 650] {
            let card = RedeemCodeInput(text: .constant(manual), international: width == 440)
            let view = NSHostingView(rootView: card.frame(width: width))
            let size = view.fittingSize
            precondition(size.width == width && (100...220).contains(size.height))
            print("RedeemCodeInput \(Int(size.width)) × \(Int(size.height))")
        }
        print("RedeemCodeInputChecks passed")
    }
}
