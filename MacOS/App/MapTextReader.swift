import CoreGraphics
import Foundation
import Vision

/// 识别地图区域列表及传送面板文字，返回相对截图的位置。
actor MapTextReader {
    func find(_ names: [String], in image: CGImage, region: CGRect, exact: Bool = false) throws -> MapScreenPoint? {
        try Task.checkCancellation()
        let clipped = region.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isEmpty else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.regionOfInterest = clipped
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        let normalized = names.map(Self.normalize).filter { !$0.isEmpty }
        let matches = request.results?.compactMap { observation -> (MapScreenPoint, Bool, Float)? in
            guard let found = observation.topCandidates(1).first, found.confidence >= 0.45 else { return nil }
            let text = Self.normalize(found.string)
            let exactMatch = normalized.contains(text)
            guard exactMatch || (!exact && normalized.contains(where: { text.contains($0) })) else { return nil }
            let box = observation.boundingBox
            let center = CGPoint(x: clipped.minX + box.midX * clipped.width, y: clipped.minY + box.midY * clipped.height)
            return (MapScreenPoint(x: center.x, y: 1 - Double(center.y)),
                    exactMatch, found.confidence)
        }
        return matches?.max { left, right in
            if left.1 != right.1 { return right.1 }
            return left.2 < right.2
        }?.0
    }

    /// 依次核对候选图标旁的文字，跳过空白、箭头和无法识别的行。
    func firstTeleportLabel(in image: CGImage, regions: [CGRect]) throws -> (region: CGRect, text: String)? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = false
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        for region in regions {
            try Task.checkCancellation()
            let pixels = CGRect(x: region.minX * bounds.width, y: region.minY * bounds.height,
                                width: region.width * bounds.width, height: region.height * bounds.height)
                .integral.intersection(bounds)
            guard !pixels.isEmpty, let row = image.cropping(to: pixels) else { continue }
            try VNImageRequestHandler(cgImage: row, orientation: .up).perform([request])
            if let text = request.results?.compactMap({ $0.topCandidates(1).first })
                .first(where: { $0.confidence >= 0.45 && Self.normalize($0.string).count > 1 })?.string {
                return (region, text)
            }
        }
        return nil
    }

    /// 只读取指定槽位的文字，将候选交给角色表做精确匹配。
    func avatarNames(in image: CGImage, region: CGRect) throws -> [String] {
        try Task.checkCancellation()
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let pixels = region.applying(.init(scaleX: bounds.width, y: bounds.height)).integral.intersection(bounds)
        guard !pixels.isEmpty, let row = image.cropping(to: pixels) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: row, orientation: .up).perform([request])
        return (request.results ?? []).flatMap { $0.topCandidates(2) }
            .filter { $0.confidence >= 0.45 }.sorted { $0.confidence > $1.confidence }.map(\.string)
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }
}
