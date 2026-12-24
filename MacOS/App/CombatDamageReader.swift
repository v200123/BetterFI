import CoreGraphics
import Vision

/// 用原版伤害数字和元素反应规则筛选 Vision 识别结果，返回目标框。
actor CombatDamageReader {
    /// 剔除治疗数值后仍可用于识别敌人方向的反应文字。
    private static let reactions = [
        "免疫", "蒸发", "感电", "結晶", "结晶", "扩散", "绽放", "冻结", "超载", "融化", "燃烧", "超导", "激化",
        "immune", "vaporize", "electro-charged", "crystallize", "swirl", "bloom", "frozen", "overloaded",
        "melt", "burning", "superconduct", "aggravate", "spread"
    ]

    /// 将识别区域内的候选文字按高度和长度加权，取最接近加权中心的框。
    func find(in image: CGImage) throws -> CombatDetectionOverlay.Region? {
        try Task.checkCancellation()
        let scale = min(Double(image.width) / 1920, 1)
        let roi = CGRect(x: 450 * scale / Double(image.width), y: max(0, 1 - 900 * scale / Double(image.height)),
                         width: 1150 * scale / Double(image.width), height: 660 * scale / Double(image.height))
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !roi.isEmpty else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        request.regionOfInterest = roi
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        let candidates = (request.results ?? []).compactMap { observation -> (CGRect, Double)? in
            guard let hit = observation.topCandidates(1).first, hit.confidence >= 0.5 else { return nil }
            let text = hit.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let isReaction = Self.reactions.contains { text.localizedCaseInsensitiveContains($0) }
            let isDamage = !text.hasPrefix("+") && text.filter(\.isNumber).count >= 4
            guard isReaction || isDamage else { return nil }
            let box = observation.boundingBox
            let region = CGRect(x: roi.minX + box.minX * roi.width, y: 1 - roi.minY - box.maxY * roi.height,
                                width: box.width * roi.width, height: box.height * roi.height)
            return (region, region.height * region.height * Double(text.count))
        }
        let total = candidates.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return nil }
        let x = candidates.reduce(0) { $0 + $1.0.midX * $1.1 } / total
        let y = candidates.reduce(0) { $0 + $1.0.midY * $1.1 } / total
        let box = candidates.min {
            abs($0.0.midX - x) + abs($0.0.midY - y) < abs($1.0.midX - x) + abs($1.0.midY - y)
        }?.0
        return box.map { .init(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
    }
}
