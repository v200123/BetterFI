import Foundation

/// 将单局任务管道中的求助、撤销和普通状态分开。图片与协议错误均不进入日志。
enum TcgRecoveryStream {
    /// 按换行分帧，处理管道拆包和粘包，丢弃 EOF 前未完整写完的最后一行。
    static func read(_ input: FileHandle, onRequest: @MainActor (TcgRecoveryRequest?) -> Void,
                     report: @MainActor (String) -> Void) async -> String? {
        var last: String?
        var buffer = Data()
        let prefix = Data("@tcg ".utf8)
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { return last }
            let start = buffer.endIndex
            buffer.append(chunk)
            // 只扫描新增字节，避免每次读入都重复扫描整幅图片。
            var begin = start
            while let end = buffer[begin...].firstIndex(of: 10) {
                let line = buffer[buffer.startIndex..<end]
                if line.starts(with: prefix) {
                    let body = line.dropFirst(prefix.count)
                    let value = body.isEmpty ? nil : try? JSONDecoder().decode(TcgRecoveryRequest.self, from: body)
                    await onRequest(value)
                } else if !line.isEmpty && line.count <= 16_384 {
                    let text = String(decoding: line, as: UTF8.self)
                    last = text
                    await report(text)
                }
                buffer.removeSubrange(...end)
                begin = buffer.startIndex
            }
        }
    }
}
