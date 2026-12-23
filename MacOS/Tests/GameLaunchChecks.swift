import Foundation

/// 与 App/PlayCoverGame.swift、App/GameLaunchSettings.swift 独立编译，不查询真实显示器或游戏进程。
@main
@MainActor
enum GameLaunchChecks {
    /// 验证模式、尺寸、屏幕选择和居中布局，不调用辅助功能接口。
    static func main() throws {
        // 模拟用户手选的应用包，只允许原神国服和国际服，不实际启动任何程序。
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for id in ["com.miHoYo.Yuanshen", "com.miHoYo.GenshinImpact", "example.unrelated"] {
            let app = root.appending(path: id + ".app")
            try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
            let info = try PropertyListEncoder().encode(["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"])
            try info.write(to: app.appending(path: "Contents/Info.plist"))
            precondition(PlayCoverGame.gameIdentifier(at: app) == (id == "example.unrelated" ? nil : id))
        }
        precondition(PlayCoverGame.gameIdentifier(at: root.appending(path: "missing.app")) == nil)

        typealias Launch = GameLaunchSettings
        let current = CGSize(width: 960, height: 540)
        for full in [false, true] {
            precondition(Launch.Mode.unchanged.wantsFullScreen(current: full) == full)
            precondition(Launch.Mode.fullScreen.wantsFullScreen(current: full))
            precondition(!Launch.Mode.windowed.wantsFullScreen(current: full))
        }
        precondition(Launch.Size.unchanged.points(width: 0, height: 0) == nil)
        precondition(Launch.Size.wide.points(width: 0, height: 0) == CGSize(width: 1280, height: 720))
        precondition(Launch.Size.custom.points(width: 960, height: 540) == current)
        precondition(Launch.Size.custom.points(width: 799, height: 450) == nil)
        precondition(Launch.Size.custom.points(width: 900, height: 1080) == nil)

        // 主屏留出菜单栏，第二块屏幕放在左上方，辅助功能坐标的两个轴均可能为负。
        let mainArea = Launch.accessibilityFrame(CGRect(x: 0, y: 0, width: 1280, height: 800), primaryTop: 830)
        let secondArea = Launch.accessibilityFrame(CGRect(x: -1440, y: 430, width: 1440, height: 900), primaryTop: 830)
        precondition(mainArea.origin == CGPoint(x: 0, y: 30))
        precondition(secondArea.origin == CGPoint(x: -1440, y: -500))
        let screens = [Launch.Display(id: "a", title: "主屏幕", area: mainArea),
                       Launch.Display(id: "b", title: "外接屏幕", area: secondArea)]
        let frame = CGRect(origin: CGPoint(x: -820, y: 10), size: current)
        precondition(Launch.display(for: frame, id: "", in: screens)?.id == "b")
        precondition(Launch.display(for: frame, id: "a", in: screens)?.id == "a")
        precondition(Launch.display(for: frame, id: "b", in: [screens[0]]) == nil)

        // 单纯移动保留原尺寸。指定超过可用区域的尺寸时，按比例缩小到当前屏幕。
        let moved = Launch.placement(current: current, requested: nil, in: secondArea)
        precondition(moved == CGRect(x: -1200, y: -320, width: 960, height: 540))
        let hd = Launch.Size.hd.points(width: 0, height: 0)
        let resized = Launch.placement(current: current, requested: hd, in: mainArea)
        precondition(resized == CGRect(x: 0, y: 70, width: 1280, height: 720))
        print("联动启动检查通过，已验证全屏状态、尺寸范围、跨屏选择、断开显示器及等比缩放。")
    }
}
