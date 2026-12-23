import CoreGraphics
import Foundation

/// 单局自动策略与 MCP 观察共用同一份帧格式，识别前不遮挡右下角的操作提示。
enum TcgFrame {
    /// 只发送当前原神窗口的 BGRA 数据，不保存截图。
    nonisolated static func pack(_ image: CGImage) throws -> Data {
        let scale = min(1.0, 1080.0 / Double(image.height))
        let w = Int((Double(image.width) * scale).rounded())
        let h = Int((Double(image.height) * scale).rounded())
        guard (800...3888).contains(w), (450...1080).contains(h) else {
            throw PlayCoverGame.failure("请保持原神为完整横屏窗口。")
        }
        var bytes = Data(count: 8 + w * h * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            buffer.storeBytes(of: UInt32(w).littleEndian, toByteOffset: 0, as: UInt32.self)
            buffer.storeBytes(of: UInt32(h).littleEndian, toByteOffset: 4, as: UInt32.self)
            guard let context = CGContext(data: buffer.baseAddress?.advanced(by: 8), width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { throw PlayCoverGame.failure("无法读取七圣画面。") }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return bytes
    }
}
