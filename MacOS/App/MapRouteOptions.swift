import Carbon.HIToolbox
import Foundation

/// macOS 路线运行参数。未指定挖矿或元素采集槽位时，执行器根据四人队头像选人。
struct MapRouteOptions: Codable, Equatable, Sendable {
    var partyName = ""
    var walkingSlot = 0
    /// 仅在明确指定时启用瓦雷莎长距离赶路，兼容旧版保存的路线选项。
    var varesaSlot: Int?
    var guardianSlot = 0
    var guardianIntervalSeconds = 0
    var guardianHold = false
    var gadgetIntervalSeconds = 0
    var recoverAtStatue = false
    var nahidaSlot = 0
    var linneaSlot = 0
    var hydroSlot = 0
    var electroSlot = 0
    var anemoSlot = 0
    var pyroSlot = 0
    var miningSlot = 0
    var lootSlot = 0
    var fightStrategy = ""
    /// 旧版偏好没有此字段，默认继续按原来的键鼠路线执行。
    var useController: Bool?
    var autoPick = true
    var retryCount = 0
    var cooldownHours = 0
    var account = ""

    static let slotKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4]

    func actionSlot(for action: String) -> Int {
        switch action {
        case "nahida_collect": nahidaSlot
        case "linnea_mining": linneaSlot
        case "hydro_collect": hydroSlot
        case "electro_collect": electroSlot
        case "anemo_collect": anemoSlot
        case "pyro_collect": pyroSlot
        case "mining": miningSlot
        case "pick_up_collect": lootSlot
        default: 0
        }
    }
}
