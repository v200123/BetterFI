import SwiftUI

extension XamlControl {
    @ViewBuilder func list(_ options: [String: String]) -> some View {
        let source = XamlElement.binding(options["ItemsSource"])
        if source == "ScriptGroups" {
            ScriptGroupSidebarList(session: session, theme: theme)
        } else {
            standardList(source)
        }
    }

    /// 非配置组列表继续使用共享的延迟布局。
    private func standardList(_ source: String?) -> some View {
        let definitions = node.property("View")?.content.first?.content ??
            node.property("Columns")?.content.first?.content ?? []
        let columns = definitions.filter { ["GridViewColumn", "DataGridTextColumn", "DataGridTemplateColumn"].contains($0.name) }
        return VStack(alignment: .leading, spacing: 0) {
            if !columns.isEmpty {
                collectionHeader(columns, source: source)
            }
            FluentScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    collectionRows(source, columns: columns)
                    group(children)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minHeight: node.name == "ItemsControl" ? 0 : 28)
    }

    @ViewBuilder private func collectionRows(_ source: String?, columns: [XamlElement]) -> some View {
        switch source {
        case "SelectedScriptGroup.Projects":
            if let group = session.selectedGroup {
                ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                    collectionRow(selected: session.selectedEntryID == entry.id, action: { session.selectedEntryID = entry.id }) {
                        HStack(spacing: 0) {
                            Text(String(index + 1)).frame(width: 40, alignment: .leading)
                            Text(URL(fileURLWithPath: entry.file).lastPathComponent).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(entry.kind == .route ? "地图追踪" : "JS脚本").frame(width: 80, alignment: .leading)
                            Toggle("启用", isOn: session.entryEnabled(entry.id))
                                .labelsHidden().toggleStyle(FluentToggleStyle())
                                .disabled(!session.model.canStartMapTask)
                                .frame(width: 80, alignment: .leading)
                        }
                    }
                }
            }
        case "TreeList" where page == "MapPathingPage":
            // 直接从仓库开始导航时，无需再打开编辑器才能切换目标或停止。
            MapNavigationControls(model: session.model)
            if let message = session.model.maps.executionMessage {
                Text(message)
                    .font(fluentFont(13))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            ForEach(session.routeFiles, id: \.self) { file in
                collectionRow(selected: session.selectedRouteFile == file, action: {
                    session.selectedRouteFile = file
                    session.openRoute(file)
                }) {
                    HStack(spacing: 8) {
                        FluentIcon(symbol: "Document24", size: 16)
                        Text(file.deletingPathExtension().lastPathComponent)
                            .lineLimit(1)
                    }
                }
                .contextMenu {
                    Button("执行任务") { session.runRoute(file) }
                        .disabled(!session.model.canStartMapTask)
                    Button("刷新", action: session.refreshRoutes)
                }
            }
        case "Runs":
            ForEach(session.model.maps.records) { record in
                collectionRow(selected: session.selectedRecordID == record.id, action: { session.selectedRecordID = record.id }) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.route).font(fluentFont(14, .semibold))
                        HStack {
                            Text(record.succeeded ? "成功" : "失败")
                                .foregroundStyle(record.succeeded ? .green : .orange)
                            Text(record.endedAt, format: .dateTime.month().day().hour().minute())
                                .foregroundStyle(theme.secondary)
                        }
                        .font(fluentFont(12))
                    }
                }
            }
        default:
            if !columns.isEmpty { Spacer(minLength: 0) }
        }
    }

    private func collectionRow<Content: View>(selected: Bool, action: @escaping () -> Void,
                                              @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            content()
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .padding(.horizontal, 4)
        }
        .buttonStyle(FluentButtonStyle(appearance: .navigation, selected: selected, radius: 6))
        .overlay(alignment: .leading) {
            if selected {
                RoundedRectangle(cornerRadius: 2).fill(theme.accent).frame(width: 3, height: 18)
            }
        }
        .padding(.bottom, 2)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func collectionHeader(_ columns: [XamlElement], source: String?) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                let label = presentation.raw(column["Header"]) ?? ""
                let width = resources.number(column["Width"]) ?? fallbackWidth(index, source: source)
                Text(label).font(fluentFont(13, .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(width: width, alignment: .leading)
                    .frame(maxWidth: width == nil ? .infinity : nil, minHeight: 30, alignment: .leading)
            }
        }
        .background(theme.card)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.divider).frame(height: 1)
        }
    }

    private func fallbackWidth(_ index: Int, source: String?) -> CGFloat? {
        switch source {
        case "SelectedScriptGroup.Projects": return [40, nil, 80, 80][safe: index] ?? nil
        case "ScriptItems": return index == 2 ? 80 : nil
        default: return nil
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
