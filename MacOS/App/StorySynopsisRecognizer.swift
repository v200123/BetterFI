import Foundation
import Vision

/// 独立于选项识别队列运行，不让加载资料或台词 OCR 阻塞确认键。
actor StorySynopsisRecognizer {
    /// 打包目录可替换为离线测试夹具。
    private let directory: URL
    /// 与选项识别独立调度，系统默认设备异常时可重试。
    private let textRecognition = StoryTextRecognition()
    /// 仅保留当前风格，切换时重新建索引。
    private var loaded: (style: StorySynopsisOptions.Style, index: StorySynopsisIndex)?

    /// 读取本地文件，无需网络或模型服务。
    init(directory: URL) {
        self.directory = directory
    }

    /// 在游戏底部裁出姓名和台词。手柄的按键说明位于更高的位置，需提前截断。
    func read(_ image: CGImage, controller: Bool) throws -> [String] {
        try Task.checkCancellation()
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let bottom: CGFloat = controller ? 0.925 : 0.962
        let top = min(0.735 * height, max(0.60 * height, height - width * 0.16))
        let rect = CGRect(x: width * 0.09, y: top, width: width * 0.82, height: height * bottom - top)
        guard let crop = image.cropping(to: rect.integral) else { return [] }
        let observations = try textRecognition.read(crop, background: true)

        // Vision 坐标从左下角起算。把被强调颜色分割的同一行片段重新按横坐标拼起来。
        var rows: [[VNRecognizedTextObservation]] = []
        for item in observations {
            let box = item.boundingBox
            if let anchor = rows.last?.first?.boundingBox,
               abs(anchor.midY - box.midY) < max(box.height, anchor.height) * 0.48 {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }
        // 对话框上方可能还留有右侧的回复按钮，姓名或首行必须位于中间。
        let lines = rows.drop(while: { row in
            let span = row.reduce(CGRect.null) { $0.union($1.boundingBox) }
            return span.maxX < 0.40 || span.minX > 0.60
        }).map { row in
            row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                .compactMap { $0.topCandidates(1).first?.string }.joined()
        }
        return StorySynopsisIndex.dialogueTexts(lines)
    }

    /// 选择风格后才读取对应资料，切换失败时绝不回退到另一套简介。
    func match(_ texts: [String], style: StorySynopsisOptions.Style) throws -> String? {
        try Task.checkCancellation()
        if loaded?.style != style {
            loaded = (style, try StorySynopsisIndex(directory: directory, style: style))
        }
        try Task.checkCancellation()
        return loaded?.index.match(texts)
    }
}
