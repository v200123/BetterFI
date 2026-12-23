import AppKit

/// 在独立剪贴板验证连续兑换、取消和用户接管，完全隔离系统通用剪贴板。
@MainActor
enum RedeemPasteboardChecks {
    /// 必须明确拒绝不安全的写入，错误说明中不能暴露兑换码。
    private static func checkRefusal(_ task: RedeemPasteboard) {
        do {
            try task.copy("TESTCODE9999")
            preconditionFailure("不应写入")
        } catch {
            precondition(error.localizedDescription.contains("剪贴板"))
            precondition(!error.localizedDescription.contains("TESTCODE"))
        }
    }

    /// 覆盖空内容、多条目、多格式、外部覆盖和不可恢复内容。
    static func run() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let empty = RedeemPasteboard(board)
        let initial = board.changeCount
        empty.restore()
        precondition(board.changeCount == initial)
        try empty.copy("TESTCODE0001")
        empty.restore()
        precondition(board.pasteboardItems?.isEmpty == true)

        // 连续写入两条，恢复最初数据及顺序。
        let first = NSPasteboardItem()
        let second = NSPasteboardItem()
        let bytes = Data([0, 1, 2, 255])
        let custom = NSPasteboard.PasteboardType("io.betterfi.test")
        precondition(first.setString("测试", forType: .string) && first.setData(bytes, forType: custom))
        precondition(second.setString("第二条", forType: .string))
        precondition(board.writeObjects([first, second]))
        let task = RedeemPasteboard(board)
        try task.copy("TESTCODE0001")
        try task.copy("TESTCODE0002")
        precondition(task.unchanged && board.string(forType: .string) == "TESTCODE0002")
        task.restore()
        let restored = board.changeCount
        task.restore()
        let items = board.pasteboardItems!
        precondition(board.changeCount == restored && items.count == 2)
        precondition(items[0].string(forType: .string) == "测试" && items[0].data(forType: custom) == bytes)
        precondition(items[1].string(forType: .string) == "第二条")

        // 原位修改和清空重写都要保留用户的新内容。
        for clear in [false, true] {
            let interrupted = RedeemPasteboard(board)
            try interrupted.copy("TESTCODE0001")
            if clear { board.clearContents() }
            precondition(board.setString("用户新内容", forType: .string))
            precondition(!interrupted.unchanged)
            checkRefusal(interrupted)
            interrupted.restore()
            precondition(board.string(forType: .string) == "用户新内容")
        }

        // 首次写入前用户已修改，或原内容带有敏感标记，不能先清空再检查。
        let waiting = RedeemPasteboard(board)
        board.clearContents()
        precondition(board.setData(bytes, forType: .init("org.nspasteboard.ConcealedType")))
        let protected = board.changeCount
        checkRefusal(waiting)
        checkRefusal(RedeemPasteboard(board))
        precondition(board.changeCount == protected)
    }
}
