import CoreGraphics
import Foundation

/// 视频学习独占一个地图识别进程，不影响游戏的定位历史。
extension MapRecognitionWorker {
    /// 将选区缩放到定位器的标准小地图位置，只传输裁剪内容，周围填黑。
    func locateVideoMap(_ crop: CGImage, reset: Bool) async throws -> MapPlayerPosition? {
        // 与 MapRecognitionStream.GetMiniMapRect 的 1920 基准宽度、左 62、上 19、边长 212 对齐。
        guard let context = CGContext(data: nil, width: 1920, height: 250, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw MapRouteError("无法准备视频小地图。")
        }
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 62, y: 19, width: 212, height: 212))
        guard let frame = context.makeImage() else { throw MapRouteError("生成视频定位帧失败。") }
        return try await recognize(MapPlayerPosition?.self, command: reset ? .relocate : .locate, image: frame)
    }
}
