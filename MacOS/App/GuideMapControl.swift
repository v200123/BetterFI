import SwiftUI

/// 地图遮罩卡片中的两项独立显示选项，沿用实时触发页的开关和按钮样式。
struct GuideMapControl: View {
    /// 同时向截图任务和浮层提供选窗与显示状态。
    @Bindable var model: MapMaskModel
    /// 弹出框选面板时保留已有选区，取消不会中断原来的绑定。
    @State private var picking = false

    /// 等用户确认选区后才开启视频采集。
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            option("显示东南西北", hint: "请在游戏设置中将小地图设为「锁定方向」。", enabled: $model.compassEnabled)
            option("显示主播位置", hint: "两边小地图都需朝北。粉色圆环表示主播位置，边缘三角表示方向。",
                   enabled: Binding(get: { model.guideEnabled }, set: { value in
                       if value && !model.guideSource.isConfigured { picking = true }
                       else { model.guideEnabled = value }
                   }))
            HStack(spacing: 10) {
                Button(model.guideSource.isConfigured ? "重新框选" : "框选主播小地图") { picking = true }
                    .disabled(!model.enabled)
                if model.guideSource.isConfigured {
                    Text(model.guideSource.title).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary).help(model.guideSource.title)
                    Spacer(minLength: 0)
                    Button("解除绑定") {
                        model.guideEnabled = false
                        model.guideSource.clear()
                        model.guideStatus = nil
                    }
                }
            }
            .buttonStyle(FluentButtonStyle())
            if model.enabled {
                // 游戏失焦后不再采集，区分上次画面识别与视频对齐结果。
                VStack(alignment: .leading, spacing: 6) {
                    if let status = model.lastRecognitionStatus {
                        Text("上次识别 · \(status)")
                    } else if model.needsMiniMapHUD || !model.points.isEmpty {
                        Text("启动截图器并切回原神后开始识别地图。")
                    }
                    if model.guideEnabled {
                        Text(model.guideStatus ?? "等待匹配主播位置。两张小地图需有共同地形。")
                    }
                }
                .font(fluentFont(12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(fluentFont())
        .sheet(isPresented: $picking) { GuideMapPicker(source: model.guideSource) }
        .onChange(of: model.guideSource.revision) {
            model.guideStatus = nil
            model.guideEnabled = model.guideSource.isConfigured
        }
    }

    /// 在窄窗口中允许说明文字换行，并将开关与其他触发项对齐。
    private func option(_ title: String, hint: String, enabled: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(hint).font(fluentFont(12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Toggle(isOn: enabled) { EmptyView() }
                .toggleStyle(FluentToggleStyle()).accessibilityLabel(title)
                .padding(.trailing, 8)
        }
        .disabled(!model.enabled)
    }
}
