import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 使用内存里的合成画面验证外部服务截图，无需游戏、窗口权限或图片文件。
@main
enum ExternalGameScreenshotChecks {
    /// 黑色游戏区域可带透明留边，以便检查遮盖位置是否跟随实际内容。
    private static func image(width: Int, height: Int, inset: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: inset, y: inset, width: width - inset * 2, height: height - inset * 2))
        return context.makeImage()!
    }

    /// 按左上角为原点读取一个灰度像素，允许 JPEG 边缘出现少量压缩误差。
    private static func brightness(_ image: CGImage, x: Int, y: Int) -> UInt8 {
        let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.data!.load(as: UInt8.self)
    }

    /// 横屏、竖屏、透明留边和小窗口均检查遮盖开关，第二次编码复用原图以验证原图不被修改。
    static func main() throws {
        for (width, height, inset, outWidth, outHeight) in [
            (3840, 2160, 120, 1920, 1080), (2560, 1600, 0, 1920, 1200),
            (1200, 2400, 0, 960, 1920), (1280, 720, 0, 1280, 720)
        ] {
            let input = image(width: width, height: height, inset: inset)
            let margin = inset * outWidth / width
            let x = outWidth - margin - 70, y = outHeight - margin - 15
            for cover in [true, false] {
                let data = try ExternalGameScreenshot.encode(input, coverUID: cover)
                precondition(!data.isEmpty && data.count <= 4_000_000)
                let source = CGImageSourceCreateWithData(data as CFData, nil)!
                precondition(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
                let output = CGImageSourceCreateImageAtIndex(source, 0, nil)!
                precondition(output.width == outWidth && output.height == outHeight)
                let uid = brightness(output, x: x, y: y)
                precondition(cover ? uid >= 245 : uid <= 10)
                precondition(brightness(output, x: x, y: margin + 15) <= 10)
                precondition(brightness(output, x: outWidth / 2, y: y) <= 10)
            }
        }
        print("外部游戏截图 JPEG 格式、尺寸、留边和 UID 遮盖检查通过。")
    }
}
