import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 从「辅助操控」进入的按键宏列表和脚本编辑器。编辑只更新配置，不发送输入。
struct KeyMacroEditor: View {
    /// 宏的总开关、草稿和最近一次执行结果。
    @Bindable var store: KeyMacroStore
    /// 与快捷键页共用录入逻辑和冲突检测。
    let shortcuts: AutoStoryShortcuts
    /// 首页手柄模式关闭时不显示手柄快捷插入按钮。
    let layout: ControllerKeyboardLayout?
    /// 仅读取现有授权状态。
    let inputAllowed: Bool
    /// 跟随主窗口的浅色与深色外观。
    let theme: FluentTheme
    /// 使用稳定标识，以便删除和导入后保持编辑对象正确。
    @State private var selection: UUID?
    /// 确认时始终删除用户当初选中的宏。
    @State private var deleting: KeyMacro?

    /// 首次进入展示第一条，空列表展示可直接添加的示例。
    private var selected: KeyMacro? {
        store.items.first(where: { $0.id == selection }) ?? store.items.first
    }

    /// 状态栏固定在底部，长脚本在编辑区独立滚动。
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Toggle("启用按键宏", isOn: $store.enabled)
                Divider().frame(height: 16)
                Text(inputAllowed ? "仅原神在前台时触发，切出游戏即停止。快捷键仍会传给游戏。"
                     : "需要辅助功能权限，请在「权限」菜单中查看。")
                    .foregroundStyle(inputAllowed ? theme.secondary : theme.caution)
                    .font(fluentFont(12))
                Spacer(minLength: 0)
            }
            .padding(.bottom, 14)
            HStack(spacing: 0) {
                library.frame(width: 204)
                Divider()
                if let item = selected {
                    editor(binding(for: item)).id(item.id)
                } else {
                    emptyState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.card, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(theme.stroke) }
            HStack {
                Text(store.message.isEmpty ? "更改自动保存。请绑定游戏里未占用的按键或鼠标侧键。" : store.message)
                    .lineLimit(1).truncationMode(.tail).help(store.message)
                Spacer(minLength: 0)
                Text(layout.map { "手柄 · \($0.title)" } ?? "手柄模式已关闭")
            }
            .foregroundStyle(theme.secondary).font(fluentFont(12)).padding(.top, 12)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            shortcuts.endEditing()
        }
        .alert("删除「\(deleting?.title ?? "")」？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { item in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                store.items.removeAll { $0.id == item.id }
                selection = nil
                store.message = ""
            }
        }
    }

    /// 避免删除后 SwiftUI 的延迟回写修改下一行。
    private func binding(for item: KeyMacro) -> Binding<KeyMacro> {
        Binding(get: { store.items.first { $0.id == item.id } ?? item }, set: { updated in
            guard let index = store.items.firstIndex(where: { $0.id == item.id }) else { return }
            store.items[index] = updated
            store.message = ""
        })
    }

    /// 列表同时展示绑定键和触发方式，关闭总开关不会清除单个宏的开关。
    private var library: some View {
        VStack(spacing: 12) {
            HStack {
                Button("＋ 新建") { add(KeyMacro(name: "新建宏", script: "")) }
                    .buttonStyle(FluentButtonStyle(appearance: .accent))
                Button("导入…", action: importFile)
            }
            .frame(maxWidth: .infinity)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(store.items) { item in
                            let chosen = selected?.id == item.id
                            Button {
                                shortcuts.endEditing()
                                selection = item.id
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Circle().fill(item.enabled ? theme.accent : theme.tertiary).frame(width: 7, height: 7)
                                        Text(item.title).font(fluentFont(13, .semibold)).lineLimit(1)
                                    }
                                    Text("\(item.shortcut?.label ?? "未绑定")  ·  \(item.mode.title)")
                                        .font(fluentFont(12)).foregroundStyle(theme.secondary).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10).contentShape(Rectangle())
                                .background(chosen ? theme.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain).help(item.title).id(item.id)
                        }
                    }
                }
                .onChange(of: selection) { _, id in if let id { reader.scrollTo(id) } }
            }
            if !store.items.isEmpty { examples }
        }
        .padding(12)
    }

    /// 用明确的样例展示单次、按住和切换三种行为。
    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "keyboard").font(.system(size: 32)).foregroundStyle(theme.accent)
            Text("添加第一个按键宏").font(fluentFont(17, .semibold))
            Text("选一个示例，绑定快捷键，再开启宏和总开关。")
                .font(fluentFont(13)).foregroundStyle(theme.secondary)
            examples.frame(width: 196)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 示例均以未绑定、未启用的状态加入列表。
    private var examples: some View {
        Menu("从示例新建") {
            Button("长按 E 一秒") {
                add(KeyMacro(name: "长按 E 一秒", script: "keydown(e)\nwait(1)\nkeyup(e)"))
            }
            Button("按住连续点击") {
                add(KeyMacro(name: "连续点击", script: "click(left)\nwait(0.1)", mode: .hold))
            }
            Button("手柄 X 连按") {
                add(KeyMacro(name: "手柄 X 连按", script: "keypress(pad.x)\nwait(0.3)", mode: .toggle))
            }
        }
    }

    /// 新建和示例始终追加，旧宏的脚本和快捷键保持不变。
    private func add(_ item: KeyMacro) {
        shortcuts.endEditing()
        store.items.append(item)
        selection = item.id
        store.message = ""
    }

    /// 右侧编辑区把名称、触发方式、快捷键和实际执行内容放在同一页。
    private func editor(_ item: Binding<KeyMacro>) -> some View {
        let macro = item.wrappedValue
        let recording = shortcuts.editingMacro == macro.id
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField("宏名称", text: item.name).lineLimit(1).textFieldStyle(.roundedBorder)
                    .font(fluentFont(14, .semibold)).accessibilityLabel("宏名称")
                Toggle("启用此宏", isOn: item.enabled)
                Button("导出…") { exportFile(macro) }
                Button {
                    shortcuts.endEditing()
                    deleting = macro
                } label: { Image(systemName: "trash") }
                .accessibilityLabel("删除按键宏")
            }
            HStack {
                Button(recording ? "等待输入…" : macro.shortcut?.label ?? "录入快捷键") {
                    if recording { shortcuts.endEditing() } else { shortcuts.editMacro(macro.id) }
                }
                .buttonStyle(FluentButtonStyle(appearance: recording ? .accent : .standard, minWidth: 104))
                .accessibilityLabel("快捷键").accessibilityValue(macro.shortcut?.label ?? "未绑定")
                Button("清除") {
                    shortcuts.endEditing()
                    item.wrappedValue.shortcut = nil
                }
                .disabled(macro.shortcut == nil && !recording)
                Spacer(minLength: 4)
                Picker("触发方式", selection: item.mode) {
                    ForEach(KeyMacro.Mode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 244)
            }
            Divider()
            HStack {
                Text("按键序列").font(fluentFont(13, .semibold))
                Text("wait 使用秒，例如 wait(0.2) 等待 200 毫秒。")
                    .font(fluentFont(12)).foregroundStyle(theme.secondary)
                Spacer(minLength: 0)
                commands(item.script).frame(width: 104)
            }
            TextEditor(text: item.script)
                .frame(minHeight: 100, maxHeight: .infinity)
                .font(.system(size: 13, design: .monospaced))
                .autocorrectionDisabled().scrollContentBackground(.hidden)
                .padding(7).background(theme.control, in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).stroke(theme.stroke) }
                .accessibilityLabel("按键序列")
            if let layout {
                HStack(spacing: 6) {
                    Text("手柄").font(fluentFont(12))
                    ForEach(ControllerLayoutPicker.buttons, id: \.self) { pad in
                        let command = "keypress(pad.\(pad.rawValue.lowercased()))"
                        Button("\(pad.rawValue) → \(pad.key(for: layout).name)") { append(command, to: item.script) }
                            .font(fluentFont(12))
                            .buttonStyle(FluentButtonStyle(insets: EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)))
                            .help("追加 \(command)")
                    }
                }
            } else {
                Text("在首页开启手柄模式即可使用 pad.x 等指令。键盘字母始终按原键发送。")
                    .font(fluentFont(12)).foregroundStyle(theme.secondary)
            }
            feedback(macro, recording: recording)
                .font(fluentFont(12)).lineLimit(2).frame(height: 32, alignment: .topLeading)
        }
        .padding(16)
    }

    /// 优先显示录入状态和脚本错误，避免把缺少绑定的宏展示为可运行。
    @ViewBuilder private func feedback(_ item: KeyMacro, recording: Bool) -> some View {
        if recording {
            Text(shortcuts.message).foregroundStyle(theme.accent)
        } else {
            let result = Result { try item.actions(layout: layout) }
            switch result {
            case let .failure(error):
                Text(error.localizedDescription).foregroundStyle(theme.caution).help(error.localizedDescription)
            case let .success(actions):
                let hint = switch item.mode {
                case .once: "按下执行一次"
                case .hold: "松开快捷键停止"
                case .toggle: "再按一次快捷键停止"
                }
                let state = !store.enabled ? "总开关已关闭" : !item.enabled ? "此宏已关闭" : hint
                Text("\(actions.count) 条指令  ·  \(state)").foregroundStyle(theme.secondary)
            }
        }
    }

    /// 常用语法可直接追加，鼠标位置统一使用 1920 × 1080 参考坐标。
    private func commands(_ script: Binding<String>) -> some View {
        Menu("追加指令") {
            ForEach(["keypress(e)", "keydown(w)\nwait(1)\nkeyup(w)", "wait(0.2)"], id: \.self) { line in
                Button(line.replacingOccurrences(of: "\n", with: "  ")) { append(line, to: script) }
            }
            Menu("鼠标") {
                ForEach(["click(left)", "click(right)", "click(left, 960, 540)", "moveby(100, 0)", "moveto(960, 540)",
                         "scroll(1)", "mousedown(left)\nwait(0.35)\nmouseup(left)"], id: \.self) { line in
                    Button(line.replacingOccurrences(of: "\n", with: "  ")) { append(line, to: script) }
                }
            }
            if let layout {
                Menu("手柄方向与左摇杆") {
                    ForEach(["up", "down", "left", "right", "stickup", "stickdown", "stickleft", "stickright"], id: \.self) { key in
                        let line = "keypress(pad.\(key))"
                        Button(line) { append(line, to: script) }
                    }
                }
                if layout == .keyboardOnly {
                    Button("手柄 LT → Tab") { append("keypress(pad.lt)", to: script) }
                    Button("手柄 RT → R") { append("keypress(pad.rt)", to: script) }
                }
            }
        }
    }

    /// 新指令独占一行，原脚本末尾的注释不会吞掉追加的内容。
    private func append(_ line: String, to script: Binding<String>) {
        let old = script.wrappedValue
        script.wrappedValue = old + (old.isEmpty || old.hasSuffix("\n") ? "" : "\n") + line
    }

    /// 仅导入用户选择的文本，避免大文件阻塞逐行校验和持久化。
    private func importFile() {
        shortcuts.endEditing()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 256 * 1024 else { throw PlayCoverGame.failure("请选择 256 KB 以内的按键宏文本。") }
            let file = try KeyMacroFile(data: Data(contentsOf: url))
            selection = store.importFile(file, name: url.deletingPathExtension().lastPathComponent, reserved: shortcuts.isAssigned)
        } catch {
            store.message = error.localizedDescription
        }
    }

    /// 使用系统面板确认保存位置，导出兼容上游的文本头。
    private func exportFile(_ item: KeyMacro) {
        shortcuts.endEditing()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = item.title.replacingOccurrences(of: "/", with: "-") + ".txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try item.file.encoded().write(to: url, options: .atomic)
            store.message = "已导出「\(url.lastPathComponent)」。"
        } catch {
            store.message = error.localizedDescription
        }
    }
}
