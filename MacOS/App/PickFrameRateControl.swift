import SwiftUI

/// 自动拾取卡片中的取帧选项，手柄适配在通用功能设置中配置。
struct PickFrameRateControl: View {
    let model: GameProbeModel
    let theme: FluentTheme

    /// 两种输入方式共用原有的捕获帧率上限。
    var body: some View {
        let rates = GameProbeModel.supportedPickFrameRates
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("连续取帧上限")
                    .font(fluentFont(14, .semibold))
                Text("识别忙时只处理最新画面。")
                    .font(fluentFont(12))
                    .foregroundStyle(theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            FluentTabBar(titles: rates.map { "\($0) FPS" },
                         selectedIndex: rates.firstIndex(of: model.pickFrameRate) ?? 0,
                         theme: theme, style: .compact) { index in
                model.setPickFrameRate(rates[index])
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("连续取帧上限")
            .help("切换后应用到自动拾取的捕获流")
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
