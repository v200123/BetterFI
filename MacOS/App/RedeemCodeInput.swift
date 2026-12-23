import AppKit
import SwiftUI

/// 只编辑待兑换列表。切换服务器、下载或添加候选码均不会提交兑换。
struct RedeemCodeInput: View {
    /// 外层持有的待兑换文本。
    @Binding var text: String
    /// 当前服务器由外层选择。
    let international: Bool
    /// 保留两服数据，切换服务器不重复联网。
    @State private var entries: [RedeemCodeFeed.Entry]?
    /// 正在进行的显式获取操作。
    @State private var request: Task<Void, Never>?
    /// 按需展开，避免初次获取就撑满外层滚动窗口。
    @State private var limit = 3
    /// 展示粘贴或下载失败的原因。
    @State private var notice = ""

    /// 追加新码时保留用户仍在编辑的内容。
    private func append(_ codes: [String]) {
        let existing = Set(RedeemCodeParser.parse(text))
        let fresh = codes.filter { !existing.contains($0) }
        guard !fresh.isEmpty else {
            notice = codes.isEmpty ? "没有找到可用的兑换码" : "兑换码已在列表中"
            return
        }
        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        text += fresh.joined(separator: "\n")
        notice = ""
    }

    /// 下载只更新候选列表，用户逐条选择后才加入编辑框。
    private func fetch() {
        notice = ""
        request = Task {
            do {
                let loaded = try await RedeemCodeFeed.load()
                guard !Task.isCancelled else { return }
                entries = loaded
                limit = 3
            } catch {
                guard !Task.isCancelled else { return }
                notice = "获取兑换码失败，请稍后重试。仍可手动输入。"
            }
            request = nil
        }
    }

    /// 录入区和按服务器筛选的候选列表。
    var body: some View {
        let parsed = RedeemCodeParser.parse(text)
        let server = international ? "国际服" : "国服"
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("待兑换 \(parsed.count) 个").fontWeight(.medium)
                Spacer()
                Text("英文码用空格或换行分隔，中文口令每行一个").font(.caption).foregroundStyle(.secondary)
            }
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .accessibilityLabel("待兑换的兑换码")
                .padding(4).frame(height: 76)
                .scrollContentBackground(.hidden)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
            HStack {
                Button("粘贴") {
                    append(RedeemCodeParser.parse(NSPasteboard.general.string(forType: .string) ?? ""))
                }
                Button("整理去重") {
                    text = parsed.joined(separator: "\n")
                    notice = ""
                }.disabled(parsed.isEmpty)
                Button("清空") { text = ""; notice = "" }.disabled(text.isEmpty)
                Spacer()
                Button(request == nil ? "获取\(server)码" : "获取中…", action: fetch)
                    .disabled(request != nil)
            }
            if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.secondary) }
            if let entries {
                let items = entries.filter { $0.international == international }
                if items.isEmpty {
                    Text("暂无\(server)兑换码").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(items.prefix(limit)) { item in
                    let added = parsed.contains(item.code)
                    HStack {
                        Text(verbatim: item.code).monospaced().lineLimit(1)
                        Text(verbatim: item.detail).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).help(item.detail).layoutPriority(-1)
                        Spacer()
                        Button(item.expired ? "已过期" : (added ? "已添加" : "添加")) { append([item.code]) }
                            .disabled(added || item.expired)
                    }
                }
                if items.count > limit { Button("显示更多") { limit += 5 } }
            }
        }
        .buttonStyle(.bordered).controlSize(.small)
        .onChange(of: international) { limit = 3 }
        .onDisappear { request?.cancel(); request = nil }
    }
}
