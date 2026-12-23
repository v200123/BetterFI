import Foundation

/// 只使用确定性坐标和时间戳验证本地视频轨迹，不访问游戏、视频或用户配置。
@main
enum VideoRouteTraceChecks {
    /// 生成测试坐标，朝向置信度设为零以验证它不参与定位质量计算。
    private static func hit(_ x: Double, _ y: Double = 0) -> MapPlayerPosition {
        MapPlayerPosition(x: x, y: y, heading: 0, confidence: 0)
    }

    /// 覆盖片头静止、孤立误识、转弯、慢速移动、跳转和长时间丢帧。
    static func main() throws {
        var still = VideoRouteTrace()
        for i in 0..<40 { still.append(hit(2), at: Double(i) / 5) }
        still.finish()
        precondition(still.samples == 40 && still.segments.isEmpty)

        var trace = VideoRouteTrace()
        for i in 0..<31 {
            let sample = i == 8 ? hit(999) : (i <= 15 ? hit(Double(i)) : hit(15, Double(i - 15)))
            trace.append(sample, at: Double(i) / 5)
        }
        for i in 0..<20 { trace.append(hit(900 + Double(i)), at: 6.2 + Double(i) / 5) }
        for i in 0..<13 { trace.append(nil, at: 10.2 + Double(i) / 5) }
        for i in 0..<80 { trace.append(hit(920 + Double(i) / 5), at: 13 + Double(i) / 5) }
        trace.finish()
        precondition(trace.segments.count == 3 && trace.samples - trace.matched == 13)
        precondition(trace.segments[0].allSatisfy { $0.point.x <= 15 })
        precondition(trace.segments[0].contains { hypot($0.point.x - 15, $0.point.y) < 2 })
        precondition(trace.segments[2].count >= 3 && trace.segments[2].count < 10)
        for i in trace.segments.indices {
            let route = trace.route(at: i, name: "测试")
            let restored = try MapRoute(data: route.encoded())
            precondition(restored.points.first?.type == "path" && restored.points.last?.type == "target")
            precondition(restored.points.allSatisfy { $0.action.isEmpty && $0.type != "teleport" })
            precondition(restored.name == "测试 · \(i + 1)")
        }
        print("视频路线静止、误识、断点、转弯、降采样与 JSON 往返验证通过")
    }
}
