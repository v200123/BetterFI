import Carbon.HIToolbox
import CoreGraphics

/// 战斗结束后扫描世界模型中的掉落物，并复用 BetterFI 的拾取规则。
@MainActor
struct CombatLootTask {
    /// 战斗结束后使用的拾取策略。
    struct Options: Sendable {
        /// 是否启用战后拾取。
        var scan = true
        /// 单次搜索时限。
        var scanLength: Duration = .seconds(15)
        /// 允许使用角色战技聚物。
        var gather = true
        /// 允许再次使用琴的战技。
        var secondGather = false
        /// 仅确认精英经验值后才聚物。
        var needEliteExperience = false
        /// 用户指定的聚物队伍。
        var pickupParty = ""
        /// 启动拾取所需的最少出招轮次。
        var threshold = 0
        /// 非精英战斗的拾取限制。
        var eliteOnly = EliteOnly.closed
    }

    /// 与原版精英掉落过滤选项对应。
    enum EliteOnly: String, Sendable {
        case closed = "Closed"
        case allowRealtimePick = "AllowAutoPickupForNonElite"
        case noPickup = "DisableAutoPickupForNonElite"
    }

    /// 世界模型返回的单个归一化目标。
    struct Detection: Decodable, Sendable {
        /// 目标类型。
        let label: String
        /// 检测置信度。
        let confidence: Double
        /// 左边界。
        let x: Double
        /// 上边界。
        let y: Double
        /// 相对宽度。
        let width: Double
        /// 相对高度。
        let height: Double

        /// 目标中心位置。
        var center: CGPoint { CGPoint(x: x + width / 2, y: y + height / 2) }
        /// 以目标底边估计需要前进或后退的距离。
        var lowerEdge: Double { y + height }
    }

    /// 当前游戏会话。
    let game: MapGameSession
    /// 本轮复用的世界识别进程。
    let worker: MapRecognitionWorker
    /// 复用用户物品过滤设置的拾取动作。
    let pick: (CGImage) async throws -> Bool

    /// 在配置的时限内扫描世界模型，沿两个方向移动到最近的掉落物。
    func scan(for length: Duration) async throws {
        guard length > .zero else { return }
        let deadline = ContinuousClock.now + length
        var emptyFrames = 0
        while .now < deadline {
            let frame = try await game.capture()
            if try await pick(frame) {
                try await Task.sleep(for: .milliseconds(130))
                continue
            }
            let state = try await worker.recognize([Detection].self, command: .combatWorld, image: frame)
            guard .now < deadline else { return }
            try game.checkCombatInput()
            let items = state.filter { $0.label == "drops" || $0.label == "ore" }
            if let closest = items.min(by: { distance(to: $0) < distance(to: $1) }) {
                emptyFrames = 0
                var keys: [Int] = []
                if closest.center.x < 880 / 1920.0 { keys.append(kVK_ANSI_A) }
                if closest.center.x > 1040 / 1920.0 { keys.append(kVK_ANSI_D) }
                if closest.lowerEdge < 770 / 1080.0 { keys.append(kVK_ANSI_W) }
                if closest.lowerEdge > 900 / 1080.0 { keys.append(kVK_ANSI_S) }
                if !keys.isEmpty { try await game.keys(keys, .milliseconds(175)) }
            } else {
                let dropView = emptyFrames.isMultiple(of: 10) ? 65 : 0
                try game.rotate(dx: 65, dy: dropView)
                emptyFrames += 1
            }
            try await Task.sleep(for: .milliseconds(170))
        }
    }

    /// 按原版参考分辨率估算目标与角色距离。
    private func distance(to item: Detection) -> Double {
        let x = (item.center.x - 0.5) * 1920
        let y = (item.lowerEdge - 888.88 / 1080) * 1080
        return x * x + 14 * y * y
    }
}
