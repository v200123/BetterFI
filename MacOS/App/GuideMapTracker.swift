import CoreGraphics
import Foundation

/// 在地图触发器的采样节奏内更新视频小地图，窗口截图再慢也不会阻塞玩家画面的识别。
@MainActor
final class GuideMapTracker {
    /// 同时最多一个窗口截图请求，且只留最新一帧。
    private var task: Task<Void, Never>?
    /// 限制独立视频窗口的取样频率。
    private var nextSampleAt = ContinuousClock.now
    /// 帧绑定选区版本与采集时间，防止窗口切换或卡顿时使用旧图。
    private var sample: (image: CGImage, revision: UInt64, time: ContinuousClock.Instant)?

    /// 游戏退到后台、截图器切换或关闭功能时立即释放采样。
    func reset() {
        task?.cancel()
        task = nil
        sample = nil
        nextSampleAt = .now
    }

    /// 截图与玩家地图识别并行，异常后降低重试频率。
    func update(_ model: MapMaskModel) {
        let source = model.guideSource
        let now = ContinuousClock.now
        guard task == nil, now >= nextSampleAt else { return }
        let revision = source.revision
        nextSampleAt = now + .milliseconds(100)
        task = Task {
            defer { if !Task.isCancelled { task = nil } }
            guard !Task.isCancelled, model.enabled, model.guideEnabled, source.revision == revision else { return }
            do {
                let image = try await source.sample()
                guard !Task.isCancelled, model.guideEnabled, source.revision == revision else { return }
                sample = (image, revision, now)
            } catch {
                guard !Task.isCancelled, source.revision == revision else { return }
                sample = nil
                model.guideStatus = error.localizedDescription
                nextSampleAt = .now + .seconds(1)
            }
        }
    }

    /// 在同一帧的实际圆框内取玩家图。静止的游戏画面仍需和新的视频帧重新匹配。
    func offset(in frame: CGImage, area: CGRect, model: MapMaskModel, worker: MapRecognitionWorker) async throws -> CGPoint? {
        guard let current = sample, current.revision == model.guideSource.revision,
              ContinuousClock.now - current.time < .milliseconds(300) else { return nil }
        let pixels = CGRect(x: area.minX * CGFloat(frame.width), y: area.minY * CGFloat(frame.height),
                            width: area.width * CGFloat(frame.width), height: area.height * CGFloat(frame.height))
        guard let player = frame.cropping(to: pixels.integral) else { return nil }
        let result = try await worker.guideOffset(player: player, guide: current.image)
        guard sample != nil, model.guideEnabled, current.revision == model.guideSource.revision,
              ContinuousClock.now - current.time < .milliseconds(300) else { return nil }
        let status = result == nil ? "上次未能对齐，请检查选区、锁定方向以及两张小地图是否有共同地形。" : "上次已对齐，切回游戏后继续更新。"
        if model.guideStatus != status { model.guideStatus = status }
        return result
    }
}
