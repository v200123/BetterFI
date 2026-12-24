import SwiftUI

extension XamlControl {
    @ViewBuilder func text(_ options: [String: String]) -> some View {
        let font = typography(options)
        let justification: TextAlignment = options["TextAlignment"] == "Center" ? .center
            : options["TextAlignment"] == "Right" ? .trailing : .leading
        let alignment: Alignment = justification == .center ? .center : justification == .trailing ? .trailing : .leading
        let inline = options["Text"] == nil && !children.isEmpty
        let content = inline
            ? inlineText(children)
            : Text(verbatim: presentation.raw(options["Text"] ?? options["Content"]) ?? node.literal)
        content
            .font(font)
            .multilineTextAlignment(justification)
            .lineLimit(options["TextTrimming"] != nil ? 1 : nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: alignment)
            .padding(resources.insets(options["Padding"]))
    }

    private func inlineText(_ elements: [XamlElement]) -> Text {
        Text(inlineRuns(elements, inherited: [:]))
    }

    /// 保留 Hyperlink 中各 Run 的独立字库和样式，链接命令仍覆盖整个文字与图标。
    private func inlineRuns(_ elements: [XamlElement], inherited: [String: String]) -> AttributedString {
        var formatted = AttributedString()
        for child in elements {
            if child.name == "LineBreak" {
                formatted += AttributedString("\n")
                continue
            }
            let options = presentation.settings(child)
            let formatting = inherited.merging(options.filter { key, _ in
                ["FontFamily", "FontWeight", "FontSize", "Foreground", "TextDecorations"].contains(key)
            }, uniquingKeysWith: { _, direct in direct })
            var run: AttributedString
            if child.content.isEmpty {
                run = AttributedString(presentation.text(child))
                if formatting["FontWeight"] != nil || formatting["FontSize"] != nil || formatting["FontFamily"] != nil {
                    run.font = typography(formatting)
                }
                if let color = resources.color(formatting["Foreground"]) { run.foregroundColor = color }
                if formatting["TextDecorations"] == "Underline" { run.underlineStyle = .single }
            } else {
                run = inlineRuns(child.content, inherited: formatting)
            }
            if child.name == "Hyperlink" {
                if let url = URL(string: options["NavigateUri"] ?? ""), url.scheme == "https" {
                    run.link = url
                } else if let command = XamlElement.binding(options["Command"]),
                          session.action(command, page: page) != nil {
                    run.link = URL(string: "betterfi-ui://command/\(command)")
                }
                if options["TextDecorations"] != "None" { run.underlineStyle = .single }
            }
            formatted += run
        }
        return formatted
    }

    func typography(_ options: [String: String]) -> Font {
        let reference: (CGFloat, Font.Weight)
        switch options["FontTypography"] {
        case "Caption": reference = (12, .regular)
        case "BodyStrong": reference = (14, .semibold)
        case "BodyLarge": reference = (18, .regular)
        case "Subtitle": reference = (20, .semibold)
        case "Title": reference = (28, .semibold)
        case "TitleLarge": reference = (40, .semibold)
        case "Display": reference = (68, .semibold)
        default: reference = (14, .regular)
        }
        let size = resources.number(options["FontSize"]) ?? reference.0
        let weight: Font.Weight
        switch options["FontWeight"] {
        case "Thin": weight = .thin
        case "Light": weight = .light
        case "Medium": weight = .medium
        case "SemiBold": weight = .semibold
        case "Bold", "ExtraBold": weight = .bold
        default: weight = reference.1
        }
        if options["FontFamily"]?.contains("FluentSystemIcons") == true {
            return .custom("FluentSystemIcons-Regular", fixedSize: size)
        }
        if options["FontFamily"] == "Consolas" { return .system(size: size, weight: weight, design: .monospaced) }
        return fluentFont(size, weight)
    }

    @ViewBuilder func card(_ options: [String: String]) -> some View {
        let expandable = node.name == "CardExpander" || node.name == "Expander"
        let header = node.property("Header")?.content ?? []
        let cardIcon = node.property("Icon")
        let padding = options["ContentPadding"].map(resources.insets) ??
            EdgeInsets(top: 16, leading: 14, bottom: 16, trailing: 14)
        let outerPadding = options["Padding"].map(resources.insets) ?? padding
        let expanded = expandable ? session.expanded(presentation.key(node),
            default: presentation.isTrue(presentation.raw(options["IsExpanded"]))) : nil
        let fill = FluentCardBackground.usesDefaultBrush(options["Background"]) ? nil : resources.color(options["Background"])
        let outline = resources.color(options["BorderBrush"] ?? "{DynamicResource CardBorderBrush}") ?? theme.stroke
        let lineWidth = resources.number(options["BorderThickness"]) ?? 1
        let radius = resources.number(options["CornerRadius"] ?? "{DynamicResource ControlCornerRadius}") ?? 6
        let disabledFill = resources.color("{DynamicResource CardBackgroundDisabled}") ?? theme.controlDisabled
        let disabledOutline = resources.color("{DynamicResource CardBorderBrushDisabled}") ?? theme.controlStroke

        if node.name == "Card" || node.name == "GroupBox" {
            FluentSimpleCard(padding: outerPadding, fill: fill, outline: outline, lineWidth: lineWidth,
                             cornerRadius: radius, disabledFill: disabledFill, disabledOutline: disabledOutline) {
                if header.isEmpty {
                    group(children)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        group(header)
                        group(children)
                    }
                }
            }
        } else if node.name == "CardAction" {
            FluentCardAction(insets: outerPadding,
                             hasIcon: cardIcon != nil || options["Icon"] != nil,
                             showsChevron: options["IsChevronVisible"] != "False",
                             fill: fill,
                             action: session.action(XamlElement.binding(options["Command"]), page: page)) {
                icon(options["Icon"], property: cardIcon, size: 24)
            } content: {
                if children.isEmpty, let content = presentation.raw(options["Content"] ?? options["Header"]) {
                    Text(content)
                } else {
                    if let content = presentation.raw(options["Content"] ?? options["Header"]) {
                        Text(content)
                    }
                    group(children)
                }
            }
        } else {
            FluentCard(expanded: expanded, hasIcon: cardIcon != nil || options["Icon"] != nil,
                       contentPadding: padding, fill: fill, outline: outline,
                       lineWidth: lineWidth, cornerRadius: radius,
                       disabledFill: disabledFill, disabledOutline: disabledOutline) {
                icon(options["Icon"], property: cardIcon, size: 24)
            } header: {
                if header.isEmpty {
                    Text(presentation.raw(options["Header"] ?? options["Content"]) ?? "")
                } else {
                    group(header)
                }
            } contents: {
                if node["ShowsStorySynopsis"] == "True" {
                    StorySynopsisControls(options: Bindable(session.model.storySettings).synopsis)
                }
                group(children)
                if node["ShowsGameLaunchSettings"] == "True" {
                    GameLaunchControls(model: session.model)
                }
            }
        }
    }

    /// 通用设置直接绑定原来的偏好，拾取切换仍由会话清理旧的识别任务。
    var controllerSettings: some View {
        let model = session.model
        return ControllerSettingsControl(
            modeEnabled: model.controllerMode.enabled,
            layout: Binding(get: { model.controllerLayout }, set: model.setControllerLayout),
            autoSwitchControllerLayout: Bindable(model).autoSwitchControllerLayout,
            confirm: Binding(get: { model.storySettings.controllerConfirm.rawValue },
                             set: { model.setStorySetting(.controllerConfirm, value: $0) }),
            storyEnabled: Binding(get: { model.storySettings.enabled(.controllerInput) },
                                  set: { model.setStorySetting(.controllerInput, value: String($0)) }),
            pickEnabled: Binding(get: { model.controllerMode.pickPreferred }, set: model.setControllerPickEnabled),
            redeemEnabled: Binding(get: {
                model.controllerMode.redeemPreferred(preference: model.redemption.controller, story: model.storySettings.enabled(.controllerInput))
            }, set: { model.redemption.controller = $0 }),
            locked: model.controllerModeLocked
        )
    }

    @ViewBuilder func actionButton(_ options: [String: String]) -> some View {
        let config = buttonConfiguration(options)
        let style = buttonStyle(options, prominent: config.prominent)
        let action = config.action
        Button { action?() } label: {
            HStack(spacing: 8) {
                icon(config.icon, property: node.property("Icon"), size: 16)
                if let label = config.label { Text(label) }
                if config.label == nil {
                    if children.count == 1, let child = children.first, child.name == "SymbolIcon" {
                        icon(child)
                    } else if !children.isEmpty {
                        group(children)
                    }
                }
            }
            .font(typography(options))
            .frame(maxWidth: options["HorizontalAlignment"] == "Stretch" || options["Width"] != nil ? .infinity : nil)
        }
        .buttonStyle(style)
        .disabled(action == nil)
        .help(config.help ?? (action == nil ? "未移植" : presentation.raw(options["ToolTip"]) ?? ""))
        .accessibilityLabel(config.label ?? presentation.text(node))
        .keyboardShortcut(options["IsDefault"] == "True" ? .defaultAction
            : options["IsCancel"] == "True" ? .cancelAction : nil)
    }

    private func buttonStyle(_ options: [String: String], prominent: Bool = false) -> FluentButtonStyle {
        let appearance: FluentButtonStyle.Appearance
        switch options["Appearance"] {
        case "Primary", "Accent": appearance = .accent
        case "Transparent": appearance = .navigation
        case "Secondary": appearance = page == "MusicPage" ? .standard : .navigation
        default: appearance = prominent ? .accent : node.name == "HyperlinkButton" ? .navigation : .standard
        }
        let insets = options["Padding"].map(resources.insets) ??
            (page == "MusicPage" && node.name == "ComboBox" ? EdgeInsets(top: 5, leading: 8, bottom: 6, trailing: 8) : nil)
        return FluentButtonStyle(appearance: appearance, insets: insets,
                                 radius: resources.number(options["CornerRadius"]),
                                 minWidth: resources.number(options["MinWidth"]),
                                 width: resources.number(options["Width"]), height: resources.number(options["Height"]),
                                 showsDisabledAccent: page == "MusicPage" || page == "OneDragonFlowPage")
    }

    private func buttonConfiguration(_ options: [String: String])
        -> (label: String?, icon: String?, prominent: Bool, action: (() -> Void)?, help: String?) {
        let command = XamlElement.binding(options["Command"])
        switch node.name {
        case "TwoStateButton":
            let active = presentation.isTrue(presentation.raw(options["IsChecked"]))
            let prefix = active ? "Disable" : "Enable"
            let path = XamlElement.binding(options[prefix + "Command"])
            return (presentation.raw(options[prefix + "Content"]), options[prefix + "Icon"], false,
                    session.action(path, page: page), nil)
        case "SoloTaskButton":
            if XamlElement.binding(options["State"]) == "SoloTaskStates[auto_fight]" {
                let model = session.model
                if model.autoFightRunning {
                    return ("停止", "{ui:SymbolIcon Dismiss24}", false, model.toggleAutoFight, nil)
                }
                if let reason = model.soloTaskStartBlockReason {
                    return ("启动", "{ui:SymbolIcon Play24}", false, nil, reason)
                }
                return ("启动", "{ui:SymbolIcon Play24}", false, model.toggleAutoFight, nil)
            }
            if XamlElement.binding(options["State"]) == "SoloTaskStates[redeem_code]" {
                if session.model.redemption.running {
                    return ("停止", "{ui:SymbolIcon Dismiss24}", false, { session.model.stopRedemption() }, nil)
                }
                return ("启动", "{ui:SymbolIcon Play24}", false, { session.dialog = .redeem }, nil)
            }
            guard let mode = XamlElement.binding(options["State"]).flatMap(MusicAlbumTask.Mode.init(rawValue:)) else {
                return ("启动", "{ui:SymbolIcon Play24}", false, nil, nil)
            }
            let model = session.model
            if model.musicMode == mode {
                return ("停止", "{ui:SymbolIcon Dismiss24}", false, { model.stopMusicGame(mode) }, nil)
            }
            if let reason = model.musicStartBlockReason {
                return ("启动", "{ui:SymbolIcon Play24}", false, nil, reason)
            }
            return ("启动", "{ui:SymbolIcon Play24}", false, { model.startMusicGame(mode) }, nil)
        default:
            return (presentation.raw(options["Content"] ?? options["Header"]),
                    options["Icon"], false, session.action(command, page: page), nil)
        }
    }

    @ViewBuilder func toggle(_ options: [String: String]) -> some View {
        let binding = XamlElement.binding(options["IsChecked"])
        let checked = presentation.isTrue(presentation.raw(options["IsChecked"]))
        let label = presentation.raw(options["Content"] ?? options["Header"])
        if options["GroupName"] == "AutoPickMode", let binding {
            let mode: PickNameFilter.Mode = binding == "IsWhitelistAutoPickMode" ? .whitelist : .blacklist
            Button { session.selectPickMode(mode) } label: {
                HStack(spacing: 14) {
                    group(children).frame(maxWidth: .infinity, alignment: .leading)
                    Circle().strokeBorder(checked || choiceHovered ? theme.accent : theme.controlStroke, lineWidth: 1.5)
                        .frame(width: 20, height: 20)
                        .overlay {
                            if checked { Circle().fill(theme.accent).frame(width: 10, height: 10) }
                        }
                        .accessibilityHidden(true)
                }
                .onHover { choiceHovered = $0 }
            }
            .buttonStyle(FluentButtonStyle(appearance: .choice, selected: checked,
                                           insets: resources.insets(options["Padding"])))
            .accessibilityAddTraits(checked ? .isSelected : [])
        } else {
            let mapped = session.toggleBinding(binding)
            let style: FluentToggleStyle.Shape = node.name == "ToggleSwitch" ? .track : node.name == "CheckBox" ? .check : .radio
            Toggle(isOn: mapped ?? .constant(checked)) {
                if let label { Text(label) }
                if label == nil, !children.isEmpty { group(children) }
            }
            .toggleStyle(FluentToggleStyle(shape: style))
            .accessibilityLabel(options["AutomationProperties.Name"] ?? label ?? "开关")
            .disabled(mapped == nil || (binding == "Config.AutoPickConfig.Enabled" &&
                                        session.model.isBusy && !session.model.isAutoPicking))
            .help(binding.map(AutoStorySettings.deferredBindings.contains) == true ? "P1 待实现" : mapped == nil ? "未移植" : "")
        }
    }

    @ViewBuilder func field(_ options: [String: String]) -> some View {
        let key = node.name == "NumberBox" ? "Value" : "Text"
        let binding = XamlElement.binding(options[key])
        let input = session.textBinding(binding)
        let numeric = storyNumberField(binding)
        let teleportDelay = QuickTeleportSettings.Delay(binding: binding)
        let cooldownNumber = SkillCooldownSettings.NumberField(binding: binding)
        let cooldownColor = SkillCooldownSettings.ColorField(binding: binding)
        let eatInterval = AutoEatSettings.Interval(binding: binding)
        let fightNumber = AutoFightConfiguration.Number(binding: binding)
        let canEdit = input != nil || numeric != nil || teleportDelay != nil
            || fightNumber != nil || binding == "Config.AutoFightConfig.Timeout"
            || cooldownNumber != nil || cooldownColor != nil || eatInterval != nil || binding == "Config.TriggerInterval"
        let value = input ?? .constant(presentation.raw(options[key]) ?? "")
        let placeholder = presentation.raw(options["PlaceholderText"]) ?? ""
        let multiline = options["AcceptsReturn"] == "True" || node.name == "RichTextBox"

        Group {
            if binding == "Config.AutoFightConfig.Timeout" {
                @Bindable var fight = session.model.autoFightSettings
                TextField("自动战斗超时（秒）", value: $fight.timeout, format: .number.grouping(.never))
                    .modifier(FluentFieldStyle())
            } else if let fightNumber {
                @Bindable var fight = session.model.autoFightSettings
                TextField(fightNumber.details.title, value: $fight[fightNumber], format: .number.grouping(.never))
                    .multilineTextAlignment(.center)
                    .modifier(FluentFieldStyle())
            } else if binding == "Config.TriggerInterval" {
                let interval = Binding(get: { session.model.triggerInterval }, set: { session.model.setTriggerInterval($0) })
                TextField("触发器间隔（毫秒）", value: interval, format: .number.grouping(.never))
                    .modifier(FluentFieldStyle())
            } else if let teleportDelay {
                @Bindable var settings = session.model.quickTeleportSettings
                TextField(teleportDelay.label, value: $settings[teleportDelay], format: .number.grouping(.never))
                    .multilineTextAlignment(.center)
                    .modifier(FluentFieldStyle())
            } else if let cooldownNumber {
                @Bindable var settings = session.model.skillCooldownSettings
                TextField(cooldownNumber.title, value: $settings[cooldownNumber], format: .number.grouping(.never))
                    .multilineTextAlignment(.center)
                    .modifier(FluentFieldStyle())
            } else if let cooldownColor {
                @Bindable var settings = session.model.skillCooldownSettings
                TextField(cooldownColor.title, text: $settings[cooldownColor])
                    .modifier(FluentFieldStyle())
            } else if let eatInterval {
                @Bindable var settings = session.model.autoEatSettings
                TextField(eatInterval.label, value: $settings[eatInterval], format: .number.grouping(.never))
                    .multilineTextAlignment(.center)
                    .modifier(FluentFieldStyle())
            } else if let numeric {
                let number = Binding(get: { Int(session.model.storySettings[numeric.key]) ?? 0 },
                                     set: { session.model.setStorySetting(numeric.key, value: String(min(max(0, $0), numeric.maximum))) })
                TextField(numeric.label, value: number, format: .number.grouping(.never))
                    .multilineTextAlignment(.center)
                    .modifier(FluentFieldStyle())
            } else if node.name == "PasswordBox" {
                SecureField(placeholder, text: value)
                    .modifier(FluentFieldStyle())
            } else if multiline {
                FluentMultilineTextField(text: value, placeholder: placeholder)
                    .frame(minHeight: 70)
            } else {
                TextField(placeholder, text: value)
                    .multilineTextAlignment(options["HorizontalContentAlignment"] == "Center" ? .center : .leading)
                    .modifier(FluentFieldStyle())
            }
        }
        .font(typography(options))
        .disabled(!canEdit || options["IsReadOnly"] == "True")
        .help(!canEdit && options["IsReadOnly"] != "True" ? "未移植" : "")
    }

    /// 原版剧情文本框只接收非负数字，语音检测上限与运行时相同。
    private func storyNumberField(_ binding: String?) -> (key: AutoStorySettings.Key, label: String, maximum: Int)? {
        guard let key = AutoStorySettings.Key(binding: binding) else { return nil }
        switch key {
        case .optionDelay: return (key, "选择对话选项前的延迟（毫秒）", Int(Int32.max))
        case .confirmDelay: return (key, "点击对话框确认按钮之前的延迟（毫秒）", Int(Int32.max))
        case .hangoutDelay: return (key, "选择邀约选项前的延迟（毫秒）", Int(Int32.max))
        case .voiceTimeout: return (key, "语音结束检测最大等待（秒）", 600)
        default: return nil
        }
    }

    @ViewBuilder func combo(_ options: [String: String]) -> some View {
        let list = children.filter { ["ComboBoxItem", "String"].contains($0.name) }
        let selectedBinding = XamlElement.binding(options["SelectedItem"] ?? options["SelectedValue"] ?? options["Text"])
        let selection = presentation.raw(options["SelectedItem"] ?? options["SelectedValue"] ?? options["Text"])
        let index = Int(presentation.raw(options["SelectedIndex"]) ?? "") ?? 0
        let label = selection ?? (list.indices.contains(index) ? presentation.text(list[index]) : "")
        if page == "MusicPage" {
            musicCombo(options, list: list)
        } else if AutoFightConfiguration.Text(binding: selectedBinding) == .damageMode {
            let settings = session.model.autoFightSettings
            let values = [("颜色识别", "Color"), ("OCR识别", "Ocr"), ("禁用", "Disabled")]
            FluentComboBox(title: "伤害数字识别模式", options: values.map(\.0),
                           selection: values.first { $0.1 == settings[.damageMode] }?.0 ?? "颜色识别",
                           style: buttonStyle(options)) { name in
                if let value = values.first(where: { $0.0 == name }) { settings[.damageMode] = value.1 }
            }
        } else if AutoFightConfiguration.Text(binding: selectedBinding) == .guardian {
            let settings = session.model.autoFightSettings
            FluentComboBox(title: "盾奶位角色", options: ["关闭", "1", "2", "3", "4"],
                           selection: settings[.guardian], placeholder: "关闭", style: buttonStyle(options)) {
                settings[.guardian] = $0 == "关闭" ? "" : $0
            }
        } else if let key = AutoStorySettings.Key(binding: selectedBinding),
                  let menu = storyMenu(key) {
            FluentComboBox(title: menu.title, options: menu.values, selection: session.model.storySettings[key],
                           placeholder: menu.title, style: buttonStyle(options)) {
                session.model.setStorySetting(key, value: $0)
            }
            .disabled(menu.values.isEmpty)
        } else if selectedBinding == "Config.AutoPickConfig.OcrEngine" {
            let engines = PickOCREngine.allCases
            // 手柄使用固定的自动识别策略，保留用户为键鼠模式选择的引擎。
            let controller = session.model.controllerPickEnabled
            let engine = controller ? PickOCREngine.automatic : session.model.pickOCREngine
            FluentComboBox(title: "自动拾取文字识别引擎", options: engines.map(\.label),
                           selection: engine.label, style: buttonStyle(options)) { label in
                if let engine = engines.first(where: { $0.label == label }) {
                    session.model.setPickOCREngine(engine)
                }
            }
            .disabled(controller)
            .help(controller ? "手柄拾取自动使用 Paddle 和 macOS Vision" : "")
        } else if selectedBinding == "Config.AutoPickConfig.PickKey" {
            if session.model.controllerPickEnabled {
                Text(session.model.pickPromptLabel).frame(maxWidth: .infinity, minHeight: 32)
            } else {
                FluentKeyPicker(keys: GameProbeModel.autoPickKeys, selection: session.model.autoPickKey) { key in
                    session.model.setAutoPickKey(key)
                }
            }
        } else if selectedBinding == "Config.AutoMusicGameConfig.MusicLevel" {
            let settings = session.model.musicAlbumSettings
            FluentComboBox(title: "专辑目标难度", options: MusicAlbumSettings.Difficulty.allCases.map(\.rawValue),
                           selection: settings.difficulty.rawValue, placeholder: "传说", style: buttonStyle(options)) {
                settings.difficulty = MusicAlbumSettings.Difficulty(rawValue: $0) ?? .legendary
            }
            .disabled(session.model.musicMode == .album)
        } else {
            Button {} label: {
                HStack(spacing: 0) {
                    Text(label)
                    Spacer(minLength: 0)
                    FluentIcon(symbol: "ChevronDown24", size: 11)
                        .foregroundStyle(theme.secondary)
                        .padding(.leading, 8)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 32)
            }
            .buttonStyle(FluentButtonStyle(insets: EdgeInsets()))
            .disabled(true)
            .help(selectedBinding.map(AutoStorySettings.deferredBindings.contains) == true ? "P1 待实现" : "未移植")
        }
    }

    /// 保持原版选项顺序，角色切换后仅提供该角色已有的结局。
    private func storyMenu(_ key: AutoStorySettings.Key) -> (title: String, values: [String])? {
        switch key {
        case .choice: return ("选择选项优先级", AutoStorySettings.Choice.allCases.map(\.rawValue))
        case .character: return ("邀约角色", session.model.storySettings.catalog.characters)
        case .ending: return ("邀约结局", session.model.storySettings.endings)
        default: return nil
        }
    }

    /// 自动演奏页沿用原版下拉框宽度和浮层，只接入当前可见的选择状态。
    @ViewBuilder private func musicCombo(_ options: [String: String], list: [XamlElement]) -> some View {
        let style = buttonStyle(options)
        let source = XamlElement.binding(options["ItemsSource"])
        let help = presentation.raw(options["ToolTip"]) ?? ""
        if source == "ViewModel.FormatFilters" {
            FluentComboBox(title: "格式筛选", options: ["全部格式"],
                           selection: session.musicFormatFilter, placeholder: "全部格式", style: style) {
                session.musicFormatFilter = $0
            }
            .help(help)
        } else if source == "ViewModel.InstrumentFilters" {
            FluentComboBox(title: "乐器筛选", options: ["全部乐器"],
                           selection: session.musicInstrumentFilter, placeholder: "全部乐器", style: style) {
                session.musicInstrumentFilter = $0
            }
            .help(help)
        } else if source == "ViewModel.MusicFolderHistory" {
            FluentComboBox(title: "历史目录", options: [], selection: "",
                           emptyText: "暂无历史目录", style: style) { _ in }
                .help(help)
        } else {
            let labels = list.map(presentation.text)
            let selectedIndex = session.musicGuidedPlayMode ? 1 : 0
            let selected = labels.indices.contains(selectedIndex) ? labels[selectedIndex] : "自动演奏"
            FluentComboBox(title: "演奏方式", options: labels, selection: selected,
                           placeholder: "自动演奏", style: style) { label in
                if let index = labels.firstIndex(of: label) {
                    session.musicGuidedPlayMode = index == 1
                }
            }
            .help(help)
        }
    }

    @ViewBuilder func flyout(_ options: [String: String]) -> some View {
        let entries = node.property("Flyout")?.first("ContextMenu")?.children ?? children
        let label = presentation.raw(options["Content"] ?? options["Header"]) ?? ""
        FluentFlyout(action: label) {
            icon(options["Icon"], property: node.property("Icon"))
            if !label.isEmpty { Text(label) }
        } contents: {
            ForEach(entries, id: \.id) { entry in
                if entry.name == "Separator" {
                    Rectangle()
                        .fill(theme.divider)
                        .frame(height: 1)
                        .padding(.vertical, 1)
                } else {
                    XamlFlyoutEntry(element: entry, presentation: presentation)
                }
            }
        }
        .disabled(entries.isEmpty)
    }

    @ViewBuilder func slider(_ options: [String: String]) -> some View {
        if let key = AutoFightConfiguration.Number(binding: XamlElement.binding(options["Value"])) {
            @Bindable var settings = session.model.autoFightSettings
            Slider(value: $settings[key], in: key.details.range, step: key == .speed ? 1 : 0.05) {
                Text(key.details.title)
            }
            .labelsHidden()
            .frame(minWidth: 104, idealWidth: 140, maxWidth: 240)
        } else {
            displaySlider(options)
        }
    }

    /// 保留未接入操作的原版播放条和滑块外观。
    private func displaySlider(_ options: [String: String]) -> some View {
        let min = resources.number(options["Minimum"]) ?? 0
        let max = resources.number(options["Maximum"]) ?? 100
        let resolved = Double(presentation.raw(options["Value"]) ?? "") ?? Double(min)
        let fraction = max > min ? ((CGFloat(resolved) - min) / (max - min)).clamped(to: 0...1) : 0
        let isPlayback = XamlElement.markup(options["Style"])?.value == "PlaybackSliderStyle"
        return FluentSlider(fraction: fraction, playback: isPlayback, theme: theme, value: resolved)
            .frame(minWidth: isPlayback ? 70 : 104, idealWidth: isPlayback ? nil : 140,
                   maxWidth: isPlayback ? .infinity : 240,
                   minHeight: isPlayback ? 26 : 21, maxHeight: isPlayback ? 26 : 21)
            .accessibilityLabel(isPlayback ? "播放进度" : "滑块")
            .help("未移植")
    }

    @ViewBuilder func progress(_ options: [String: String]) -> some View {
        let value = Double(presentation.raw(options["Value"] ?? options["Progress"]) ?? "") ?? 0
        if node.name == "ProgressRing" {
            let size = resources.number(options["Width"]) ?? resources.number(options["Height"]) ?? 60
            FluentProgressRing(progress: value, indeterminate: presentation.isTrue(presentation.raw(options["IsIndeterminate"])),
                               theme: theme)
                .frame(width: size, height: size)
        } else {
            let height = resources.number(options["Height"]) ?? 4
            FluentProgressBar(value: value, indeterminate: presentation.isTrue(presentation.raw(options["IsIndeterminate"])),
                              height: height, theme: theme)
        }
    }

    @ViewBuilder func tabs(_ options: [String: String]) -> some View {
        let items = children.filter { $0.name == "TabItem" }
        let selected = session.tab(presentation.key(node), default: Int(presentation.raw(options["SelectedIndex"]) ?? "") ?? 0)
        let titles = items.map { item in
            presentation.raw(item["Header"]) ?? item.property("Header").map(presentation.text) ?? ""
        }
        let tabStyle: FluentTabBar.Style = {
            if page == "AutoPickWhitelistConfigWindow" || page == "AutoPickBlacklistConfigWindow" {
                return .original
            }
            if page == "AccountRecordsPage" {
                return .underline
            }
            return .standard
        }()
        VStack(spacing: 0) {
            FluentTabBar(titles: titles, selectedIndex: selected.wrappedValue, theme: theme,
                         style: tabStyle) { index in
                selected.wrappedValue = index
            }
            if items.indices.contains(selected.wrappedValue) {
                let content = items[selected.wrappedValue].content
                if content.count == 1, let child = content.first {
                    GeometryReader { _ in render(child) }
                } else {
                    group(content)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct XamlFlyoutEntry: View {
    let element: XamlElement
    let presentation: XamlPresentation
    @Environment(\.dismissFluentFlyout) private var dismiss

    var body: some View {
        let command = XamlElement.binding(element["Command"])
        let action = presentation.session.action(command, page: presentation.page)
        Button {
            dismiss()
            action?()
        } label: {
            HStack(spacing: 6) {
                if let icon = XamlElement.markup(element["Icon"]), icon.kind == "ui:SymbolIcon" {
                    FluentIcon(symbol: icon.value, size: 16)
                }
                Text(presentation.text(element)).font(fluentFont())
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minWidth: 120, minHeight: 31, alignment: .leading)
        }
        .buttonStyle(FluentButtonStyle(appearance: .navigation))
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .disabled(action == nil)
        .help(action == nil ? "未移植" : "")
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(range.upperBound, max(self, range.lowerBound)) }
}
