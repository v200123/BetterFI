import Accessibility
import SwiftUI

/// macOS 窗口由原版主窗口的导航结构驱动。
struct BetterFIWindowView: View {
    @State private var session: WindowsUISession
    @State private var window: FluentWindowBridge
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: GameProbeModel, openCapturePicker: @escaping (CaptureWindowPicker.Purpose) -> Void,
         openPickRules: @escaping (PickNameFilter.Mode) -> Void,
         openMapMaskSettings: @escaping () -> Void,
         openSkillCooldownRules: @escaping () -> Void,
         onAttachWindow: @escaping (NSWindow) -> Void) {
        _window = State(initialValue: FluentWindowBridge(onAttach: onAttachWindow))
        _session = State(initialValue: WindowsUISession(
            model: model,
            openCapturePicker: openCapturePicker,
            openPickRules: openPickRules,
            openMapMaskSettings: openMapMaskSettings,
            openSkillCooldownRules: openSkillCooldownRules
        ))
    }

    private var model: GameProbeModel { session.model }

    var body: some View {
        let source = WindowsViews.document("View/MainWindow")
        let theme = FluentTheme(dark: colorScheme == .dark)
        let contentShape = UnevenRoundedRectangle(topLeadingRadius: 8)
        @Bindable var session = session

        VStack(spacing: 0) {
            FluentTitleBar(source: source?.first("TitleBar"), bridge: window, openRedeem: { session.dialog = .redeem })
            HStack(spacing: 0) {
                if let navigation = WindowsViews.document("MainNavigation") {
                    FluentNavigationPane(source: navigation, selection: $session.selectedPage)
                }
                WindowsPageView(name: session.selectedPage, theme: theme, session: session)
                    .id(session.selectedPage)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        FluentWindowMaterial(role: .content).clipShape(contentShape)
                    }
                    .clipShape(contentShape)
                    .overlay {
                        contentShape.strokeBorder(theme.stroke, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
            }
        }
        .font(fluentFont())
        .foregroundStyle(theme.text)
        .background { FluentWindowMaterial() }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 760, minHeight: 520)
        .background {
            FluentPopupRootProbe()
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
            if let toast = model.toast {
                FluentToast(message: toast.message, theme: theme) {
                    model.dismissToast()
                }
                .padding(16)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.toast?.id)
        .overlay(alignment: .topLeading) {
            FluentPopupHost()
                .zIndex(290)
        }
        .overlay {
            if let prompt = session.groupPrompt {
                FluentGroupPrompt(prompt: prompt, session: session, theme: theme)
                    .id(prompt.id)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: session.groupPrompt?.id)
        .task { model.refreshPermissions() }
        .task(id: model.toast?.id) { await dismissToastAfterDelay() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // 仅在用户启用监听且切回本程序时提取候选，绝不自动启动兑换。
            if session.dialog == nil, session.groupPrompt == nil, model.musicStartBlockReason == nil,
               model.redemption.importClipboardIfEnabled() { session.dialog = .redeem }
        }
        .sheet(item: $session.dialog, onDismiss: session.refreshRoutes) { dialog in
            WindowsDialogView(dialog: dialog, theme: theme, session: session)
        }
    }

    /// 通知旁白并关闭对应 Toast，避免连续点击时旧计时器关掉新的提示。
    private func dismissToastAfterDelay() async {
        guard let toast = model.toast else { return }
        AccessibilityNotification.Announcement(toast.message).post()
        try? await Task.sleep(for: .seconds(5))
        if !Task.isCancelled, model.toast?.id == toast.id {
            model.dismissToast()
        }
    }
}
