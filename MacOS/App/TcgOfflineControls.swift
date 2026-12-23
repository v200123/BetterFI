import Darwin
import SwiftUI
import UniformTypeIdentifiers

/// 独立任务仅负责启动和回收七圣进程，画面判断和按键由进程完成。
@MainActor
enum TcgDuelTask {
    /// 只允许选择随应用打包的策略，按编号顺序显示。
    static let scripts: [URL] = {
        guard let folder = Bundle.main.resourceURL?.appending(path: "Tcg/Strategies"),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                        options: .skipsHiddenFiles) else { return [] }
        return files.filter { $0.pathExtension == "txt" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }()

    /// 读取每行状态。调用方取消后仍等待进程退出，避免恢复实时触发时七圣仍在发送输入。
    static func run(strategy: URL?, confirm: String, layout: ControllerKeyboardLayout, supportCards: Bool,
                    recovery: TcgRecoverySession,
                    report: @escaping @MainActor (String) -> Void) async throws {
        guard let executable = Bundle.main.resourceURL?.appending(path: "TcgTask/BetterFI.TcgTask"),
              FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw PlayCoverGame.failure("未找到七圣召唤任务程序，请检查 BetterFI 安装包。")
        }
        let worker = Process()
        let input = Pipe()
        let output = Pipe()
        let command = input.fileHandleForWriting
        let messages = output.fileHandleForReading
        // 任务可能已因失焦退出，再按停止时不能让管道中断信号终止主程序。
        guard fcntl(command.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw PlayCoverGame.failure("无法配置七圣召唤任务的停止通道。")
        }
        worker.executableURL = executable
        // 传入开局时的开关值，不让独立进程从自己的偏好域读取。
        worker.arguments = TcgTaskArguments.workerArguments(script: strategy?.path ?? "-", confirm: confirm,
                                                           layout: layout, supportCards: supportCards)
        worker.standardInput = input
        worker.standardOutput = output
        worker.standardError = FileHandle.standardError
        try Task.checkCancellation()
        try worker.run()
        defer {
            recovery.finish()
            try? command.close()
            try? messages.close()
        }
        report("七圣召唤已启动，正在识别对局。")
        recovery.begin(send: { try command.write(contentsOf: $0) }, report: report)
        // 大图按块在后台读取，避免主界面逐字节处理 Base64。只有普通状态行可进入日志和错误提示。
        let reader = Task.detached(priority: .userInitiated) {
            await TcgRecoveryStream.read(messages, onRequest: { recovery.update($0) }, report: report)
        }
        let code = await withTaskCancellationHandler {
            await Task.detached(priority: .utility) {
                worker.waitUntilExit()
                return worker.terminationStatus
            }.value
        } onCancel: {
            // 先通知任务松开按键并退出，三秒内未响应再终止同一个进程。
            try? command.write(contentsOf: Data("stop\n".utf8))
            try? command.close()
            Task.detached {
                try? await Task.sleep(for: .seconds(3))
                if worker.isRunning { worker.terminate() }
            }
        }
        let last = await reader.value
        try Task.checkCancellation()
        if code != 0 { throw PlayCoverGame.failure(last ?? "七圣召唤任务异常退出。") }
        if last == nil { report("七圣召唤已结束。") }
    }
}

/// 自动对局与截图预览共用策略，手柄确认键沿用本次会话的设置。
struct TcgOfflineControls: View {
    /// 任务和状态归应用会话管理，离线图片及结果只保留在本视图。
    let model: GameProbeModel
    /// 组合框只有最后一项不指定卡组。
    private let generic = "通用（尝试普攻）"
    /// 当前策略也用于可选的离线分析。
    private var strategy: URL? { model.tcgStrategy }
    /// 自动打辅助牌独立保存，启动时直接传递开关的当前值。
    @AppStorage("TcgSupportCardsEnabled") private var supportCards = true
    /// 上次手动导入的图片，可在切换策略后重新判定。
    @State private var image: URL?
    /// 系统文件选择器是否打开。
    @State private var importing = false
    /// 同时只运行一个离线识别进程。
    @State private var busy = false
    /// 当前图片与策略对应的判定结果。
    @State private var report: TcgOfflineReport?
    /// 文件或进程错误显示在卡片中。
    @State private var errorText: String?

    /// 非手柄模式锁定对局配置，保留已选卡组和辅助牌偏好，截图分析仍可使用。
    private var duelSettingsLocked: Bool { !model.controllerMode.enabled || model.tcgRunning }

    /// 独立任务优先显示启动按钮，截图导入折叠收纳，不作为自动对局的前置步骤。
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("卡组策略")
                Spacer(minLength: 8)
                let titles = TcgDuelTask.scripts.map { $0.deletingPathExtension().lastPathComponent }
                FluentComboBox(title: "卡组策略", options: titles + [generic],
                               selection: strategy?.deletingPathExtension().lastPathComponent ?? generic,
                               style: FluentButtonStyle(width: 210)) { name in
                    guard !duelSettingsLocked, !busy else { return }
                    model.tcgStrategy = titles.firstIndex(of: name).map { TcgDuelTask.scripts[$0] }
                }
            }
            .disabled(busy || duelSettingsLocked)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("自动打辅助牌（试用）")
                    Text("仅支持简体中文。为技能预留骰子，只打出能明确识别且无需选择目标的部分支援牌和事件牌。")
                        .font(fluentFont(12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle(isOn: model.controllerMode.enabled ? $supportCards : .constant(false)) { EmptyView() }
                    .toggleStyle(FluentToggleStyle())
                    .accessibilityLabel("自动打辅助牌（试用）")
            }
            .disabled(duelSettingsLocked)
            if model.controllerMode.enabled {
                TcgRecoveryControl(session: model.tcgRecovery, running: model.tcgRunning,
                                   mcpReady: model.externalAccess.isRunning && model.externalAccess.settings.mcpEnabled &&
                                       model.externalAccess.settings.allowScreenshot && model.externalAccess.settings.allowControl)
                Text(strategy == nil
                     ? "通用模式尝试使用当前角色的普通攻击，保留当前的重投选择。"
                     : "请按策略顺序从左到右排列角色。对局中按策略重投骰子并使用角色技能。")
                    .font(fluentFont(12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("请先在原神中进入对局。手柄映射和确认键可在「设置 → 通用功能设置 → 手柄适配」中修改。启动后请在 10 秒内切回游戏，游戏失焦时自动停止。")
                    .font(fluentFont(12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button(model.tcgRunning ? "停止对局" : "启动自动对局") {
                    if model.tcgRunning { model.stopTcg() }
                    else { model.startTcg(supportCards: supportCards) }
                }
                .buttonStyle(FluentButtonStyle(appearance: model.tcgRunning ? .standard : .accent))
                .disabled(!model.tcgRunning && (!model.controllerMode.enabled || busy || model.musicStartBlockReason != nil))
                if model.controllerMode.enabled || model.tcgRunning {
                    let status = model.tcgRunning ? model.tcgStatus : model.musicStartBlockReason ?? model.tcgStatus
                    Text(status).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("当前仅可分析截图。").foregroundStyle(.secondary)
                }
            }
            Divider()
            DisclosureGroup("辅助功能 · 截图分析") { preview.padding(.top, 10) }
        }
        .font(fluentFont())
        .padding(16)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.png, .jpeg]) { result in
            switch result {
            case .success(let url):
                image = url
                analyze(url)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    errorText = "无法导入截图，请检查文件的读取权限。"
                }
            }
        }
        .onChange(of: strategy) {
            if let image { analyze(image) }
        }
    }

    /// 离线分析不会占用独立任务槽，也不会向游戏发送任何输入。
    private var preview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button(image == nil ? "导入截图" : "更换截图") { importing = true }
                    .buttonStyle(FluentButtonStyle())
                    .disabled(busy || model.tcgRunning)
                if busy {
                    ProgressView().controlSize(.small)
                    Text("正在判定…")
                } else {
                    Text(image?.lastPathComponent ?? "PNG 或 JPEG，需包含完整对局画面")
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
            }
            if let errorText {
                Text(errorText).fixedSize(horizontal: false, vertical: true)
            } else if let report {
                Divider()
                Text(report.title).font(fluentFont(15, .semibold))
                ForEach(report.details(usingStrategy: strategy != nil), id: \.self) { line in
                    Text(line).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("仅分析当前截图，不会控制游戏。")
                .font(fluentFont(12)).foregroundStyle(.secondary)
        }
    }

    /// 导入或切换策略时清空旧结论，在后台读完识别结果再刷新界面。
    private func analyze(_ url: URL) {
        guard !busy else { return }
        busy = true
        errorText = nil
        report = nil
        Task {
            defer { busy = false }
            do {
                report = try await TcgOfflineReport.read(image: url, strategy: strategy)
            } catch {
                errorText = "未能判定，请导入至少 800 × 450 像素的完整横屏 PNG 或 JPEG 截图。"
            }
        }
    }
}

/// 子进程仅返回当前截图的识别结果，坐标与置信度留给命令行查看。
private struct TcgOfflineReport: Decodable, Sendable {
    /// 单个骰子以素材名称标识元素。
    struct Die: Decodable, Sendable {
        /// 素材使用的小写英文元素名。
        let element: String
    }

    /// 白色四角标示手柄焦点，金色描边标示已选重投。两个状态互相独立。
    struct RollMarkers: Decodable, Sendable {
        /// 未发现手柄焦点时为空。
        let focusedDie: Int?
        /// 边框可确认已选重投的骰子。
        let selected: [Int]
        /// 与策略目标不同的序号。无策略或边框模糊时为空值。
        let toggle: [Int]?
    }

    /// 角色状态按画面位置显示，不推断角色名。
    struct Card: Decodable, Sendable {
        /// 从左至右的角色位。
        let index: Int
        /// 是否出战。
        let active: Bool
        /// 是否已被击倒。
        let defeated: Bool
        /// 是否冻结。
        let frozen: Bool
        /// 是否被水泡困住。
        let bubbled: Bool

        /// 没检测到状态图标时不推定角色可行动。
        var description: String {
            var tags: [String] = []
            if active { tags.append("出战") }
            if defeated { tags.append("已倒下") }
            if frozen { tags.append("冻结") }
            if bubbled { tags.append("水泡") }
            return "第 \(index) 位　" + (tags.isEmpty ? "未见状态标记" : tags.joined(separator: "、"))
        }
    }

    /// 仅供首回合参考的策略起手信息。
    struct Opening: Decodable, Sendable {
        /// 策略首发角色名。
        let firstCharacter: String
        /// 策略首发角色位。
        let firstCharacterIndex: Int
        /// 建议保留的骰子元素。
        let keepElements: [String]
    }

    /// 识别阶段或无法确定的原因。
    let phase: String
    /// 按画面顺序识别到的骰子。
    let dice: [Die]
    /// 本方可定位的角色卡。
    let cards: [Card]
    /// 未选择策略时为空。
    let opening: Opening?
    /// 仅完整投掷阶段返回序号，空数组表示均保留。
    let reroll: [Int]?
    /// 仅在识别到完整投骰布局时分析焦点和选择状态。
    let rollMarkers: RollMarkers?

    /// 只启动应用内的单次离线识别命令，在后台先读完管道再等待进程结束。
    static func read(image: URL, strategy: URL?) async throws -> Self {
        try await Task.detached(priority: .userInitiated) {
            guard image.isFileURL, let resources = Bundle.main.resourceURL else { throw CocoaError(.fileReadUnknown) }
            let scoped = image.startAccessingSecurityScopedResource()
            defer { if scoped { image.stopAccessingSecurityScopedResource() } }
            let worker = Process()
            worker.executableURL = resources.appending(path: "Recognition/BetterFI.Mac.Recognition")
            worker.arguments = ["--tcg-offline", resources.appending(path: "Tcg").path, strategy?.path ?? "-", image.path]
            let output = Pipe()
            worker.standardOutput = output
            worker.standardError = FileHandle.nullDevice
            try worker.run()
            let data = try output.fileHandleForReading.readToEnd()
            worker.waitUntilExit()
            guard worker.terminationStatus == 0, let data else { throw CocoaError(.fileReadCorruptFile) }
            return try JSONDecoder().decode(Self.self, from: data)
        }.value
    }

    /// 通用确定框和退出提示不能证明当前为换牌阶段或对局胜利。
    var title: String {
        switch phase {
        case "initialHand": "初始手牌"
        case "opponentFirst": "对方先手提示"
        case "rollStart": "即将投掷，等待骰子出现"
        case "artifactTarget": "选择圣遗物装备角色"
        case "characterSwitch": "确认切换出战角色"
        case "victory": "对局胜利"
        case "characterPick": "选择出战角色"
        case "roll": "投掷阶段"
        case "partialRoll": "未能确认完整的两排骰子"
        case "myAction": "我方行动阶段"
        case "opponentAction": "对方行动"
        case "endPhase": "回合结算"
        case "characterTakenOut": "需要重新选择出战角色"
        case "exitPrompt": "检测到退出挑战提示，无法判断胜负"
        case "elementalTuning": "元素调和"
        case "diceLack": "元素骰子不足"
        case "confirmOnly": "仅识别到确定按钮，无法判断阶段"
        case "conflict": "画面标记冲突，无法判断阶段"
        default: "未识别到明确的七圣对局阶段"
        }
    }

    /// 转换元素素材名，未知素材保留为问号。
    private static func elementName(_ value: String) -> String {
        ["omni": "万能", "cryo": "冰", "hydro": "水", "pyro": "火", "electro": "雷",
         "dendro": "草", "anemo": "风", "geo": "岩"][value] ?? "？"
    }

    /// 有完整的选择或投掷画面才给首轮建议，避免误用到阵亡换人或其他阶段。
    func details(usingStrategy: Bool) -> [String] {
        var lines: [String] = []
        if !dice.isEmpty {
            let names = dice.map { Self.elementName($0.element) }
            lines.append("识别到 \(dice.count) 枚骰子　" + names.joined(separator: "、"))
        }
        lines += cards.map(\.description)
        if phase == "roll", let rollMarkers {
            lines.append("骰子按上排到下排、每排从左到右编号。")
            if let focus = rollMarkers.focusedDie {
                lines.append("手柄焦点在第 \(focus) 枚。")
            }
            let selected = rollMarkers.selected.map(String.init).joined(separator: "、")
            lines.append(selected.isEmpty ? "未见明确的重投选中标记。" : "已选重投第 \(selected) 枚。")
        }
        guard usingStrategy, let opening else { return lines }
        if phase == "characterPick", cards.count == 3, !cards.contains(where: \.defeated) {
            lines.append("策略首发为第 \(opening.firstCharacterIndex) 位「\(opening.firstCharacter)」。尚未核对画面中的实际阵容。")
        } else if phase == "roll", dice.count == 8, let reroll {
            lines.append("按首回合策略，保留" + opening.keepElements.map(Self.elementName).joined(separator: "、") + "骰。")
            if reroll.isEmpty {
                lines.append("建议全部保留，无需重投。")
            } else {
                let positions = reroll.map(String.init).joined(separator: "、")
                lines.append("建议重投第 \(positions) 枚。")
            }
            if let toggle = rollMarkers?.toggle {
                let changes = toggle.map(String.init).joined(separator: "、")
                lines.append(changes.isEmpty ? "当前选择已符合策略。" : "还需切换第 \(changes) 枚的选中状态。")
            } else {
                lines.append("无法确认全部选中状态，暂不建议切换。")
            }
        }
        return lines
    }
}
