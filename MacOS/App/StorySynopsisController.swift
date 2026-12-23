import AppKit
import os

/// 连接自动剧情的有效帧与只读面板，所有输入仍由原有剧情状态机决定。
@MainActor
final class StorySynopsisController {
    /// 与自动剧情共用一份配置。
    private let settings: AutoStorySettings
    /// 关闭遮罩只取消简介查询，自动剧情仍可处理当前选项和按键。
    var allowsDisplay = true {
        didSet { if !allowsDisplay { reset() } }
    }
    /// 按需创建后台识别器，关闭功能后释放索引。
    private var recognizer: StorySynopsisRecognizer?
    /// 切换风格时丢弃旧结果。
    private var style: StorySynopsisOptions.Style?
    /// 当前对话的识别预算与展示状态。
    private var session = StorySynopsisSession()
    /// 只保留一个待识别画面和最近一组回复，避免截图在后台积压。
    private var work: Task<Void, Never>?
    private var pendingReply: String?
    /// 即使截图暂停也能按时隐藏面板。
    private var timer: Task<Void, Never>?
    /// 当前的原神窗口和去除黑边后的相对内容区域。
    private var game: NSRunningApplication?
    private var windowID: CGWindowID?
    private var content = CGRect.zero
    /// 面板仅在命中期间存在。
    private var panel: StorySynopsisOverlay?
    /// 只记录识别异常，不写入台词与用户的回复内容。
    private let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "StorySynopsis")

    /// 不启动额外的截图器或输入服务。
    init(settings: AutoStorySettings) {
        self.settings = settings
    }

    /// 只接收自动剧情已经验证过的游戏帧。
    func observe(_ frame: AutoStoryVision.Frame, app: NSRunningApplication, windowID: CGWindowID) {
        let options = settings.synopsis
        guard allowsDisplay, options.enabled, settings.enabled(.enabled) else {
            if style != nil { reset() }
            return
        }
        if style != options.style || self.windowID != windowID || game?.processIdentifier != app.processIdentifier {
            reset()
            guard let url = Bundle.main.resourceURL?.appending(path: "AutoStory/Synopsis") else { return }
            recognizer = StorySynopsisRecognizer(directory: url)
            style = options.style
            self.windowID = windowID
            game = app
        }
        content = frame.content
        let now = ContinuousClock.now
        let observation = frame.observation
        advance(talking: observation.talk, at: now)
        guard observation.talk, work == nil,
              session.takeSample(at: now, performance: options.performance, quick: settings.enabled(.quick)) else { return }
        start(image: frame.image, controller: observation.controllerTalk)
    }

    /// 回复已经由自动剧情排好序并进行过 OCR，直接复用，避免重复识别或等待。
    func responses(_ options: [String]) {
        guard session.acceptsMatch, let reply = StorySynopsisIndex.replyText(options) else { return }
        pendingReply = reply
        if work == nil { start() }
    }

    /// 优先查找当前帧台词，再处理识别期间送来的回复；结果越过会话边界时立即放弃。
    private func start(image: CGImage? = nil, controller: Bool = false) {
        guard let recognizer, let style else { return }
        work = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    self.work = nil
                    if self.pendingReply != nil, self.session.acceptsMatch { self.start() }
                }
            }
            do {
                let candidates: [String]
                if let image {
                    candidates = try await recognizer.read(image, controller: controller)
                } else if let reply = self.pendingReply {
                    self.pendingReply = nil
                    candidates = [StorySynopsisIndex.normalize(reply)]
                } else { return }
                guard !Task.isCancelled, self.session.acceptsMatch, self.session.remember(candidates),
                      let summary = try await recognizer.match(candidates, style: style),
                      !Task.isCancelled, let bounds = self.activeContent() else { return }
                let now = ContinuousClock.now
                self.advance(talking: false, at: now)
                guard self.session.acceptsMatch else { return }
                self.show(summary, in: bounds, at: now)
            } catch is CancellationError {
                return
            } catch {
                self.logger.error("剧情简介识别失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 确认游戏仍在前台、窗口可见、风格未改变，再换算游戏画面在桌面的位置。
    private func activeContent() -> CGRect? {
        guard allowsDisplay, settings.enabled(.enabled), settings.synopsis.enabled, settings.synopsis.style == style,
              let game, PlayCoverGame.isForeground(game), let windowID,
              let window = PlayCoverGame.windowBounds(windowID, processID: game.processIdentifier, requireOnscreen: true)
        else { return nil }
        return CGRect(x: window.minX + window.width * content.minX, y: window.minY + window.height * content.minY,
                      width: window.width * content.width, height: window.height * content.height)
    }

    /// 对话结束即撤销旧帧和回复，展示剩余时间由原版的缩短策略控制。
    private func advance(talking: Bool, at now: ContinuousClock.Instant) {
        if session.update(talking: talking, now: now, options: settings.synopsis) {
            work?.cancel()
            work = nil
            pendingReply = nil
        }
        if session.deadline == nil, panel != nil { hide() }
    }

    /// 非激活面板随窗口移动，最小化、切换程序和停用开关均立即收起。
    private func show(_ summary: String, in bounds: CGRect, at now: ContinuousClock.Instant) {
        pendingReply = nil
        session.present(at: now, options: settings.synopsis)
        panel = StorySynopsisOverlay(summary: summary, appearance: settings.synopsis.appearance, content: bounds)
        panel?.orderFrontRegardless()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self else { return }
                guard let bounds = self.activeContent() else { self.reset(); return }
                self.advance(talking: false, at: .now)
                self.panel?.position(in: bounds, appearance: self.settings.synopsis.appearance)
            }
        }
    }

    /// 释放面板与定时器，保留当前对话已显示的标记。
    private func hide() {
        timer?.cancel()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
    }

    /// 从自动剧情退出或更换窗口时，清理所有待处理工作。
    func reset() {
        hide()
        work?.cancel()
        work = nil
        pendingReply = nil
        game = nil
        windowID = nil
        recognizer = nil
        style = nil
        session = StorySynopsisSession()
    }
}
