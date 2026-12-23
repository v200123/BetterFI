import SwiftUI

/// 角色冷却规则使用独立 Fluent 窗口，保存前保留已有配置。
struct SkillCooldownRuleWindow: View {
    static let title = "角色 CD 配置"
    static let sceneID = "skill-cooldown-rules"

    let settings: SkillCooldownSettings

    @Environment(\.colorScheme) private var colorScheme
    @State private var window = FluentWindowBridge()
    @State private var rules: [SkillCooldownSettings.Rule] = []

    /// 布局预览与角色规则编辑共用窗口，草稿互不覆盖。
    @State private var editingLayout = false

    private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }

    var body: some View {
        VStack(spacing: 0) {
            FluentTitleBar(source: nil, bridge: window, displayTitle: Self.title)
            if editingLayout {
                SkillCooldownLayoutEditor(settings: settings) { editingLayout = false }
                    .padding(20)
                    .background { FluentWindowMaterial(role: .content).ignoresSafeArea(edges: .bottom) }
            } else {
                rulesEditor
            }
        }
        .frame(minWidth: 480, minHeight: 320)
        .font(fluentFont())
        .foregroundStyle(theme.text)
        .buttonStyle(FluentButtonStyle())
        .textFieldStyle(.plain)
        .background { FluentWindowMaterial() }
        .ignoresSafeArea(.container, edges: .top)
        .onAppear { rules = settings.rules.isEmpty ? [.init()] : settings.rules }
    }

    /// 保留原有规则的保存与取消逻辑。
    private var rulesEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("游戏未显示冷却数字时，使用为该角色填写的秒数。留空时使用角色默认值。")
                .foregroundStyle(theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            FluentScrollView {
                VStack(spacing: 8) {
                    ForEach($rules) { $rule in
                        HStack(spacing: 8) {
                            TextField("角色名", text: $rule.name)
                                .modifier(FluentFieldStyle())
                            TextField("秒数（可留空）", text: $rule.seconds)
                                .modifier(FluentFieldStyle())
                                .frame(width: 135)
                            Button {
                                rules.removeAll { $0.id == rule.id }
                            } label: {
                                FluentIcon(symbol: "Delete24", size: 16)
                            }
                            .accessibilityLabel("删除这一条角色冷却规则")
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            if hasInvalidSeconds {
                Text("冷却秒数须为非负数字。")
                    .foregroundStyle(.red)
            }
            HStack {
                Button("添加角色") { rules.append(.init()) }
                Button("计时器布局") { editingLayout = true }
                Spacer()
                Button("取消", action: window.close)
                    .keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .buttonStyle(FluentButtonStyle(appearance: .accent))
                    .keyboardShortcut(.defaultAction)
                    .disabled(hasInvalidSeconds)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { FluentWindowMaterial(role: .content).ignoresSafeArea(edges: .bottom) }
    }

    private var hasInvalidSeconds: Bool {
        rules.contains { rule in
            let seconds = rule.seconds.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !seconds.isEmpty else { return false }
            return SkillCooldownSettings.parseSeconds(seconds) == nil
        }
    }

    private func save() {
        settings.saveRules(rules.compactMap { rule in
            let name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            var saved = rule
            saved.name = name
            saved.seconds = rule.seconds.trimmingCharacters(in: .whitespacesAndNewlines)
            return saved
        })
        window.close()
    }
}
