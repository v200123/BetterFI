import Foundation

/// 将路线文件、识别和执行的错误原文显示在任务状态栏。
struct MapRouteError: LocalizedError {
    let message: String

    /// 需要玩家处理的情况应直接停下，不重复启动路线。
    let retryable: Bool

    /// 普通识别失败沿用路线的重试次数。
    init(_ message: String, retryable: Bool = true) {
        self.message = message
        self.retryable = retryable
    }

    var errorDescription: String? { message }
}

/// 神像恢复会中断当前路线，调用方可重新从首个传送点开始。
struct MapRouteRecovered: LocalizedError {
    var errorDescription: String? { "已到达七天神像并等待恢复。" }
}
