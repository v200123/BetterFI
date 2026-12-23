import CoreGraphics
import CryptoKit
import Foundation

/// 独立存储简介选项，升级时不改动手柄确认键、语音等待和邀约路线。
struct StorySynopsisOptions: Codable, Equatable, Sendable {
    /// 两种风格的段落编号不同，必须分别按台词建立索引。
    enum Style: String, Codable, CaseIterable, Sendable {
        case serious = "正经"
        case funny = "搞笑"

        /// BetterGI.Assets.Other 中的原版文件名。
        var filename: String { self == .serious ? "DialogueSynopsis.json" : "DialogueSynopsisFunny.json" }
    }

    /// 与原版的识别间隔、连续未命中次数一致。
    enum Performance: String, Codable, CaseIterable, Sendable {
        case low = "低"
        case medium = "中"
        case high = "高"

        /// 每次只允许一个文字识别请求。
        var interval: Duration {
            switch self {
            case .low: .milliseconds(800)
            case .medium: .milliseconds(500)
            case .high: .milliseconds(200)
            }
        }

        /// 快速跳过时较早放弃没有资料的对话。
        func limit(quick: Bool) -> Int {
            switch self {
            case .low: quick ? 10 : 20
            case .medium: quick ? 15 : 40
            case .high: quick ? 30 : 60
            }
        }
    }

    /// 默认关闭，避免首次升级后出现剧透。
    var enabled = false
    /// 当前选中的简介库。
    var style = Style.serious
    /// 后台识别的资源预算。
    var performance = Performance.medium
    /// 正常显示秒数。
    var duration = 60
    /// 离开对话五秒后，一次性从剩余时间减去的秒数。
    var shorten = 50
    /// 以游戏内容区域为基准的面板位置和样式。
    var appearance = Appearance()

    /// 颜色以 sRGB 数值保存，避免与系统的明暗主题绑定。
    struct Appearance: Codable, Equatable, Sendable {
        /// 位置与大小相对于游戏画面左上角，排除窗口标题栏和黑边。
        var left = 420.0 / 1920
        var top = 40.0 / 1080
        var width = 1080.0 / 1920
        var height = 360.0 / 1080
        /// 1080p 基准字号。
        var fontSize = 26.0
        /// 普通文本、关键词和背景的 RGB 分量。
        var text: UInt32 = 0xE6F0FF
        var accent: UInt32 = 0xE0C38C
        var background: UInt32 = 0x161B26
        /// 仅作用于面板背景。
        var opacity = 0.85

        /// 滑杆按可移动距离归一化，0 为最左，1 为最右。保存仍使用原有画面比例。
        var horizontalPosition: Double {
            get { width < 1 ? min(1, max(0, left / (1 - width))) : 0.5 }
            set { left = max(0, 1 - width) * min(1, max(0, newValue)) }
        }

        /// 从最上到最下的相对位置，铺满高度时无可用行程。
        var verticalPosition: Double {
            get { height < 1 ? min(1, max(0, top / (1 - height))) : 0.5 }
            set { top = max(0, 1 - height) * min(1, max(0, newValue)) }
        }

        /// 改变大小时保留对齐方式，避免拖到边缘后缩放出现跳动。
        mutating func resize(width newWidth: Double, height newHeight: Double) {
            let x = horizontalPosition, y = verticalPosition
            width = min(1, max(0.25, newWidth))
            height = min(1, max(0.15, newHeight))
            horizontalPosition = x
            verticalPosition = y
        }

        /// 从方框内拖动时保留抓取点。点击空白区域则把方框中心移到点击处。
        mutating func move(from start: CGPoint, to point: CGPoint, in size: CGSize) {
            guard size.width > 0, size.height > 0 else { return }
            let box = rect(in: size)
            let inside = box.contains(start)
            let offsetX = inside ? start.x - box.minX : box.width / 2
            let offsetY = inside ? start.y - box.minY : box.height / 2
            left = min(max(0, 1 - width), max(0, Double((point.x - offsetX) / size.width)))
            top = min(max(0, 1 - height), max(0, Double((point.y - offsetY) / size.height)))
        }

        /// 拖到边缘或改变面板尺寸时，保证简介仍在画面内。
        func rect(in size: CGSize) -> CGRect {
            let w = min(1, max(0.25, width)), h = min(1, max(0.15, height))
            let x = min(1 - w, max(0, left))
            let y = min(1 - h, max(0, top))
            return CGRect(x: CGFloat(x) * size.width, y: CGFloat(y) * size.height,
                          width: CGFloat(w) * size.width, height: CGFloat(h) * size.height)
        }
    }
}

/// 直接读取原版剧情库，保留精确匹配，避免用相似的句子猜剧情。
struct StorySynopsisIndex: Sendable {
    /// 一个章节包含一段简介和若干条台词指纹。
    private struct Entry: Decodable {
        /// 含关键词标记的原文。
        let summary: String
        /// 原版生成的 MD5 前 12 位。
        let hash: [String]
    }

    /// 同一段简介的多条台词共享字符串存储。
    private var summaries: [String: String] = [:]
    /// 供打包检查验证资料完整性。
    let entryCount: Int
    var hashCount: Int { summaries.count }

    /// 编号较小的章节优先，忽略没有内容的记录。
    init(directory: URL, style: StorySynopsisOptions.Style) throws {
        let data = try Data(contentsOf: directory.appendingPathComponent(style.filename), options: .mappedIfSafe)
        let entries = try JSONDecoder().decode([Int: Entry].self, from: data)
        entryCount = entries.count
        summaries.reserveCapacity(entries.values.reduce(0) { $0 + $1.hash.count })
        for id in entries.keys.sorted() {
            guard let entry = entries[id], !entry.summary.isEmpty else { continue }
            for key in entry.hash where summaries[key] == nil { summaries[key] = entry.summary }
        }
    }

    /// 与上游相同，仅保留基本汉字、ASCII 字母和数字，区分大小写。
    static func normalize(_ text: String) -> String {
        String(text.unicodeScalars.filter {
            switch $0.value {
            case 48...57, 65...90, 97...122, 0x4E00...0x9FFF: true
            default: false
            }
        })
    }

    /// MD5 仅用作本地资料的兼容查询键。
    static func key(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(normalize(text).utf8)).prefix(6)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// 原版把唯一回复作为旅人的台词，多选项按屏幕顺序拼接。漏识别时不降级为单选。
    static func replyText(_ options: [String]) -> String? {
        guard !options.isEmpty, options.allSatisfy({ !normalize($0).isEmpty }) else { return nil }
        return (options.count == 1 ? "旅人" : "") + options.joined()
    }

    /// 正文可能换行，部分人物在姓名下还有一行称谓。只在完整文本未命中时尝试去掉称谓。
    static func dialogueTexts(_ rows: [String]) -> [String] {
        let lines = rows.map(normalize).filter { !$0.isEmpty }
        guard let speaker = lines.first else { return [] }
        var candidates = [lines.joined()]
        if lines.count >= 3 { candidates.append(speaker + lines.dropFirst(2).joined()) }
        return candidates
    }

    /// 按已经归一化的候选台词顺序查询。
    func match(_ candidates: [String]) -> String? {
        for text in candidates where !text.isEmpty {
            if let result = summaries[Self.key(text)] { return result }
        }
        return nil
    }
}

/// 以单调时钟划分对话，确保短过场不重复展示，离开时只缩短一次。
struct StorySynopsisSession {
    /// 最近一次识别到对话标志的时间。
    private var lastTalk: ContinuousClock.Instant?
    /// 当前对话是否已经展示过。
    private var shown = false
    /// 上一次采样时间和采样次数。
    private var sampled: ContinuousClock.Instant?
    private var attempts = 0
    /// 仅保留最近十组候选，用于排除静止画面。
    private var recent: [[String]] = []
    /// 最晚隐藏时刻，由独立的显示定时器检查。
    private(set) var deadline: ContinuousClock.Instant?

    /// 是否允许提交台词或回复的识别结果。
    var acceptsMatch: Bool { lastTalk != nil && !shown && deadline == nil }

    /// 返回是否切断了旧对话，调用方应丢弃仍在识别中的旧帧。
    @discardableResult
    mutating func update(talking: Bool, now: ContinuousClock.Instant, options: StorySynopsisOptions) -> Bool {
        let ended = lastTalk.map { now - $0 >= .seconds(5) } ?? false
        if ended {
            lastTalk = nil
            shown = false
            sampled = nil
            attempts = 0
            recent.removeAll(keepingCapacity: true)
            deadline = deadline.map { $0 - .seconds(min(120, max(0, options.shorten))) }
        }
        if let deadline, now >= deadline { self.deadline = nil }
        if talking { lastTalk = now }
        return ended
    }

    /// 限制的是台词 OCR 次数，复用已有的回复文字不消耗此预算。
    mutating func takeSample(at now: ContinuousClock.Instant, performance: StorySynopsisOptions.Performance,
                             quick: Bool) -> Bool {
        guard acceptsMatch, attempts < performance.limit(quick: quick),
              sampled.map({ now - $0 >= performance.interval }) ?? true else { return false }
        sampled = now
        attempts += 1
        return true
    }

    /// 同一组台词只查一次。
    mutating func remember(_ texts: [String]) -> Bool {
        guard !texts.isEmpty, !recent.contains(texts) else { return false }
        recent.append(texts)
        if recent.count > 10 { recent.removeFirst() }
        return true
    }

    /// 同段对话中即使显示期已满，也不再次弹出。
    mutating func present(at now: ContinuousClock.Instant, options: StorySynopsisOptions) {
        shown = true
        deadline = now + .seconds(min(120, max(5, options.duration)))
    }
}
