import AppKit
import SwiftUI

/// 单独运行的系统 Vision 和面板绘制检查，无需录屏权限、游戏进程或主程序。
@main
struct StorySynopsisVisionChecks {
    /// 在内存中合成底部台词和手柄操作区，使用与截图相同的左上角坐标。
    @MainActor
    static func frame(width: Int, height: Int, controller: Bool) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.13, green: 0.16, blue: 0.21, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        // 角色名和正文以画面中心对齐，底部手柄说明不能参与摘要查询。
        func draw(_ text: String, y: CGFloat, size: CGFloat, color: NSColor) {
            let label = NSAttributedString(string: text, attributes: [
                .font: NSFont.boldSystemFont(ofSize: size * CGFloat(height) / 1080), .foregroundColor: color
            ])
            label.draw(at: CGPoint(x: (CGFloat(width) - label.size().width) / 2,
                                   y: (1 - y) * CGFloat(height) - label.size().height / 2))
        }
        draw("派蒙", y: 0.795, size: 34, color: .systemYellow)
        draw("你还好吗？", y: 0.852, size: 34, color: .white)
        if controller { draw("A 确认  B 返回", y: 0.96, size: 27, color: .white) }
        return context.makeImage()!
    }

    /// 同时检查风格切换、关键词和离屏布局。
    @MainActor
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let worker = StorySynopsisRecognizer(directory: directory)
        for (width, height, controller) in [(1920, 1080, false), (1858, 1080, true), (1280, 720, true)] {
            let image = frame(width: width, height: height, controller: controller)
            let candidates = try await worker.read(image, controller: controller)
            let serious = try await worker.match(candidates, style: .serious)
            let funny = try await worker.match(candidates, style: .funny)
            guard let serious, let funny, serious != funny, serious.contains("德瑟布尔") else {
                throw NSError(domain: "StorySynopsisVisionChecks", code: width, userInfo: [
                    NSLocalizedDescriptionKey: "示例未命中 \(width) × \(height) · \(candidates)"
                ])
            }
            print("Vision 离线识别 \(width) × \(height) · \(controller ? "手柄" : "键鼠") · 两种风格均命中")
        }
        let formatted = StorySynopsisCard.formatted("甲<b>关键词</b><i>乙</i>", accent: .yellow)
        precondition(String(formatted.characters) == "甲关键词乙" && formatted.runs.count == 3)
        let card = StorySynopsisCard(summary: "旅行者抵达<b>璃月港</b>。", appearance: .init(), scale: 1)
        let renderer = ImageRenderer(content: card.frame(width: 1080, height: 360))
        guard let image = renderer.cgImage, image.width == 1080, image.height == 360 else {
            throw NSError(domain: "StorySynopsisVisionChecks", code: 1)
        }
        print("剧情简介关键词及离屏绘制检查通过")
    }
}
