import AppKit

/// 一批兑换码共用一次剪贴板快照。调用方在任务退出时用 defer 恢复。
@MainActor
final class RedeemPasteboard {
    /// 测试使用独立的命名剪贴板。
    private let board: NSPasteboard
    /// 任务开始或上次写入时的剪贴板版本。
    private var generation: Int
    /// 每个原始条目及其所有格式的独立副本，空数组表示原剪贴板为空。
    private var original: [NSPasteboardItem]?
    /// 用于检测未改变版本号的原位修改。
    private var written: String?

    /// 创建时只记录版本，等到确实需要粘贴才读取内容。
    init(_ board: NSPasteboard = .general) {
        self.board = board
        generation = board.changeCount
    }

    /// 在粘贴、切换下一条和恢复前核实剪贴板仍归本任务使用。
    var unchanged: Bool {
        guard board.changeCount == generation else { return false }
        guard let written else { return true }
        guard let items = board.pasteboardItems, items.count == 1,
              items[0].types == [.string], items[0].string(forType: .string) == written else { return false }
        return board.changeCount == generation
    }

    /// 仅在本机写入，避免将临时兑换码同步到其他设备。
    func copy(_ code: String) throws {
        guard unchanged else { throw Failure.changed }
        if original == nil { original = try snapshot() }
        // 提取延迟提供的数据期间，用户可能已复制了其他内容。
        guard unchanged else { throw Failure.changed }
        generation = board.prepareForNewContents(with: .currentHostOnly)
        written = nil
        guard board.setString(code, forType: .string) else {
            if board.pasteboardItems?.isEmpty == true { restore() }
            else { original = nil }
            throw Failure.write
        }
        written = code
        guard unchanged else { throw Failure.changed }
    }

    /// 无操作、重复退出或用户接管时均不改动剪贴板。
    func restore() {
        guard let original, unchanged else { return }
        self.original = nil
        written = nil
        generation = board.prepareForNewContents(with: .currentHostOnly)
        if !original.isEmpty { board.writeObjects(original) }
    }

    /// 原条目绑定着旧剪贴板，必须在清空前逐一复制所有格式的数据。
    private func snapshot() throws -> [NSPasteboardItem] {
        guard let items = board.pasteboardItems else { throw Failure.read }
        return try items.map { item in
            let copy = NSPasteboardItem()
            let types = item.types
            // 密码管理器等应用提供的临时内容可能已设置自动清除，不能在任务结束后重新写入。
            guard !types.isEmpty, !types.contains(.init("org.nspasteboard.ConcealedType")),
                  !types.contains(.init("org.nspasteboard.TransientType")) else { throw Failure.read }
            for type in types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
                    throw Failure.read
                }
            }
            return copy
        }
    }

    /// 错误说明不附带剪贴板内容或兑换码。
    private enum Failure: LocalizedError {
        case read, changed, write

        /// 供兑换任务直接显示的原因。
        var errorDescription: String? {
            switch self {
            case .read: "无法安全备份剪贴板，请先复制一段普通文字再试。"
            case .changed: "剪贴板已变化，已停止兑换并保留新内容。"
            case .write: "无法写入兑换码，已停止兑换。"
            }
        }
    }
}
