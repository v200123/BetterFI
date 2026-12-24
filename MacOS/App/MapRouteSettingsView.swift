import SwiftUI

/// 路线运行、账号冷却和动作使用的角色槽位。
struct MapRouteSettingsView: View {
    @Binding var options: MapRouteOptions
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("路线运行设置").font(.title2.weight(.semibold))
            Form {
                Toggle("手柄跑图（实验）", isOn: Binding(get: { options.useController == true }, set: {
                    options.useController = $0
                }))
                if options.useController == true {
                    Text("请开启首页手柄模式，使用游戏默认手柄键位并锁定小地图方向。传送需手动完成，落地后自动继续。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Toggle("执行中自动拾取", isOn: $options.autoPick)
                Stepper("失败后重试 \(options.retryCount) 次", value: $options.retryCount, in: 0...5)
                TextField("账号标记", text: $options.account, prompt: Text("用于区分各账号的路线冷却"))
                    .modifier(FluentFieldStyle())
                Stepper("路线冷却 \(options.cooldownHours) 小时", value: $options.cooldownHours, in: 0...168)
                TextField("队伍名称", text: $options.partyName)
                    .modifier(FluentFieldStyle())
                slot("行走位", selection: $options.walkingSlot)
                slot("瓦雷莎赶路", selection: Binding(get: { options.varesaSlot ?? 0 }, set: {
                    options.varesaSlot = $0 == 0 ? nil : $0
                }))
                slot("生存位", selection: $options.guardianSlot)
                Stepper("生存位战技间隔 \(options.guardianIntervalSeconds) 秒", value: $options.guardianIntervalSeconds, in: 0...120)
                Toggle("长按生存位战技", isOn: $options.guardianHold)
                Stepper("定时使用小道具 \(options.gadgetIntervalSeconds) 秒", value: $options.gadgetIntervalSeconds, in: 0...300)
                if options.useController == true {
                    Toggle("提瓦特低血量时停止并提示手动回血", isOn: $options.recoverAtStatue)
                } else {
                    Toggle("提瓦特低血量时前往七天神像", isOn: $options.recoverAtStatue)
                }
                slot("纳西妲", selection: $options.nahidaSlot)
                slot("莉奈娅", selection: $options.linneaSlot)
                slot("水元素采集", selection: $options.hydroSlot, automatic: true)
                slot("雷元素采集", selection: $options.electroSlot, automatic: true)
                slot("风元素采集", selection: $options.anemoSlot, automatic: true)
                slot("火元素采集", selection: $options.pyroSlot, automatic: true)
                slot("挖矿", selection: $options.miningSlot, automatic: true)
                slot("聚集材料", selection: $options.lootSlot)
                if options.useController == true {
                    Text("使用「键盘和鼠标」时，战斗点仅在可见敌人偏离画面中心时水平微调镜头，不改变寻路。路线和本机策略均为空时使用当前角色普攻 \(MapRouteController.defaultFight)。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                TextField("自动战斗策略", text: $options.fightStrategy, axis: .vertical)
                    .lineLimit(2...5)
                    .modifier(FluentFieldStyle(multiline: true, minimumHeight: 70))
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("完成") {
                    save()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(minWidth: 480, minHeight: 520, idealHeight: 660)
    }

    private func slot(_ title: String, selection: Binding<Int>, automatic: Bool = false) -> some View {
        Picker(title, selection: selection) {
            Text(automatic ? "自动识别" : "未指定").tag(0)
            ForEach(1...4, id: \.self) { Text("\($0) 号位").tag($0) }
        }
    }
}
