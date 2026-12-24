import SwiftUI

/// 直接渲染所选 Windows 页面，并用导航模板同样的 200 毫秒滑入过渡。
struct WindowsPageView: View {
    let name: String
    let theme: FluentTheme
    let session: WindowsUISession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false

    var body: some View {
        if name == "OneDragonFlowPage" {
            // 任务与配置由本机模型提供，无需加载旧版占位控件树。
            OneDragonPage(model: session.model) { session.dialog = .dispatcher }
        } else if let document = WindowsViews.document(WindowsViews.controlPath(name) ?? "View/Pages/\(name)") {
            let presentation = XamlPresentation(page: name, resources: XamlResources(document: document, theme: theme),
                                                theme: theme, session: session, item: WindowsPageDefaults.values(for: name))
            Group {
                if name == "CommonSettingsPage" {
                    RuntimeLogSettings(log: session.model.runtimeLog, selection: session.tab("CommonSettingsPage", default: 0),
                                       theme: theme) {
                        scrollingPage(document, presentation: presentation)
                    }
                } else if name == "NotificationSettingsPage" {
                    FluentScrollView {
                        NotificationSettingsPage(service: session.model.notifications, theme: theme)
                    }
                } else if name == "HotKeyPage" {
                    ScrollViewReader { reader in
                        FluentScrollView {
                            AutoStoryShortcutPage(shortcuts: session.model.storyShortcuts, theme: theme)
                        }
                        .onAppear {
                            if let target = session.shortcutTarget {
                                reader.scrollTo(target, anchor: .center)
                                session.shortcutTarget = nil
                            }
                        }
                    }
                } else if document.name == "Page" {
                    scrollingPage(document, presentation: presentation)
                } else {
                    XamlControl(node: document, presentation: presentation)
                }
            }
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "betterfi-ui" else { return .systemAction }
                guard let command = session.action(url.lastPathComponent, page: name) else { return .discarded }
                command()
                return .handled
            })
            .offset(y: entered || reduceMotion ? 0 : 18)
            .opacity(entered || reduceMotion ? 1 : 0)
            .onAppear {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) { entered = true }
            }
            .task {
                if name == "MapPathingPage" { session.refreshRoutes() }
            }
        } else {
            ContentUnavailableView("无法读取界面", systemImage: "exclamationmark.triangle")
        }
    }

    /// 常规设置和其余 Windows 页面共用原有的滚动布局。
    private func scrollingPage(_ document: XamlElement, presentation: XamlPresentation) -> some View {
        FluentScrollView {
            pageContent(document, presentation: presentation)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    /// 长设置页的根 StackPanel 直接交给滚动容器按需创建子控件。
    @ViewBuilder private func pageContent(_ document: XamlElement, presentation: XamlPresentation) -> some View {
        if document.content.count == 1, let panel = document.content.first,
           panel.name == "StackPanel", panel.attributes.keys.allSatisfy({ $0 == "Margin" || $0 == "x:Name" }),
           panel.property("Style") == nil, panel.property("Background") == nil {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(panel.content.filter { presentation.shows($0) }, id: \.id) { element in
                    XamlControl(node: element, presentation: presentation)
                }
            }
            .padding(presentation.resources.insets(panel["Margin"]))
            .padding(presentation.resources.insets(document["Padding"]))
            .foregroundStyle(presentation.resources.color(document["Foreground"]) ?? theme.text)
        } else {
            XamlControl(node: document, presentation: presentation)
        }
    }
}
