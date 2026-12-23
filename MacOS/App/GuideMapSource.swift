import AppKit
import Observation
@preconcurrency import ScreenCaptureKit

/// 主播小地图只绑定本次会话中选定的窗口，不持久化窗口信息或画面。
@MainActor @Observable
final class GuideMapSource {
    /// 框选时解析一次单窗口过滤器，取样时无需枚举桌面。
    @MainActor struct Window {
        /// 与游戏截图器分开的窗口来源。
        let source: PlayCoverGame.WindowSource
        /// 保留框选时的逻辑尺寸，窗口平移不影响取样。
        private let size: CGSize

        /// 只接受用户选择的进程和窗口。
        init(_ target: PlayCoverGame.WindowTarget) async throws {
            guard let source = try await PlayCoverGame.findWindow(processID: target.processID, windowID: target.id),
                  let bounds = PlayCoverGame.windowBounds(target.id, processID: target.processID, requireOnscreen: true)
            else { throw PlayCoverGame.failure("找不到视频窗口，请还原窗口并刷新。") }
            self.source = source
            size = bounds.size
        }

        /// 单窗口截图不包含桌面或鼠标。取帧前后都核对窗口，拒绝缩放或最小化时的旧画面。
        func capture(_ config: SCStreamConfiguration? = nil) async throws -> CGImage {
            try validate()
            let image: CGImage
            if let config {
                image = try await SCScreenshotManager.captureImage(contentFilter: source.filter, configuration: config)
            } else {
                image = try await source.screenshot()
            }
            try Task.checkCancellation()
            try validate()
            return image
        }

        /// 切换空间、窗口关闭或改变大小时暂停定位。
        private func validate() throws {
            guard let bounds = PlayCoverGame.windowBounds(source.windowID, processID: source.target.processID,
                                                         requireOnscreen: true) else {
                throw PlayCoverGame.failure("请还原视频窗口并留在游戏所在的桌面。")
            }
            guard bounds.size == size else { throw PlayCoverGame.failure("视频窗口大小已改变，请重新框选小地图。") }
        }
    }

    /// 确认后只保留过滤器、采样参数和输出像素坐标。
    private var selection: (window: Window, config: SCStreamConfiguration, area: CGRect)?
    /// 替换或清除后，异步匹配可据此丢弃过期结果。
    private(set) var revision: UInt64 = 0
    /// 是否已经完成选窗和框选。
    var isConfigured: Bool { selection != nil }
    /// 设置页显示选择时的窗口标题。
    var title: String { selection?.window.source.target.title ?? "" }

    /// 独立窗口截图总是返回完整窗口。先限制输出分辨率，再按相同比例裁剪小地图。
    func configure(window: Window, area: CGRect, pixels: CGSize) {
        let scale = min(1, 224 / area.width)
        let config = SCStreamConfiguration()
        config.width = Int((pixels.width * scale).rounded())
        config.height = Int((pixels.height * scale).rounded())
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        config.scalesToFit = true
        let side = (area.width * scale).rounded()
        let crop = CGRect(x: min((area.minX * scale).rounded(), CGFloat(config.width) - side),
                          y: min((area.minY * scale).rounded(), CGFloat(config.height) - side),
                          width: side, height: side)
        selection = (window, config, crop)
        revision &+= 1
    }

    /// 仅向识别层提供方形区域，切换来源期间不回传上一个窗口的截图。
    func sample() async throws -> CGImage {
        guard let selection else { throw PlayCoverGame.failure("请先框选主播小地图。") }
        let version = revision
        let image = try await selection.window.capture(selection.config)
        guard version == revision else { throw CancellationError() }
        guard image.width == selection.config.width, image.height == selection.config.height,
              let crop = image.cropping(to: selection.area) else {
            throw PlayCoverGame.failure("无法裁剪主播小地图，请重新框选。")
        }
        return crop
    }

    /// 解除绑定并作废在途取样。
    func clear() {
        selection = nil
        revision &+= 1
    }
}
