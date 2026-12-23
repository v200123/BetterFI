import AppKit

/// 手动截图只使用用户连接的原神窗口。奖励调试复用实时帧，不向游戏输入按键。
@MainActor
final class DebugScreenshotCapture {
    /// 手动保存和奖励识别各自只接受一个在途任务，避免连续按键堆积游戏帧。
    private var manual: Task<Void, Never>?
    /// 后台识别完成前丢弃额外的帧。
    private var reward: Task<Void, Never>?
    /// 奖励识别独立节流，避免占用剧情或拾取的逐帧预算。
    private var nextCheck = ContinuousClock.now
    /// 只为新出现的奖励页保存调试条。
    private var tracker = DebugRewardTracker()

    /// 关闭、切换窗口或修改遮盖设置时丢弃在途图片。
    func cancel() {
        manual?.cancel()
        reward?.cancel()
        tracker = DebugRewardTracker()
    }

    /// 每次按下快捷键时按窗口 ID 重新获取原始像素尺寸，禁止回退到屏幕或其他同名窗口。
    func capture(window: PlayCoverGame.WindowTarget, app: NSRunningApplication, settings: DebugScreenshotSettings,
                 report: @escaping (String) -> Void) {
        guard manual == nil, window.isGame, window.processID == app.processIdentifier,
              PlayCoverGame.isForeground(app) else { return }
        guard CGPreflightScreenCaptureAccess() else { report("未保存截图，请检查 BetterFI 的屏幕录制权限。"); return }
        manual = Task {
            defer { manual = nil }
            do {
                guard let source = try await PlayCoverGame.findWindow(processID: window.processID, windowID: window.id),
                      source.target.isGame, PlayCoverGame.isForeground(app), !Task.isCancelled else { return }
                let image = try await source.screenshot()
                guard !Task.isCancelled, PlayCoverGame.isForeground(app),
                      PlayCoverGame.windowBounds(window.id, processID: window.processID, requireOnscreen: true) != nil else { return }
                // 遮盖与目录都使用按下快捷键时的快照，切换路径不会把在途截图送到新目录。
                let file = try await DebugScreenshotFolder.game.save(image, coverUID: settings[.coverUID],
                                                                    custom: settings.customDirectories[.game])
                report("游戏截图已保存 · \(file.lastPathComponent)")
            } catch {
                if !Task.isCancelled { report("截图保存失败 · \(error.localizedDescription)") }
            }
        }
    }

    /// 使用原有的游戏识别帧，仅把卡片标注区域写入奖励目录。
    func inspect(_ image: CGImage, directory: URL?, valid: @escaping @MainActor () -> Bool,
                 report: @escaping (String) -> Void) {
        let now = ContinuousClock.now
        guard reward == nil, now >= nextCheck, valid() else { return }
        nextCheck = now + .milliseconds(800)
        reward = Task(priority: .utility) {
            defer { reward = nil }
            let band = await Self.recognize(image)
            guard !Task.isCancelled, valid(),
                  tracker.shouldSave(found: band != nil, at: .now), let band else { return }
            do {
                let file = try await DebugScreenshotFolder.reward.save(band, coverUID: false, custom: directory)
                report("已保存奖励卡片标注 · \(file.lastPathComponent)")
            } catch {
                if !Task.isCancelled { report("奖励截图保存失败 · \(error.localizedDescription)") }
            }
        }
    }

    /// 在后台裁去透明边框，避免主线程等待模板和文字识别。
    private nonisolated static func recognize(_ image: CGImage) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return DebugRewardRecognition.annotatedBand(in: MapCaptureContent.crop(image).image)
    }
}
