import SwiftUI

/// 原版配置窗使用原版控件树，macOS 特有编辑器复用现有工具视图。
struct WindowsDialogView: View {
    let dialog: WindowsUISession.Dialog
    let theme: FluentTheme
    let session: WindowsUISession

    var body: some View {
        switch dialog {
        case .keyMacros:
            let model = session.model
            chrome("按键宏（不识图）") {
                KeyMacroEditor(store: model.keyMacros, shortcuts: model.storyShortcuts,
                               layout: model.keyMacroLayout, inputAllowed: model.inputAccessGranted, theme: theme)
                    .frame(width: 800, height: 514)
            }
            .onDisappear { model.storyShortcuts.endEditing() }
        case .redeem:
            chrome("自动使用兑换码") {
                RedeemCodeDialog(model: session.model)
                    .frame(width: 560, height: 500)
            }
            .onDisappear { session.model.stopRedemption() }
        case .routes:
            chrome("开发者工具") {
                MapTrackingView(model: session.model)
                    .frame(width: 840, height: 600)
            }
        case .routeRepository:
            MapRouteRepositoryView(model: session.model, imported: session.model.maps.appendGroup)
        case .routeSettings:
            @Bindable var maps = session.model.maps
            chrome("设置") {
                MapRouteSettingsView(options: $maps.options) {
                    do { try maps.saveOptions() } catch { session.model.showMapError(error) }
                }
            }
        case .scripts:
            chrome("打开脚本目录") {
                MapScriptView(model: session.model).frame(width: 680, height: 280)
            }
        case .dispatcher:
            chrome("配置组") {
                MapDispatcherView(model: session.model).frame(width: 840, height: 520)
            }
        }
    }

    private func chrome<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(fluentFont(12))
                Spacer()
                Button { session.dialog = nil } label: {
                    FluentIcon(symbol: "Dismiss16", size: 12).frame(width: 44, height: 30)
                }
                .buttonStyle(FluentButtonStyle(appearance: .close))
                .accessibilityLabel("关闭")
                .keyboardShortcut(.cancelAction)
            }
            .padding(.leading, 16)
            .frame(height: 32)
            content()
                .buttonStyle(FluentButtonStyle())
                .toggleStyle(FluentToggleStyle())
                .textFieldStyle(.plain)
        }
        .font(fluentFont())
        .foregroundStyle(theme.text)
        .background(theme.mica)
    }
}
