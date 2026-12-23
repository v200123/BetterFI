import AppKit
import SwiftUI

extension StorySynopsisOptions.Appearance {
    /// 读取本地保存的 sRGB 颜色。
    static func color(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }

    /// 将颜色面板返回的任意色域转换到 sRGB 后保存。
    static func rgb(_ color: Color) -> UInt32? {
        guard let value = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        let parts = [value.redComponent, value.greenComponent, value.blueComponent]
        return parts.reduce(UInt32(0)) { ($0 << 8) | UInt32((min(1, max(0, $1)) * 255).rounded()) }
    }
}

/// 预览与游戏叠加层共用排版，资料内容仅按纯文本和加粗标签处理。
struct StorySynopsisCard: View {
    /// 从资料中匹配到的章节简介。
    let summary: String
    /// 用户保存的字号和颜色。
    let appearance: StorySynopsisOptions.Appearance
    /// 游戏窗口宽度换算到 1080p 基准的比例。
    let scale: CGFloat

    /// 仅突出原版标记的关键词，不解析 HTML、链接或图片。
    static func formatted(_ text: String, accent: Color) -> AttributedString {
        var result = AttributedString()
        var bold = false
        var remaining = text[...]
        while !remaining.isEmpty {
            let start = remaining.firstIndex(of: "<") ?? remaining.endIndex
            var part = AttributedString(String(remaining[..<start]))
            if bold {
                part.foregroundColor = accent
                part.inlinePresentationIntent = .stronglyEmphasized
            }
            result.append(part)
            guard let end = remaining[start...].firstIndex(of: ">") else {
                result.append(AttributedString(String(remaining[start...])))
                break
            }
            switch remaining[start...end].lowercased() {
            case "<b>": bold = true
            case "</b>": bold = false
            default: break
            }
            remaining = remaining[remaining.index(after: end)...]
        }
        return result
    }

    /// 仅背景使用透明度，文字过长时优先缩小字体。
    var body: some View {
        let size = max(10, CGFloat(appearance.fontSize) * scale)
        let accent = StorySynopsisOptions.Appearance.color(appearance.accent)
        VStack(alignment: .leading, spacing: size * 0.38) {
            Text("剧情简介")
                .foregroundStyle(accent)
                .font(.system(size: size * 0.92, weight: .semibold))
                .lineLimit(1)
            Text(Self.formatted(summary, accent: accent))
                .foregroundColor(StorySynopsisOptions.Appearance.color(appearance.text))
                .font(.system(size: size))
                .lineSpacing(size * 0.18)
                .minimumScaleFactor(0.6)
                .multilineTextAlignment(.leading)
        }
        .padding(size * 0.7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(StorySynopsisOptions.Appearance.color(appearance.background).opacity(appearance.opacity),
                    in: RoundedRectangle(cornerRadius: size * 0.55))
        .clipped()
    }
}

/// 非激活式透明面板，完全透传鼠标和键盘，不会抢走手柄焦点。
@MainActor
final class StorySynopsisOverlay: NSPanel {
    /// 无论何时都不占用游戏输入焦点。
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// 只在首次命中时创建此窗口。
    init(summary: String, appearance: StorySynopsisOptions.Appearance, content: CGRect) {
        let card = StorySynopsisCard(summary: summary, appearance: appearance, scale: content.width / 1920)
        let host = NSHostingView(rootView: card)
        host.sizingOptions = []
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        backgroundColor = .clear
        isOpaque = false
        isReleasedWhenClosed = false
        isMovable = false
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        animationBehavior = .none
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = host
        position(in: content, appearance: appearance)
    }

    /// 从截图的左上原点换算到 AppKit 的左下原点，兼容扩展屏负坐标。
    func position(in content: CGRect, appearance: StorySynopsisOptions.Appearance) {
        guard let top = NSScreen.screens.first?.frame.maxY else { return }
        let rect = appearance.rect(in: content.size)
        let target = CGRect(x: content.minX + rect.minX, y: top - content.minY - rect.maxY,
                            width: rect.width, height: rect.height).integral
        if frame != target { setFrame(target, display: true) }
    }
}
