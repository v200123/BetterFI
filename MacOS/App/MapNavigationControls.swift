import SwiftUI

/// 地图追踪和调度器共用同一份导航进度。在任一页都可以跳点、回退或停止。
struct MapNavigationControls: View {
    /// 主窗口持有本次导航，不随页面切换重建。
    let model: GameProbeModel

    var body: some View {
        if let navigation = model.mapMask.navigation {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Label(navigation.name, systemImage: "location.north.line.fill").lineLimit(1)
                    Text(navigation.progress).monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button("上一点") { navigation.select(navigation.index - 1) }
                        .disabled(navigation.index == 0)
                    Button(navigation.finished ? "重新导航" : "跳过此点") {
                        navigation.select(navigation.finished ? 0 : navigation.index + 1)
                    }
                    Button("停止导航", systemImage: "stop.circle", action: model.stopNavigation)
                }
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(10).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    /// 最近一次定位状态在切出游戏后仍可查看。
    private var hint: String {
        if !model.maskWindow[.enabled] { return "导航已暂停，请在软件设置开启遮罩窗口。" }
        if !model.canStartMapTask { return "独立任务或录制期间暂停导航，结束后自动恢复。" }
        if !model.hasGame { return "正在等待原神启动。导航只显示路线，移动和传送由你操作。" }
        return model.mapMask.lastRecognitionStatus ?? "请切回原神并锁定小地图方向，首次定位需等待数秒。手动传送至黄色标记处。"
    }
}
