import AppKit
import SwiftUI

/// 地图追踪列表的勾选与编辑器当前打开的路线互不影响。
struct MapRouteFileList: View {
    /// 与调度器共享文件清单和操作状态。
    let session: WindowsUISession
    /// 保持与原版列表相同的选中样式。
    let theme: FluentTheme
    /// 只有明确勾选的路线才进入批量操作。
    @State private var selection = Set<URL>()
    /// 单条与批量操作共用删除确认窗口。
    @State private var pending: MapRouteDeletion?

    /// 批量操作显示清单顺序，刷新后已消失的文件不会参与。
    private var checkedFiles: [URL] {
        session.routeFiles.filter { selection.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Button(selection.count == session.routeFiles.count && !selection.isEmpty ? "取消全选" : "全选") {
                    selection = selection.count == session.routeFiles.count ? [] : Set(session.routeFiles)
                }
                .disabled(session.routeFiles.isEmpty)
                Text("已选 \(selection.count) / \(session.routeFiles.count)").foregroundStyle(.secondary)
                Spacer()
                Button("刷新", systemImage: "arrow.clockwise", action: session.refreshRoutes)
                Button("删除所选", systemImage: "trash", role: .destructive) { prepare(checkedFiles) }
                    .disabled(selection.isEmpty || !session.model.canStartMapTask)
            }
            .padding(6)
            // 直接从仓库开始导航时，无需再打开编辑器才能切换目标或停止。
            MapNavigationControls(model: session.model)
            if let message = session.model.maps.executionMessage {
                Text(message)
                    .font(fluentFont(13))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
            }
            FluentScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(session.routeFiles, id: \.self) { file in row(file) }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
            }
        }
        .onChange(of: session.routeFiles) { _, files in selection.formIntersection(files) }
        .sheet(item: $pending) { plan in
            MapRouteDeletionDialog(plan: plan, allowed: session.model.canStartMapTask) { include in
                confirm(plan, includingReferenced: include)
            }
        }
    }

    /// 文件名按钮打开编辑器，勾选框只改变批量选择，右键删除始终标明作用范围。
    private func row(_ file: URL) -> some View {
        let selected = session.selectedRouteFile == file
        let name = file.deletingPathExtension().lastPathComponent
        let relative = file.pathComponents.dropFirst(MapRouteLibrary.routes.pathComponents.count)
        let folder = relative.dropLast().joined(separator: "/")
        return HStack(spacing: 8) {
            Toggle("选择 \(name)", isOn: Binding(get: { selection.contains(file) }, set: { checked in
                if checked { selection.insert(file) } else { selection.remove(file) }
            }))
            .toggleStyle(.checkbox).labelsHidden()
            Button {
                session.selectedRouteFile = file
                session.openRoute(file)
            } label: {
                HStack(spacing: 8) {
                    FluentIcon(symbol: "Document24", size: 16)
                    Text(name).lineLimit(1)
                    Spacer(minLength: 0)
                    if !folder.isEmpty {
                        Text(folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(FluentButtonStyle(appearance: .navigation, selected: selected, radius: 6))
            .overlay(alignment: .leading) {
                if selected {
                    RoundedRectangle(cornerRadius: 2).fill(theme.accent).frame(width: 3, height: 18)
                }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        .contentShape(Rectangle())
        .help(relative.joined(separator: "/"))
        .contextMenu {
            Button("执行任务") { session.runRoute(file) }
                .disabled(!session.model.canStartMapTask)
            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            Button("刷新", action: session.refreshRoutes)
            Divider()
            Button("删除此路线…", role: .destructive) { prepare([file]) }
                .disabled(!session.model.canStartMapTask)
            if selection.contains(file), selection.count > 1 {
                Button("删除所选 \(selection.count) 条路线…", role: .destructive) { prepare(checkedFiles) }
                    .disabled(!session.model.canStartMapTask)
            }
        }
    }

    /// 只弹出确认窗口，不在选择或右键时改动文件。
    private func prepare(_ files: [URL]) {
        guard session.model.canStartMapTask, !files.isEmpty else { return }
        do { pending = try session.model.maps.prepareDeletion(files) }
        catch {
            session.refreshRoutes()
            session.model.showMapError(error)
        }
    }

    /// 领取实际删除结果，保留跳过的勾选项和无关配置。
    private func confirm(_ plan: MapRouteDeletion, includingReferenced: Bool) {
        pending = nil
        guard session.model.canStartMapTask else { return }
        defer { session.refreshRoutes() }
        do {
            let maps = session.model.maps
            let removed = try maps.deleteRoutes(plan, includingReferenced: includingReferenced)
            selection.subtract(removed)
            if let id = session.selectedEntryID, session.selectedGroup?.entries.contains(where: { $0.id == id }) != true {
                session.selectedEntryID = nil
            }
            let skipped = plan.items.count - removed.count
            maps.executionMessage = "已将 \(removed.count) 条路线移到废纸篓。" +
                (skipped > 0 ? "已跳过 \(skipped) 条被引用的路线。" : "")
        } catch { session.model.showMapError(error) }
    }
}

/// 删除前逐条显示相对路径和引用组，默认保护有调度任务的文件。
struct MapRouteDeletionDialog: View {
    /// 确认期间保持原始列表，提交时再次核验。
    let plan: MapRouteDeletion
    /// 正在执行任务或录制时禁止删除。
    let allowed: Bool
    /// 只有按下删除按钮才会执行此回调。
    let confirm: (Bool) -> Void
    /// 关闭确认窗口不产生任何变更。
    @Environment(\.dismiss) private var dismiss
    /// 需要主动授权才能同时移除配置组中的路线引用。
    @State private var includeReferenced = false

    var body: some View {
        let count = plan.targets(includingReferenced: includeReferenced).count
        VStack(alignment: .leading, spacing: 12) {
            Text("确认删除路线").font(.title2.bold())
            Text("文件会移到废纸篓。仅检查调度器的路线项，无法检查 JS 脚本内的动态引用。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(plan.items) { item in
                        Text(item.path).fontWeight(.medium).textSelection(.enabled)
                        if !item.groupNames.isEmpty {
                            Text("调度器引用 · " + item.groupNames.joined(separator: "、"))
                                .foregroundStyle(.orange).font(.callout)
                        }
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: min(250, CGFloat(plan.items.count) * 64 + 12))
            if plan.items.contains(where: { !$0.groupNames.isEmpty }) {
                Toggle("同时移除调度器引用并删除这些路线", isOn: $includeReferenced).toggleStyle(.checkbox)
                Text(includeReferenced ? "会保留配置组。恢复文件不会自动恢复调度项。" : "未勾选时跳过所有被引用的路线。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("移到废纸篓（\(count)）", role: .destructive) { confirm(includeReferenced) }
                    .disabled(!allowed || count == 0)
            }
        }
        .padding(20).frame(width: 510)
    }
}
