import AppKit
import SwiftUI

/// 原版 XAML 控件在 macOS 上的呈现入口。文档中的分组、文本、边距和网格由同一棵树驱动。
struct XamlControl: View {
    let node: XamlElement
    let presentation: XamlPresentation
    var ancestors: [String] = []
    @State private var horizontalSplits: [Int: CGFloat] = [:]
    @State private var verticalSplits: [Int: CGFloat] = [:]
    @State var choiceHovered = false

    var theme: FluentTheme { presentation.theme }
    var resources: XamlResources { presentation.resources }
    var session: WindowsUISession { presentation.session }
    var page: String { presentation.page }
    var attributes: [String: String] { presentation.settings(node) }
    var children: [XamlElement] {
        (node.content + (node.property("Content")?.content ?? [])).filter { presentation.shows($0) }
    }

    var body: some View {
        let options = attributes
        let visibility = presentation.visibility(options["Visibility"])
        if visibility != "Collapsed" {
            let margin = resources.insets(options["Margin"])
            let height = resources.number(options["Height"])
            let width = resources.number(options["Width"])
            let visual = box(options, margin: margin, width: width, height: height) {
                decorated(control(options), options: options)
            }
            Group {
                if visibility == "Hidden" { visual.hidden().accessibilityHidden(true) } else { visual }
            }
            .zIndex(resources.number(options["Panel.ZIndex"]) ?? 0)
        }
    }

    func render(_ element: XamlElement) -> AnyView {
        AnyView(XamlControl(node: element, presentation: presentation, ancestors: ancestors))
    }

    @ViewBuilder func group(_ elements: [XamlElement], axis: Axis = .vertical) -> some View {
        XamlStackLayout(axis: axis) {
            ForEach(elements.filter { presentation.shows($0) }, id: \.id) { render($0) }
        }
    }

    private func box<Content: View>(_ options: [String: String], margin: EdgeInsets,
                                    width: CGFloat?, height: CGFloat?, @ViewBuilder content: () -> Content) -> some View {
        let horizontal = options["HorizontalAlignment"] ?? defaultHorizontalAlignment(options)
        let vertical = options["VerticalAlignment"] ?? (isCompactControl ? "Center" : "Stretch")
        return XamlBoxLayout(margin: margin, width: width, height: height,
                             minWidth: resources.number(options["MinWidth"]) ?? 0,
                             minHeight: resources.number(options["MinHeight"]) ?? 0,
                             maxWidth: resources.number(options["MaxWidth"]) ?? .infinity,
                             maxHeight: resources.number(options["MaxHeight"]) ?? .infinity,
                             horizontal: horizontal, vertical: vertical) { content() }
    }

    private func defaultHorizontalAlignment(_ options: [String: String]) -> String {
        if ["SymbolIcon", "SymbolIconFilled", "FontIcon"].contains(node.name) { return "Center" }
        if options["GroupName"] == "AutoPickMode" || node.name == "ComboBox" { return "Stretch" }
        return isCompactControl ? "Left" : "Stretch"
    }

    private var isCompactControl: Bool {
        ["Button", "HyperlinkButton", "ToggleSwitch", "CheckBox", "RadioButton", "ComboBox", "DropDownButton",
         "SplitButton", "SymbolIcon", "SymbolIconFilled", "FontIcon", "SoloTaskButton", "TwoStateButton"].contains(node.name)
    }

    @ViewBuilder private func decorated<V: View>(_ view: V, options: [String: String]) -> some View {
        let radius = resources.number(options["CornerRadius"]) ?? 0
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        let foreground = resources.color(options["Foreground"])
        let ownsSurface = options["GroupName"] == "AutoPickMode" ||
            ["CardControl", "CardExpander", "Expander", "CardAction", "Card", "GroupBox"].contains(node.name)
        let background = ownsSurface || node.name == "GridSplitter" ? nil : resources.color(options["Background"])
        let usesCardBackground = node.name == "Border" && FluentCardBackground.usesDefaultBrush(options["Background"])
        let stroke = ownsSurface ? nil : resources.color(options["BorderBrush"])
        let borders = resources.insets(options["BorderThickness"])
        let rawEnabled = presentation.raw(options["IsEnabled"])
        let view = view
            .foregroundStyle(foreground ?? theme.text)
            .background {
                if usesCardBackground {
                    FluentCardBackground(theme: theme).clipShape(shape)
                } else if let background {
                    shape.fill(background)
                }
                if let brush = node.property("Background")?.content.first {
                    if brush.name == "ImageBrush" {
                        imageBrush(brush).clipShape(shape)
                    } else if brush.name == "SolidColorBrush",
                              let field = SkillCooldownSettings.ColorField(binding: XamlElement.binding(brush["Color"])) {
                        shape.fill(Color(nsColor: session.model.skillCooldownSettings.color(field)))
                    }
                }
            }
            .overlay {
                if let stroke, borders.top == borders.leading, borders.top == borders.trailing, borders.top == borders.bottom {
                    shape.strokeBorder(stroke, lineWidth: max(0, borders.top)).allowsHitTesting(false)
                } else if let stroke {
                    Rectangle().fill(stroke)
                        .mask {
                            VStack(spacing: 0) {
                                Rectangle().frame(height: max(0, borders.top))
                                HStack(spacing: 0) {
                                    Rectangle().frame(width: max(0, borders.leading))
                                    Spacer(minLength: 0)
                                    Rectangle().frame(width: max(0, borders.trailing))
                                }
                                Rectangle().frame(height: max(0, borders.bottom))
                            }
                        }
                        .clipShape(shape)
                        .allowsHitTesting(false)
                }
            }
            .opacity(Double(options["Opacity"] ?? "") ?? 1)
            .disabled(rawEnabled?.lowercased() == "false")
            .allowsHitTesting(options["IsHitTestVisible"] != "False")

        let hasGroupRowMenu = page == "ScriptControlPage" && XamlElement.binding(options["ItemsSource"]) == "ScriptGroups"
        if !hasGroupRowMenu, let menu = node.property("ContextMenu")?.content.first(where: { $0.name == "ContextMenu" }),
           options["IsHitTestVisible"] != "False", rawEnabled?.lowercased() != "false" {
            let withMenu = view.contextMenu { contextItems(menu.children) }
            if let help = presentation.raw(options["ToolTip"]), !help.isEmpty {
                withMenu.help(help)
            } else {
                withMenu
            }
        } else if let help = presentation.raw(options["ToolTip"]), !help.isEmpty {
            view.help(help)
        } else {
            view
        }
    }

    @ViewBuilder private func control(_ options: [String: String]) -> some View {
        switch node.name {
        case "Border":
            // Border 的画刷和描边覆盖整个待呈现区域，子控件在此区域内自行对齐。
            grid().padding(resources.insets(options["Padding"]))
        case "ContentControl" where children.isEmpty:
            group(presentation.styledContent(node))
        case "Page", "UserControl", "FluentWindow", "Window", "ContentControl", "Viewbox",
             "HeaderedContentControl", "Decorator", "AdornerDecorator", "TransitioningContentControl":
            if children.count == 1, let child = children.first {
                render(child).padding(resources.insets(options["Padding"]))
            } else {
                group(children).padding(resources.insets(options["Padding"]))
            }
        case "Grid": grid()
        case "StackPanel": group(children, axis: options["Orientation"] == "Horizontal" ? .horizontal : .vertical)
        case "DockPanel": dock()
        case "WrapPanel":
            XamlWrapLayout(axis: options["Orientation"] == "Vertical" ? .vertical : .horizontal,
                           itemWidth: resources.number(options["ItemWidth"]),
                           itemHeight: resources.number(options["ItemHeight"])) {
                ForEach(children, id: \.id) { render($0) }
            }
        case "UniformGrid": uniformGrid(options)
        case "ScrollViewer":
            let allowsHorizontal = ["Auto", "Visible", "Hidden"].contains(options["HorizontalScrollBarVisibility"] ?? "")
            let allowsVertical = options["VerticalScrollBarVisibility"] != "Disabled"
            let axes = allowedAxes(horizontal: allowsHorizontal, vertical: allowsVertical)
            let hidden = allowedAxes(horizontal: options["HorizontalScrollBarVisibility"] == "Hidden",
                                     vertical: options["VerticalScrollBarVisibility"] == "Hidden")
            FluentScrollView(axes: axes, hiddenIndicators: hidden) { group(children) }
        case "TextBlock", "Label", "AccessText", "Run", "Hyperlink": text(options)
        case "SymbolIcon", "SymbolIconFilled", "FontIcon": icon(node)
        case "ImageIcon", "Image": image(options["Source"])
        case "CardControl", "CardExpander", "Expander", "CardAction", "Card", "GroupBox": card(options)
        case "Button", "MenuItem", "HyperlinkButton", "ToggleButton", "TwoStateButton", "SoloTaskButton", "RepeatButton":
            actionButton(options)
        case "DropDownButton", "SplitButton", "Menu": flyout(options)
        case "ToggleSwitch", "CheckBox", "RadioButton": toggle(options)
        case "TextBox", "PasswordBox", "NumberBox", "RichTextBox", "AutoSuggestBox": field(options)
        case "ComboBox", "MultiSelectComboBox", "CascadeSelector", "ComboBoxWithPopup": combo(options)
        case "CombatStrategyPicker" where options["SoloFight"] == "True":
            @Bindable var fight = session.model.autoFightSettings
            CombatStrategyPickerView(strategy: $fight.strategy, controller: session.model.controllerMode.enabled)
                .disabled(session.model.autoFightRunning)
        case "CombatTeamControl":
            @Bindable var fight = session.model.autoFightSettings
            CombatTeamControl(names: $fight.teamNames,
                              controller: session.model.controllerMode.enabled ? session.model.automationLayout : nil)
                .disabled(session.model.autoFightRunning)
        case "CombatOptions":
            if session.model.controllerMode.enabled {
                ControllerFightOptions(settings: session.model.autoFightSettings, layout: session.model.automationLayout,
                                       pickEnabled: session.model.controllerPickEnabled)
                    .disabled(session.model.autoFightRunning)
            } else {
                group(children)
            }
        case "TabControl": tabs(options)
        case "ControllerModeControl":
            ControllerModeControl(enabled: Binding(get: { session.model.controllerMode.enabled },
                                                   set: session.model.setControllerModeEnabled),
                                  layout: session.model.controllerLayout, locked: session.model.controllerModeLocked,
                                  theme: theme)
        case "ControllerSettingsControl": controllerSettings
        case "ExternalAccessControl": ExternalAccessControl(service: session.model.externalAccess, theme: theme)
        case "PickFrameRateControl": PickFrameRateControl(model: session.model, theme: theme)
        case "GuideMapControl": GuideMapControl(model: session.model.mapMask)
        case "StoryAdvanceControl": StoryAdvanceControl(settings: session.model.storySettings)
        case "TcgOfflineControls": TcgOfflineControls(model: session.model)
        case "Slider": slider(options)
        case "ProgressBar", "ProgressRing": progress(options)
        case "ListView", "TreeListView", "ListBox", "ItemsControl", "DataGrid", "TreeView": list(options)
        case "Separator":
            Rectangle().fill(resources.color(options["Background"]) ?? theme.divider)
                .frame(height: resources.number(options["Height"]) ?? 1)
                .accessibilityHidden(true)
        case "GridSplitter":
            Rectangle().fill(resources.color(options["Background"]) ?? theme.divider)
        case "Ellipse", "Rectangle", "InfoBadge":
            if node.name == "Ellipse" {
                Ellipse().fill(resources.color(options["Fill"]) ?? theme.accent)
            } else if node.name == "InfoBadge" {
                Circle().fill(theme.accent).frame(width: 8, height: 8)
            } else {
                Rectangle().fill(resources.color(options["Fill"]) ?? theme.accent)
            }
        case "TitleBar":
            Text(presentation.raw(options["Title"]) ?? "").font(fluentFont(12))
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .padding(.horizontal, 16)
        case "CustomDrawer" where !presentation.isTrue(presentation.raw(options["IsOpen"])):
            EmptyView()
        case "NavigationViewItemSeparator", "NavigationViewItemHeader", "ContextMenu", "ToolTip", "ContentPresenter",
             "ResourceDictionary", "DataTemplate", "Style", "Path", "InfoBar", "Popup":
            EmptyView()
        default: customControl()
        }
    }

    private func grid() -> some View {
        let horizontal = tracks("ColumnDefinitions", axis: .horizontal)
        let vertical = tracks("RowDefinitions", axis: .vertical)
        let children = children
        return XamlGridLayout(columns: horizontal, rows: vertical, cells: children.map(XamlGridLayout.Cell.init),
                              horizontalSplits: horizontalSplits, verticalSplits: verticalSplits) {
            ForEach(children, id: \.id) { child in
                if child.name == "GridSplitter" {
                    splitter(child, columns: horizontal.count, rows: vertical.count)
                } else {
                    render(child)
                }
            }
        }
    }

    @ViewBuilder private func splitter(_ child: XamlElement, columns: Int, rows: Int) -> some View {
        let cell = XamlGridLayout.Cell(child)
        let horizontal = child["ResizeDirection"] == "Columns" ||
            (child["ResizeDirection"] != "Rows" && resources.number(child["Height"]) == nil)
        let index = horizontal ? cell.column : cell.row
        let count = horizontal ? columns : rows
        if index > 0 && index < count - 1 {
            let offset = Binding(get: { (horizontal ? horizontalSplits : verticalSplits)[index] ?? 0 },
                                 set: { if horizontal { horizontalSplits[index] = $0 } else { verticalSplits[index] = $0 } })
            FluentGridSplitter(axis: horizontal ? .horizontal : .vertical, movement: offset,
                               showsIndicator: child["macOS.SplitterAppearance"] != "Hidden") {
                render(child)
            }
        } else {
            render(child)
        }
    }

    private func tracks(_ key: String, axis: Axis) -> [XamlGridLayout.Track] {
        if let definitions = node.property(key)?.content, !definitions.isEmpty {
            return definitions.map { XamlGridLayout.Track($0, axis: axis) }
        }
        if let definitions = node[key] {
            return definitions.split(separator: ",").map { definition in
                let element = XamlElement(
                    id: -1, name: key,
                    attributes: [axis == .horizontal ? "Width" : "Height": definition.trimmingCharacters(in: .whitespaces)])
                return XamlGridLayout.Track(element, axis: axis)
            }
        }
        return [XamlGridLayout.Track(axis: axis)]
    }

    @ViewBuilder private func dock() -> some View {
        dockContent(ArraySlice(children))
    }

    private func dockContent(_ elements: ArraySlice<XamlElement>) -> AnyView {
        guard let first = elements.first else { return AnyView(EmptyView()) }
        guard elements.count > 1 else { return render(first) }
        let rest = dockContent(elements.dropFirst())
        switch first["DockPanel.Dock"] {
        case "Top": return AnyView(VStack(spacing: 0) {
            render(first).fixedSize(horizontal: false, vertical: true)
            rest
        })
        case "Bottom": return AnyView(VStack(spacing: 0) {
            rest
            render(first).fixedSize(horizontal: false, vertical: true)
        })
        case "Right": return AnyView(HStack(spacing: 0) {
            rest
            render(first).fixedSize(horizontal: true, vertical: false)
        })
        default: return AnyView(HStack(spacing: 0) {
            render(first).fixedSize(horizontal: true, vertical: false)
            rest
        })
        }
    }

    private func allowedAxes(horizontal: Bool, vertical: Bool) -> Axis.Set {
        var axes: Axis.Set = []
        if horizontal { axes.insert(.horizontal) }
        if vertical { axes.insert(.vertical) }
        return axes
    }

    private func uniformGrid(_ options: [String: String]) -> some View {
        let columns: [GridItem]
        if let count = Int(options["Columns"] ?? ""), count > 0 {
            columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: count)
        } else {
            columns = [GridItem(.adaptive(minimum: resources.number(options["ItemWidth"]) ?? 160), spacing: 0)]
        }
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
            ForEach(children, id: \.id) { render($0) }
        }
    }

    @ViewBuilder private func customControl() -> some View {
        if let path = WindowsViews.controlPath(node.name), !ancestors.contains(path), ancestors.count < 8,
           let document = WindowsViews.document(path) {
            let documentResources = XamlResources(document: document, theme: theme)
            let reference = XamlPresentation(page: page, resources: documentResources,
                                             theme: theme, session: session, item: presentation.item)
            AnyView(XamlControl(node: document, presentation: reference, ancestors: ancestors + [path]))
        } else if !children.isEmpty {
            group(children)
        } else if let value = presentation.raw(node["Content"]), !value.isEmpty {
            Text(value)
        }
    }

    @ViewBuilder func icon(_ element: XamlElement, size: CGFloat? = nil) -> some View {
        let options = presentation.settings(element)
        let points = resources.number(options["FontSize"]) ?? size ?? 20
        if let symbol = presentation.raw(options["Symbol"]) {
            FluentIcon(symbol: symbol, size: points, filled: element.name == "SymbolIconFilled")
        } else if let glyph = presentation.raw(options["Glyph"]) {
            let transform = element.property("RenderTransform")?.first("ScaleTransform") ??
                resources.style(element["Style"]).last { $0["Property"] == "RenderTransform" }?.first("ScaleTransform")
            let font = options["FontFamily"]?.contains("FluentSystemIcons") == true
                ? "FluentSystemIcons-Regular" : "FgiRegular"
            Text(verbatim: glyph).font(.custom(font, fixedSize: points))
                .frame(width: points, height: points)
                .scaleEffect(x: resources.number(transform?["ScaleX"]) ?? 1, y: resources.number(transform?["ScaleY"]) ?? 1)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder func icon(_ input: String?, property: XamlElement?, size: CGFloat = 16) -> some View {
        if let icon = property?.content.first {
            self.icon(icon, size: size)
        } else if let symbol = XamlElement.markup(input), symbol.kind == "ui:SymbolIcon" {
            FluentIcon(symbol: symbol.value, size: size)
        }
    }

    @ViewBuilder func image(_ resource: String?) -> some View {
        if let file = imageFile(resource),
           let image = NSImage(contentsOf: file) {
            Image(nsImage: image).resizable().scaledToFit().accessibilityHidden(true)
        }
    }

    @ViewBuilder private func imageBrush(_ brush: XamlElement) -> some View {
        if let file = imageFile(brush["ImageSource"]), let image = NSImage(contentsOf: file) {
            GeometryReader { geometry in
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                    .mask {
                        if let mask = node.property("OpacityMask")?.first("LinearGradientBrush") {
                            let stops = mask.content.compactMap { stop -> Gradient.Stop? in
                                guard let color = resources.color(stop["Color"]) else { return nil }
                                return Gradient.Stop(color: color, location: resources.number(stop["Offset"]) ?? 0)
                            }
                            LinearGradient(stops: stops, startPoint: .bottomLeading, endPoint: .topTrailing)
                        } else {
                            Rectangle()
                        }
                    }
                    .accessibilityHidden(true)
            }
        }
    }

    private func imageFile(_ value: String?) -> URL? {
        guard let value else { return nil }
        if XamlElement.binding(value) == "BannerImageSource" {
            if let banner = session.banner { return banner }
            return Bundle.main.url(forResource: "banner", withExtension: "png", subdirectory: "WindowsUI/Images")
        }
        guard let path = presentation.raw(value), let name = path.split(separator: "/").last else { return nil }
        return Bundle.main.resourceURL?.appendingPathComponent("WindowsUI/Images/\(name)")
    }

    func contextItems(_ elements: [XamlElement]) -> AnyView {
        AnyView(ForEach(elements.filter { presentation.shows($0) }, id: \.id) { item in
            if item.name == "Separator" {
                Divider()
            } else if item.name == "MenuItem" {
                let label = presentation.text(item)
                let action = session.action(XamlElement.binding(item["Command"]), page: page)
                let enabled = presentation.raw(item["IsEnabled"]).map { presentation.isTrue($0) } ?? true
                if item.content.contains(where: { $0.name == "MenuItem" }) {
                    Menu(label) { contextItems(item.content) }.disabled(!enabled)
                } else {
                    Button(label) { action?() }.disabled(!enabled || action == nil)
                }
            }
        })
    }
}
