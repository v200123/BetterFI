import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 开发者截图独立于录屏权限、实时遮罩和游戏输入设置。
struct DebugScreenshotSettings {
    /// 复用原版开发者卡片中的三个开关，首次使用不自动保存图片。
    enum Option: String, CaseIterable {
        case enabled = "Config.CommonConfig.ScreenshotEnabled"
        case coverUID = "Config.CommonConfig.ScreenshotUidCoverEnabled"
        case rewards = "Config.CommonConfig.RewardRecognitionScreenshotEnabled"
    }

    /// 关闭总开关时保留 UID 和奖励条选项。
    private var values: [Option: Bool] = [:]
    /// 两类截图分别记住用户选择的实际目录。未自定义时继续使用安装时的数据目录。
    private(set) var customDirectories: [DebugScreenshotFolder: URL] = [:]
    /// 快捷键仅在用户主动开启后生效。
    var enabled: Bool { self[.enabled] }
    /// 保存奖励识别调试图需要显式开启两项设置。
    var savesRewards: Bool { enabled && self[.rewards] }

    /// 按原版默认遮盖右下角，支持离线检查使用独立偏好域。
    init(defaults: UserDefaults = .standard) {
        for option in Option.allCases {
            values[option] = defaults.object(forKey: option.rawValue) as? Bool ?? (option == .coverUID)
        }
        // 外置盘可能暂时离线，启动时保留原选择，实际使用时再检查。
        for folder in DebugScreenshotFolder.allCases {
            if let path = defaults.string(forKey: folder.directoryKey), path.hasPrefix("/") {
                customDirectories[folder] = URL(fileURLWithPath: path, isDirectory: true)
            }
        }
    }

    /// 界面和保存操作读取相同的值。
    subscript(_ option: Option) -> Bool { values[option] ?? (option == .coverUID) }

    /// 设置变化立即写回，不改变其他开关。
    mutating func set(_ option: Option, enabled: Bool, defaults: UserDefaults = .standard) {
        values[option] = enabled
        defaults.set(enabled, forKey: option.rawValue)
    }

    /// 供目录链接、目录选择器和模板工具读取，浏览设置时不创建文件夹。
    func location(for folder: DebugScreenshotFolder) -> URL {
        customDirectories[folder] ?? folder.defaultDirectory()
    }

    /// 先验证新位置再更新偏好。恢复默认只清除指定项，不移动或清理以前的图片。
    mutating func setDirectory(_ url: URL?, for folder: DebugScreenshotFolder, defaults: UserDefaults = .standard) throws {
        if let url {
            let directory = try folder.directory(custom: url)
            guard FileManager.default.isWritableFile(atPath: directory.path) else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: directory.path])
            }
            defaults.set(directory.path, forKey: folder.directoryKey)
        } else {
            defaults.removeObject(forKey: folder.directoryKey)
        }
        customDirectories[folder] = url
    }
}

/// 将原分辨率游戏截图或局部奖励条写入各自的目录。
enum DebugScreenshotFolder: String, CaseIterable {
    case game = "screenshot"
    case reward = "RewardRecognition"

    /// 不与原有的截图功能开关共用偏好键。
    var directoryKey: String { "DebugScreenshotDirectory.\(rawValue)" }

    /// 选择器和结果提示显示当前操作的图片类型。
    var title: String { self == .game ? "游戏截图" : "奖励识别截图" }

    /// 未选择目录时兼容早期安装路径。
    func defaultDirectory(in root: URL = BetterFIPaths.applicationSupport) -> URL {
        root.appending(path: "log").appending(path: rawValue, directoryHint: .isDirectory)
    }

    /// Finder 与保存操作使用同一路径。仅自动创建默认目录，外置盘离线时不写到其他位置。
    func directory(in root: URL = BetterFIPaths.applicationSupport, custom: URL? = nil) throws -> URL {
        if let custom {
            var isDirectory: ObjCBool = false
            guard custom.isFileURL, FileManager.default.fileExists(atPath: custom.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                throw Self.failure("\(title)目录不可用，请检查文件夹或在开发者功能中更改目录。")
            }
            return custom
        }
        let folder = defaultDirectory(in: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// 对独立副本遮盖 UID。按实际游戏内容计算，向右下边缘补齐，兼顾窗口留边和 16:10 黑边。
    static func coveringUID(_ image: CGImage) throws -> CGImage {
        let size = CGSize(width: image.width, height: image.height)
        let content = MapCaptureContent.crop(image).rectangle
        let width = content.width * size.width, height = content.height * size.height
        let scale = min(width / 1920, height / 1080)
        let horizontalInset = max(0, (width - height * 16 / 9) / 2)
        let verticalInset = max(0, (height - width * 9 / 16) / 2)
        let coverWidth = (1 - content.maxX) * size.width + horizontalInset + 268 * scale
        let coverHeight = (1 - content.maxY) * size.height + verticalInset + 44 * scale
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw failure("无法遮盖 UID，已取消保存。")
        }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(origin: .zero, size: size))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        // CGContext 的原点在左下，不能套用截图左上角坐标。
        context.fill(CGRect(x: size.width - coverWidth, y: 0, width: coverWidth, height: coverHeight).integral)
        guard let result = context.makeImage() else { throw failure("无法遮盖 UID，已取消保存。") }
        return result
    }

    /// 原始帧不会先落盘。PNG 编码和文件写入在主线程之外完成。
    func save(_ image: CGImage, coverUID: Bool, in root: URL = BetterFIPaths.applicationSupport,
              custom: URL? = nil) async throws -> URL {
        try Task.checkCancellation()
        let output = try coverUID ? Self.coveringUID(image) : image
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw Self.failure("无法创建 PNG 编码器。")
        }
        CGImageDestinationAddImage(encoder, output, nil)
        guard CGImageDestinationFinalize(encoder) else { throw Self.failure("截图编码失败。") }
        try Task.checkCancellation()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let name = "\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(6)).png"
        let file = try directory(in: root, custom: custom).appending(path: name)
        try Task.checkCancellation()
        try (data as Data).write(to: file, options: .withoutOverwriting)
        return file
    }

    /// 错误交给调用方显示，不退回未遮盖的原图。
    private static func failure(_ reason: String) -> NSError {
        NSError(domain: "BetterFI.Screenshot", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
    }
}

/// 同一奖励页只保存一次，连续未命中后再允许记录下一页。
struct DebugRewardTracker {
    /// 连续漏识两次才重新计入，防止动画导致同页重复。
    private var misses = 2
    /// 切换焦点或短时识别失败时限制重复写入。
    private var lastSaved: ContinuousClock.Instant?

    /// 返回本次是否需要保存，检测周期由实时触发器控制。
    mutating func shouldSave(found: Bool, at now: ContinuousClock.Instant) -> Bool {
        guard found else { misses = min(2, misses + 1); return false }
        guard misses == 2, lastSaved.map({ now - $0 >= .seconds(4) }) ?? true else {
            if misses < 2 { misses = 0 }
            return false
        }
        misses = 0
        lastSaved = now
        return true
    }
}
