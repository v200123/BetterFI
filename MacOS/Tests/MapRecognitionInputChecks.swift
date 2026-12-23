import CoreGraphics
import Foundation

/// 用离线像素图核对原版小地图取样范围，不连接游戏或识别进程。
@main
enum MapRecognitionInputChecks {
    /// 生成带有横纵位置标记的测试画面，能够识别上下颠倒或原点偏移。
    private static func frame(width: Int, height: Int) -> CGImage {
        let context = bitmap(width: width, height: height)
        for y in stride(from: 0, to: height, by: 13) {
            for x in stride(from: 0, to: min(width, 300), by: 17) {
                context.setFillColor(red: CGFloat(x % 97) / 97, green: CGFloat(y % 131) / 131, blue: 0.5, alpha: 1)
                context.fill(CGRect(x: x, y: y, width: 17, height: 13))
            }
        }
        return context.makeImage()!
    }

    /// 统一位图布局，排除裁剪图继承的每行字节数差异。
    private static func bitmap(width: Int, height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    }

    /// 独立复现 MapRecognitionStream.GetMiniMapRect 的尺寸上限与取整规则。
    private static func pixels(_ image: CGImage) -> Data {
        let scale = min(1, Double(image.width) / 1920)
        let side = Int((212 * scale).rounded(.toNearestOrEven))
        let rect = CGRect(x: Int((62 * scale).rounded(.toNearestOrEven)), y: Int((19 * scale).rounded(.toNearestOrEven)),
                          width: side, height: side)
        let context = bitmap(width: side, height: side)
        context.draw(image.cropping(to: rect)!, in: CGRect(x: 0, y: 0, width: side, height: side))
        return Data(bytes: context.data!, count: side * side * 4)
    }

    /// 覆盖非整数比例、宽屏、视频标准帧和需要全画面的命令。
    static func main() {
        typealias Command = MapRecognitionWorker.Command
        for (width, height) in [(854, 450), (1280, 720), (1365, 768), (1920, 1080), (2560, 1440), (3840, 2160)] {
            let image = frame(width: width, height: height)
            let original = pixels(image)
            for command in [Command.locate, .relocate, .heading] {
                let input = MapRecognitionWorker.mapInput(image, command: command)
                precondition(input.width == min(width, 1920) && input.height <= 250)
                precondition(pixels(input) == original, "小地图像素偏移：\\(width) × \\(height)")
            }
            for command in [Command.mapBounds, .interface, .quickTeleport, .mapMask, .mapMaskWithMiniMap,
                            .mapMaskWithHUD, .guideMapOffset, .combatTarget, .actionInterface, .fish, .fishingInterface] {
                precondition(MapRecognitionWorker.mapInput(image, command: command) === image)
            }
        }
        let movie = frame(width: 1920, height: 250)
        precondition(MapRecognitionWorker.mapInput(movie, command: .locate) === movie)
        print("小地图定位、重定位和朝向的像素范围一致，视频帧及全屏识别输入保持原样。")
    }
}
