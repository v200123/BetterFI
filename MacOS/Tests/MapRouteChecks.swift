import Foundation
import CoreGraphics

/// 用原版仓库路线验证 JSON 往返，以及地图坐标与脚本入口的回归。
@main
struct MapRouteChecks {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            throw MapRouteError("缺少原版示例路线或 JavaScript 运行器路径。")
        }
        let original = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        var route = try MapRoute(data: original)
        let decoder = JSONDecoder()
        let source = try decoder.decode([String: MapRouteValue].self, from: original)
        let copy = try decoder.decode([String: MapRouteValue].self, from: route.encoded())
        precondition(source == copy, "路线 JSON 往返丢失字段。")
        precondition(route.mapName == "Teyvat" && route.points.first?.type == "teleport")
        route.name = "macOS 往返验证"
        route.points[0].action = "force_tp"
        let edited = try MapRoute(data: route.encoded())
        precondition(edited.name == route.name && edited.points[0].action == "force_tp")
        precondition(edited.points.dropFirst().map(\.fields) == route.points.dropFirst().map(\.fields))
        let originalJSON5 = Data("""
            {
              // 原版路线允许注释和尾随逗号
              "positions": [{"x": 42.2, "y": -13, }],
            }
            """.utf8)
        let legacy = try MapRoute(data: originalJSON5)
        precondition(legacy.points.first?.type == "path")
        precondition(legacy.points.first?.moveMode == "walk")
        let bounds = MapScreenBounds(left: 210, right: 10, top: 90, bottom: -10)
        let projected = bounds.project(x: 160, y: 20)
        precondition(projected?.x == 0.25 && projected?.y == 0.7)
        try checkMapMask()
        checkCompassAnchor()
        let position = MapPlayerPosition(x: 10, y: 10, heading: 0, confidence: 1)
        precondition(position.bearing(to: MapRoutePoint(x: 9, y: 10)) == 0)
        precondition(position.bearing(to: MapRoutePoint(x: 10, y: 9)) == 90)
        try checkCapturePadding()
        let combat = try MapCombatCommands.parse("2 e(hold),q; 当前角色 attack(1.3),wait(0.5)")
        precondition(combat.count == 4 && combat[0].slot == 2 && combat[0].seconds == 0.8 && combat[2].slot == nil)
        try checkScript(executable: URL(fileURLWithPath: CommandLine.arguments[2]))
        print("原版路线 JSON、坐标轴、透明留边、战斗策略和 JavaScript 路线入口校验通过。")
    }

    /// 复现实机圆边切换、误检和窗口缩放。文字不跟随单帧抖动，资源点继续使用实时投影。
    private static func checkCompassAnchor() {
        let window = CGSize(width: 1478, height: 859)
        let frames = [CGRect(x: 62, y: 48, width: 201, height: 201),
                      CGRect(x: 57, y: 46, width: 206, height: 206),
                      CGRect(x: 62, y: 46, width: 204, height: 204)]
        var anchor = MapMaskProjection.CompassAnchor()
        precondition(!anchor.isTracking)
        let outlier = CGRect(x: 22, y: 120, width: 120, height: 120)
        precondition(anchor.update(outlier, in: window) == nil && anchor.isTracking)
        precondition(anchor.update(frames[2], in: window) == nil)
        guard let fixed = anchor.update(frames[0], in: window) else { fatalError("方位未完成校准") }
        precondition(fixed.midX == frames[0].midX && fixed.midY == frames[0].midY && fixed.width == 201)
        for i in 0..<120 {
            let frame = i % 9 == 0 ? outlier : frames[i % frames.count]
            precondition(anchor.update(frame, in: window) == fixed)
        }
        // 真实布局改变必须持续出现，不能累加分散的误检。
        let moved = frames[2].offsetBy(dx: 26, dy: 15)
        for _ in 0..<4 { precondition(anchor.update(moved, in: window) == fixed) }
        precondition(anchor.update(moved, in: window) == moved)
        let resized = CGSize(width: 1920, height: 1080)
        let large = CGRect(x: 73, y: 85, width: 250, height: 250)
        precondition(anchor.update(large, in: resized) == nil)
        precondition(anchor.update(large, in: resized) == nil)
        precondition(anchor.update(large, in: resized) == large)
        let player = CGPoint(x: 0.5, y: 0.5)
        precondition(MapMaskProjection.location(player, in: frames[0], circle: true)
                     != MapMaskProjection.location(player, in: frames[1], circle: true))
        print("小地图方位抗抖、离群帧、布局切换和窗口缩放检查通过。")
    }

    private static func checkMapMask() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let label = try decoder.decode(MapMaskAPI.Label.self, from: Data(#"{"id":1,"name":"传送点","icon":""}"#.utf8))
        precondition(label.iconURL == nil)
        let payload = Data(#"{"id":5,"label_id":41,"x_pos":-909.75,"y_pos":2302}"#.utf8)
        let point = try decoder.decode(MapMaskAPI.Point.self, from: payload)
        precondition(point.x == 160 && point.y == 20)
        let world = MapScreenBounds(left: 210, right: 10, top: 90, bottom: -10)
        let area = CGRect(x: 20, y: 40, width: 800, height: 500)
        precondition(MapMaskProjection.location(world.project(x: point.x, y: point.y), in: area, circle: false)
                     == CGPoint(x: 220, y: 390))
        precondition(MapMaskProjection.location(world.project(x: 211, y: 20), in: area, circle: false) == nil)

        // 左缘仍露出部分图标时显示。命中范围按屏幕尺寸计算，重叠判定仅取与目标直接相交超过一半的点位。
        precondition(MapMaskProjection.location(world.project(x: 211, y: 20), in: area, circle: false, size: 12)
                     == CGPoint(x: 16, y: 390))
        let hit = MapMaskProjection.HitCircle(center: .zero, radius: 5)
        precondition(hit.contains(CGPoint(x: 3, y: 4)) && !hit.contains(CGPoint(x: 4, y: 4)))
        precondition(hit.overlaps(.init(center: CGPoint(x: 4, y: 0), radius: 5)))
        precondition(!hit.overlaps(.init(center: CGPoint(x: 4.1, y: 0), radius: 5)))
        precondition(hit.overlaps(.init(center: .zero, radius: 11)))
        precondition(!hit.overlaps(.init(center: CGPoint(x: 11, y: 0), radius: 11)))

        // 从屏幕两侧拖动时，轨迹不应经过左上角或最右侧分层按钮。
        for frame in [CGSize(width: 1920, height: 1080), CGSize(width: 1600, height: 1000)] {
            precondition(!MapScreenBounds.canSelect(CGPoint(x: 0.16, y: 0.2), in: frame))
            for target in [CGPoint(x: -1, y: 2), CGPoint(x: 2, y: -1), CGPoint(x: 0.16, y: 0.2)] {
                let drag = MapScreenBounds.dragToCenter(target)
                precondition(MapScreenBounds.canSelect(drag.start, in: frame) && MapScreenBounds.canSelect(drag.end, in: frame))
                precondition(abs(drag.end.x - drag.start.x - min(max(0.5 - target.x, -0.34), 0.34)) < 0.0001)
                precondition(abs(drag.end.y - drag.start.y - min(max(0.5 - target.y, -0.33), 0.33)) < 0.0001)
            }
        }

        let result = Data(#"{"center":{"x":160,"y":20},"halfWidth":{"x":0,"y":-100},"area":{"x":0.05,"y":0.02,"width":0.1,"height":0.2}}"#.utf8)
        let mini = try JSONDecoder().decode(MapMaskProjection.MiniViewport.self, from: result)
        precondition(mini.project(x: point.x, y: point.y) == CGPoint(x: 0.5, y: 0.5))
        precondition(mini.project(x: 160, y: -30) == CGPoint(x: 0.75, y: 0.5))
        precondition(mini.project(x: 210, y: 20) == CGPoint(x: 0.5, y: 0.75))
        precondition(MapMaskProjection.location(mini.project(x: 260, y: -80), in: area, circle: true) == nil)
        precondition(MapMaskProjection.location(CGPoint(x: 0.99, y: 0.5), in: area, circle: true) != nil)
        precondition(MapMaskProjection.location(CGPoint(x: 0.99, y: 0.6), in: area, circle: true) == nil)
        let rect = mini.area.inContent(CGRect(x: 0.1, y: 0, width: 0.8, height: 1))
        precondition(abs(rect.minX - 0.14) < 0.001 && abs(rect.width - 0.08) < 0.001)
        precondition(rect.minY == 0.02 && rect.height == 0.2)
        // 用实机截图回放得到的小地图位置校验急冻树洞口标注。
        let crystalViewport = try JSONDecoder().decode(MapMaskProjection.MiniViewport.self, from: Data("""
            {"center":{"x":-1643.617,"y":2075.773},"halfWidth":{"x":-176.819,"y":-0.062},
             "area":{"x":0.032407,"y":0.015741,"width":0.110532,"height":0.176852}}
            """.utf8))
        let crystal = try decoder.decode(MapMaskAPI.Point.self, from: Data(#"{"id":2923,"label_id":63,"x_pos":915.5,"y_pos":250.14383833486409}"#.utf8))
        let correctedCrystal = crystal.correctingKnownPosition()
        let crystalArea = crystalViewport.area.inContent(CGRect(x: 0, y: 0, width: 2880, height: 1800))
        let oldMarker = MapMaskProjection.location(crystalViewport.project(x: crystal.x, y: crystal.y), in: crystalArea, circle: true)
        let newMarker = MapMaskProjection.location(crystalViewport.project(x: correctedCrystal.x, y: correctedCrystal.y), in: crystalArea, circle: true)
        precondition(hypot(oldMarker!.x - crystalArea.midX, oldMarker!.y - crystalArea.midY) > 19)
        precondition(hypot(newMarker!.x - crystalArea.midX, newMarker!.y - crystalArea.midY) < 1)
        for updated in [
            MapMaskAPI.Point(id: 2923, labelId: 63, xPos: 894, yPos: 247),
            MapMaskAPI.Point(id: 2924, labelId: 63, xPos: crystal.xPos, yPos: crystal.yPos),
            MapMaskAPI.Point(id: 2923, labelId: 64, xPos: crystal.xPos, yPos: crystal.yPos)
        ] {
            let unchanged = updated.correctingKnownPosition()
            precondition(unchanged.x == updated.x && unchanged.y == updated.y)
        }
        let catalog = MapTeleportCatalog(data: [
            .init(mapName: "Teyvat", description: "", points: [
                .init(name: "望风角", country: "蒙德", type: "TeleportWaypoint",
                      position: [2832.875, 0, -1627.452], tranPosition: nil),
                .init(name: "并列锚点甲", country: "蒙德", type: "TeleportWaypoint",
                      position: [20, 0, 100], tranPosition: nil),
                .init(name: "并列锚点乙", country: "蒙德", type: "TeleportWaypoint",
                      position: [20, 0, 140], tranPosition: nil)
            ])
        ])
        let webPoints = try decoder.decode([MapMaskAPI.Point].self, from: Data("""
            [
              {"id":10,"label_id":3,"x_pos":889,"y_pos":-483.5},
              {"id":11,"label_id":200,"x_pos":889,"y_pos":-483.5},
              {"id":12,"label_id":3,"x_pos":-869.75,"y_pos":2302}
            ]
            """.utf8))
        let corrected = catalog.waypointCorrections(for: webPoints)
        precondition(corrected.count == 1 && corrected[10]?.name == "望风角")
        print("地图遮罩网页坐标转换、大地图投影、旋转小地图与留边校验通过。")
    }

    private static func checkCapturePadding() throws {
        guard let context = CGContext(data: nil, width: 640, height: 400, bitsPerComponent: 8,
                                      bytesPerRow: 640 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw MapRouteError("无法创建透明留边测试图。")
        }
        context.clear(CGRect(x: 0, y: 0, width: 640, height: 400))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 20, y: 10, width: 590, height: 350))
        guard let image = context.makeImage() else { throw MapRouteError("无法生成留边测试图。") }
        let content = MapCaptureContent.crop(image)
        precondition(content.image.width == 590 && content.image.height == 350)
        precondition(abs(content.rectangle.minX - 20.0 / 640) < 0.005)
        precondition(abs(content.rectangle.minY - 40.0 / 400) < 0.005)

        // 用户截图中大地图缩小约 4.7%，并向下偏移约 84 像素。
        let bounds = CGRect(x: 0, y: 0, width: 2880, height: 1800)
        let pixels = CGRect(x: 0, y: 84, width: 2746, height: 1716)
        guard let surface = CGContext(data: nil, width: 2880, height: 1800, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage() else {
            throw MapRouteError("无法创建窗口缓冲区测试图。")
        }
        let window = MapCaptureContent.cropWindowSurface(surface, reportedContent: pixels)
        precondition(window.image.width == 2746 && window.image.height == 1716)
        let area = MapMaskProjection.windowArea(of: window.rectangle, capturedContent: window.rectangle)
        precondition(area == MapMaskProjection.fullArea)
        let full = MapMaskProjection.windowArea(of: MapMaskProjection.fullArea, capturedContent: window.rectangle)
            .applying(CGAffineTransform(scaleX: bounds.width, y: bounds.height))
        let marker = CGPoint(x: 1595.0 / 2880, y: 331.0 / 1800)
        let paddedMarker = CGPoint(x: marker.x * window.rectangle.width,
                                   y: window.rectangle.minY + marker.y * window.rectangle.height)
        let location = MapMaskProjection.location(paddedMarker, in: full, circle: false)
        precondition(location.map { hypot($0.x - 1595, $0.y - 331) < 0.01 } == true)
        let clipped = MapCaptureContent.cropWindowSurface(surface, reportedContent: CGRect(x: 0, y: 0, width: 2746, height: 1800))
        precondition(clipped.image === surface, "只有水平裁剪的可见片段不能作为完整窗口")
        let widescreen = MapCaptureContent.cropWindowSurface(surface,
                                                            reportedContent: CGRect(x: 0, y: 90, width: 2880, height: 1620),
                                                            windowSize: CGSize(width: 1440, height: 810))
        precondition(widescreen.image.width == 2880 && widescreen.image.height == 1620)
        precondition(MapMaskProjection.windowArea(of: widescreen.rectangle, capturedContent: widescreen.rectangle)
                     == MapMaskProjection.fullArea)
    }

    private static func checkScript(executable: URL) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "bgi-script-check-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "test.js")
        try Data("""
            if (!await pathingScript.run({info: {name: "检测"}, positions: [{x: 1, y: 2}]})) {
                throw new Error("没有收到路线成功结果");
            }
            if (await pathingScript.RunFile("nested/测试.json")) throw new Error("应接收到失败结果");
            const position = genshin.GetPositionFromMap("Teyvat");
            if (position.X !== 12 || position.Y !== 23) throw new Error("脚本读到错误的地图坐标");
            """.utf8).write(to: url)
        let worker = Process()
        let requests = Pipe()
        let replies = Pipe()
        worker.executableURL = executable
        worker.arguments = [url.path]
        worker.standardOutput = requests
        worker.standardInput = replies
        try worker.run()
        try requests.fileHandleForWriting.close()
        try replies.fileHandleForReading.close()
        defer {
            try? requests.fileHandleForReading.close()
            try? replies.fileHandleForWriting.close()
            if worker.isRunning { worker.terminate() }
        }
        for expected in ["run", "runFile", "game.position", "done"] {
            let line = try readLine(from: requests.fileHandleForReading)
            let request = try JSONDecoder().decode([String: String].self, from: line)
            precondition(request["command"] == expected, "脚本请求顺序或方法名错误。")
            switch expected {
            case "run":
                let route = try MapRoute(data: Data((request["argument"] ?? "").utf8))
                precondition(route.points.first?.x == 1)
                try replies.fileHandleForWriting.write(contentsOf: Data("{\"ok\":true,\"value\":\"true\"}\n".utf8))
            case "runFile":
                precondition(request["argument"] == "nested/测试.json")
                try replies.fileHandleForWriting.write(contentsOf: Data("{\"ok\":true,\"value\":\"false\"}\n".utf8))
            case "game.position":
                let args = try JSONDecoder().decode([String: String].self, from: Data((request["argument"] ?? "").utf8))
                precondition(args["scene"] == "Teyvat")
                let data = try JSONSerialization.data(withJSONObject: ["ok": true, "value": #"{"X":12,"Y":23}"#])
                try replies.fileHandleForWriting.write(contentsOf: data + Data([10]))
            default: break
            }
        }
        worker.waitUntilExit()
        precondition(worker.terminationStatus == 0)
    }

    private static func readLine(from handle: FileHandle) throws -> Data {
        // 夹具只产生短消息，逐字节读取保持每条消息独立。
        var data = Data()
        while data.count < 4096, let byte = try handle.read(upToCount: 1), !byte.isEmpty {
            if byte.first == 10 { return data }
            data.append(byte)
        }
        throw MapRouteError("脚本运行器未返回完整测试消息。")
    }
}
