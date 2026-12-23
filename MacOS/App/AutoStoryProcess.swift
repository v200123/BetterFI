import Darwin
import Foundation

/// 独立队列上的持久辅助进程。每条请求只产生一行响应，超时后回收管道。
actor AutoStoryProcess {
    private let queue = DispatchSerialQueue(label: "BetterFI.AutoStory.Worker", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let arguments: [String]
    private let feature: String
    /// 由独立任务进程传入应用资源目录。主应用默认使用自身资源。
    private let resourceRoot: URL?
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?

    init(arguments: [String], feature: String = "自动剧情", resourceRoot: URL? = nil) {
        self.arguments = arguments
        self.feature = feature
        self.resourceRoot = resourceRoot
    }

    /// 大帧通过非阻塞管道传递，使用专用队列等待可写或可读。
    func request<Reply: Decodable & Sendable>(_ type: Reply.Type, payload: Data) throws -> Reply {
        do {
            try Task.checkCancellation()
            try start()
            guard let input, let output else { throw failure("辅助识别进程未启动") }
            let deadline = ContinuousClock.now + .seconds(3)
            var sent = 0
            while sent < payload.count {
                try wait(input.fileDescriptor, event: Int16(POLLOUT), deadline: deadline)
                let count = payload.withUnsafeBytes {
                    Darwin.write(input.fileDescriptor, $0.baseAddress!.advanced(by: sent), payload.count - sent)
                }
                if count > 0 { sent += count }
                else if count < 0, errno != EAGAIN, errno != EINTR { throw failure("无法发送识别数据") }
            }
            var response = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while response.last != 10 {
                try wait(output.fileDescriptor, event: Int16(POLLIN), deadline: deadline)
                let count = Darwin.read(output.fileDescriptor, &chunk, chunk.count)
                if count > 0 { response.append(contentsOf: chunk.prefix(count)) }
                else if count == 0 || (errno != EAGAIN && errno != EINTR) { throw failure("辅助识别进程已退出") }
                guard response.count <= 16_384 else { throw failure("识别结果过长") }
            }
            return try JSONDecoder().decode(type, from: response)
        } catch {
            close()
            throw error
        }
    }

    func close() {
        if let process, process.isRunning { process.terminate() }
        try? input?.close()
        try? output?.close()
        process = nil
        input = nil
        output = nil
    }

    private func start() throws {
        if let process, process.isRunning { return }
        // 单局策略和支付状态不能在进程意外退出后从头重放。
        if resourceRoot != nil, process != nil { throw failure("本局识别进程已退出") }
        close()
        guard let resources = resourceRoot ?? Bundle.main.resourceURL else { throw failure("找不到应用资源") }
        let worker = Process()
        worker.executableURL = resources.appending(path: "Recognition/BetterFI.Mac.Recognition")
        worker.arguments = arguments
        let request = Pipe()
        let response = Pipe()
        worker.standardInput = request
        worker.standardOutput = response
        worker.standardError = FileHandle.standardError
        try worker.run()
        process = worker
        input = request.fileHandleForWriting
        output = response.fileHandleForReading
        try request.fileHandleForReading.close()
        try response.fileHandleForWriting.close()
        for descriptor in [request.fileHandleForWriting.fileDescriptor, response.fileHandleForReading.fileDescriptor] {
            guard fcntl(descriptor, F_SETFL, O_NONBLOCK) != -1 else { throw failure("无法配置识别管道") }
        }
        guard fcntl(request.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw failure("无法配置识别管道中断处理")
        }
    }

    private func wait(_ fd: Int32, event: Int16, deadline: ContinuousClock.Instant) throws {
        var descriptor = pollfd(fd: fd, events: event, revents: 0)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let ready = poll(&descriptor, 1, 20)
            if ready > 0 {
                guard descriptor.revents & event != 0 else { throw failure("识别管道已断开") }
                return
            }
            if ready < 0, errno != EINTR { throw failure("无法等待识别结果") }
        }
        throw failure("识别超时")
    }

    private func failure(_ message: String) -> NSError {
        PlayCoverGame.failure("\(feature)：\(message)。")
    }
}
