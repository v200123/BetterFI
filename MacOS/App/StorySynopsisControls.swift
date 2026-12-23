import SwiftUI

/// 自动剧情卡片中的简介设置，修改立即保存，预览不访问游戏。
struct StorySynopsisControls: View {
    /// 使用独立配置，切换风格不会改动手柄和邀约设置。
    @Binding var options: StorySynopsisOptions

    /// 默认仅显示开关和剧透提示。
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("剧情简介")
                    Text("匹配到中文台词或回复时，在游戏上方显示本地章节简介。可能含剧透。")
                        .font(fluentFont(12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle(isOn: $options.enabled) { EmptyView() }
                    .toggleStyle(FluentToggleStyle()).accessibilityLabel("剧情简介")
            }
            if options.enabled {
                HStack {
                    Text("简介风格")
                    Spacer()
                    Picker("简介风格", selection: $options.style) {
                        ForEach(StorySynopsisOptions.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 160)
                }
                HStack {
                    Text("识别频率")
                    Spacer()
                    Picker("识别频率", selection: $options.performance) {
                        ForEach(StorySynopsisOptions.Performance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 160)
                }
                Stepper(value: $options.duration, in: 5...120) {
                    HStack { Text("显示时长"); Spacer(); Text("\(options.duration) 秒").monospacedDigit() }
                }
                Stepper(value: $options.shorten, in: 0...120) {
                    HStack { Text("退出对话后缩短"); Spacer(); Text("\(options.shorten) 秒").monospacedDigit() }
                }
                Divider()
                StorySynopsisPositionEditor(appearance: $options.appearance)
                DisclosureGroup("文字与颜色") { appearanceSettings.padding(.top, 8) }
            }
        }
        .font(fluentFont())
        .padding(16)
    }

    /// 单独展示配色和排版样例，避免把文字样例误认为可移动区域。
    private var appearanceSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Slider(value: $options.appearance.opacity, in: 0...1) { Text("背景不透明度") }
            Stepper("基准字号 \(Int(options.appearance.fontSize))", value: $options.appearance.fontSize, in: 10...72)
            HStack(spacing: 16) {
                colorPicker("正文", $options.appearance.text)
                colorPicker("关键词", $options.appearance.accent)
                colorPicker("背景", $options.appearance.background)
            }
            Text("文字效果预览").font(fluentFont(12)).foregroundStyle(.secondary)
            StorySynopsisCard(summary: "旅行者与派蒙抵达<b>璃月港</b>，听说了今年海灯节的筹备进展。",
                              appearance: options.appearance, scale: 0.65)
                .frame(height: 126)
            Button("恢复默认位置与外观") { options.appearance = .init() }
        }
    }

    /// 颜色与透明度分开调整，避免不小心将正文设为透明。
    private func colorPicker(_ title: String, _ value: Binding<UInt32>) -> some View {
        ColorPicker(title, selection: Binding(get: { StorySynopsisOptions.Appearance.color(value.wrappedValue) },
                                              set: { color in
            if let rgb = StorySynopsisOptions.Appearance.rgb(color) { value.wrappedValue = rgb }
        }), supportsOpacity: false)
    }
}

/// 在设置页直接编辑位置和尺寸，游戏面板保持鼠标穿透。
private struct StorySynopsisPositionEditor: View {
    /// 由自动剧情设置保存，拖动一次只回写一份完整值。
    @Binding var appearance: StorySynopsisOptions.Appearance
    /// 手势开始时固定原始位置，避免连续事件把位移重复累加。
    @State private var initial: StorySynopsisOptions.Appearance?

    /// 窄窗口下将滑杆移到预览下方。
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("显示位置")
                Spacer()
                Button("重置布局") {
                    let defaults = StorySynopsisOptions.Appearance()
                    var layout = appearance
                    layout.width = defaults.width
                    layout.height = defaults.height
                    layout.left = defaults.left
                    layout.top = defaults.top
                    appearance = layout
                }
                .controlSize(.small)
            }
            Text("点击预览空白处定位，或拖动简介框。游戏内浮层不响应拖动。")
                .font(fluentFont(12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) {
                    preview.frame(width: 240, height: 135)
                    adjustments.frame(minWidth: 225)
                }
                VStack(spacing: 10) {
                    preview.aspectRatio(16 / 9, contentMode: .fit).frame(maxWidth: 320)
                    adjustments
                }
            }
            if appearance.width >= 1 || appearance.height >= 1 {
                Text("该方向已铺满画面，调小宽度或高度后即可移动。")
                    .font(fluentFont(12)).foregroundStyle(.secondary)
            }
        }
    }

    /// 整个预览使用同一个固定坐标系，鼠标可在方框外按下或松开。
    private var preview: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let rect = appearance.rect(in: size)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.14))
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.accentColor.opacity(0.15))
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 1.5) }
                    .overlay {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                            if rect.width >= 86 { Text("剧情简介") }
                        }
                        .font(.caption).lineLimit(1)
                    }
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    if initial == nil { initial = appearance }
                    move(value, in: size)
                }
                .onEnded { value in
                    move(value, in: size)
                    initial = nil
                })
            .accessibilityHidden(true)
        }
    }

    /// 按最初的抓取点更新预览与持久配置，抬起鼠标也保存最后的位置。
    private func move(_ drag: DragGesture.Value, in size: CGSize) {
        var layout = initial ?? appearance
        layout.move(from: drag.startLocation, to: drag.location, in: size)
        if layout != appearance { appearance = layout }
    }

    /// 位置可独立于拖动微调，宽高仍按整个游戏画面计算。
    private var adjustments: some View {
        VStack(spacing: 10) {
            slider("水平位置", $appearance.horizontalPosition).disabled(appearance.width >= 1)
            slider("垂直位置", $appearance.verticalPosition).disabled(appearance.height >= 1)
            slider("宽度", Binding(get: { appearance.width }, set: { value in
                appearance.resize(width: value, height: appearance.height)
            }), minimum: 0.25)
            slider("高度", Binding(get: { appearance.height }, set: { value in
                appearance.resize(width: appearance.width, height: value)
            }), minimum: 0.15)
        }
    }

    /// 对齐标签与读数，支持使用方向键微调。
    private func slider(_ label: String, _ value: Binding<Double>, minimum: Double = 0) -> some View {
        HStack(spacing: 8) {
            Text(label).frame(width: 58, alignment: .leading)
            Slider(value: value, in: minimum...1) { Text(label) }.labelsHidden()
            Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
        }
    }
}
