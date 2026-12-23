import SwiftUI

/// 在设置窗口中拖动四个示例计时器。游戏遮罩始终保持鼠标穿透。
struct SkillCooldownLayoutEditor: View {
    /// 布局和自定义颜色来自正在使用的设置。
    let settings: SkillCooldownSettings
    /// 保存或取消后返回角色规则编辑器。
    let close: () -> Void
    /// 位置依旧用旧版的 1080p 左上角坐标保存。
    @State private var origin: CGPoint
    /// 预览缩放只在保存时应用。
    @State private var scale: Double
    /// 重置后让间距重新跟随游戏中的队伍编号。
    @State private var resetGap = false
    /// 仅记录当前拖动，不向游戏发送鼠标事件。
    @GestureState private var translation: CGSize = .zero

    /// 载入草稿；未经确认不改变已保存的规则或计时器。
    init(settings: SkillCooldownSettings, close: @escaping () -> Void) {
        self.settings = settings
        self.close = close
        _origin = State(initialValue: CGPoint(x: settings[.x], y: settings[.y]))
        _scale = State(initialValue: min(2, max(0.6, settings[.scale])))
    }

    /// 遮罩上头像中心为 (1803, 268)。允许向左移动 300 像素，上下移动 40 像素。
    private func constrained(_ delta: CGSize, unit: CGFloat) -> CGPoint {
        CGPoint(x: min(1766, max(1466, origin.x + delta.width / unit)),
                y: min(290, max(210, origin.y + delta.height / unit)))
    }

    var body: some View {
        VStack(spacing: 12) {
            Text("拖动示例计时器调整位置，四个计时器会一起移动。")
                .frame(maxWidth: .infinity, alignment: .leading)
            GeometryReader { area in
                let gap = resetGap ? 96 : settings[.gap]
                let unit = max(0.01, min(area.size.width / 520, area.size.height / (168 + 3 * gap)))
                let location = constrained(translation, unit: unit)
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.22))
                    ForEach(0..<4, id: \.self) { index in
                        let row = area.size.height / 2 + (Double(index) - 1.5) * gap * unit
                        let anchor = area.size.width / 2 + 150 * unit
                        Text("\(index + 1)")
                            .font(.system(size: 24 * unit, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 70 * unit, height: 70 * unit)
                            .background(.white.opacity(0.18), in: Circle())
                            .position(x: anchor, y: row)
                        preview(index: index, size: scale * unit)
                            .position(x: anchor + (location.x - 1766) * unit, y: row + (location.y - 250) * unit)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1)
                    .updating($translation) { drag, state, _ in state = drag.translation }
                    .onEnded { origin = constrained($0.translation, unit: unit) })
            }
            HStack {
                Text("大小")
                Slider(value: $scale, in: 0.6...2, step: 0.1)
                Text(scale.formatted(.number.precision(.fractionLength(1))) + "×").monospacedDigit()
            }
            HStack {
                Button("重置位置") {
                    origin = CGPoint(x: SkillCooldownSettings.NumberField.x.initial,
                                     y: SkillCooldownSettings.NumberField.y.initial)
                    resetGap = true
                }
                Spacer()
                Button("取消", action: close).keyboardShortcut(.cancelAction)
                Button("保存布局") {
                    let saved = constrained(.zero, unit: 1)
                    settings[.x] = saved.x
                    settings[.y] = saved.y
                    settings[.scale] = scale
                    if resetGap { settings.restoreAutomaticSpacing() }
                    close()
                }
                .buttonStyle(FluentButtonStyle(appearance: .accent))
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// 与游戏遮罩共用就绪阈值和进度条色相。
    private func preview(index: Int, size: CGFloat) -> some View {
        let slot = SkillCooldownSlot(remaining: [10.8, 7.2, 3.1, 0][index], total: 12)
        return VStack(spacing: size) {
            Text(slot.displayed.formatted(.number.precision(.fractionLength(1))))
                .font(.system(size: 22 * size, weight: .semibold)).monospacedDigit()
                .foregroundStyle(Color(nsColor: settings.color(slot.ready ? .textReady : .textNormal)))
            Capsule().fill(.white.opacity(0.21))
                .frame(width: 60 * size, height: 3 * size)
                .overlay(alignment: .leading) {
                    Capsule().fill(Color(hue: slot.hue, saturation: 0.82, brightness: 1))
                        .frame(width: 60 * size * slot.progress)
                }
        }
        .frame(width: 74 * size, height: 36 * size)
        .background(Color(nsColor: settings.color(slot.ready ? .backgroundReady : .backgroundNormal)),
                    in: RoundedRectangle(cornerRadius: 9 * size))
    }
}
