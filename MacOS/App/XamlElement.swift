import Foundation

/// 从应用包读取原版 XAML，保留控件树、属性、标记扩展和文档顺序。
final class XamlElement {
    let id: Int
    let name: String
    let qualifiedName: String
    fileprivate(set) var attributes: [String: String]
    fileprivate(set) var children: [XamlElement] = []
    fileprivate(set) var text = ""

    init(id: Int, name: String, attributes: [String: String]) {
        self.id = id
        qualifiedName = name
        self.name = name.split(separator: ":").last.map(String.init) ?? name
        self.attributes = attributes
    }

    subscript(_ name: String) -> String? { attributes[name] }

    /// 不把模板、事件和属性元素作为普通子控件呈现。
    var content: [XamlElement] {
        children.filter { !$0.name.contains(".") && $0.name != "ContextMenu" }
    }

    func property(_ name: String) -> XamlElement? {
        children.first { $0.name == "\(self.name).\(name)" } ??
            children.first { $0.name.hasSuffix(".\(name)") }
    }

    func first(_ name: String) -> XamlElement? {
        first { $0.name == name }
    }

    /// 深度优先定位具有指定结构或绑定的控件。
    fileprivate func first(where matches: (XamlElement) -> Bool) -> XamlElement? {
        if matches(self) { return self }
        for child in children {
            if let match = child.first(where: matches) { return match }
        }
        return nil
    }

    /// 在不改动 Windows XAML 的情况下替换 macOS 展示所用的属性。
    fileprivate func updating(_ overrides: [String: String]) -> XamlElement {
        let element = XamlElement(id: id, name: qualifiedName, attributes: attributes.merging(overrides) { _, new in new })
        element.children = children
        element.text = text
        return element
    }

    var literal: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func markup(_ input: String?) -> (kind: String, value: String)? {
        guard let input, input.hasPrefix("{"), input.hasSuffix("}"),
              let space = input.firstIndex(of: " ") else { return nil }
        return (String(input[input.index(after: input.startIndex)..<space]),
                String(input[input.index(after: space)..<input.index(before: input.endIndex)]))
    }

    static func display(_ input: String?) -> String? {
        guard let input else { return nil }
        if input.hasPrefix("{}") { return String(input.dropFirst(2)) }
        guard input.hasPrefix("{") else { return input }
        guard let markup = markup(input), markup.kind == "i18n:T" else { return nil }
        return markup.value
    }

    static func binding(_ input: String?) -> String? {
        guard let markup = markup(input), markup.kind == "Binding" else { return nil }
        // 原版旋转寻敌等绑定在 Binding 后留有多个空格。
        let first = markup.value.split(separator: ",", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces) ?? ""
        if first.hasPrefix("Path=") { return String(first.dropFirst(5)) }
        return first.contains("=") ? nil : first
    }
}

/// 为 XML 节点分配文档内稳定标识，供展开状态与导航动画使用。
final class XamlDocumentParser: NSObject, XMLParserDelegate {
    private var stack: [XamlElement] = []
    private var nextID = 0
    private var root: XamlElement?

    static func read(_ url: URL) -> XamlElement? {
        guard let parser = XMLParser(contentsOf: url) else { return nil }
        let delegate = XamlDocumentParser()
        parser.delegate = delegate
        return parser.parse() ? delegate.root : nil
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes attributeDict: [String: String]) {
        let node = XamlElement(id: nextID, name: qualifiedName ?? elementName, attributes: attributeDict)
        nextID += 1
        if let parent = stack.last { parent.children.append(node) } else { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        _ = stack.popLast()
    }
}

/// 同一份 XAML 在导航、页面和弹窗中按需加载并缓存。
@MainActor
enum WindowsViews {
    private static let controls: [String: String] = {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("WindowsUI"),
              let files = FileManager.default.enumerator(at: root.appendingPathComponent("View"),
                                                        includingPropertiesForKeys: nil) else { return [:] }
        var index: [String: String] = [:]
        for case let url as URL in files where url.pathExtension == "xaml" {
            let relative = String(url.deletingPathExtension().path.dropFirst(root.path.count + 1))
            index[url.deletingPathExtension().lastPathComponent.lowercased()] = relative
        }
        return index
    }()

    static func controlPath(_ name: String) -> String? { controls[name.lowercased()] }

    private static var documents: [String: XamlElement] = [:]

    static func document(_ path: String) -> XamlElement? {
        if let document = documents[path] { return document }
        guard let directory = Bundle.main.resourceURL?.appendingPathComponent("WindowsUI"),
              let document = XamlDocumentParser.read(directory.appendingPathComponent(path + ".xaml")) else { return nil }
        if path == "View/Pages/HomePage" {
            // PlayCover 只连接本机游戏窗口，保留普通横幅和截图器。
            removeSettingsRows(in: document.first("StackPanel"), bindings: [
                "CloudWebInstanceDisplayName", "OpenCloudWebInstanceWindowCommand", "OpenChildSessionWindowCommand"
            ])
            adaptHomeCaptureSettings(in: document)
            adaptHomeStartSettings(in: document)
            adaptHomeControllerMode(in: document)
        } else if path == "View/Pages/ScriptControlPage" {
            adaptScriptControlSidebar(in: document)
        } else if path == "View/Pages/CommonSettingsPage" {
            adaptCommonSettings(in: document)
            adaptExternalAccess(in: document)
            adaptControllerSettings(in: document)
            adaptMaskWindowSettings(in: document)
            adaptDeveloperSettings(in: document)
        } else if path == "View/Pages/NotificationSettingsPage" {
            removeSettingsRows(in: document.first("StackPanel"), bindings: ["Config.NotificationConfig.WindowsUwpNotificationEnabled"])
        } else if path == "View/Pages/KeyBindingsSettingsPage" {
            removeSettingsRows(in: document.first("Grid"), bindings: ["FetchFromRegistryCommand"])
        } else if path == "View/Pages/TriggerSettingsPage" {
            adaptTriggerSettings(in: document)
        } else if path == "View/Pages/TaskSettingsPage" {
            adaptAutoFightSettings(in: document)
            adaptTcgSettings(in: document)
            adaptMusicGameSettings(in: document)
        } else if path.hasPrefix("View/Windows/AutoPick") && path.hasSuffix("ConfigWindow") {
            adaptPickRuleWindow(in: document)
        }
        applyProductName(to: document)
        documents[path] = document
        return document
    }

    /// Mac 使用菜单栏和前台输入，移除托盘、Win32 窗口控制、系统通知及 WGC 截图设置。
    private static func adaptCommonSettings(in document: XamlElement) {
        guard let panel = document.first("StackPanel") else { return }
        removeSettingsRows(in: panel, bindings: ["Config.CommonConfig.ExitToTray"])
        guard let other = panel.content.first(where: { card in
            card.first { XamlElement.binding($0["IsChecked"]) == "Config.OtherConfig.WindowClassDetectPreferred" } != nil
        }) else { return }
        let hint = other.property("Header")?.first { $0.name == "TextBlock" && $0["Grid.Row"] == "1" }
        hint?.attributes["Text"] = "{i18n:T 服务器时区、图标识别和 OCR 配置}"
        removeSettingsRows(in: other.content.first { $0.name == "StackPanel" }, bindings: [
            "Config.OtherConfig.WindowClassDetectPreferred", "Config.OtherConfig.RestoreFocusOnLostEnabled",
            "Config.OtherConfig.SuppressWindowsNotificationsDuringSoloTask", "Config.DisableInputMonitor",
            "Config.WgcMinUpdateIntervalMs", "Config.WgcV2UseCpuConvert"
        ])
    }

    /// 保留原卡片标题、图标和展开状态，使用原生控件管理本机服务、端口和访问令牌。
    private static func adaptExternalAccess(in document: XamlElement) {
        guard let card = document.first(where: { node in
            node.name == "CardExpander" && node.first(where: {
                XamlElement.binding($0["IsChecked"]) == "Config.ExternalAccessConfig.McpEnabled"
            }) != nil
        }), let index = card.children.firstIndex(where: { $0.name == "StackPanel" }) else { return }
        let hint = card.property("Header")?.first { $0.name == "TextBlock" && $0["Grid.Row"] == "1" }
        hint?.attributes["Text"] = "{i18n:T 仅限本机，支持 AI 客户端通过 MCP 连接}"
        card.attributes["ContentPadding"] = "16"
        card.children[index] = XamlElement(id: card.children[index].id, name: "macOS:ExternalAccessControl", attributes: [:])
    }

    /// 保留原版开发者入口和目录链接，说明游戏窗口限制与 Mac 奖励调试图的范围。
    private static func adaptDeveloperSettings(in document: XamlElement) {
        guard let card = document.first(where: { node in
            node.name == "CardExpander" && node.first(where: {
                XamlElement.binding($0["Command"]) == "OpenRecognitionTemplateEditorFromImageCommand"
            }) != nil
        }), let stack = card.content.first(where: { $0.name == "StackPanel" }) else { return }
        for row in stack.content {
            let hint = row.children.first { $0.name == "TextBlock" && $0["Grid.Row"] == "1" }
            if let toggle = row.first("ToggleSwitch") {
                toggle.attributes["AutomationProperties.Name"] = XamlElement.display(row.first("TextBlock")?["Text"])
                switch XamlElement.binding(toggle["IsChecked"]) {
                case "Config.CommonConfig.ScreenshotEnabled":
                    adaptScreenshotDirectory(hint, binding: "GameScreenshotDirectory",
                                             detail: "启动截图器并切回原神，用快捷键保存原尺寸 PNG。")
                case "Config.CommonConfig.ScreenshotUidCoverEnabled":
                    hint?.attributes["Text"] = "{i18n:T 保存前用白色遮盖截图右下角的 UID 区域，不改变游戏画面。}"
                case "Config.CommonConfig.RewardRecognitionScreenshotEnabled":
                    adaptScreenshotDirectory(hint, binding: "RewardScreenshotDirectory",
                                             detail: "识别到中文奖励页时自动保存带卡片框的奖励区域，不统计物品数量。")
                default: break
                }
            } else if let button = row.first("Button") {
                if XamlElement.binding(button["Command"]) == "GoToHotKeyPageCommand" {
                    button.attributes["Content"] = "{Binding GameScreenshotShortcutText, Mode=OneWay}"
                    hint?.attributes["Text"] = "{i18n:T 在快捷键页面设置「游戏截图」，支持组合键和鼠标侧键。}"
                } else {
                    hint?.attributes["Text"] = "{i18n:T 选择本地图片，框选模板与搜索范围，导出 PNG 和 Recognition.json。}"
                }
            }
        }
    }

    /// 保留原有的 Finder 链接，在它旁边独立提供更改和重置操作。路径仅展示，不能双向回写。
    private static func adaptScreenshotDirectory(_ hint: XamlElement?, binding: String, detail: String) {
        guard let hint, let description = hint.first("Run"), let open = hint.first("Hyperlink"),
              let path = open.first("Run") else { return }
        description.attributes["Text"] = "{i18n:T \(detail)}"
        path.attributes["Text"] = "{Binding \(binding), Mode=OneWay}"
        let base = -1000 - hint.id * 10
        hint.children = [description, XamlElement(id: base, name: "LineBreak", attributes: [:]),
                         XamlElement(id: base - 1, name: "Run", attributes: ["Text": "{i18n:T 保存到 }"]), open]
        for (index, action) in [("Choose", "更改目录…"), ("Reset", "恢复默认")].enumerated() {
            let id = base - 2 - index * 3
            let link = XamlElement(id: id, name: "Hyperlink", attributes: [
                "Command": "{Binding \(action.0)\(binding)Command}"
            ])
            link.children = [XamlElement(id: id - 1, name: "Run", attributes: ["Text": "{i18n:T \(action.1)}"])]
            hint.children.append(XamlElement(id: id - 2, name: "Run", attributes: ["Text": "    "]))
            hint.children.append(link)
        }
    }

    /// 复用原版遮罩总开关，Mac 运行时补上由 Windows 样式编辑器动态生成的状态和日志开关。
    private static func adaptMaskWindowSettings(in document: XamlElement) {
        guard let card = document.first(where: { element in
            element.name == "CardExpander" && element.property("Header")?.first(where: {
                XamlElement.binding($0["IsChecked"]) == "Config.MaskWindowConfig.MaskEnabled"
            }) != nil
        }), let header = card.property("Header"),
            let stack = card.content.first(where: { $0.name == "StackPanel" }) else { return }
        header.first("ToggleSwitch")?.attributes["AutomationProperties.Name"] = "启用遮罩窗口"
        let hint = header.first { $0.name == "TextBlock" && $0["Grid.Row"] == "1" }
        hint?.attributes["Text"] = "{i18n:T 连接截图器并切回原神后显示状态、日志及识别结果。立即生效，关闭后自动化任务仍会运行。}"
        let items = [("ShowStatus", "显示任务状态栏"), ("ShowLogBox", "显示最近两条任务日志")]
        for (index, item) in items.enumerated() {
            stack.children.insert(XamlElement(id: -107 - index, name: "ui:ToggleSwitch", attributes: [
                "Content": "{i18n:T \(item.1)}", "Margin": "16,12,16,4",
                "IsChecked": "{Binding Config.MaskWindowConfig.\(item.0), Mode=TwoWay}"
            ]), at: index)
        }
    }

    /// 在「通用功能设置」的按键绑定前放置手柄适配，不改变 Windows 原版页面。
    private static func adaptControllerSettings(in document: XamlElement) {
        guard let stack = document.content.first(where: { $0.name == "StackPanel" }) else { return }
        let bindings = stack.children.firstIndex { card in
            card.first { XamlElement.binding($0["Command"]) == "OpenKeyBindingsWindowCommand" } != nil
        }
        // 上游若移除按键绑定，仍可从设置页访问手柄配置。
        let card = XamlElement(id: -105, name: "ui:CardExpander", attributes: [
            "Header": "{i18n:T 手柄适配}", "Icon": "{ui:SymbolIcon XboxController24}",
            "Margin": "0,0,0,12", "ContentPadding": "16,0,16,16", "IsExpanded": "True"
        ])
        card.children = [XamlElement(id: -106, name: "macOS:ControllerSettingsControl", attributes: [:])]
        stack.children.insert(card, at: bindings ?? stack.children.endIndex)
    }

    /// 界面资源仍来自上游 XAML，只替换 macOS 展示给用户的品牌文本。
    private static func applyProductName(to node: XamlElement) {
        let keys = ["Text", "Title", "Header", "Content", "ToolTip"]
        for key in keys {
            guard let value = node[key], XamlElement.display(value) != nil else { continue }
            node.attributes[key] = productText(value)
        }
        if node.children.isEmpty { node.text = productText(node.text) }
        for child in node.children { applyProductName(to: child) }
    }

    private static func productText(_ value: String) -> String {
        value.replacingOccurrences(of: "BetterGI 更好的原神", with: "BetterFI")
            .replacingOccurrences(of: "更好的原神，免费且开源", with: "原神工具 · macOS 版")
            .replacingOccurrences(of: #"(?<![A-Za-z0-9_])BetterGI(?![A-Za-z0-9_])"#,
                                  with: "BetterFI", options: .regularExpression)
    }

    /// 调度器改用不可见拖拽热区，隐藏原版中点和整条分割线装饰。
    private static func adaptScriptControlSidebar(in document: XamlElement) {
        guard let grid = document.first(where: { element in
            element.name == "Grid" && element.content.contains {
                $0.name == "GridSplitter" && $0["Grid.Column"] == "1"
            }
        }) else { return }

        for index in grid.children.indices {
            let child = grid.children[index]
            guard child["Grid.Column"] == "1" else { continue }
            if child.name == "GridSplitter" {
                grid.children[index] = child.updating([
                    "Width": "16",
                    "macOS.SplitterAppearance": "Hidden"
                ])
            } else if child.name == "FontIcon" || child.name == "Rectangle" {
                grid.children[index] = child.updating(["Visibility": "Collapsed"])
            }
        }
    }

    /// 首页截图器下方单独放置开关，不影响 Windows 页面，也不依赖截图器的展开状态。
    private static func adaptHomeControllerMode(in document: XamlElement) {
        guard let panel = document.content.first(where: { $0.name == "StackPanel" }) else { return }
        let capture = panel.children.firstIndex { row in
            row.first { XamlElement.binding($0["EnableCommand"]) == "StartTriggerCommand" } != nil
        }
        let control = XamlElement(id: -109, name: "macOS:ControllerModeControl", attributes: ["Margin": "0,0,0,12"])
        panel.children.insert(control, at: capture.map { $0 + 1 } ?? panel.children.endIndex)
    }

    /// 启动卡片沿用原版布局，只替换平台相关的捕获设置。
    private static func adaptHomeCaptureSettings(in document: XamlElement) {
        let captureCard = document.first(where: { element in
            element.name == "CardExpander" && element.first(where: {
                XamlElement.binding($0["SelectedValue"]) == "Config.CaptureMode"
            }) != nil
        })
        guard let settings = document.first(where: { panel in
            panel.name == "StackPanel" && panel.content.contains { row in
                row.name == "Grid" && row.content.contains { XamlElement.binding($0["SelectedValue"]) == "Config.CaptureMode" }
            }
        }) else { return }

        if let header = captureCard?.property("Header")?.first("Grid"),
           let buttonStack = header.first(where: { element in
               element.name == "StackPanel" && element.first(where: {
                   XamlElement.binding($0["EnableCommand"]) == "StartTriggerCommand"
               }) != nil
           }) {
            buttonStack.attributes["Grid.RowSpan"] = "1"
            header.children.append(XamlElement(id: -102, name: "ui:TextBlock", attributes: [
                "Grid.Row": "1",
                "Grid.Column": "1",
                "Margin": "0,0,24,0",
                "HorizontalAlignment": "Right",
                "VerticalAlignment": "Center",
                "FontSize": "11",
                "Foreground": "{ui:ThemeResource TextFillColorTertiaryBrush}",
                "Text": "{Binding GameAvailabilityText, Mode=OneWay}"
            ]))
        }

        // 识别子进程不使用 Windows 推理设备选择器或位图缓存。
        removeSettingsRows(in: settings, bindings: [
            "Config.AutoFixWin11BitBlt", "Config.WgcUseBitmapCache", "OpenHardwareAccelerationSettingsCommand"
        ])

        for row in settings.content where row.name == "Grid" {
            for (index, control) in row.children.enumerated() {
                if XamlElement.binding(control["SelectedValue"]) == "Config.CaptureMode" {
                    var layout = control.attributes.filter { $0.key.hasPrefix("Grid.") || $0.key == "Margin" }
                    layout["Text"] = "{Binding Config.CaptureMode, Mode=OneWay}"
                    layout["VerticalAlignment"] = "Center"
                    row.children[index] = XamlElement(id: control.id, name: "TextBlock", attributes: layout)
                } else if XamlElement.binding(control["Command"]) == "ManualPickWindowCommand" {
                    row.children[index] = control.updating(["IsEnabled": "{Binding CanManuallyAttachCapture}"])
                } else if let text = XamlElement.display(control["Text"]) {
                    switch text {
                    case "推荐选择 BitBlt，问题较少":
                        row.children[index] = control.updating(["Text": "使用 macOS 的窗口捕获接口"])
                    case "默认50ms，普通用户不建议调整这个值，具体调整方式见文档":
                        row.children[index] = control.updating(["Text": "默认 50 毫秒，用于实时触发检查画面的间隔"])
                    case "测试功能，测试几种截图模式的效果":
                        row.children[index] = control.updating(["Text": "选择窗口，预览 ScreenCaptureKit 捕获的画面"])
                    default:
                        break
                    }
                }
            }
        }
    }

    /// 启动卡片保留 macOS 可使用的同时启动、应用选择、自动检测和自动进入游戏。
    private static func adaptHomeStartSettings(in document: XamlElement) {
        guard let card = document.first(where: { element in
            element.name == "CardExpander" && element.first(where: {
                XamlElement.binding($0["IsChecked"]) == "Config.GenshinStartConfig.LinkedStartEnabled"
            }) != nil
        }), let settings = card.content.first(where: { $0.name == "StackPanel" }) else { return }

        // 窗口模式、尺寸和显示器由原生控件管理。
        card.attributes["ShowsGameLaunchSettings"] = "True"
        for row in settings.content {
            for (index, control) in row.children.enumerated() {
                if XamlElement.display(control["Text"]) == "原神安装位置（不支持云原神的联动启动）" {
                    row.children[index] = control.updating(["Text": "{i18n:T 原神安装位置}"])
                } else if XamlElement.binding(control["Text"]) == "Config.GenshinStartConfig.InstallPath" {
                    row.children[index] = control.updating([
                        "Text": "{Binding GenshinInstallStatusText, Mode=OneWay}"
                    ])
                }
            }
            addGenshinDetectionButton(to: row)
        }

        removeSettingsRows(in: settings, bindings: [
            "Config.GenshinStartConfig.AutoDisableGenshinHdrEnabled",
            "Config.GenshinStartConfig.StartGameWithCmd",
            "Config.GenshinStartConfig.RecordGameTimeEnabled",
            "Config.GenshinStartConfig.GenshinStartArgs"
        ])
    }

    /// 在指定容器内按控件绑定匹配整行或整张卡片，避免依赖 Windows 文案或排列顺序。
    /// 删除整行时同步移除其前置分隔线，避免卡片末尾残留空行。
    private static func removeSettingsRows(in settings: XamlElement?, bindings: Set<String>) {
        guard let settings else { return }
        let rows = settings.children.indices.filter { index in
            settings.children[index].first(where: { control in
                [control["IsChecked"], control["Text"], control["Command"]]
                    .compactMap(XamlElement.binding).contains(where: bindings.contains)
            }) != nil
        }
        for index in rows.reversed() {
            settings.children.remove(at: index)
            if index > 0, settings.children[index - 1].name == "Separator" {
                settings.children.remove(at: index - 1)
            }
        }
    }

    /// 在原版浏览按钮左侧插入按状态显示的检测按钮。
    private static func addGenshinDetectionButton(to row: XamlElement) {
        guard row.name == "Grid",
              let browseIndex = row.children.firstIndex(where: {
                  XamlElement.binding($0["Command"]) == "SelectInstallPathCommand"
              }) else { return }
        if let columns = row.property("ColumnDefinitions") {
            columns.children.insert(XamlElement(id: -100, name: "ColumnDefinition", attributes: ["Width": "Auto"]), at: 1)
        }
        row.children[browseIndex] = row.children[browseIndex].updating(["Grid.Column": "2"])
        let detect = XamlElement(id: -101, name: "ui:Button", attributes: [
            "Grid.Row": "0",
            "Grid.RowSpan": "2",
            "Grid.Column": "1",
            "Margin": "0,0,10,0",
            "Command": "{Binding DetectGenshinInstallPathCommand}",
            "Content": "{i18n:T 检测}",
            "Visibility": "{Binding ShowGenshinDetectButton, Converter={StaticResource BooleanToVisibilityConverter}}"
        ])
        row.children.insert(detect, at: browseIndex)
    }

    /// 移除未提供的触发入口，适配地图遮罩、传送和拾取的设置。
    private static func adaptTriggerSettings(in document: XamlElement) {
        // 剧情简介跟随自动剧情卡片，手柄设置统一在通用功能设置中提供。
        if let storyCard = document.first(where: { node in
            node.name == "CardExpander" && node.property("Header")?.first(where: {
                XamlElement.binding($0["IsChecked"]) == "Config.AutoSkipConfig.Enabled"
            }) != nil
        }) {
            storyCard.attributes["ShowsStorySynopsis"] = "True"
            // 前台剧情不提供 Windows 后台按键、自动切回或画中画。
            removeSettingsRows(in: storyCard.content.first { $0.name == "StackPanel" }, bindings: [
                "Config.AutoSkipConfig.RunBackgroundEnabled", "Config.AutoSkipConfig.BringGameToFrontAfterBackgroundDialogEnabled",
                "Config.AutoSkipConfig.PictureInPictureEnabled"
            ])
            // 将对白间隔放在快速跳过开关下方，手柄和键鼠共用同一项设置。
            if let stack = storyCard.content.first(where: { $0.name == "StackPanel" }),
               let quick = stack.children.firstIndex(where: { row in
                   row.children.contains { XamlElement.binding($0["IsChecked"]) == "Config.AutoSkipConfig.QuicklySkipConversationsEnabled" }
               }) {
                // 只调整 Mac 设置页的说明，保留 Windows 原始 XAML 和开关绑定。
                let hint = stack.children[quick].children.first { $0.name == "TextBlock" && $0["Grid.Row"] == "1" }
                hint?.attributes["Text"] = "{i18n:T 关闭后暂停对白和黑屏推进，默认同时暂停自动选择回复。}"
                stack.children.insert(XamlElement(id: -104, name: "macOS:StoryAdvanceControl",
                                                  attributes: ["Margin": "16,0,16,16"]), at: quick + 1)
            }
        }
        if let container = document.first(where: { $0.children.contains(where: { $0.name == "QuestVoiceCard" }) }) {
            container.children.removeAll { $0.name == "QuestVoiceCard" }
        }
        let maskEnabled = "Config.MapMaskConfig.Enabled"
        if let maskSettings = document.first(where: {
            $0.name == "StackPanel" && XamlElement.binding($0["IsEnabled"]) == maskEnabled
        }) {
            maskSettings.attributes.removeValue(forKey: "IsEnabled")
            // 与点位开关并列，方位和攻略对齐不要求选中任何资源点。
            maskSettings.children.append(XamlElement(id: -110, name: "macOS:GuideMapControl",
                                                     attributes: ["Margin": "16,0,16,16"]))
            maskSettings.children.append(XamlElement(id: maskSettings.id * -1, name: "ui:Button", attributes: [
                "Content": "{i18n:T 地图点位设置}",
                "Command": "{Binding OpenMapMaskSettingsCommand}",
                "Margin": "16,0,16,16",
                "HorizontalAlignment": "Left"
            ]))
        }
        if let modeStack = document.first(where: {
            $0.name == "StackPanel" && $0.children.contains(where: {
                $0["Visibility"]?.contains("IsWhitelistAutoPickMode") == true
            })
        }), let whitelistIndex = modeStack.children.firstIndex(where: {
            $0["Visibility"]?.contains("IsWhitelistAutoPickMode") == true
        }) {
            // 名单规则之后插入 macOS 的连续取帧设置，黑名单模式下也保持可见。
            modeStack.children.insert(XamlElement(
                id: -103,
                name: "macOS:PickFrameRateControl",
                attributes: ["Margin": "16"]
            ), at: whitelistIndex + 1)
        }
        let fishingBinding = "Config.AutoFishingConfig.Enabled"
        let isHalfAutoFishing: (XamlElement) -> Bool = { card in
            card.name == "CardExpander" && card.property("Header")?.first(where: {
                XamlElement.binding($0["IsChecked"]) == fishingBinding
            }) != nil
        }
        if let container = document.first(where: { $0.children.contains(where: isHalfAutoFishing) }) {
            container.children.removeAll(where: isHalfAutoFishing)
        }
        updateDescendants(in: document) { element in
            // 手柄跳过提示位于右下角，键鼠布局才使用左上角的点击按钮。
            if XamlElement.display(element["Text"]) == "存在跳过按钮时自动点击" {
                return element.updating(["Text": "{i18n:T 自动跳过已读邀约剧情}"])
            }
            if XamlElement.display(element["Text"]) == "邀约过程中左上角存在跳过按钮时候，自动点击跳过" {
                return element.updating(["Text": "{i18n:T 手柄模式下识别到右下角的跳过提示后按 Y，键鼠模式下点击左上角的跳过按钮。}"])
            }
            if XamlElement.binding(element["IsChecked"]) == "Config.MapMaskConfig.MiniMapMaskEnabled" {
                return element.updating(["IsEnabled": "{Binding \(maskEnabled)}"])
            }
            if XamlElement.display(element["Text"]) == "在遮罩窗口中显示大地图位置与标点信息" {
                return element.updating(["Text": "{Binding MapMaskStatusText}"])
            }
            if XamlElement.display(element["Text"]) == "检测角色红血状态，自动使用便携营养袋回复生命值" {
                return element.updating(["Text": "{i18n:T 装备便携营养袋并将快捷使用小道具设为 Z，可自动恢复生命值或复活。}"])
            }
            if element.name == "TextBlock", let shortcut = element.content.first(where: {
                $0.name == "Hyperlink" && XamlElement.binding($0["Command"]) == "GoToHotKeyPageCommand"
            }) {
                return XamlElement(id: element.id, name: "ui:HyperlinkButton", attributes: [
                    "Grid.Row": element["Grid.Row"] ?? "0",
                    "Grid.Column": element["Grid.Column"] ?? "0",
                    "Padding": "0,2,8,2",
                    "Command": shortcut["Command"] ?? "",
                    "Content": "{Binding QuickTeleportHoldShortcutText}"
                ])
            }
            if element.name == "ComboBox",
               XamlElement.binding(element["SelectedItem"]) == "Config.AutoPickConfig.OcrEngine" {
                return element.updating(["Width": "132"])
            }
            if let text = XamlElement.display(element["Text"]),
               text == "Paddle可识别所有文字，速度慢，消耗少；Yap可识别部分文字，快且准，消耗大" {
                return element.updating([
                    "Text": "{i18n:T 键鼠自动切换优先尝试 Yap，手动选择时只使用所选引擎。手柄拾取使用 Paddle 和 Apple Vision。}"
                ])
            }
            return nil
        }
    }

    /// 只扩展独立战斗卡片。原版的自动秘境共用策略绑定，但不应随之获得启动入口。
    private static func adaptAutoFightSettings(in document: XamlElement) {
        guard let card = document.first(where: { element in
            element.name == "CardExpander" && element.property("Header")?.first(where: {
                XamlElement.binding($0["State"]) == "SoloTaskStates[auto_fight]"
            }) != nil
        }), let stack = card.content.first(where: { $0.name == "StackPanel" }),
           let selector = stack.children.firstIndex(where: { $0.first("CombatStrategyPicker") != nil }),
           let cooldown = stack.children.firstIndex(where: { row in
               row.first { XamlElement.binding($0["Text"]) == "Config.AutoFightConfig.ActionSchedulerByCd" } != nil
           }), selector < cooldown else { return }

        // 切换输入方案时保留原版键鼠设置树，手柄只显示能实际执行的选项。
        let details = XamlElement(id: -201, name: "macOS:CombatOptions", attributes: [:])
        details.children = Array(stack.children.dropFirst(cooldown + 1))
        stack.children.replaceSubrange((cooldown + 1)..., with: [details])
        let row = stack.children[selector]
        row.first("CombatStrategyPicker")?.attributes["SoloFight"] = "True"
        row.first { $0.name == "TextBlock" && $0["Grid.Row"] == "1" }?.attributes["Text"] =
            "{i18n:T 角色名 TXT 可按队伍匹配。数字槽位策略请直接选择文件。}"
        // 原版「强制指定队伍」输入框位于已注释的卡片中，在选择器下方补上可编辑入口。
        stack.children.insert(XamlElement(id: -202, name: "macOS:CombatTeamControl", attributes: [
            "Margin": "16,0,52,0"
        ]), at: selector + 1)
        card.property("Header")?.first("Run")?.attributes["Text"] = "{Binding FightModeDescription, Mode=OneWay}"
    }

    /// 保留原版图标与展开状态，由 Mac 任务卡统一提供对局启停、策略和截图预览。
    private static func adaptTcgSettings(in document: XamlElement) {
        guard let card = document.first(where: { node in
            node.name == "CardExpander" && node.first(where: {
                XamlElement.binding($0["SelectedItem"]) == "Config.AutoGeniusInvokationConfig.StrategyName"
            }) != nil
        }), let header = card.property("Header")?.first("Grid"),
           let index = card.children.firstIndex(where: { $0.name == "StackPanel" }) else { return }

        header.children.removeAll { $0.name == "SoloTaskButton" }
        for text in header.content where text.name == "TextBlock" {
            text.children.removeAll()
            text.attributes["Text"] = text["Grid.Row"] == "1"
                ? "{Binding TcgModeDescription, Mode=OneWay}" : "{i18n:T 七圣召唤}"
        }
        card.children[index] = XamlElement(id: card.children[index].id, name: "macOS:TcgOfflineControls", attributes: [:])
    }

    /// macOS 始终使用原生截图流，移除 Windows 专用的管线开关整行。
    private static func adaptMusicGameSettings(in document: XamlElement) {
        let binding = "Config.AutoMusicGameConfig.UseCapturePipeline"
        guard let container = document.first(where: { $0.name == "StackPanel" && $0.children.contains(where: { row in
            row.name == "Grid" && row.children.contains(where: { XamlElement.binding($0["IsChecked"]) == binding })
        }) }) else { return }
        removeSettingsRows(in: container, bindings: [binding])
    }

    /// 独立规则窗口使用自绘标题栏，并把底部按钮固定为原版尺寸。
    private static func adaptPickRuleWindow(in document: XamlElement) {
        updateDescendants(in: document) { element in
            if element.name == "TitleBar" {
                return element.updating(["Visibility": "Collapsed"])
            }
            guard element.name == "Button",
                  ["SaveCommand", "CancelCommand"].contains(XamlElement.binding(element["Command"])) else {
                return nil
            }
            return element.updating([
                "MinWidth": "88",
                "MinHeight": "32",
                "Height": "32",
                "VerticalAlignment": "Center"
            ])
        }
    }

    /// 把规则编辑区和操作行交给窗口分别布局，操作行始终占用底部的自然高度。
    static func pickRuleLayout(in document: XamlElement) -> (editor: XamlElement, footer: XamlElement?)? {
        guard let grid = document.content.first else { return nil }
        guard let footer = grid.content.first(where: { row in
            row["Grid.Row"] == "3" && row.first { XamlElement.binding($0["Command"]) == "SaveCommand" } != nil
        }) else { return (grid, nil) }

        let editor = grid.updating([:])
        editor.children.removeAll { $0 === footer }
        return (editor, footer)
    }

    /// 原地替换符合条件的后代；返回 nil 时继续向下查找。
    private static func updateDescendants(in node: XamlElement,
                                          transform: (XamlElement) -> XamlElement?) {
        for index in node.children.indices {
            if let replacement = transform(node.children[index]) {
                node.children[index] = replacement
            } else {
                updateDescendants(in: node.children[index], transform: transform)
            }
        }
    }
}
