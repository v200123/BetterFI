import Darwin
import Foundation

/// 将 JavaScript 子进程的路线请求交给现有地图执行器，子进程退出时释放管道。
@MainActor
enum MapScriptProcess {
    private struct Request: Decodable {
        let command: String
        let argument: String
    }

    private struct Reply: Encodable {
        let ok: Bool
        let value: String?
        let error: String?
    }

    static func run(_ script: URL, gameAPI: MapScriptGameAPI, notify: (String, Bool) -> Void,
                    runRoute: (MapRoute) async throws -> Void, status: (String) -> Void) async throws {
        let granted = script.startAccessingSecurityScopedResource()
        defer { if granted { script.stopAccessingSecurityScopedResource() } }
        let selected = script.resolvingSymlinksInPath().standardizedFileURL
        let folder: URL
        let main: URL
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: selected.path, isDirectory: &isDirectory) else {
            throw MapRouteError("找不到所选的脚本。")
        }
        if isDirectory.boolValue {
            folder = selected
            let manifest = try Data(contentsOf: folder.appending(path: "manifest.json"))
            guard let object = try JSONSerialization.jsonObject(with: manifest) as? [String: Any],
                  let entry = object["main"] as? String else { throw MapRouteError("脚本包 manifest.json 缺少 main。") }
            main = try MapRouteLibrary.resolve(entry, under: folder)
        } else {
            main = selected
            folder = selected.deletingLastPathComponent()
        }

        guard let executable = Bundle.main.resourceURL?.appending(path: "BetterFI.MapScript") else {
            throw MapRouteError("找不到地图脚本运行器。")
        }
        let worker = Process()
        let input = Pipe()
        let output = Pipe()
        worker.executableURL = executable
        worker.arguments = [main.path]
        worker.standardInput = input
        worker.standardOutput = output
        worker.standardError = FileHandle.standardError
        try worker.run()
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            if worker.isRunning {
                worker.terminate()
                if worker.isRunning { kill(worker.processIdentifier, SIGKILL) }
            }
        }
        try input.fileHandleForReading.close()
        try output.fileHandleForWriting.close()
        let readFD = output.fileHandleForReading.fileDescriptor
        let writeFD = input.fileHandleForWriting.fileDescriptor
        guard fcntl(readFD, F_SETFL, O_NONBLOCK) != -1,
              fcntl(writeFD, F_SETFL, O_NONBLOCK) != -1,
              fcntl(writeFD, F_SETNOSIGPIPE, 1) != -1 else {
            throw MapRouteError("无法配置脚本运行管道。")
        }

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let maximumSize = 32 * 1024 * 1024
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let deadline = ContinuousClock.now + .seconds(45)
            while !pending.contains(10) {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw MapRouteError("JavaScript 长时间未返回。") }
                let count = Darwin.read(readFD, &buffer, buffer.count)
                if count > 0 {
                    pending.append(contentsOf: buffer.prefix(count))
                    if pending.count > maximumSize { throw MapRouteError("脚本请求超过 32 MB。") }
                } else if count == 0 {
                    throw MapRouteError("脚本运行进程在返回结果前退出。")
                } else if errno == EAGAIN || errno == EINTR {
                    try await Task.sleep(for: .milliseconds(8))
                } else {
                    throw MapRouteError("读取脚本请求失败。")
                }
            }
            guard let newline = pending.firstIndex(of: 10) else { continue }
            let request = try decoder.decode(Request.self, from: Data(pending[..<newline]))
            pending.removeSubrange(...newline)
            if request.command == "done" { return }
            if request.command == "error" { throw MapRouteError(request.argument) }
            let reply: Reply
            do {
                let data = try await execute(request, folder: folder, gameAPI: gameAPI, notify: notify, runRoute: runRoute, status: status)
                reply = Reply(ok: true, value: data, error: nil)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                reply = Reply(ok: false, value: nil, error: error.localizedDescription)
            }
            let bytes = try encoder.encode(reply) + Data([10])
            guard bytes.count <= maximumSize else { throw MapRouteError("脚本响应超过 32 MB。") }
            var sent = 0
            while sent < bytes.count {
                try Task.checkCancellation()
                let count = bytes.withUnsafeBytes { buffer in
                    Darwin.write(writeFD, buffer.baseAddress!.advanced(by: sent), bytes.count - sent)
                }
                if count > 0 { sent += count }
                else if count < 0 && errno != EAGAIN && errno != EINTR { throw MapRouteError("脚本运行进程已关闭。") }
                else { try await Task.sleep(for: .milliseconds(5)) }
            }
        }
    }

    private static func execute(_ request: Request, folder: URL, gameAPI: MapScriptGameAPI, notify: (String, Bool) -> Void,
                                runRoute: (MapRoute) async throws -> Void,
                                status: (String) -> Void) async throws -> String? {
        let argument = request.argument
        if request.command.hasPrefix("game.") {
            return try await gameAPI.execute(request.command, json: argument)
        }
        switch request.command {
        case "run":
            let route = try MapRoute(data: Data(argument.utf8))
            return try await runForScript(route, execute: runRoute, status: status)
        case "runFile", "runFileFromUser":
            let root = request.command == "runFile" ? folder : MapRouteLibrary.routes
            let file = try MapRouteLibrary.resolve(argument, under: root)
            let route = try MapRouteLibrary.read(file)
            return try await runForScript(route, execute: runRoute, status: status)
        case "read", "readUser":
            let root = request.command == "read" ? folder : MapRouteLibrary.routes
            let file = try MapRouteLibrary.resolve(argument, under: root)
            return try String(contentsOf: file, encoding: .utf8)
        case "exists", "isFile", "isFolder":
            let file = try MapRouteLibrary.resolve(argument, under: MapRouteLibrary.routes)
            var directory = ObjCBool(false)
            let exists = FileManager.default.fileExists(atPath: file.path, isDirectory: &directory)
            if request.command == "exists" { return String(exists) }
            return String(exists && (directory.boolValue == (request.command == "isFolder")))
        case "list":
            let path = try MapRouteLibrary.resolve(argument, under: MapRouteLibrary.routes)
            let directory = MapRouteLibrary.routes.resolvingSymlinksInPath().standardizedFileURL
            let relative = path.path.dropFirst(directory.path.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: path.path)) ?? []
            let paths = entries.sorted().map { relative.isEmpty ? $0 : "\(relative)/\($0)" }
            return String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
        case "notify", "notifyError":
            // 不向脚本暴露任何通道配置、凭据或投递结果。
            notify(argument, request.command == "notifyError")
            return nil
        case "log":
            status(String(argument.prefix(500)))
            return nil
        case "sleep":
            guard let milliseconds = Double(argument), milliseconds.isFinite, (0...3_600_000).contains(milliseconds) else {
                throw MapRouteError("脚本等待时间无效。")
            }
            try await Task.sleep(for: .milliseconds(milliseconds))
            return nil
        default:
            throw MapRouteError("未知的地图脚本接口。")
        }
    }

    private static func runForScript(_ route: MapRoute, execute: (MapRoute) async throws -> Void,
                                     status: (String) -> Void) async throws -> String {
        do {
            try await execute(route)
            return "true"
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            status(error.localizedDescription)
            return "false"
        }
    }
}
