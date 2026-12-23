import SwiftUI

/// 独立的点位设置窗口，与实时地图遮罩共用筛选配置。
struct MapMaskSettingsView: View {
    static let title = "地图点位设置"
    static let sceneID = "map-mask-settings"

    let model: MapMaskModel

    @Environment(\.colorScheme) private var colorScheme
    @State private var window = FluentWindowBridge()
    @StateObject private var popupCenter = FluentPopupCenter()
    @State private var query = ""

    private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }

    private var results: [(category: MapMaskAPI.Label, labels: [MapMaskAPI.Label])] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.categories.compactMap { category in
            let labels = category.orderedChildren
            let matches = search.isEmpty || category.name.localizedStandardContains(search)
                ? labels : labels.filter { $0.name.localizedStandardContains(search) }
            return matches.isEmpty ? nil : (category, matches)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            FluentTitleBar(source: nil, bridge: window, displayTitle: Self.title)

            VStack(alignment: .leading, spacing: 12) {
                filters
                HStack(spacing: 10) {
                    Toggle("低负载模式", isOn: Bindable(model).lowLoad)
                        .toggleStyle(.checkbox)
                    Text("降低地图刷新频率并回收全图索引。远距离传送后重新定位可能多等几秒。")
                        .font(fluentFont(12)).foregroundStyle(theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TextField("搜索点位类型", text: $query)
                    .modifier(FluentFieldStyle())
                status
                if let issue = model.issue {
                    HStack(spacing: 10) {
                        FluentIcon(symbol: "Warning20", size: 16)
                            .foregroundStyle(theme.caution)
                            .accessibilityHidden(true)
                        Text(issue)
                            .foregroundStyle(theme.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("重试", action: model.reload)
                    }
                    .padding(10)
                    .background(theme.cautionBackground, in: .rect(cornerRadius: 6))
                }
                catalog
                Text("大地图上按住 Option 左键查看点位，右键隐藏。点位重叠时可从列表中选择。")
                    .font(fluentFont(12))
                    .foregroundStyle(theme.secondary)
            }
            .padding(20)
            .background { FluentWindowMaterial(role: .content).ignoresSafeArea(edges: .bottom) }
        }
        .frame(minWidth: 530, minHeight: 420)
        .font(fluentFont())
        .foregroundStyle(theme.text)
        .buttonStyle(FluentButtonStyle())
        .background { FluentWindowMaterial() }
        .ignoresSafeArea(.container, edges: .top)
        .background {
            FluentPopupRootProbe(center: popupCenter)
                .allowsHitTesting(false)
        }
        .overlay {
            FluentPopupHost(center: popupCenter)
        }
        .onAppear { model.loadIfNeeded(includeCatalog: true) }
    }

    private var filters: some View {
        HStack(spacing: 10) {
            Text("数据源").fontWeight(.semibold)
            FluentComboBox(title: "数据源", options: MapMaskAPI.Source.allCases.map(\.rawValue),
                           selection: model.source.rawValue, style: FluentButtonStyle(width: 184),
                           popupCenter: popupCenter) { value in
                if let source = MapMaskAPI.Source(rawValue: value) { model.setSource(source) }
            }
            if model.source == .hoyolab {
                Text("语言").fontWeight(.semibold)
                    .padding(.leading, 6)
                FluentComboBox(title: "语言", options: MapMaskAPI.Language.allCases.map(\.title),
                               selection: model.language.title, style: FluentButtonStyle(width: 158),
                               popupCenter: popupCenter) { value in
                    if let language = MapMaskAPI.Language.allCases.first(where: { $0.title == value }) {
                        model.setLanguage(language)
                    }
                }
            }
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            if model.loading {
                FluentProgressRing(progress: 0, indeterminate: true, theme: theme)
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                Text("正在加载点位…")
            } else if model.selected.isEmpty {
                Text("请选择要显示的点位类型。")
            } else {
                Text("已选 \(model.selected.count) 类 · \(model.points.count) 个点位")
                    .monospacedDigit()
            }
            Spacer()
            Button("恢复隐藏点位（\(model.hidden.count)）", action: model.showHidden)
                .disabled(model.hidden.isEmpty)
        }
        .foregroundStyle(theme.secondary)
    }

    private var catalog: some View {
        let groups = results
        return Group {
            if groups.isEmpty {
                if !model.loading, model.issue == nil {
                    Text(query.isEmpty ? "该数据源暂无点位类型" : "没有匹配的点位类型")
                        .foregroundStyle(theme.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Color.clear
                }
            } else {
                FluentScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(groups, id: \.category.id) { category, labels in
                            Section {
                                ForEach(labels) { label in
                                    Toggle(isOn: Binding(get: { model.selected.contains(label.id) },
                                                         set: { model.setSelected($0, label: label.id) })) {
                                        HStack(spacing: 8) {
                                            Text(label.name)
                                            Spacer(minLength: 8)
                                            if let count = label.pointCount, count > 0 {
                                                Text(count.formatted())
                                                    .monospacedDigit()
                                                    .foregroundStyle(theme.secondary)
                                            }
                                        }
                                    }
                                    .toggleStyle(FluentToggleStyle(shape: .check))
                                }
                            } header: {
                                Text(category.name)
                                    .font(fluentFont(13, .semibold))
                                    .foregroundStyle(theme.secondary)
                                    .padding(.horizontal, 11)
                                    .padding(.top, 10)
                                    .padding(.bottom, 3)
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.control, in: .rect(cornerRadius: 8))
        .clipShape(.rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(theme.controlStroke)
                .allowsHitTesting(false)
        }
    }
}
