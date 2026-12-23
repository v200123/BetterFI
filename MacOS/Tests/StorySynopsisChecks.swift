import CoreGraphics
import Foundation

/// 用打包后的两套原版资料执行离线检查，不打开游戏或 BetterFI。
@main
struct StorySynopsisChecks {
    /// 验证台词、回答、称谓、配置和对话的时间边界。
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        typealias Index = StorySynopsisIndex
        precondition(Index.normalize("　派蒙—ABCd３12!☆\n") == "派蒙ABCd12")
        precondition(Index.key("派蒙 你还好吗？") == "33da066a7414")
        precondition(Index.key("甘雨你好，旅行者。") == "d493a486c65b")
        precondition(Index.replyText(["烤肉排"]) == "旅人烤肉排")
        precondition(Index.replyText(["第一条", "第二条"]) == "第一条第二条")
        precondition(Index.replyText(["第一条", "…"]) == nil)
        precondition(Index.replyText([]) == nil)
        var byStyle: [String] = []
        for style in StorySynopsisOptions.Style.allCases {
            let db = try Index(directory: directory, style: style)
            precondition(db.entryCount >= 10_000 && db.hashCount >= 60_000)
            let summary = db.match(Index.dialogueTexts(["派蒙", "你还好", "吗？"]))
            precondition(summary?.contains("德瑟布尔") == true)
            precondition(db.match(Index.dialogueTexts(["派蒙", "心向导", "你还好吗？"])) == summary)
            precondition(db.match(Index.dialogueTexts(["甘雨", "你好，旅行者。"])) != nil)
            precondition(db.match(Index.dialogueTexts(["香菱", "怎么了？"])) != nil)
            precondition(db.match(Index.dialogueTexts(["芙宁娜", "你是谁？"])) != nil)
            precondition(db.match([Index.replyText(["烤肉排"])!])?.contains("丽莎") == true)
            precondition(db.match(["完全没有收录的文本0000"]) == nil)
            byStyle.append(summary!)
            print("剧情简介 \(style.rawValue) · \(db.entryCount) 段 · \(db.hashCount) 条有效索引")
        }
        precondition(Set(byStyle).count == 2)
        var options = StorySynopsisOptions()
        precondition(!options.enabled && options.style == .serious && options.performance == .medium)
        let decoded = try JSONDecoder().decode(StorySynopsisOptions.self, from: JSONEncoder().encode(options))
        precondition(decoded == options)
        let size = CGSize(width: 1920, height: 1080)
        precondition(options.appearance.rect(in: size) == CGRect(x: 420, y: 40, width: 1080, height: 360))
        options.appearance.left = 2
        options.appearance.top = -1
        let edge = options.appearance.rect(in: size)
        precondition(edge.maxX == 1920 && edge.minY == 0)

        // 保留抓取点，预览移动 32 × 44 点应等比映射到 1080p 游戏画面。
        let preview = CGSize(width: 240, height: 135)
        var layout = StorySynopsisOptions.Appearance()
        layout.move(from: CGPoint(x: 100, y: 30), to: CGPoint(x: 132, y: 74), in: preview)
        let moved = layout.rect(in: size)
        precondition(abs(moved.minX - 676) < 0.01 && abs(moved.minY - 392) < 0.01)

        // 点击空白处、拖过边缘、拖动滑杆和缩放都应保持在画面内。
        let corner = CGPoint(x: 5, y: 130)
        layout.move(from: corner, to: corner, in: preview)
        let bottomLeft = layout.rect(in: size)
        precondition(bottomLeft.minX == 0 && abs(bottomLeft.maxY - size.height) < 0.01)
        layout.move(from: CGPoint(x: 40, y: 110), to: CGPoint(x: 400, y: -10), in: preview)
        precondition(layout.horizontalPosition == 1 && layout.verticalPosition == 0)
        layout.horizontalPosition = 0.5
        layout.verticalPosition = 0.75
        layout.resize(width: 0.4, height: 0.6)
        let resized = layout.rect(in: size)
        precondition(abs(resized.midX - 960) < 0.01 && abs(resized.minY - 324) < 0.01)
        options.appearance = layout
        let reloaded = try JSONDecoder().decode(StorySynopsisOptions.self, from: JSONEncoder().encode(options))
        precondition(reloaded.appearance.rect(in: size) == resized)
        layout.resize(width: 1, height: 1)
        layout.move(from: .zero, to: corner, in: preview)
        precondition(layout.rect(in: size) == CGRect(origin: .zero, size: size))
        precondition(layout.horizontalPosition.isFinite && layout.verticalPosition.isFinite)
        print("剧情简介拖动、点击定位、滑杆、尺寸和布局保存检查通过")

        let start = ContinuousClock.now
        for performance in StorySynopsisOptions.Performance.allCases {
            for quick in [true, false] {
                var session = StorySynopsisSession()
                precondition(!session.acceptsMatch)
                session.update(talking: true, now: start, options: options)
                var time = start
                for _ in 0..<performance.limit(quick: quick) {
                    session.update(talking: true, now: time, options: options)
                    precondition(session.takeSample(at: time, performance: performance, quick: quick))
                    precondition(!session.takeSample(at: time + .milliseconds(100), performance: performance, quick: quick))
                    time += performance.interval
                }
                precondition(!session.takeSample(at: time, performance: performance, quick: quick))
                precondition(session.acceptsMatch)
                precondition(session.remember(["台词"]) && !session.remember(["台词"]))
                for i in 0..<10 { precondition(session.remember([String(i)])) }
                precondition(session.remember(["台词"]))
            }
        }

        var session = StorySynopsisSession()
        session.update(talking: true, now: start, options: options)
        session.present(at: start, options: options)
        precondition(!session.acceptsMatch && session.deadline == start + .seconds(60))
        precondition(!session.update(talking: false, now: start + .seconds(4), options: options))
        precondition(session.update(talking: false, now: start + .seconds(5), options: options))
        session.update(talking: false, now: start + .seconds(6), options: options)
        precondition(session.deadline == start + .seconds(10))
        session.update(talking: true, now: start + .seconds(10), options: options)
        precondition(session.acceptsMatch)
        options.duration = 5
        session.present(at: start + .seconds(10), options: options)
        session.update(talking: true, now: start + .seconds(14), options: options)
        session.update(talking: true, now: start + .seconds(15), options: options)
        precondition(!session.acceptsMatch && session.deadline == nil)
        print("剧情简介台词、回复、风格、频率和显示时序检查通过")
    }
}
