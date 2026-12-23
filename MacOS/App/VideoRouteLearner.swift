import CoreGraphics
import Foundation
import Observation

/// 一次本地路线学习会话。只使用用户选定的来源，不操作播放器或游戏。
@MainActor @Observable
final class VideoRouteLearner {
    /// 仅该面板持有的视频窗口选区，与实时跟随主播的选区分离。
    let window = GuideMapSource()
    /// 本地文件和窗口二选一；打开文件不要求录屏权限。
    private(set) var movie: VideoRouteMovie?
    /// 框选用静态预览，关闭面板后释放。
    private(set) var preview: CGImage?
    /// 视频文件中小地图的正方形像素区域。
    var area = CGRect.zero
    /// 预览的时间，拖动后刷新。
    var previewTime = 0.0
    /// 本地视频分析起止秒数。
    var start = 0.0
    /// 末尾时间不参与采样。
    var end = 0.0
    /// 导出名称可修改，窗口标题不会自动写进路线文件。
    var name = "视频路线"
    /// 本机采样目标频率，窗口实际取决于识别速度。
    var rate = 5
    /// 采样结果及分段轨迹。
    private(set) var trace = VideoRouteTrace()
    /// 当前选中查看的路段。
    var selected = 0
    /// 最新一帧的小地图预览。
    private(set) var tile: CGImage?
    /// 视频时间轴或窗口采集的实际进度。
    private(set) var elapsed = 0.0
    /// 解码预览和分析不得同时操作播放器。
    private(set) var loading = false
    /// 正在加载索引、采样或收尾。
    private(set) var running = false
    /// 仅显示统计和提示，不输出视频内容。
    var message = "选择本地视频或框选播放窗口，无需启动原神。"
    /// 只允许一条分析任务，关闭面板或提前结束时中断。
    @ObservationIgnored private var job: Task<Void, Never>?

    /// 所选来源和时间范围是否已准备好。
    var ready: Bool {
        guard !running, !loading else { return false }
        if let movie {
            return area.width >= 64 && start.isFinite && end.isFinite && start >= 0 && end > start && end <= movie.duration + 0.001
        }
        return window.isConfigured
    }

    /// 仅替换已成功解码的视频，取消或失败时保留原结果。
    func open(_ url: URL) async {
        guard !loading, !running else { return }
        loading = true
        defer { loading = false }
        do {
            let file = try await VideoRouteMovie(url: url)
            let first = try await file.image(at: 0)
            window.clear()
            movie = file
            preview = first
            previewTime = 0
            start = 0
            end = file.duration
            area = .zero
            name = String(url.deletingPathExtension().lastPathComponent.prefix(60))
            resetTrace()
            message = "拖动预览时间找到游戏画面，再沿小地图圆框对角拖动选区。"
        } catch { message = "打开失败 · " + error.localizedDescription }
    }

    /// 确认框选后才切换来源，取消选窗仍保留本地视频。
    func useWindow() {
        guard window.isConfigured, !running else { return }
        movie = nil
        preview = nil
        name = "视频路线"
        resetTrace()
        message = "建议先暂停视频，等提示可播放时再继续。请勿缩放或最小化窗口。"
    }

    /// 预览可跳过片头与广告，保持同一视频的选区。
    func seek() async {
        guard let movie, !loading, !running else { return }
        loading = true
        defer { loading = false }
        do { preview = try await movie.image(at: previewTime) }
        catch { message = "预览失败 · " + error.localizedDescription }
    }

    /// 新分析不复用上次的坐标或历史画面。
    private func resetTrace() {
        trace = VideoRouteTrace()
        selected = 0
        elapsed = 0
        tile = nil
    }

    /// 先加载本机地图索引，播放窗口不在预热期间取样。
    func begin() {
        guard ready else { return }
        resetTrace()
        running = true
        message = "正在加载本机提瓦特地图索引…"
        job = Task {
            let worker = MapRecognitionWorker(scene: .teyvat, method: "SIFT")
            var failure: String?
            do {
                try await worker.prepareMiniMapMask()
                try Task.checkCancellation()
                if let movie {
                    message = "正在本机分析选定时间段…"
                    try await readMovie(movie, worker: worker)
                } else {
                    message = "现在可以播放视频。播放结束后点「结束并整理」。"
                    try await readWindow(worker: worker)
                }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
            await worker.close()
            trace.finish()
            running = false
            job = nil
            let result = trace.segments.isEmpty
                ? "没有提取到连续移动。请检查圆框是否贴合、地图是否锁北，并选择有明显地形的移动片段。"
                : "已提取 \(trace.segments.count) 段。断点未连线，保存前请检查轨迹。"
            message = failure.map { "已中断 · \($0) " + result } ?? result
        }
    }

    /// 请求立即停止，保留此前已经确认的路段。
    func stop() {
        guard running else { return }
        message = "正在整理已定位的路段…"
        job?.cancel()
    }

    /// 逐帧按需解码，处理较慢时不会跳过本地视频的中间部分。
    private func readMovie(_ movie: VideoRouteMovie, worker: MapRecognitionWorker) async throws {
        var frame = 0
        while true {
            try Task.checkCancellation()
            let seconds = start + Double(frame) / Double(rate)
            guard seconds < end else { return }
            let crop = try await movie.image(at: seconds, area: area)
            try await consume(crop, time: seconds, worker: worker)
            frame += 1
        }
    }

    /// 实时模式在同一时间只处理一帧，不能及时识别时直接采集新画面。
    private func readWindow(worker: MapRecognitionWorker) async throws {
        let origin = ContinuousClock.now
        while !Task.isCancelled {
            let now = ContinuousClock.now
            let age = (now - origin).components
            let seconds = Double(age.seconds) + Double(age.attoseconds) / 1e18
            let crop = try await window.sample()
            try await consume(crop, time: seconds, worker: worker)
            try await Task.sleep(until: now + .seconds(1 / Double(rate)), clock: .continuous)
        }
    }

    /// 只给地图定位器传入小地图，朝向质量不作为坐标正确率。
    private func consume(_ crop: CGImage, time: Double, worker: MapRecognitionWorker) async throws {
        tile = crop
        let position = try await worker.locateVideoMap(crop, reset: trace.misses >= rate)
        try Task.checkCancellation()
        trace.append(position, at: time)
        elapsed = time
    }
}
