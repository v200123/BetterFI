import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 仅在内存中处理调用方提供的游戏画面，不负责获取窗口或保存文件。
enum ExternalGameScreenshot {
    /// 沿用开发者截图的 UID 保护，输出最长边不超过 1920 像素的 JPEG。
    nonisolated static func encode(_ image: CGImage, coverUID: Bool) throws -> Data {
        // 原始透明留边用于定位游戏内容。遮盖失败时直接报错，不回退到原图。
        let source = try coverUID ? DebugScreenshotFolder.coveringUID(image) : image
        let scale = min(1, 1920 / Double(max(source.width, source.height)))
        let width = max(1, Int((Double(source.width) * scale).rounded()))
        let height = max(1, Int((Double(source.height) * scale).rounded()))

        // 重新绘制为不透明 RGB，保留原始比例，小窗口不放大。
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw failure("无法调整游戏截图尺寸。")
        }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))

        // 编码完成后检查实际字节数，不返回超限或不完整的图片。
        let data = NSMutableData()
        guard let output = context.makeImage(),
              let encoder = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw failure("无法创建游戏截图编码器。")
        }
        CGImageDestinationAddImage(encoder, output, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(encoder) else { throw failure("游戏截图编码失败。") }
        guard data.length <= 4_000_000 else { throw failure("游戏截图超过 4 MB，请缩小游戏窗口后重试。") }
        return data as Data
    }

    /// 对外仅返回错误原因，不附带截图或路径。
    private nonisolated static func failure(_ message: String) -> NSError {
        NSError(domain: "BetterFI.ExternalGameScreenshot", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
