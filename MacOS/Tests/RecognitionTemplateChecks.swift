import SwiftUI

/// 使用合成双色图片检查坐标、导出兼容性，以及配置冲突时的保护。
@main
@MainActor
struct RecognitionTemplateChecks {
    /// 上半部分红色、下半部分蓝色，用于确认裁剪方向。
    static func image() -> CGImage {
        let context = CGContext(data: nil, width: 640, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 200, width: 640, height: 200))
        return context.makeImage()!
    }

    /// 仅写入一次性目录，不打开真实窗口或接入游戏。
    static func main() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        var asset = RecognitionTemplateAsset(image: image(), name: "测试模板")
        precondition(asset.problem != nil)
        let half = CGSize(width: 320, height: 200)
        asset.selection = asset.rectangle(from: CGPoint(x: 60, y: 40), to: CGPoint(x: 2, y: 3), canvas: half)
        precondition(asset.selection == CGRect(x: 4, y: 6, width: 116, height: 74))
        precondition(asset.effectiveSearch == CGRect(x: 0, y: 0, width: 130, height: 90))
        precondition(asset.rectangle(from: .zero, to: CGPoint(x: 680, y: 480), canvas: half) == asset.bounds)
        precondition(asset.rectangle(from: .zero, to: CGPoint(x: 0, y: 50), canvas: half) == nil)
        asset.search = CGRect(x: 0, y: 0, width: 10, height: 20)
        precondition(asset.problem != nil)
        asset.search = CGRect(x: 0, y: 0, width: 200, height: 100)
        asset.threshold = 0.92
        for width: CGFloat in [720, 1140] {
            let host = NSHostingView(rootView: RecognitionTemplateView(asset: asset).frame(width: width, height: 560))
            precondition(host.fittingSize == CGSize(width: width, height: 560))
        }

        let output = try asset.export(to: folder)
        let json = output.appending(path: "Recognition.json")
        let data = try Data(contentsOf: json)
        let root = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let item = (root["objects"] as! [String: [String: Any]])["测试模板"]!
        precondition(root["version"] as? Int == 1 && item["type"] as? String == "TemplateMatch")
        precondition(item["template"] as? String == "测试模板.png" && item["threshold"] as? Double == 0.92)
        let reference = item["reference"] as! [String: Any]
        precondition(reference["size"] as? [Int] == [640, 400] && reference["bbox"] as? String == "rect(4, 6, 116, 74)")
        let search = item["search"] as! [String: Any]
        precondition(search["box"] as? String == "rect(0, 0, 200, 100)" && search["expand"] as? [Int] == [0, 0])
        let png = output.appending(path: "1920x1080/测试模板.png")
        let crop = NSBitmapImageRep(data: try Data(contentsOf: png))!
        let color = crop.colorAt(x: 4, y: 4)!.usingColorSpace(.deviceRGB)!
        precondition(crop.pixelsWide == 116 && crop.pixelsHigh == 74 && color.redComponent > color.blueComponent)

        asset.threshold = 0.6
        precondition((try? asset.export(to: folder)) == nil)
        let unchanged = try Data(contentsOf: json)
        precondition(data == unchanged)
        asset.name = "../bad"
        precondition(asset.problem != nil && (try? asset.export(to: folder)) == nil)
        print("模板编辑器离线检查通过，包含原图坐标、反向框选、搜索框、裁剪方向、PNG/JSON 导出、冲突保护及两种布局。")
    }
}
