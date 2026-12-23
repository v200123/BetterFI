import CoreGraphics
import Foundation
import ImageIO

/// 使用隔离目录和合成色块验证开发者截图，不请求录屏或访问用户图片。
@main
struct DebugScreenshotChecks {
    /// 生成不同分辨率和透明留边的画面，用原始像素检查遮盖方向。
    static func image(width: Int, height: Int, padding: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: padding, y: padding, width: width - padding * 2, height: height - padding * 2))
        return context.makeImage()!
    }

    /// 读取左上原点 PNG 的指定像素亮度。
    static func sample(_ image: CGImage, x: Int, y: Int) -> UInt8 {
        let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.data!.load(as: UInt8.self)
    }

    /// 总开关默认关闭，打开后不自动记录奖励，关闭后保留两个子项。
    static func checkSettings() {
        let domain = "BetterFI.ScreenshotChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        var settings = DebugScreenshotSettings(defaults: defaults)
        precondition(!settings.enabled && settings[.coverUID] && !settings[.rewards])
        settings.set(.rewards, enabled: true, defaults: defaults)
        precondition(!settings.savesRewards)
        settings.set(.enabled, enabled: true, defaults: defaults)
        precondition(settings.savesRewards)
        settings.set(.coverUID, enabled: false, defaults: defaults)
        settings.set(.enabled, enabled: false, defaults: defaults)
        settings = DebugScreenshotSettings(defaults: defaults)
        precondition(!settings.savesRewards && settings[.rewards] && !settings[.coverUID])
    }

    /// 同一页面、瞬时漏帧、动画期间和下一次真实出现分别验证。
    static func checkTracker() {
        var tracker = DebugRewardTracker()
        let start = ContinuousClock.now
        precondition(tracker.shouldSave(found: true, at: start))
        precondition(!tracker.shouldSave(found: true, at: start + .seconds(6)))
        precondition(!tracker.shouldSave(found: false, at: start + .seconds(7)))
        precondition(!tracker.shouldSave(found: true, at: start + .seconds(8)))
        precondition(!tracker.shouldSave(found: false, at: start + .seconds(9)))
        precondition(!tracker.shouldSave(found: false, at: start + .seconds(10)))
        precondition(tracker.shouldSave(found: true, at: start + .seconds(11)))
    }

    /// 两类图片各自保存到选定目录，重载偏好、目录失效和恢复默认均不影响已存图片。
    static func checkDirectories(in root: URL) async throws {
        let domain = "BetterFI.ScreenshotDirectories." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let files = FileManager.default
        let game = root.appending(path: "原神 截图 100%", directoryHint: .isDirectory)
        let reward = root.appending(path: "奖励 调试 %20", directoryHint: .isDirectory)
        try files.createDirectory(at: game, withIntermediateDirectories: true)
        try files.createDirectory(at: reward, withIntermediateDirectories: true)
        var settings = DebugScreenshotSettings(defaults: defaults)
        let defaultGame = BetterFIPaths.applicationSupport.appending(path: "log/screenshot")
        let defaultReward = BetterFIPaths.applicationSupport.appending(path: "log/RewardRecognition")
        precondition(settings.location(for: .game).path == defaultGame.path)
        precondition(settings.location(for: .reward).path == defaultReward.path)

        // 选择目录不启用截图，路径中的空格、中文和百分号在重新加载后仍按文件名保留。
        try settings.setDirectory(game, for: .game, defaults: defaults)
        precondition(settings.location(for: .reward).path == defaultReward.path)
        try settings.setDirectory(reward, for: .reward, defaults: defaults)
        settings = DebugScreenshotSettings(defaults: defaults)
        precondition(!settings.enabled && !settings.savesRewards)
        precondition(settings.location(for: .game).path == game.path)
        precondition(settings.location(for: .reward).path == reward.path)
        let raw = image(width: 960, height: 540, padding: 0)
        let shot = try await DebugScreenshotFolder.game.save(raw, coverUID: true, in: root,
                                                            custom: settings.customDirectories[.game])
        let band = try await DebugScreenshotFolder.reward.save(raw, coverUID: false, in: root,
                                                               custom: settings.customDirectories[.reward])
        precondition(shot.deletingLastPathComponent().path == game.path)
        precondition(band.deletingLastPathComponent().path == reward.path)

        // 已存在的 PNG 不是目录。校验失败后，当前配置和已保存的偏好都必须保留原值。
        do {
            try settings.setDirectory(shot, for: .game, defaults: defaults)
            preconditionFailure("不应接受普通文件作为截图目录")
        } catch {
            precondition(settings.location(for: .game).path == game.path)
        }
        settings = DebugScreenshotSettings(defaults: defaults)
        precondition(settings.location(for: .game).path == game.path)

        // 模拟移动磁盘离线。重载后保存应报错，不重建路径，也不转存到应用默认目录。
        let missing = root.appending(path: "外置磁盘", directoryHint: .isDirectory)
        try files.createDirectory(at: missing, withIntermediateDirectories: true)
        try settings.setDirectory(missing, for: .reward, defaults: defaults)
        try files.removeItem(at: missing)
        settings = DebugScreenshotSettings(defaults: defaults)
        do {
            _ = try await DebugScreenshotFolder.reward.save(raw, coverUID: false, in: root,
                                                           custom: settings.customDirectories[.reward])
            preconditionFailure("目录失效时不应保存截图")
        } catch {
            precondition(!files.fileExists(atPath: missing.path))
            precondition(!files.fileExists(atPath: root.appending(path: "log").path))
        }

        // 可逐项恢复默认。新截图走默认目录，两个旧目录里的图片原地保留。
        try settings.setDirectory(nil, for: .game, defaults: defaults)
        settings = DebugScreenshotSettings(defaults: defaults)
        precondition(settings.customDirectories[.game] == nil && settings.location(for: .game).path == defaultGame.path)
        precondition(settings.location(for: .reward).path == missing.path)
        try settings.setDirectory(nil, for: .reward, defaults: defaults)
        settings = DebugScreenshotSettings(defaults: defaults)
        precondition(settings.customDirectories[.reward] == nil && settings.location(for: .reward).path == defaultReward.path)
        let next = try await DebugScreenshotFolder.game.save(raw, coverUID: true, in: root,
                                                            custom: settings.customDirectories[.game])
        precondition(next.deletingLastPathComponent().path == root.appending(path: "log/screenshot").path)
        precondition(files.fileExists(atPath: shot.path) && files.fileExists(atPath: band.path))
    }

    /// 在临时目录实际写入并解码 PNG，验证原始图不被修改、保存没有同名覆盖。
    static func main() async throws {
        checkSettings()
        checkTracker()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try await checkDirectories(in: root.appending(path: "自定义目录"))
        for (width, height, padding) in [(1920, 1080, 0), (1440, 900, 0), (2560, 1440, 84)] {
            let raw = image(width: width, height: height, padding: padding)
            let x = width - padding - 100, y = height - padding - 15
            for cover in [true, false] {
                let url = try await DebugScreenshotFolder.game.save(raw, coverUID: cover, in: root)
                precondition(url.path.hasSuffix(".png") && url.path.contains("/log/screenshot/"))
                let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
                let saved = CGImageSourceCreateImageAtIndex(source, 0, nil)!
                precondition(saved.width == width && saved.height == height)
                precondition(sample(saved, x: x, y: y) == (cover ? 255 : 0))
                precondition(sample(saved, x: x, y: padding + 15) == 0)
                precondition(sample(saved, x: width / 2, y: y) == 0)
                precondition(sample(raw, x: x, y: y) == 0)
            }
        }
        let directory = try DebugScreenshotFolder.game.directory(in: root)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        precondition(files.count == 6)
        let band = image(width: 1480, height: 220, padding: 0)
        let path = try await DebugScreenshotFolder.reward.save(band, coverUID: false, in: root)
        precondition(path.path.contains("/log/RewardRecognition/"))
        print("调试截图开关、UID 遮盖方向、留边、PNG 原始尺寸、自定义目录、失效保护、恢复默认和同页去重通过。")
    }
}
