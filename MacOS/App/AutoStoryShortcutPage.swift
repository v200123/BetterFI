import SwiftUI

/// 快捷键页中已接入的实时触发与游戏截图设置项。
struct AutoStoryShortcutPage: View {
    let shortcuts: AutoStoryShortcuts
    let theme: FluentTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("快捷键设置").font(fluentFont()).fontWeight(.semibold)
            Text("请保持原神在前台。自动战斗可直接启停，实时功能快捷键需先开启截图器或实时触发。")
                .foregroundStyle(theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(AutoStoryShortcuts.Item.allCases) { item in
                    if item != .story { Divider() }
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                            if item == .gameScreenshot {
                                Text(shortcuts.screenshotEnabled
                                     ? "连接原神截图器后，按一次保存一张游戏画面。"
                                     : "请在「设置 → 开发者功能」中开启「启用保存截图功能」。")
                                    .font(fluentFont(12))
                                    .foregroundStyle(theme.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                        Button(shortcuts.editing == item ? "等待输入…" : shortcuts.label(for: item)) {
                            shortcuts.edit(item)
                        }
                        .buttonStyle(FluentButtonStyle(minWidth: 104))
                        .accessibilityLabel(item.title)
                        .accessibilityValue(shortcuts.label(for: item))
                        Button("清除") { shortcuts.clear(item) }
                            .buttonStyle(FluentButtonStyle())
                            .disabled(shortcuts.label(for: item) == "未设置")
                            .accessibilityLabel("清除\(item.title)")
                    }
                    .padding(12)
                    .id(item.id)
                }
            }
            .background {
                FluentCardBackground(theme: theme)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(theme.stroke).allowsHitTesting(false)
            }
            if !shortcuts.message.isEmpty {
                Text(shortcuts.message).foregroundStyle(theme.secondary)
            }
        }
        .font(fluentFont())
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .onDisappear(perform: shortcuts.endEditing)
    }
}
