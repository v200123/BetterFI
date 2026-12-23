import Foundation

/// 只调整地图识别的取样间隔，保持导航和其他识别器各自的时效要求。
enum MapMaskCadence {
    /// 连续三帧丢失才退避。正常导航的间隔短于 350 毫秒的移动遮罩有效期。
    static func interval(lowLoad: Bool, tracking: Bool, navigating: Bool, misses: Int) -> Duration {
        guard lowLoad else { return .milliseconds(tracking ? 75 : 180) }
        if misses >= 3 { return .milliseconds(240) }
        guard tracking else { return .milliseconds(195) }
        return .milliseconds(navigating ? 95 : 145)
    }
}
