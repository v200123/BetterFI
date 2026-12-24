import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 保留 Windows 策略选择位置，展开时刷新本地文件并支持键盘搜索。
struct CombatStrategyPickerView: View {
    /// 保存自动匹配范围、相对策略路径或用户直接选取的文件路径。
    @Binding var strategy: String
    /// 手柄不能执行键鼠录制，列表中只显示手柄可选的策略类型。
    let controller: Bool
    /// 每次打开时读取最新目录。
    @State private var entries: [CombatStrategyLibrary.Entry] = []
    /// 当前搜索词，只筛选显示结果。
    @State private var search = ""
    /// 控制弹出策略列表。
    @State private var expanded = false
    /// 控制本地 TXT 和 JSON 文件选择器。
    @State private var selectingFile = false
    /// 仅在文件系统操作失败时显示原因。
    @State private var error: String?
    /// 列表出现时允许直接输入搜索词。
    @FocusState private var searching: Bool

    /// 触发按钮显示策略标题，保留匹配范围和录制类型。
    private var label: String {
        if strategy == CombatStrategyLibrary.automatic { return "按队伍匹配" }
        if strategy.hasPrefix("auto:") { return "按队伍匹配 · " + strategy.dropFirst(5) }
        if strategy.hasPrefix("keymouse:") {
            return "键鼠录制 · " + (String(strategy.dropFirst(9)) as NSString).deletingPathExtension
        }
        return strategy.hasPrefix("/") ? URL(fileURLWithPath: strategy).deletingPathExtension().lastPathComponent
            : (strategy as NSString).deletingPathExtension
    }

    /// 首次展开时加载候选项，选择后由设置对象保存引用。
    var body: some View {
        Button {
            entries = CombatStrategyLibrary.entries().filter { !controller || !$0.reference.hasPrefix("keymouse:") }
            error = nil
            search = ""
            expanded = true
        } label: {
            HStack {
                Text(label).lineLimit(1)
                Spacer(minLength: 8)
                FluentIcon(symbol: "ChevronDown24", size: 11)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(FluentButtonStyle())
        .accessibilityLabel("选择战斗策略")
        .accessibilityValue(label)
        .help(strategy.hasPrefix("/") ? strategy : label)
        .popover(isPresented: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                TextField("搜索策略", text: $search)
                    .focused($searching)
                    .modifier(FluentFieldStyle())
                if controller {
                    Text("手柄支持 TXT 和条件 JSON 中的游戏动作。键鼠录制和键鼠专属指令不可用。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                let filtered = entries.filter { search.isEmpty || $0.title.localizedStandardContains(search) }
                if filtered.isEmpty {
                    Text("没有匹配的策略").padding(.vertical, 8)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(filtered) { entry in
                                Button {
                                    strategy = entry.reference
                                    expanded = false
                                } label: {
                                    Label(entry.title, systemImage: strategy == entry.reference ? "checkmark.circle" : "doc.text")
                                        .lineLimit(2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(FluentButtonStyle(appearance: .navigation))
                                .accessibilityAddTraits(strategy == entry.reference ? .isSelected : [])
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                }
                Divider()
                HStack {
                    Button("选择文件…") {
                        expanded = false
                        selectingFile = true
                    }
                    Button("打开策略文件夹") {
                        do {
                            let folder = CombatStrategyLibrary.directory
                            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            if NSWorkspace.shared.open(folder) { expanded = false }
                            else { self.error = "无法打开策略文件夹。" }
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(12)
            .frame(width: 300)
            .onAppear { searching = true }
        }
        .fileImporter(isPresented: $selectingFile, allowedContentTypes: [.plainText, .json]) { result in
            switch result {
            case .success(let file): strategy = file.path(percentEncoded: false)
            case .failure(let error):
                self.error = error.localizedDescription
                expanded = true
            }
        }
    }
}
