import CoreGraphics
import Foundation

/// 纯离线检查，不连接游戏或发送输入。第一个参数是随应用打包的 combat_avatar.json。
@main
struct MapRouteSkillChecks {
    /// 对照 0.68 角色表检查关键动作及旧版路线设置的解码。
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw MapRouteError("缺少角色表。") }
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let avatars = try JSONDecoder().decode([SkillCooldownAvatar].self, from: data)
        func avatar(_ name: String) -> SkillCooldownAvatar? { avatars.first { $0.name == name } }
        precondition(avatar("艾梅莉埃")?.skillCD == 14 && avatar("凝光")?.normalAttack == true)
        let team = [avatar("诺艾尔"), avatar("烟绯"), avatar("爱诺"), nil]
        let hydro = MapRouteSkillPlan.select(action: "hydro_collect", preferred: 0, team: team)
        let pyro = MapRouteSkillPlan.select(action: "pyro_collect", preferred: 0, team: team)
        precondition(hydro?.slot == 3 && hydro?.script == "e" && hydro?.cooldown == 10)
        precondition(pyro?.slot == 2 && pyro?.script == "attack(0.1)")
        precondition(MapRouteSkillPlan.select(action: "anemo_collect", preferred: 0, team: team) == nil)
        precondition(MapRouteSkillPlan.select(action: "anemo_collect", preferred: 4, team: team)?.script == "e")
        let automatic = MapRouteSkillPlan.select(action: "mining", preferred: 0, team: team)
        let manual = MapRouteSkillPlan.select(action: "mining", preferred: 1, team: team)
        precondition(automatic?.slot == 3 && automatic?.script == "attack(1.5)")
        precondition(manual?.slot == 1 && manual?.script == "attack(1.3)")
        var strategies = 0
        for avatar in avatars {
            guard let plan = MapRouteSkillPlan.select(action: "mining", preferred: 0, team: [avatar]) else { continue }
            _ = try MapCombatCommands.parse(plan.script)
            strategies += 1
        }
        precondition(strategies == 22)
        let commands = try MapCombatCommands.parse("attack(1.5),attack(1.3),attack(0.2),attack")
        precondition(commands.map(\.attackCount) == [8, 7, 2, 1])
        var settings = MapRouteOptions()
        settings.walkingSlot = 4
        let legacy = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(MapRouteOptions.self, from: legacy)
        precondition(decoded == settings && decoded.varesaSlot == nil)
        checkProgress()
        checkDash()
        print("战技冷却进度、角色数据、采集与挖矿、瓦雷莎疾冲和旧版路线设置检查通过。")
    }

    /// 中途首次看到时采用已知冷却；小幅回升保留总时长，重新施放才重算。
    private static func checkProgress() {
        let first = SkillCooldownSlot.total(remaining: 7, previous: nil, known: 14)
        let slot = SkillCooldownSlot(remaining: 7, total: first)
        precondition(slot.progress == 0.5 && slot.hue > 0 && slot.hue < 1.0 / 3)
        precondition(SkillCooldownSlot.total(remaining: 7.5, previous: slot, known: 10) == 14)
        precondition(SkillCooldownSlot.total(remaining: 7.6, previous: slot, known: 10) == 10)
        precondition(SkillCooldownSlot.total(remaining: 13, previous: slot, known: 10) == 13)
        precondition(SkillCooldownSlot.total(remaining: 0, previous: slot, known: 10) == 0)
        precondition(SkillCooldownSlot(remaining: 0.74, total: 14).progress == 1)
        precondition(!SkillCooldownSlot(remaining: 0.79, total: 14).ready)
    }

    /// 合成仅包含技能充能和夜魂色块的测试帧，分别覆盖 16:9 与缩放后的 16:10。
    private static func checkDash() {
        precondition(!MapVaresaDash.canEnter(mode: "fly", nextMode: nil, distance: 80))
        precondition(!MapVaresaDash.canEnter(mode: "run", nextMode: "jump", distance: 80))
        precondition(!MapVaresaDash.canEnter(mode: "dash", nextMode: nil, distance: 50))
        precondition(MapVaresaDash.canEnter(mode: "run", nextMode: nil, distance: 51))
        for (width, height) in [(1920, 1080), (1280, 800)] {
            let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            let scale = Double(width) / 1920
            func frame(charge: CGFloat, bar: CGFloat = 0) -> CGImage {
                context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.setFillColor(red: 0, green: 220.0 / 255, blue: 250.0 / 255, alpha: 1)
                context.fill(CGRect(x: Double(width) - 250 * scale, y: 120 * scale,
                                    width: charge * scale, height: charge * scale))
                context.setFillColor(red: 1, green: 0.5, blue: 0.7, alpha: 1)
                context.fill(CGRect(x: Double(width) / 2 - 140 * scale, y: Double(height) / 2,
                                    width: 12 * scale, height: bar * scale))
                return context.makeImage()!
            }
            var dash = MapVaresaDash()
            let start = ContinuousClock.now
            precondition(!dash.shouldCast(in: frame(charge: 1), at: start))
            precondition(!dash.shouldCast(in: frame(charge: 34), at: start))
            precondition(dash.shouldCast(in: frame(charge: 8), at: start))
            precondition(!dash.shouldCast(in: frame(charge: 8), at: start + .seconds(1)))
            precondition(!dash.shouldCast(in: frame(charge: 8, bar: 100), at: start + .seconds(2)))
            precondition(!dash.shouldCast(in: frame(charge: 0, bar: 30), at: start + .seconds(3)))
            precondition(dash.shouldCast(in: frame(charge: 8, bar: 30), at: start + .seconds(4)))
            precondition(!dash.shouldCast(in: frame(charge: 8, bar: 30), at: start + .milliseconds(4290)))
        }
    }
}
