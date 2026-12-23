import AVFoundation
import CoreGraphics
import Foundation

/// 本地视频的时间轴和解码器。不接收网络链接，不将帧写到磁盘。
@MainActor
final class VideoRouteMovie {
    /// 每次只解码请求的画面，预览与采样统一使用视频实际显示方向。
    private let generator: AVAssetImageGenerator
    /// 视频总时长，单位为秒。
    let duration: Double
    /// 生命周期覆盖整个学习会话的本机文件访问许可。
    private let scopedURL: URL?

    /// 打开一个本地影片并验证有效视频轨道。
    init(url: URL) async throws {
        guard url.isFileURL, ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased()) else {
            throw MapRouteError("请选择本地 MP4、MOV 或 M4V 视频。")
        }
        let granted = url.startAccessingSecurityScopedResource()
        do {
            let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
            let seconds = try await asset.load(.duration).seconds
            guard seconds.isFinite, seconds > 0, !(try await asset.loadTracks(withMediaType: .video)).isEmpty else {
                throw MapRouteError("没有可解码的视频轨道。")
            }
            duration = seconds
            generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.04, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.04, preferredTimescale: 600)
            scopedURL = granted ? url : nil
        } catch {
            if granted { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    deinit { scopedURL?.stopAccessingSecurityScopedResource() }

    /// 仅在预览时保留完整帧，学习时立刻裁剪选区。
    func image(at seconds: Double, area: CGRect? = nil) async throws -> CGImage {
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        // 在主线程提交单帧请求，回调仅返回帧或错误，不跨隔离域传递解码器。
        let frame: CGImage = try await withCheckedThrowingContinuation { continuation in
            generator.generateCGImageAsynchronously(for: time) { image, _, error in
                if let image { continuation.resume(returning: image) }
                else { continuation.resume(throwing: error ?? MapRouteError("无法解码视频帧。")) }
            }
        }
        try Task.checkCancellation()
        guard let area else { return frame }
        guard CGRect(x: 0, y: 0, width: frame.width, height: frame.height).contains(area),
              let crop = frame.cropping(to: area) else { throw MapRouteError("视频尺寸改变，请重新选择小地图。") }
        return crop
    }
}
