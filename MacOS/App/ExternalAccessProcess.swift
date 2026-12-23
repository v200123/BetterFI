import Foundation

/// 子进程只能提交有编号的固定指令，参数不接受文件、脚本或任意输入事件。
struct ExternalAccessRequest: Decodable, Sendable {
    /// 所有可修改的任务参数，按具体方法检查必填项。
    struct Arguments: Decodable, Sendable {
        /// 要启动的任务。
        let task: String?
        /// 自动功能标识。
        let trigger: String?
        /// 要保存的开关值。
        let enabled: Bool?
        /// 七圣任务签发的一次性求助编号。
        let requestId: String?
        /// 逐步出牌时绑定到最新七圣画面的一次性编号。
        let frameId: String?
        /// 本次求助或七圣画面允许的单步操作。
        let action: String?
        /// 当前金色对勾在我方角色中的位置。
        let focus: Int?
    }

    /// 子进程生成的请求编号。
    let id: Int
    /// 由主应用再次检查的操作名。
    let method: String
    /// 只读查询可以省略参数。
    let arguments: Arguments?
}

/// 按行收发本机协议进程的消息。管道与进程实例一一对应，重启不会混用新旧指令。
@MainActor
final class ExternalAccessProcess {
    /// 子进程没有终端，启动参数也不会包含凭据。
    private let process = Process()
    /// 向协议进程发送启动参数、日志与请求结果。
    private let input = Pipe()
    /// 串行写入防止截图数据与普通消息交错，避免阻塞主线程。
    private let writer = DispatchQueue(label: "BetterFI.ExternalAccess.input")
    /// 只对当前进程的输出进行派发。
    var onMessage: ((Data) -> Void)?
    /// 读到输出 EOF 并确认进程已退出后才能复用监听端口。
    var onExit: (() -> Void)?

    /// 将标准输出作为唯一的请求通道。继承的环境中不传入其他服务的凭据。
    func start(executable: URL, arguments: [String] = []) throws {
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = ["DOTNET_ENVIRONMENT": "Production", "DOTNET_EnableDiagnostics": "0"]
        let handle = input.fileHandleForWriting
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()

        // 读取端始终在后台等待下一行。主线程只处理短小的状态通知和请求。
        let reader = output.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [weak self, process] in
            var pending = Data()
            while true {
                let chunk = reader.availableData
                guard !chunk.isEmpty else { break }
                pending.append(chunk)
                while let end = pending.firstIndex(of: 10) {
                    let line = pending.subdata(in: pending.startIndex..<end)
                    pending.removeSubrange(...end)
                    DispatchQueue.main.async { [weak self] in self?.onMessage?(line) }
                }
            }
            process.waitUntilExit()
            DispatchQueue.main.async { [weak self] in self?.onExit?() }
        }
    }

    /// 序列化也在后台执行，大图不占用界面线程。仅接收应用内部构造的 JSON 值。
    func send(_ message: [String: any Sendable]) {
        let handle = input.fileHandleForWriting
        writer.async {
            guard var data = try? JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes) else { return }
            data.append(10)
            try? handle.write(contentsOf: data)
        }
    }

    /// 先通知服务停用监听，再关闭输入。子进程意外结束时写管道失败不会终止主程序。
    func stop() {
        onMessage = nil
        if process.isRunning { process.terminate() }
        let handle = input.fileHandleForWriting
        writer.async { try? handle.close() }
    }
}
