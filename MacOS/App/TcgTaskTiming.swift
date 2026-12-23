/// 七圣任务的单局上限与等待提示。动画或对方回合不要求本机发键。
enum TcgTaskTiming {
    /// 保留整局的时间和按键上限，单次等待时长不参与退出判断。
    static func canContinue(elapsed: Duration, presses: Int) -> Bool {
        elapsed < .seconds(1200) && presses < 360
    }

    /// 长时间没有输入时继续取帧，降低轮询频率并显示当前原因，不补发上一条指令。
    static func wait(reason: String, sinceInput: Duration) -> (message: String, interval: Duration) {
        if sinceInput >= .seconds(35) {
            return ("已超过 35 秒未发键，继续识别。\(reason)", .milliseconds(450))
        }
        return (reason, .milliseconds(160))
    }
}
