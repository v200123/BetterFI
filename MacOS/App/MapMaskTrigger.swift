import AppKit
import os

/// 独立识别任务只保留最新帧，地图求解不会阻塞拾取、剧情或快速传送。
@MainActor
final class MapMaskTrigger {
    private struct Result: Decodable, Sendable {
        enum Status: String, Decodable, Sendable {
            case disabled = "Disabled"
            case bigMap = "BigMap"
            case otherInterface = "OtherInterface"
            case mainHUDNotFound = "MainHudNotFound"
            case terrainNotFound = "TerrainNotFound"
            case located = "Located"
            case tracked = "Tracked"
            /// 只需圆框，无需世界坐标。
            case miniMapHUD = "MiniMapHud"
        }

        let map: MapScreenBounds?
        let mini: MapMaskProjection.MiniViewport?
        let status: Status
        let content: MapMaskProjection.MiniViewport.Area?
        /// 即使地下地形没有收录，仍可在实际 HUD 上绘制方位与主播。
        let hudArea: MapMaskProjection.MiniViewport.Area?

        /// 大地图控件出现时地形可能尚未定位，和小地图待重搜一样，静止帧仍需再次识别。
        var canReuseOnUnchangedImage: Bool { status != .terrainNotFound && (status != .bigMap || map != nil) }
    }

    private struct Frame {
        let image: CGImage
        let surfaceContent: CGRect?
        let displayedAt: ContinuousClock.Instant
        let repeated: Bool
        let app: NSRunningApplication
        let windowID: CGWindowID
        let windowSize: CGSize
        let generation: UInt64
        let isCurrent: @MainActor () -> Bool
    }

    private struct Recognition {
        /// 静止画面也需偶尔让辅助进程完成首次精修和回收全图索引。
        let computedAt = ContinuousClock.now
        let image: CGImage
        let command: MapRecognitionWorker.Command
        let result: Result
        let surfaceContent: CGRect?
        let recognizedArea: CGRect
        let capturedContent: CGRect
    }

    private enum MiniMapStatus: String {
        case noData = "点位数据尚未加载或未选中点位"
        case mainHUDNotFound = "派蒙模板未命中"
        case terrainNotFound = "主界面已识别，地形未定位"
        case otherInterface = "已离开小地图场景"
        case expired = "定位结果超龄"
        case captureChanged = "截图会话已失效"
        case noPoints = "已定位，视口内无可见点位"
        case visible = "已定位"
    }

    private let model: MapMaskModel
    private let overlay: MapMaskOverlay
    private let worker = MapRecognitionWorker(scene: .teyvat, method: "SIFT")
    /// 主播采样独立于点位数据与玩家地图索引。
    private let guide = GuideMapTracker()
    /// 导航和资源点共用提瓦特索引与定位结果，不重复截取游戏画面。
    private var needsPointLocation: Bool {
        model.navigation != nil || (model.enabled && model.miniMapEnabled && !model.points.isEmpty)
    }
    /// 无资源订阅时也允许导航单独运行。
    private var hasContent: Bool { overlay.allowsDisplay && model.hasMapContent }
    /// 关闭显示时不再读取其他应用的窗口。
    private var tracksGuide: Bool { overlay.allowsDisplay && model.enabled && model.guideEnabled && model.guideSource.isConfigured }
    private let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "MapMask")
    private var nextSampleAt = ContinuousClock.now
    private var pending: Frame?
    private var task: Task<Void, Never>?
    private var lastError: String?
    private var lastRecognition: Recognition?
    private var lastMiniMapStatus: MiniMapStatus?
    private var lastMiniMapFixAt: ContinuousClock.Instant?
    private var reportedTerrainTracking = false
    private var preparedMiniMap = false
    /// 捕获流会与其他功能共享，单独记录本轮是否已经启动地图进程。
    private var workerActive = false
    /// 连续无法定位时放慢复查，短时漏帧仍按跟踪频率重试。
    private var consecutiveMisses = 0
    private var streamGeneration: UInt64?
    private var latestFrame: Frame?
    private var generation: UInt64 = 0

    init(model: MapMaskModel, overlay: MapMaskOverlay) {
        self.model = model
        self.overlay = overlay
    }

    func submit(_ image: CGImage, surfaceContent: CGRect?, at displayedAt: ContinuousClock.Instant, repeated: Bool,
                streamGeneration: UInt64?, app: NSRunningApplication, windowID: CGWindowID, windowSize: CGSize,
                isCurrent: @escaping @MainActor () -> Bool) {
        guard hasContent else { return }
        if self.streamGeneration != streamGeneration {
            reset(captureChanged: true)
            self.streamGeneration = streamGeneration
        }
        if !repeated { overlay.noteNewFrame() }
        let now = ContinuousClock.now
        let frame = Frame(image: image, surfaceContent: surfaceContent, displayedAt: displayedAt, repeated: repeated,
                          app: app, windowID: windowID, windowSize: windowSize, generation: generation, isCurrent: isCurrent)
        latestFrame = frame
        guard now - displayedAt < .milliseconds(650) else { return }
        // 有一帧已经排队时，后续画面替换它，但不额外增加一次识别。
        if pending != nil {
            pending = frame
            return
        }
        guard now >= nextSampleAt else { return }
        if preparedMiniMap || !needsPointLocation {
            // 单帧丢失时维持跟踪频率，让下一帧在浮窗过期前有机会恢复定位。
            let tracking = lastMiniMapFixAt.map { now - $0 < .milliseconds(400) } ?? false
            let retrying = lastRecognition?.result.status == .terrainNotFound
            let interval = MapMaskCadence.interval(lowLoad: model.lowLoad, tracking: tracking || retrying,
                navigating: model.navigation != nil || tracksGuide, misses: consecutiveMisses)
            nextSampleAt = now + interval
        }
        pending = frame
        startIfNeeded()
    }

    func reset(captureChanged: Bool = false) {
        // 切换捕获流时使旧帧失效，仍让子进程完成首次特征加载。
        if captureChanged, model.miniMapEnabled, let latestFrame {
            reportMiniMap(.captureChanged, image: latestFrame.image)
        }
        generation &+= 1
        guide.reset()
        pending = nil
        latestFrame = nil
        streamGeneration = nil
        overlay.hide()
        lastRecognition = nil
        lastMiniMapStatus = nil
        lastMiniMapFixAt = nil
        consecutiveMisses = 0
        reportedTerrainTracking = false
        nextSampleAt = .now
    }

    func close() async {
        reset()
        task?.cancel()
        await task?.value
        await worker.close()
        preparedMiniMap = false
        workerActive = false
    }

    /// 仅由取帧循环在不再递交画面时调用，避免关闭正在复用的进程。
    func releaseIfNeeded() async {
        if workerActive || task != nil { await close() }
    }

    private func startIfNeeded() {
        guard task == nil, pending != nil else { return }
        task = Task {
            while !Task.isCancelled, let frame = pending {
                pending = nil
                do {
                    guard hasContent, frame.generation == generation, frame.isCurrent() else { continue }
                    // 切回仅方位或仅大地图时释放提瓦特小地图索引。
                    if preparedMiniMap && !needsPointLocation {
                        await worker.close()
                        preparedMiniMap = false
                        lastRecognition = nil
                        try Task.checkCancellation()
                    }
                    workerActive = true
                    if needsPointLocation, !preparedMiniMap {
                        // 预热时 submit 持续替换待处理帧。等索引就绪后，从最新画面开始识别。
                        try await worker.prepareMiniMapMask()
                        preparedMiniMap = true
                        lastError = nil
                        nextSampleAt = .now
                        pending = pending ?? frame
                        continue
                    }
                    try await process(frame)
                    lastError = nil
                } catch {
                    guard !Task.isCancelled else { break }
                    preparedMiniMap = false
                    guard frame.generation == generation else { continue }
                    if frame.isCurrent() {
                        overlay.missedRecognition()
                        recordStatus("地图识别暂时失败。")
                    }
                    if lastError != error.localizedDescription {
                        lastError = error.localizedDescription
                        logger.error("\(error.localizedDescription, privacy: .public)")
                    }
                    nextSampleAt = .now + .seconds(1)
                    pending = nil
                }
            }
            task = nil
            startIfNeeded()
        }
    }

    private func process(_ frame: Frame) async throws {
        guard frame.generation == generation, frame.isCurrent() else { return }
        guard ContinuousClock.now - frame.displayedAt < .milliseconds(650) else { return }
        guard hasContent else {
            guide.reset()
            overlay.hide()
            if model.miniMapEnabled { reportMiniMap(.noData, image: frame.image) }
            return
        }
        let command: MapRecognitionWorker.Command = needsPointLocation ? (model.lowLoad ? .mapMaskEconomy : .mapMaskWithMiniMap)
            : (model.needsMiniMapHUD ? .mapMaskWithHUD : .mapMask)
        let recognition: Recognition
        if let cached = lastRecognition, cached.image === frame.image, cached.command == command,
           cached.surfaceContent == frame.surfaceContent, cached.result.canReuseOnUnchangedImage,
           command != .mapMaskEconomy || cached.result.mini == nil || ContinuousClock.now - cached.computedAt < .seconds(2) {
            recognition = cached
        } else {
            recognition = try await recognize(frame, command: command)
        }
        try Task.checkCancellation()
        guard frame.generation == generation else { return }
        guard frame.isCurrent() else {
            if model.miniMapEnabled { reportMiniMap(.captureChanged, image: frame.image) }
            return
        }
        // 大地图和菜单不采集主播画面。先把上一次取样送去对齐，同时请求下一帧。
        let gameArea = recognition.result.content?.inContent(recognition.recognizedArea) ?? recognition.recognizedArea
        let hudArea = recognition.result.hudArea?.inContent(gameArea)
        var guideOffset: CGPoint?
        if tracksGuide, let hudArea {
            guide.update(model)
            guideOffset = try await guide.offset(in: frame.image, area: hudArea, model: model, worker: worker)
            guard frame.generation == generation, frame.isCurrent() else { return }
        } else {
            guide.reset()
        }
        guard hasContent,
              let window = PlayCoverGame.windowBounds(frame.windowID, processID: frame.app.processIdentifier, requireOnscreen: true),
              window.size == frame.windowSize else {
            overlay.hide()
            return
        }
        // 特征首次加载可能超时。保留识别结果，供取帧器确认仍是同一张静止画面时复用。
        lastRecognition = recognition
        let now = ContinuousClock.now
        // 取帧器仍在重复同一张图时，识别结果对应的就是当前画面。大小地图都以最近一次确认计时。
        let confirmedAt: ContinuousClock.Instant?
        if let latestFrame, latestFrame.repeated, latestFrame.image === frame.image,
           latestFrame.surfaceContent == frame.surfaceContent, latestFrame.windowID == frame.windowID,
           latestFrame.windowSize == frame.windowSize, latestFrame.isCurrent() {
            confirmedAt = latestFrame.displayedAt
        } else {
            confirmedAt = nil
        }
        let age = now - (confirmedAt ?? frame.displayedAt)
        let missed = recognition.result.status == .terrainNotFound || recognition.result.status == .mainHUDNotFound
            || (hudArea != nil && age >= .milliseconds(200))
        consecutiveMisses = missed ? min(3, consecutiveMisses + 1) : 0
        if recognition.result.status == .bigMap || recognition.result.status == .otherInterface {
            if age < .milliseconds(800) { lastMiniMapFixAt = nil }
            if model.miniMapEnabled { reportMiniMap(.otherInterface, image: frame.image) }
        }
        if let map = recognition.result.map, age < .milliseconds(800) {
            let area = MapMaskProjection.windowArea(of: gameArea, capturedContent: recognition.capturedContent)
            let count = overlay.render(area: area, isMiniMap: false,
                                       app: frame.app, windowID: frame.windowID, windowBounds: window,
                                       isCurrent: frame.isCurrent, project: map.project)
            if model.points.isEmpty {
                recordStatus("已识别大地图。")
            } else {
                recordStatus(count > 0 ? "大地图已显示所选点位。" : "大地图已定位，视野内没有可显示的已选点位。")
            }
        } else if let hudArea, (model.enabled && model.needsMiniMapHUD) || (needsPointLocation && recognition.result.mini != nil) {
            // 移动时即使识别正确，延迟太久的结果也会偏离当前位置。
            guard age < .milliseconds(200) else {
                reportMiniMap(.expired, image: frame.image, age: age)
                recordStatus("小地图识别耗时过长，已跳过这一帧。")
                overlay.missedRecognition()
                // 子进程已记住这个位置，下一张新帧可用局部匹配复核。
                if !model.lowLoad || consecutiveMisses < 3 { nextSampleAt = .now }
                return
            }
            lastMiniMapFixAt = now
            let interval = MapMaskCadence.interval(lowLoad: model.lowLoad, tracking: true,
                navigating: model.navigation != nil || tracksGuide, misses: consecutiveMisses)
            nextSampleAt = min(nextSampleAt, now + interval)
            if recognition.result.status == .tracked, !reportedTerrainTracking {
                reportedTerrainTracking = true
                logger.notice("小地图特征短暂漏识，已由当前帧地形复核恢复。")
            }
            let area = MapMaskProjection.windowArea(of: hudArea, capturedContent: recognition.capturedContent)
            let mini = recognition.result.mini
            // 只有未过期的小地图可确认到达。浏览大地图和失焦不改变进度。
            if let mini, overlay.allowsDisplay, mini.project(x: mini.center.x, y: mini.center.y) != nil {
                model.navigation?.update(x: mini.center.x, y: mini.center.y, at: now)
            }
            let count = overlay.render(area: area, isMiniMap: true,
                                       app: frame.app, windowID: frame.windowID, windowBounds: window,
                                       stableFrame: confirmedAt != nil,
                                       projectAvailable: mini != nil, compass: model.enabled && model.compassEnabled, guideOffset: guideOffset,
                                       isCurrent: frame.isCurrent) { x, y in mini?.project(x: x, y: y) }
            if mini != nil {
                reportMiniMap(count == 0 ? .noPoints : .visible, image: frame.image, markers: count)
                if model.navigation != nil { recordStatus("小地图已定位，正在显示导航。") }
                else { recordStatus(count > 0 ? "小地图已显示所选点位。" : "小地图已定位，视野内没有可显示的已选点位。") }
            } else if recognition.result.status == .miniMapHUD {
                recordStatus(model.compassEnabled ? "已识别小地图并显示方位。" : "已识别小地图圆框。")
            }
        } else if recognition.result.status == .bigMap || recognition.result.status == .otherInterface {
            if age < .milliseconds(800) {
                overlay.hide()
                recordStatus(recognition.result.status == .bigMap ? "已识别大地图，尚未定位地形。" : "已进入其他界面，地图遮罩已收起。")
            }
        } else {
            overlay.missedRecognition()
            if recognition.result.status == .disabled { recordStatus("未识别到大地图。") }
        }
        // 点位定位失败时可能仍能绘制方位或主播。仅开方位时也要提示小地图识别失败。
        switch recognition.result.status {
        case .mainHUDNotFound:
            if model.miniMapEnabled { reportMiniMap(.mainHUDNotFound, image: frame.image) }
            recordStatus("未识别到小地图，请在大世界中保持小地图可见。")
        case .terrainNotFound:
            reportMiniMap(.terrainNotFound, image: frame.image)
            recordStatus("已识别小地图圆框，尚未定位地形。")
        default: break
        }
    }

    /// 只在状态变化时刷新设置页，不跟随点位数量波动，也不让切换窗口覆盖上次结果。
    private func recordStatus(_ message: String) {
        guard overlay.allowsDisplay, model.lastRecognitionStatus != message else { return }
        model.lastRecognitionStatus = message
    }

    /// 打开大地图时用同一帧原图补齐地形。持续浏览大地图时直接请求原图，避免重复识别。
    private func recognizeImage(_ image: CGImage, command: MapRecognitionWorker.Command) async throws -> Result {
        if command == .mapMaskEconomy, lastRecognition?.result.status != .bigMap,
           MapRecognitionWorker.supportsMaskStrips(image) {
            let preview = try await worker.recognize(Result.self, command: .mapMaskStrips, image: image)
            if preview.status != .bigMap { return preview }
            try Task.checkCancellation()
        }
        return try await worker.recognize(Result.self, command: command, image: image)
    }

    private func recognize(_ frame: Frame, command: MapRecognitionWorker.Command) async throws -> Recognition {
        let fullArea = MapMaskProjection.fullArea
        let content = MapCaptureContent.cropWindowSurface(frame.image, reportedContent: frame.surfaceContent,
                                                         windowSize: frame.windowSize)
        var cropped: Recognition?
        if content.image !== frame.image {
            let result = try await recognizeImage(content.image, command: command)
            let recognition = Recognition(image: frame.image, command: command, result: result,
                                          surfaceContent: frame.surfaceContent,
                                          recognizedArea: content.rectangle, capturedContent: content.rectangle)
            if result.map != nil || result.mini != nil || result.status == .miniMapHUD || frame.generation != generation || !frame.isCurrent() {
                return recognition
            }
            cropped = recognition
        }
        // 整帧可以补回被元数据裁掉的 HUD。把识别结果及留边一起换算到实际窗口。
        let full = try await recognizeImage(frame.image, command: command)
        if full.status == .mainHUDNotFound, let cropped { return cropped }
        return Recognition(image: frame.image, command: command, result: full,
                           surfaceContent: frame.surfaceContent,
                           recognizedArea: fullArea, capturedContent: content.rectangle)
    }

    private func reportMiniMap(_ status: MiniMapStatus, image: CGImage, age: Duration? = nil, markers: Int? = nil) {
        guard lastMiniMapStatus != status else { return }
        lastMiniMapStatus = status
        if let markers, markers > 0 {
            logger.notice("小地图已定位，绘制 \(markers) 个标记。")
        } else if let age {
            let milliseconds = age.components.seconds * 1_000 + age.components.attoseconds / 1_000_000_000_000_000
            logger.notice("小地图定位结果超龄，帧龄 \(milliseconds) ms。")
        } else {
            logger.notice("小地图\(status.rawValue, privacy: .public)，窗口帧 \(image.width) × \(image.height)。")
        }
    }
}
