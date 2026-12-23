import AppKit

/// 用合成手柄画面跑实际的七圣回放命令和中文 OCR，不连接游戏、不发按键。
@main
struct TcgHandVisionChecks {
    /// 单个用例同时指定绘制内容和需要在识别结果中核对的牌名。
    private struct Sample {
        /// 原图高度，宽度固定为 16:9。
        let height: Int
        /// 标题区域绘制的文字。
        let title: String
        /// 对应识别器牌库的语义键，未知手牌为空。
        let key: String?
        /// 是否显示有效的打出操作。
        var play = true
        /// 是否按游戏内设置交换 A/B 键。
        var swapped = false
        /// 是否具备返回提示。
        var back = true
        /// 显示宽详情和左下「正在行动」，模拟展开手牌时恢复任务。
        var expanded = false
        /// 两次确认为同一手牌页后，只请求收牌一次。
        var expectReturn = false
    }

    /// 仅解码回放接口中的手牌证据与最终动作。
    private struct Response: Decodable {
        /// 识别器确认的牌名。
        struct Card: Decodable {
            /// 游戏文案的语义键。
            let key: String
        }
        /// 手柄手牌浮层的识别结果。
        struct Hand: Decodable {
            /// 焦点按 1080 高度归一化。
            let focus: Int?
            /// 未识别出白名单牌名时为空。
            let card: Card?
            /// 仅描述操作栏是否出现「打出手牌」。
            let canPlay: Bool
            /// 是否能从当前操作页返回。
            let canReturn: Bool
        }
        /// 对局状态机给出的操作。
        struct Answer: Decodable {
            /// 此测试直接从已展开的手牌进入，不得接管出牌。
            let key: String
            /// 由确认和返回提示的位置决定的物理面键。
            let expectedButton: String?
        }
        /// 开启辅助牌后回传的画面证据。
        let hand: Hand
        /// 当前帧的单步处理结果。
        let answer: Answer
    }

    /// 默认只测八帧。传入 --all 时覆盖完整辅助牌名单和附加反例。
    @MainActor static func main() {
        let arguments = CommandLine.arguments
        let all = arguments.count == 4 && arguments.last == "--all"
        guard arguments.count == 3 || all else {
            print("用法：TcgHandVisionChecks <BetterFI.Mac.Recognition> <Tcg> [--all]")
            exit(2)
        }
        do {
            if try !check(all: all) { exit(1) }
        } catch {
            print("七圣手牌测试失败，\(error.localizedDescription)")
            exit(1)
        }
    }

    /// 在临时目录生成样本，一次启动识别器完成全部用例，结束时删除合成画面。
    @MainActor private static func check(all: Bool) throws -> Bool {
        let worker = URL(fileURLWithPath: CommandLine.arguments[1])
        let language = worker.deletingLastPathComponent().appending(path: "GameTask/I18n/zh-Hans.json")
        let text = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: language))
        let names = all
            ? ["JadeChamber", "Liben", "Chang", "Timmie", "Vanarana", "Katherine", "LiuSu", "Seelie",
               "LiyueHarbor", "WangshuInn", "Cathedral", "Parametric", "Tian", "Paimon", "Strategize", "Companion"]
            : ["Strategize", "Liben"]
        let required = names + ["Acting", "Tuning", "Play", "Confirm", "Return", "Ok"]
        guard required.allSatisfy({ text["Tcg.Hand." + $0] != nil }) else {
            print("测试需要包含七圣手牌中文文案的识别器资源目录。")
            return false
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        // 支援牌、事件牌、未知牌和错误操作文案分别检查，交换后的 A/B 仍对应同一语义。
        var samples: [Sample] = []
        for height in [1080, 720] {
            let liben = "Tcg.Hand.Liben"
            for (index, name) in names.enumerated() {
                let key = "Tcg.Hand." + name
                samples.append(Sample(height: height, title: text[key]!, key: key, swapped: index.isMultiple(of: 2)))
            }
            samples.append(Sample(height: height, title: "未知牌", key: nil))
            samples.append(Sample(height: height, title: text[liben]!, key: liben, play: false))
            if all {
                samples.append(Sample(height: height, title: text[liben]! + "的故事", key: nil))
                samples.append(Sample(height: height, title: text[liben]!, key: nil, back: false))
            }
        }
        // 复用现有字形测试宽详情标题。只有三种操作和我方回合提示同时存在才可恢复。
        if all {
            let key = "Tcg.Hand.Strategize"
            for swapped in [false, true] {
                for index in 0..<3 {
                    samples.append(Sample(height: 1080, title: text[key]!, key: key, swapped: swapped,
                                          expanded: true, expectReturn: index == 1))
                }
            }
        }
        let images = try samples.enumerated().map { index, sample in
            let file = directory.appending(path: "\(index).png")
            try draw(sample, text: text).write(to: file)
            return file.path
        }
        let process = Process()
        process.executableURL = worker
        process.arguments = ["--tcg-duel-replay", CommandLine.arguments[2], "-", "--support"] + images
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let lines = data.split(separator: 10)
        guard process.terminationStatus == 0, lines.count == samples.count else {
            print("识别进程未返回全部手牌判定，共收到 \(lines.count) 帧。")
            return false
        }
        var errors = 0
        for (sample, line) in zip(samples, lines) {
            let result = try JSONDecoder().decode(Response.self, from: line)
            let hand = result.hand
            // 未知牌允许核对打出按钮，但必须没有可用牌名，且不得给出实际输入。
            let valid = abs((hand.focus ?? 0) - 940) <= 2 && hand.canReturn == sample.back
                && hand.canPlay == (sample.play && sample.back)
                && hand.card?.key == sample.key && result.answer.key == (sample.expectReturn ? "cancel" : "wait")
                && result.answer.expectedButton == (sample.expectReturn ? (sample.swapped ? "A" : "B") : nil)
            if !valid {
                errors += 1
                print("失败 \(sample.height)p \(sample.title)  焦点 \(hand.focus ?? 0)  牌名 \(hand.card?.key ?? "未知")"
                      + "  打出 \(hand.canPlay)  返回 \(hand.canReturn)  指令 \(result.answer.key)")
            }
        }
        print("手牌 OCR 共 \(samples.count) 帧，通过 \(samples.count - errors)，不符 \(errors)。")
        return errors == 0
    }

    /// 建立独立位图，按屏幕左上原点绘制纯色卡框、标题与手柄操作栏。
    @MainActor private static func draw(_ sample: Sample, text: [String: String]) throws -> Data {
        let height = sample.height
        let width = height * 16 / 9
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let cg = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { throw CocoaError(.fileWriteUnknown) }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        let scale = CGFloat(height) / 1080
        cg.translateBy(x: 0, y: CGFloat(height))
        cg.scaleBy(x: scale, y: -scale)
        cg.setFillColor(CGColor(red: 0.23, green: 0.33, blue: 0.38, alpha: 1))
        cg.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        cg.setFillColor(CGColor(gray: 0.17, alpha: 1))
        cg.fill(CGRect(x: 250, y: 112, width: 310, height: 390))
        cg.fill(CGRect(x: 1050, y: 960, width: 870, height: 120))

        // 牌宽和四角间距按手柄展开布局设置，选中项比相邻手牌抬高。
        for index in -2...2 {
            cg.setFillColor(CGColor(gray: 0.4, alpha: 1))
            cg.fill(CGRect(x: 858 + index * 182, y: index == 0 ? 752 : 782, width: 164, height: 278))
        }
        cg.setFillColor(CGColor(gray: 1, alpha: 1))
        for x in [846, 1016] {
            for y in [740, 1022] {
                cg.fill(CGRect(x: x, y: y == 740 ? y : y + 14, width: 18, height: 4))
                cg.fill(CGRect(x: x == 846 ? x : x + 14, y: y, width: 4, height: 18))
            }
        }
        /// 中文标题和操作提示使用真实字形。手柄键名字母在深灰色圆底上居中。
        func label(_ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, button: NSColor? = nil) {
            let font = button == nil ? NSFont(name: "PingFangSC-Semibold", size: size)! : NSFont.boldSystemFont(ofSize: size)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: button ?? NSColor.white]
            let bounds = (value as NSString).size(withAttributes: attributes)
            (value as NSString).draw(at: CGPoint(x: x - (button == nil ? 0 : bounds.width / 2), y: y - bounds.height / 2),
                                     withAttributes: attributes)
        }
        if sample.expanded {
            label(sample.title, 401, 172, 36)
            label(text["Tcg.Hand.Acting"]!, 178, 1025, 20)
        } else {
            label(sample.title, 264, 146, 34)
        }
        /// 配色与 Xbox 的黄、绿、红三种面键对应，调和与出牌不能混用。
        func button(_ key: String, _ x: CGFloat, _ action: String) {
            let hue: CGFloat = key == "Y" ? 0.125 : key == "A" ? 0.30 : 0.025
            let color = NSColor(deviceHue: hue, saturation: 0.75, brightness: 1, alpha: 1)
            cg.setFillColor(CGColor(gray: 0.21, alpha: 1))
            cg.fillEllipse(in: CGRect(x: x - 19, y: 991, width: 38, height: 38))
            label(key, x, 1010, 25, button: color)
            label(text["Tcg.Hand." + action]!, x + 27, 1010, 25)
        }
        button("Y", 1320, "Tuning")
        button(sample.swapped ? "B" : "A", 1530, sample.play ? "Play" : "Confirm")
        button(sample.swapped ? "A" : "B", 1740, sample.back ? "Return" : "Ok")
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return png
    }
}
