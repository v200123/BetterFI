import SwiftUI

/// 用模拟时钟和独立的测试进程检验对白间隔，不启动游戏、不发送输入。
@main
struct StoryAdvanceChecks {
    /// 测试进程的配置与已安装应用隔离，运行后恢复原值。
    @MainActor
    static func main() {
        let defaults = UserDefaults.standard
        let key = "AutoStorySettings"
        let previous = defaults.object(forKey: key)
        defer { defaults.set(previous, forKey: key) }
        defaults.set(["QuicklySkipConversationsEnabled": "false", "AfterChooseOptionSleepDelay": "500"], forKey: key)
        let settings = AutoStorySettings()
        precondition(settings.advanceIntervalMilliseconds == 200)
        settings.advanceIntervalMilliseconds = 725
        let restored = AutoStorySettings()
        precondition(restored.duration(.advanceInterval) == .milliseconds(725))
        precondition(!restored.enabled(.quick) && restored.duration(.optionDelay) == .milliseconds(500))
        // 旧配置默认一并暂停回复。单独恢复回复时不应改变快进状态或间隔。
        precondition(!restored.allowsDialogueReplies)
        let previousRevision = restored.dialogueRevision
        restored[.replyWithoutQuick] = "true"
        precondition(!restored.enabled(.quick) && restored.allowsDialogueReplies)
        precondition(AutoStorySettings().allowsDialogueReplies && restored.dialogueRevision != previousRevision)
        restored[.replyWithoutQuick] = "false"
        precondition(!restored.allowsDialogueReplies && restored.advanceIntervalMilliseconds == 725)
        settings.advanceIntervalMilliseconds = 1
        precondition(settings.advanceIntervalMilliseconds == 100)
        settings.advanceIntervalMilliseconds = 60_001
        precondition(settings.advanceIntervalMilliseconds == 60_000)
        settings[.advanceInterval] = "invalid"
        precondition(settings.advanceIntervalMilliseconds == 200)

        // 按键从按下时计时，取帧和按住时间不能让下次输入提前。
        let start = ContinuousClock.now
        for ms in [100, 150, 200, 275, 500, 725, 2000, 60_000] {
            var timing = StoryAdvanceTiming()
            let interval = Duration.milliseconds(ms)
            timing.beginCheck(at: start)
            precondition(timing.canAdvance(at: start, interval: interval))
            timing.didAdvance(at: start, interval: interval)
            precondition(timing.nextCheck == start + min(interval, .milliseconds(200)))
            let before = start + interval - .milliseconds(1)
            timing.beginCheck(at: before)
            precondition(!timing.canAdvance(at: before, interval: interval))
            precondition(timing.nextCheck == start + interval)
            precondition(timing.canAdvance(at: start + interval, interval: interval))
            precondition(timing.canAdvance(at: start + .milliseconds(150), interval: .milliseconds(100)))
        }

        // 用实际打包的触发设置检查插入位置，并在内存中布局控件。
        let page = WindowsViews.document("View/Pages/TriggerSettingsPage")!
        // 从公开的控件树查找自动剧情卡片，不依赖页面排列顺序。
        func storyCard(in element: XamlElement) -> XamlElement? {
            if element["ShowsStorySynopsis"] == "True" { return element }
            for child in element.children {
                if let match = storyCard(in: child) { return match }
            }
            return nil
        }
        let card = storyCard(in: page)!
        let rows = card.content.first(where: { $0.name == "StackPanel" })!.content
        let index = rows.firstIndex(where: { $0.name == "StoryAdvanceControl" })!
        precondition(index > 0 && rows.filter { $0.name == "StoryAdvanceControl" }.count == 1)
        precondition(rows[index - 1].children.contains {
            XamlElement.binding($0["IsChecked"]) == "Config.AutoSkipConfig.QuicklySkipConversationsEnabled"
        })
        precondition(rows[index - 1].children.contains { $0["Text"]?.contains("默认同时暂停") == true })
        for width: CGFloat in [420, 720] {
            settings[.quick] = "false"
            let view = NSHostingView(rootView: StoryAdvanceControl(settings: settings).frame(width: width))
            let size = view.fittingSize
            precondition(size.width == width && size.height >= 32 && size.height.isFinite)
            // 打开快进后不再显示单独的回复开关。
            settings[.quick] = "true"
            let active = NSHostingView(rootView: StoryAdvanceControl(settings: settings).frame(width: width))
            precondition(active.fittingSize.width == width && active.fittingSize.height < size.height)
        }
        print("对白间隔、快进和回复开关检查通过，包含 8 组时序、设置保存、范围校验及两种界面宽度。")
    }
}
