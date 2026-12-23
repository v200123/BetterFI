using System.Buffers.Binary;
using System.Text.Json;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>在同一工作进程内复用剧情模板，按触发状态只检查需要的画面区域。</summary>
internal sealed partial class AutoStoryVision(string directory) : IDisposable
{
    /// <summary>当前进程所用的窗口缩放比例和已缩放的模板。</summary>
    private readonly Dictionary<(string Name, double Scale, bool Color, bool Mask), (Mat Image, Mat? Mask)> _templates = new();

    /// <summary>接收调用方按需打包的 BGRA 游戏帧。</summary>
    public static int Run(string directory)
    {
        Cv2.SetNumThreads(2);
        using var vision = new AutoStoryVision(directory);
        using var input = Console.OpenStandardInput();
        var header = new byte[12];
        var pixels = Array.Empty<byte>();
        var json = new JsonSerializerOptions(JsonSerializerDefaults.Web);

        while (input.ReadByte() is var first && first >= 0)
        {
            header[0] = (byte)first;
            input.ReadExactly(header.AsSpan(1));
            var width = BinaryPrimitives.ReadInt32LittleEndian(header);
            var height = BinaryPrimitives.ReadInt32LittleEndian(header.AsSpan(4));
            if (width is < 320 or > 3888 || height is < 240 or > 1080)
                throw new ArgumentException("自动剧情画面尺寸无效。");

            var length = checked(width * height * 4);
            if (pixels.Length != length)
                pixels = new byte[length];
            input.ReadExactly(pixels);

            using var bgra = Mat.FromPixelData(height, width, MatType.CV_8UC4, pixels);
            var result = vision.Recognize(bgra, (Checks)header[8], (char)header[9]);
            Console.WriteLine(JsonSerializer.Serialize(result, json));
        }

        return 0;
    }

    /// <summary>验证 16:10 窗口的缩放回退、邀约掩码和空画面保护。</summary>
    public static void SelfTest(string directory)
    {
        using var vision = new AutoStoryVision(directory);
        using var frame = new Mat(1080, 1728, MatType.CV_8UC4, new Scalar(62, 56, 53, 255));
        var empty = vision.Recognize(frame, Checks.Hangout, 'F');
        if (empty.Talk || empty.Black || empty.Hangout.Count > 0)
            throw new InvalidOperationException("自动剧情误识别空画面。");

        Place("disabled_ui", 100, 46);
        Place("icon_option", 1100, 520);
        Place("icon_option", 1100, 580);
        Cv2.Rectangle(frame, new Rect(1145, 575, 105, 10), new Scalar(51, 198, 247, 255), -1);
        var dialogue = vision.Recognize(frame, Checks.Hangout, 'F');
        if (!dialogue.Talk || dialogue.Options.Count != 2 || dialogue.Options.Count(option => option.Orange) != 1 ||
            dialogue.Hangout.Count != 0)
            throw new InvalidOperationException("自动剧情未识别 16:10 窗口的两个对话选项。");

        frame.SetTo(new Scalar(62, 56, 53, 255));
        Place("disabled_ui", 100, 46);
        Place("icon_option", 1100, 520);
        Place("icon_daily_reward", 1100, 565);
        Place("icon_explore", 1100, 632);
        var dailyLabel = new Rect(1150, 583, 90, 10);
        var expeditionLabel = new Rect(1150, 647, 90, 10);
        var inactive = new Scalar(235, 235, 235, 255);
        var active = new Scalar(51, 198, 247, 255);
        Cv2.Rectangle(frame, dailyLabel, inactive, -1);
        Cv2.Rectangle(frame, expeditionLabel, inactive, -1);
        var services = vision.Recognize(frame, 0, 'F').Options.OrderBy(option => option.Y).ToArray();
        if (services.Length != 3 || services[0].Service != null || services[1].Service != "daily" ||
            services[2].Service != "expedition" || services[1].Orange || services[2].Orange)
            throw new InvalidOperationException("凯瑟琳服务图标未与普通对话选项区分，或将白字误判为高亮。");

        Cv2.Rectangle(frame, dailyLabel, active, -1);
        var available = vision.Recognize(frame, 0, 'F').Options.SingleOrDefault(option => option.Service == "daily" && option.Orange);
        if (available is null)
            throw new InvalidOperationException("凯瑟琳委托的橙色高亮未识别。");

        Cv2.Rectangle(frame, dailyLabel, inactive, -1);
        Cv2.Rectangle(frame, expeditionLabel, active, -1);
        var highlighted = vision.Recognize(frame, 0, 'F').Options.Where(option => option.Orange).ToArray();
        if (highlighted.Length != 1 || highlighted[0].Service != "expedition")
            throw new InvalidOperationException("凯瑟琳派遣应独立于白字委托识别高亮。");

        frame.SetTo(new Scalar(62, 56, 53, 255));
        Place("disabled_ui", 100, 46);
        Place("icon_option", 1320, 560);
        Place("hangout_unselected", 650, 540);
        Place("hangout_selected", 1100, 460);
        var hangout = vision.Recognize(frame, Checks.Hangout, 'F');
        if (hangout.Options.Count == 0 || hangout.Hangout.Count != 2 || hangout.Hangout.Count(option => option.Selected) != 1)
            throw new InvalidOperationException("普通选项候选不应屏蔽自动邀约分支识别。");

        // 手柄模式的图标位于底部。单独出现菱形或眼睛时都不能触发。
        frame.SetTo(new Scalar(62, 56, 53, 255));
        Place("controller_advance", 844, 1000);
        Place("controller_hide", 270, 1000);
        if (vision.Recognize(frame, 0, 'F').Talk)
            throw new InvalidOperationException("手柄剧情必须同时识别隐藏界面和播放记录。");

        Place("controller_history", 113, 1000);
        var controller = vision.Recognize(frame, 0, 'F');
        if (!controller.Talk || !controller.ControllerTalk || !controller.ControllerAdvance || controller.Interaction)
            throw new InvalidOperationException("未识别手柄模式的对白与推进提示。");

        Cv2.Rectangle(frame, new Rect(844, 1000, 40, 44), new Scalar(62, 56, 53, 255), -1);
        // 左下角的操作栏足以确认普通对白，底部中央即使没有菱形也应允许推进。
        var toolbarOnly = vision.Recognize(frame, 0, 'F');
        if (!toolbarOnly.ControllerTalk || !toolbarOnly.ControllerAdvance || toolbarOnly.Options.Count != 0)
            throw new InvalidOperationException("手柄对白不能依赖句末菱形。");

        // 任务图标和服务回复都属于待选项，即使同时显示菱形，也不应退回普通对白的快速确认。
        Place("controller_advance", 844, 1000);
        Place("icon_exclamation", 1110, 520);
        var mission = vision.Recognize(frame, 0, 'F');
        if (mission.Exclamation is null || mission.ControllerAdvance)
            throw new InvalidOperationException("手柄任务选项必须优先于对白推进。");
        Cv2.Rectangle(frame, new Rect(1050, 470, 220, 200), new Scalar(62, 56, 53, 255), -1);
        Place("icon_daily_reward", 1100, 565);
        var service = vision.Recognize(frame, 0, 'F');
        if (service.Options.All(row => row.Service != "daily") || service.ControllerAdvance)
            throw new InvalidOperationException("手柄服务选项不得触发普通推进。");
        Cv2.Rectangle(frame, new Rect(1050, 470, 220, 200), new Scalar(62, 56, 53, 255), -1);

        Place("icon_option", 1110, 530);
        Place("icon_option", 1110, 590);
        Cv2.FillConvexPoly(frame, [new(1070, 584), new(1081, 595), new(1070, 606)],
            new Scalar(250, 250, 250, 255));
        var controllerReplies = vision.Recognize(frame, 0, 'F');
        if (controllerReplies.Options.Count != 2 || controllerReplies.ControllerAdvance ||
            controllerReplies.ControllerFocusY != controllerReplies.Options.Max(row => row.Y + row.Height / 2))
            throw new InvalidOperationException("手柄回复未定位到当前焦点。");

        // 焦点箭头缺失时检测白色边框，两个不同的焦点或只有一条亮边时都不能擅自确认。
        var outline = new Scalar(245, 245, 245, 255);
        Cv2.Rectangle(frame, new Rect(1090, 509, 390, 53), outline, 2);
        if (vision.Recognize(frame, 0, 'F').ControllerFocusY is not null)
            throw new InvalidOperationException("手柄回复出现冲突焦点时应等待。");
        Cv2.Rectangle(frame, new Rect(1055, 575, 30, 38), new Scalar(62, 56, 53, 255), -1);
        var outlined = vision.Recognize(frame, 0, 'F');
        if (outlined.ControllerFocusY != 535 || outlined.Options.Count != 2)
            throw new InvalidOperationException("手柄回复未识别第一条的高亮边框。");
        Cv2.Rectangle(frame, new Rect(1080, 557, 420, 8), new Scalar(62, 56, 53, 255), -1);
        if (vision.Recognize(frame, 0, 'F').ControllerFocusY is not null)
            throw new InvalidOperationException("手柄回复误将单条分隔线当作焦点。");

        // 缩小三点气泡时，同一条回复仍应只有一个 OCR 区域。
        Cv2.Rectangle(frame, new Rect(1010, 440, 600, 260), new Scalar(62, 56, 53, 255), -1);
        Cv2.Circle(frame, new Point(1160, 600), 16, Scalar.All(255), -1);
        if (vision.Recognize(frame, 0, 'F').Options.Count != 0)
            throw new InvalidOperationException("无三点的浅色轮廓不能视为回复。");
        using var dots = Cv2.ImRead(Path.Combine(directory, "icon_option.png"), ImreadModes.Color);
        using var smallDots = dots.Resize(default, 0.8, 0.8, InterpolationFlags.Area);
        using var patch = new Mat(frame, new Rect(1149, 596, smallDots.Width, smallDots.Height));
        Cv2.CvtColor(smallDots, patch, ColorConversionCodes.BGR2BGRA);
        var scaled = vision.Recognize(frame, 0, 'F');
        if (scaled.Options.Count != 1 || scaled.ControllerAdvance || scaled.ControllerFocusY is not null)
            throw new InvalidOperationException("手柄缩小气泡应识别成一条未标记焦点的回复。");

        // 姓名和字幕中的「德」「要」都有三个相邻空隙。模拟带上下笔画的字，不能挤掉同屏的真实缩放回复。
        var ink = new Scalar(250, 250, 250, 255);
        foreach (var (x, y, small) in new[] { (920, 757, true), (1350, 846, false) })
        {
            Cv2.Rectangle(frame, new Rect(x, y, 32, 3), ink, -1);
            Cv2.Rectangle(frame, new Rect(x + 10, y, 4, 22), ink, -1);
            Cv2.Rectangle(frame, new Rect(x + 19, y, 4, 22), ink, -1);
            Cv2.Rectangle(frame, new Rect(x, y + 19, 32, 3), ink, -1);
            // 第一个字用缩放模板模拟，第二个字覆盖小窗口下直接命中标准模板的情形。
            if (small)
            {
                using var strokes = new Mat(frame, new Rect(x + 5, y + 6, smallDots.Width, smallDots.Height));
                patch.CopyTo(strokes);
            }
            else
                Place("icon_option", x + 2, y + 6);
        }
        Cv2.FillConvexPoly(frame, [new(1100, 589), new(1111, 600), new(1100, 611)], ink);
        var mixed = vision.Recognize(frame, 0, 'F');
        if (mixed.Options.Count != 1 || mixed.ControllerFocusY != 600)
            throw new InvalidOperationException("姓名或字幕中的笔画干扰了手柄回复数量或焦点。");
        Cv2.Rectangle(frame, new Rect(1080, 570, 120, 60), new Scalar(62, 56, 53, 255), -1);
        Cv2.Rectangle(frame, new Rect(844, 1000, 40, 44), new Scalar(62, 56, 53, 255), -1);
        var subtitle = vision.Recognize(frame, 0, 'F');
        if (subtitle.Options.Count != 0 || !subtitle.ControllerAdvance)
            throw new InvalidOperationException("普通对白中的相邻笔画不能挡住手柄推进。");

        // 同高的左右邀约不能只比纵坐标。左方对勾代表历史，右方三角才是当前焦点。
        var background = new Scalar(62, 56, 53, 255);
        frame.SetTo(background);
        Place("controller_hide", 270, 1000);
        Place("controller_history", 113, 1000);
        Place("hangout_selected", 575, 432);
        Place("hangout_unselected", 1100, 430);
        Place("hangout_unselected", 1100, 583);
        var unfocused = vision.Recognize(frame, Checks.Hangout, 'F');
        if (unfocused.Hangout.Count != 3 || unfocused.ControllerAdvance || unfocused.ControllerHangoutFocus is not null)
            throw new InvalidOperationException("手柄邀约未识别三条分支，或误将历史勾选作为焦点。");
        Cv2.FillConvexPoly(frame, [new(1070, 442), new(1080, 452), new(1070, 462)], Scalar.All(255));
        var right = vision.Recognize(frame, Checks.Hangout, 'F');
        if (right.ControllerHangoutFocus is not { X: > 1000, Y: < 500, Selected: false })
            throw new InvalidOperationException("手柄邀约未识别右上方焦点。");
        Cv2.FillConvexPoly(frame, [new(650, 442), new(640, 452), new(650, 462)], Scalar.All(255));
        if (vision.Recognize(frame, Checks.Hangout, 'F').ControllerHangoutFocus != null)
            throw new InvalidOperationException("邀约左右出现冲突焦点时应等待。");
        Cv2.Rectangle(frame, new Rect(1060, 430, 35, 40), background, -1);
        if (vision.Recognize(frame, Checks.Hangout, 'F').ControllerHangoutFocus is not { Selected: true })
            throw new InvalidOperationException("手柄邀约未识别朝左的焦点箭头。");
        Cv2.Rectangle(frame, new Rect(632, 430, 30, 40), background, -1);
        Cv2.Rectangle(frame, new Rect(1152, 585, 200, 36), new Scalar(214, 181, 110, 255), -1);
        if (vision.Recognize(frame, Checks.Hangout, 'F').ControllerHangoutFocus is not { Y: > 550 })
            throw new InvalidOperationException("手柄邀约未识别右下分支的高亮光带。");

        // 亮底会吞掉气泡轮廓。复用原版图标并检查历史勾选、当前焦点和空背景。
        foreach (var shade in new[] { 210, 235, 250, 255 })
        {
            frame.SetTo(Scalar.All(shade));
            Place("controller_hide", 270, 1000);
            Place("controller_history", 113, 1000);
            if (vision.Recognize(frame, Checks.Hangout, 'F').Hangout.Count != 0)
                throw new InvalidOperationException("亮色空背景误识别出邀约分支。");
            Place("hangout_selected", 575, 432);
            Place("hangout_unselected", 1100, 430);
            Place("hangout_unselected", 1100, 583);
            Cv2.FillConvexPoly(frame, [new(1070, 442), new(1080, 452), new(1070, 462)], Scalar.All(255));
            var bright = vision.Recognize(frame, Checks.Hangout, 'F');
            if (bright.Hangout.Count != 3 || bright.Hangout.Count(row => row.Selected) != 1 ||
                (shade < 255 ? bright.ControllerHangoutFocus is not { X: > 1000, Y: < 500, Selected: false }
                             : bright.ControllerHangoutFocus is not null))
                throw new InvalidOperationException($"手柄邀约在灰度 {shade} 时误判分支或焦点。");
        }

        // 黑底居中独白没有左下角操作栏。逐个补全标志，确保文字、按键或菱形缺失时都不会猜测推进。
        frame.SetTo(Scalar.All(0));
        Cv2.PutText(frame, "Story", new Point(775, 442), HersheyFonts.HersheySimplex, 2, Scalar.All(255), 4);
        Place("controller_advance", 844, 985);
        // 给灰度模板中的下三角补上金色，仅用于验证颜色门槛。
        Cv2.FillConvexPoly(frame, [new(856, 1015), new(871, 1015), new(864, 1021)], new Scalar(10, 185, 252, 255));
        if (vision.Recognize(frame, 0, 'F').ControllerTalk)
            throw new InvalidOperationException("缺少继续提示时不能只凭黑屏和菱形判断手柄叙事。");
        Cv2.Circle(frame, new Point(1540, 1007), 27, Scalar.All(65), -1);
        Cv2.PutText(frame, "A", new Point(1531, 1017), HersheyFonts.HersheySimplex, 1, new Scalar(72, 200, 160, 255), 2);
        if (vision.Recognize(frame, 0, 'F').ControllerTalk)
            throw new InvalidOperationException("仅有手柄圆标时仍须等待操作文字。");
        Cv2.PutText(frame, "Continue", new Point(1582, 1015), HersheyFonts.HersheySimplex, 0.8, Scalar.All(255), 2);
        var narration = vision.Recognize(frame, Checks.Hangout, 'F');
        if (!narration.Black || !narration.ControllerTalk || narration.ControllerContinue is not { X: > 1560 }
            || narration.ControllerAdvance || narration.Options.Count != 0)
            throw new InvalidOperationException("黑底叙事应只提供操作文字框，由系统 OCR 确认继续提示。");
        Cv2.Rectangle(frame, new Rect(700, 320, 300, 170), Scalar.All(0), -1);
        if (vision.Recognize(frame, 0, 'F').ControllerTalk)
            throw new InvalidOperationException("黑底加载画面缺少正文时不应确认。");

        Console.WriteLine("自动剧情缩放、凯瑟琳选项、邀约、手柄操作栏推进与选项保护、黑底叙事与双列邀约焦点检查通过。");
        return;

        // 在任一布局中放置一枚随应用打包的界面模板。
        void Place(string name, int x, int y)
        {
            using var icon = Cv2.ImRead(Path.Combine(directory, name + ".png"), ImreadModes.Color);
            using var destination = new Mat(frame, new Rect(x, y, icon.Width, icon.Height));
            Cv2.CvtColor(icon, destination, ColorConversionCodes.BGR2BGRA);
        }
    }

    /// <summary>由自动剧情状态机启用相应的单帧识别分支。</summary>
    [Flags]
    private enum Checks : byte
    {
        /// <summary>剧情结束后检查道具、角色和普通弹页。</summary>
        Popups = 1,
        /// <summary>检查物品提交表单和可选输入框。</summary>
        Goods = 2,
        /// <summary>检查邀约分支图标和已读跳过按钮。</summary>
        Hangout = 4,
        /// <summary>检查每日委托奖励和领取确认。</summary>
        Daily = 8,
        /// <summary>检查派遣页的全部领取按钮。</summary>
        Expedition = 16,
        /// <summary>检查放入物品的黑色确认按钮。</summary>
        GoodsConfirm = 32,
        /// <summary>检查领奖弹页的再次派遣按钮。</summary>
        ExpeditionRepeat = 64,
        /// <summary>检查交付表单的白色确认按钮。</summary>
        GoodsDeliver = 128
    }

    /// <summary>所有位置以缩放后的截图像素表示。</summary>
    /// <param name="X">左边界。</param>
    /// <param name="Y">上边界。</param>
    /// <param name="Width">区域宽度。</param>
    /// <param name="Height">区域高度。</param>
    /// <param name="Selected">邀约选项是否已选择过。</param>
    /// <param name="Orange">对话选项是否含橙色像素。</param>
    /// <param name="Service">由凯瑟琳图标识别出的服务类型。</param>
    private sealed record Box(int X, int Y, int Width, int Height, bool Selected = false, bool Orange = false, string? Service = null)
    {
        /// <summary>将 OpenCV 识别矩形转换为管道响应。</summary>
        public static Box From(Rect rect, bool selected = false, bool orange = false, string? service = null) =>
            new(rect.X, rect.Y, rect.Width, rect.Height, selected, orange, service);
    }

    /// <summary>一帧的识别结果。界面和动作的先后顺序由 Swift 运行时决定。</summary>
    private sealed class Result
    {
        /// <summary>检测到对话界面。</summary>
        public bool Talk { get; set; }
        /// <summary>识别到手柄布局的剧情操作提示。</summary>
        public bool ControllerTalk { get; set; }
        /// <summary>普通手柄对白的操作栏已出现且没有待选项，允许由状态机按配置推进。</summary>
        public bool ControllerAdvance { get; set; }
        /// <summary>黑底叙事右下角的操作文字区域，交给 Vision 复核「继续」后才允许推进。</summary>
        public Box? ControllerContinue { get; set; }
        /// <summary>回复列表中手柄焦点的纵坐标。</summary>
        public int? ControllerFocusY { get; set; }
        /// <summary>手柄当前高亮的邀约图标。左右选项可能同高，历史绿勾不能代表当前焦点。</summary>
        public Box? ControllerHangoutFocus { get; set; }
        /// <summary>手柄邀约的好感度栏已出现，允许核对右下角跳过文字。</summary>
        public bool ControllerHangoutHearts { get; set; }
        /// <summary>检测到可以推进的部分黑屏。</summary>
        public bool Black { get; set; }
        /// <summary>检测到对话交互键。</summary>
        public bool Interaction { get; set; }
        /// <summary>检测到大地图界面。</summary>
        public bool Map { get; set; }
        /// <summary>检测到游戏主界面。</summary>
        public bool Main { get; set; }
        /// <summary>检测到提交物品表单。</summary>
        public bool GoodsScreen { get; set; }
        /// <summary>检测到每日委托原石奖励。</summary>
        public bool Reward { get; set; }
        /// <summary>检测到允许关闭的普通弹页。</summary>
        public bool ClosePage { get; set; }
        /// <summary>检测到初见角色介绍。</summary>
        public bool CharacterPopup { get; set; }
        /// <summary>道具弹页的底部三角。</summary>
        public Box? Triangle { get; set; }
        /// <summary>任务优先选项的感叹号位置。</summary>
        public Box? Exclamation { get; set; }
        /// <summary>邀约已读跳过图标的位置。</summary>
        public Box? Skip { get; set; }
        /// <summary>当前阶段对应的确认按钮。</summary>
        public Box? Confirm { get; set; }
        /// <summary>领取全部探索派遣奖励的按钮。</summary>
        public Box? Collect { get; set; }
        /// <summary>再次派遣按钮。</summary>
        public Box? Repeat { get; set; }
        /// <summary>普通选项及其 OCR 范围。</summary>
        public List<Box> Options { get; } = [];
        /// <summary>邀约选项及其已选状态。</summary>
        public List<Box> Hangout { get; } = [];
        /// <summary>待依次填写的提交物品区域。</summary>
        public List<Box> Goods { get; } = [];
    }

    /// <summary>优先检查小范围界面标识，在对话、弹页或连续操作中再扩展识别范围。</summary>
    private Result Recognize(Mat frame, Checks checks, char key)
    {
        using var gray = frame.CvtColor(ColorConversionCodes.BGRA2GRAY);
        Mat? color = null;
        var w = frame.Width;
        var h = frame.Height;
        var scale = Math.Min(w / 1920d, 1);
        var alternate = Math.Min(1, h / 1080d);
        var bounds = new Rect(0, 0, w, h);
        var result = new Result();
        var layoutScale = scale;

        try
        {
            var talkArea = new Rect(0, 0, w / 3, h / 8);
            var dialog = Match("disabled_ui", talkArea, 0.8, scale);
            if (Math.Abs(alternate / scale - 1) > 0.035)
            {
                var other = Match("disabled_ui", talkArea, 0.8, alternate);
                if (other.Count > 0 && (dialog.Count == 0 || other[0].Score > dialog[0].Score + 0.01))
                {
                    dialog = other;
                    layoutScale = alternate;
                }
            }
            result.Talk = dialog.Count > 0 || Find("stop_auto", new Rect(0, 0, w / 5, h / 8), threshold: 0.86) is not null;
            if (!result.Talk && HasControllerDialogueControls())
            {
                result.Talk = true;
                result.ControllerTalk = true;
                layoutScale = alternate;
            }
            if ((checks & (Checks.Daily | Checks.GoodsConfirm | Checks.GoodsDeliver)) != 0)
            {
                var center = new Rect(w / 5, h / 4, w * 3 / 5, h * 3 / 4);
                var name = checks.HasFlag(Checks.GoodsDeliver) ? "btn_white_confirm" : "btn_black_confirm";
                result.Confirm = ToBox(Find(name, center, rgb: true, threshold: 0.85));
                result.Reward = checks.HasFlag(Checks.Daily) && Find("primogem", new Rect(w / 4, h / 3, w / 2, h / 3)) is not null;
            }

            if (checks.HasFlag(Checks.Expedition))
                result.Collect = ToBox(Find("collect", new Rect(0, h * 2 / 3, w / 3, h / 3)));
            if (checks.HasFlag(Checks.ExpeditionRepeat))
                result.Repeat = ToBox(Find("re", new Rect(w / 2, h * 3 / 4, w / 3, h / 4)));
            if (result.Talk)
            {
                // 手柄底部有独立的操作栏，不把确认键和播放提示当作回复气泡。
                var choiceArea = result.ControllerTalk
                    ? new Rect(w / 2, h / 12, w * 36 / 100, h * 3 / 4)
                    : new Rect(w / 2, h / 12, w / 3, h - h / 12);
                result.Exclamation = ToBox(Find("icon_exclamation", choiceArea, atScale: layoutScale));
                ReadOptions(choiceArea);

                if (result.ControllerTalk)
                {
                    // 保留邀约和普通气泡的边界。关闭自动邀约时也不能把已识别的分支当成普通回复确认。
                    result.ControllerHangoutHearts = HasHangoutHearts(gray, layoutScale);
                    if (checks.HasFlag(Checks.Hangout) || result.ControllerHangoutHearts)
                        ReadControllerHangout(gray, GetColor(), result, layoutScale);
                    if (result.Hangout.Count == 0)
                        result.ControllerFocusY = FindControllerReplyFocus();

                    // 普通对白按操作栏判断。确认键也会提交选项，先排除所有回复与分支，再交给状态机处理延迟和语音。
                    result.ControllerAdvance = result.Options.Count == 0 && result.Exclamation is null && result.Hangout.Count == 0;
                    return result;
                }
                if (checks.HasFlag(Checks.Hangout))
                    ReadHangout();
                if (result.Options.Count == 0 && result.Exclamation is null)
                {
                    var interaction = new Rect(w / 2 + (int)(100 * layoutScale), h / 4, (int)(275 * layoutScale), h * 3 / 5);
                    result.Interaction = Find(key is 'E' or 'G' ? key.ToString() : "F", interaction, atScale: layoutScale) is not null;
                }
                return result;
            }

            if (checks.HasFlag(Checks.Hangout))
                result.Skip = ToBox(Find("hangout_skip", new Rect(0, 0, w / 5, h / 8), threshold: 0.86));

            if ((checks & (Checks.Goods | Checks.GoodsDeliver)) != 0)
            {
                result.GoodsScreen = Find("submit_icon_exclamation", new Rect(0, 0, w, h / 4), threshold: 0.85) is not null;
                if (result.GoodsScreen && checks.HasFlag(Checks.Goods))
                    result.Goods.AddRange(FindGoods(GetColor(), scale));
            }

            if ((checks & (Checks.Popups | Checks.Expedition | Checks.ExpeditionRepeat)) != 0)
                result.Main = Find("paimon_menu", talkArea) is not null;
            if (checks.HasFlag(Checks.Popups))
            {
                result.Map = Find("MapScaleButton", ScaleRect(22, 425, 64, 225), masked: true) is not null
                    || Find("MapSettingsButton", new Rect(0, h * 9 / 10, w / 10, h / 10)) is not null;
                if (!result.Map && !result.Main)
                {
                    result.Triangle = FindTriangle(GetColor(), scale);
                    result.CharacterPopup = result.Triangle is null && IsCharacterPopup(GetColor());
                    result.ClosePage = Find("page_close", new Rect(w * 7 / 8, 0, w / 8, h / 8)) is not null
                        && Find("guiding_notes", talkArea) is null && Find("chat_history", talkArea) is null
                        && Find("valiant_chronicles", talkArea) is null;
                }
            }

            // 降采样统计黑屏比例，避免在每个待机周期遍历整幅画面。
            using var middle = new Mat(gray, new Rect(0, h / 3, w, h / 3));
            using var sampled = new Mat();
            Cv2.Resize(middle, sampled, new Size(160, 32), interpolation: InterpolationFlags.Nearest);
            var black = 1 - Cv2.CountNonZero(sampled) / (double)(sampled.Width * sampled.Height);
            result.Black = !result.Map && black is >= 0.5 and < 0.98999;

            // 黑底独白没有左下角的播放记录和隐藏图标。独立复核文字、菱形和按键，不放宽普通黑屏点击条件。
            if (!result.Talk && !result.Map && !result.Main && !result.GoodsScreen && !result.ClosePage
                && !result.CharacterPopup && result.Triangle is null && result.Confirm is null && black >= 0.85
                && FindNarrationPrompt() is { } prompt)
            {
                result.ControllerContinue = Box.From(prompt);
                result.ControllerTalk = true;
                result.Black = true;
                // 不在此设置 ControllerAdvance，避免仅凭画面形状发送确认键。
            }
            return result;
        }
        finally
        {
            color?.Dispose();
        }

        // 按原版 1080P 坐标定义小搜索区，仅在需要比较颜色时转换整帧。
        Rect ScaleRect(int x, int y, int width, int height) =>
            new((int)(x * scale), (int)(y * scale), (int)(width * scale), (int)(height * scale));
        Mat GetColor() => color ??= frame.CvtColor(ColorConversionCodes.BGRA2BGR);
        Box? ToBox(Rect? rect) => rect is { } found ? Box.From(found) : null;

        // 单目标和多目标共用缓存，得到一个结果后屏蔽重叠位置。
        Rect? Find(string name, Rect roi, bool rgb = false, bool masked = false, double threshold = 0.8, double? atScale = null) =>
            Match(name, roi, threshold, atScale ?? layoutScale, rgb, masked)
                .Select(match => (Rect?)match.Rect).FirstOrDefault();
        List<(Rect Rect, double Score)> Match(string name, Rect roi, double threshold, double atScale, bool rgb = false, bool masked = false,
            int limit = 1, Mat? image = null)
        {
            var searchImage = image ?? (rgb ? GetColor() : gray);
            var reduced = roi & new Rect(0, 0, searchImage.Width, searchImage.Height);
            var (template, mask) = GetTemplate(name, atScale, rgb, masked);
            if (reduced.Width < template.Width || reduced.Height < template.Height)
                return [];

            using var search = new Mat(searchImage, reduced);
            using var scores = new Mat();
            if (mask is null)
                Cv2.MatchTemplate(search, template, scores, TemplateMatchModes.CCoeffNormed);
            else
                Cv2.MatchTemplate(search, template, scores, TemplateMatchModes.CCoeffNormed, mask);
            Cv2.PatchNaNs(scores, -1);
            if (mask is not null)
                Cv2.Threshold(scores, scores, 1.001, 0, ThresholdTypes.TozeroInv);
            var matches = new List<(Rect Rect, double Score)>();
            while (matches.Count < limit)
            {
                Cv2.MinMaxLoc(scores, out _, out var score, out _, out var position);
                if (!double.IsFinite(score) || score < threshold)
                    break;

                matches.Add((new Rect(position + reduced.Location, template.Size()), score));
                if (matches.Count == limit)
                    break;

                var overlap = new Rect(position.X - template.Width + 1, position.Y - template.Height + 1,
                    template.Width * 2 - 1, template.Height * 2 - 1) & new Rect(0, 0, scores.Width, scores.Height);
                using var suppressed = new Mat(scores, overlap);
                suppressed.SetTo(Scalar.All(-1));
            }
            return matches;
        }

        // 黑底叙事须有屏幕中部白字、底部中央的金色菱形，以及同一行的手柄圆形按键与文字。
        Rect? FindNarrationPrompt()
        {
            using var center = new Mat(gray, new Rect(w / 3, h / 5, w / 3, h * 3 / 5));
            using var white = center.Threshold(210, 255, ThresholdTypes.Binary);
            if (Cv2.CountNonZero(white) < 90 * alternate * alternate)
                return null;

            // 菱形会随动画浮动、变亮。只有在黑底和正文已确认时才允许更宽的模板匹配范围。
            var bottom = new Rect(w * 47 / 100, h * 88 / 100, w * 6 / 100, h * 10 / 100);
            foreach (var factor in new[] { 1.0, 0.88, 1.12 })
            {
                if (Find("controller_advance", bottom, threshold: 0.68, atScale: alternate * factor) is not { } diamond)
                    continue;
                if (Math.Abs(diamond.X + diamond.Width / 2 - w / 2) > 10 * alternate)
                    continue;

                using var icon = new Mat(frame, diamond);
                using var gold = icon.InRange(new Scalar(0, 55, 110, 0), new Scalar(95, 225, 255, 255));
                if (Cv2.CountNonZero(gold) < 12 * alternate * alternate)
                    continue;
                return FindContinueLabel(gray, diamond.Y + diamond.Height / 2, alternate);
            }
            return null;
        }

        // 用底部同一行的播放记录与隐藏界面共同判定手柄对白。
        bool HasControllerDialogueControls()
        {
            var bottom = h * 9 / 10;
            var eyeArea = new Rect(w / 10, bottom, w / 5, h - bottom);
            foreach (var factor in new[] { 1.0, 0.88, 1.12 })
            {
                var size = alternate * factor;
                // 亮色背景会降低半透明图标的相关性。收紧图标间距和纵向偏差，联合确认两个匹配。
                if (Find("controller_hide", eyeArea, threshold: 0.70, atScale: size) is not { } eye)
                    continue;

                var left = Math.Max(0, eye.Left - (int)(178 * size));
                var right = Math.Max(left, eye.Left - (int)(90 * size));
                var top = Math.Max(bottom, eye.Top - eye.Height / 4);
                var height = Math.Min(h - top, eye.Height * 3 / 2);
                var history = new Rect(left, top, right - left, height);
                if (Find("controller_history", history, threshold: 0.70, atScale: size) is not null)
                    return true;
            }

            return false;
        }

        // 手柄光标可能在按钮外，或仅显示高亮边框。两种标记必须指向同一条回复。
        int? FindControllerReplyFocus()
        {
            var rows = result.Options.Select(option => option.X == 0
                ? option : option with { X = option.X - (int)(34 * layoutScale) }).ToList();
            if (result.Exclamation is { } task && !rows.Any(row => Math.Abs(row.Y + row.Height / 2 - task.Y - task.Height / 2) < row.Height / 2))
                rows.Add(task);

            int? focus = null;
            foreach (var row in rows)
            {
                var center = row.Y + row.Height / 2;
                var left = Math.Max(0, row.X - (int)(130 * alternate));
                var top = Math.Max(0, center - (int)(24 * alternate));
                var area = new Rect(left, top, row.X - left, (int)(48 * alternate)) & bounds;
                if (area.Width <= 0 || area.Height <= 0)
                    continue;

                using var slice = new Mat(GetColor(), area);
                using var white = slice.InRange(new Scalar(188, 198, 205), new Scalar(255, 255, 255));
                Cv2.FindContours(white, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
                if (!contours.Any(contour => IsRightSelector(contour, alternate)) && !HasReplyOutline(row.X, center))
                    continue;

                if (focus is not null)
                    return null;
                focus = center;
            }
            return focus;
        }

        // 检查同一回复上、下两条细长亮边，要求它们相对文字中线对称，排除字幕和单条分隔线。
        bool HasReplyOutline(int iconX, int center)
        {
            var radius = (int)(54 * alternate);
            var area = new Rect(iconX, center - radius, (int)(290 * alternate), radius * 2) & bounds;
            if (area.Width < 100 * alternate || area.Height < radius * 2)
                return false;

            using var slice = new Mat(gray, area);
            using var edges = slice.Threshold(186, 255, ThresholdTypes.Binary);
            using var line = Cv2.GetStructuringElement(MorphShapes.Rect, new Size((int)(90 * alternate), 1));
            Cv2.MorphologyEx(edges, edges, MorphTypes.Open, line);
            Cv2.FindContours(edges, out Point[][] lines, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
            var bands = lines.Select(Cv2.BoundingRect)
                .Where(band => band.Height <= 6 * alternate && band.Left <= 65 * alternate)
                .Select(band => band.Y + band.Height / 2 - radius).ToArray();
            return bands.Any(upper => upper <= -20 * alternate &&
                bands.Any(lower => lower >= 20 * alternate && Math.Abs(upper + lower) <= 6 * alternate));
        }

        // 凯瑟琳的服务图标可能直接替换普通气泡，也可能和气泡出现在同一行。
        void ReadOptions(Rect area)
        {
            var rows = Match("icon_option", area, 0.82, layoutScale, limit: 8)
                .Select(hit => (Icon: hit.Rect, Service: (string?)null)).ToList();
            if (result.ControllerTalk)
            {
                // 手柄和键鼠气泡内三点的间距不同。只在浅色气泡内复核其他尺寸，并合并同一图标。
                using var search = new Mat(gray, area);
                using var white = search.Threshold(185, 255, ThresholdTypes.Binary);
                Cv2.FindContours(white, out Point[][] parts, out _, RetrievalModes.List, ContourApproximationModes.ApproxSimple);
                foreach (var part in parts)
                {
                    var box = Cv2.BoundingRect(part);
                    if (box.Width < 20 * layoutScale || box.Width > 60 * layoutScale ||
                        box.Height < 14 * layoutScale || box.Height > 54 * layoutScale ||
                        box.Width < box.Height * 0.86 || box.Width > box.Height * 1.9)
                        continue;

                    var bubble = new Rect(area.X + box.X, area.Y + box.Y, box.Width, box.Height);
                    if (rows.Any(row => (row.Icon & bubble).Width > 0 && (row.Icon & bubble).Height > 0))
                    {
                        // 低分辨率下笔画也可能直接命中标准模板。只复核被更大轮廓包围的三点，独立图标不变。
                        rows.RemoveAll(row => bubble.Contains(row.Icon) && !HasBubbleFill(white, row.Icon, area));
                        continue;
                    }

                    var match = new[] { 0.7, 0.8, 0.9, 1.1, 1.2, 1.3 }.SelectMany(factor =>
                        Match("icon_option", bubble, 0.78, layoutScale * factor)).DefaultIfEmpty().MaxBy(hit => hit.Score);
                    // 缩放匹配仅覆盖三点，汉字中的「罒」也可能高分命中。复核三点上下两条浅色气泡底纹。
                    if (match.Score > 0 && HasBubbleFill(white, match.Rect, area))
                        rows.Add((match.Rect, null));
                }
            }
            foreach (var (name, service) in new[] { ("icon_daily_reward", "daily"), ("icon_explore", "expedition") })
            {
                if (Find(name, area, threshold: 0.88) is not { } icon)
                    continue;

                var index = rows.FindIndex(row => row.Service is null &&
                    Math.Abs(row.Icon.Y + row.Icon.Height / 2 - icon.Y - icon.Height / 2) <= 22 * layoutScale &&
                    Math.Abs(row.Icon.X - icon.X) <= 100 * layoutScale);
                if (index >= 0)
                    rows[index] = (rows[index].Icon, service);
                else
                    rows.Add((icon, service));
            }

            foreach (var (icon, service) in rows)
            {
                var height = (int)(40 * layoutScale);
                var textArea = new Rect(icon.Right + (int)(6 * layoutScale), icon.Y + (icon.Height - height) / 2,
                    (int)(535 * layoutScale), height) & bounds;
                if (textArea.Width < 10 || textArea.Height < 5)
                    continue;

                using var text = new Mat(GetColor(), textArea);
                using var orange = text.InRange(new Scalar(38, 180, 235), new Scalar(70, 214, 255));
                result.Options.Add(Box.From(textArea, service: service,
                    orange: Cv2.CountNonZero(orange) > textArea.Width * textArea.Height * 0.006));
            }
        }

        void ReadHangout()
        {
            // 先在半分辨率上找候选点，再回到原比例复查，避免对整幅窗口做带掩码匹配。
            using var small = gray.Resize(default, 0.5, 0.5, InterpolationFlags.Area);
            var coarseArea = new Rect(small.Width / 16, small.Height / 6, small.Width * 7 / 8, small.Height * 4 / 5);
            var candidates = new List<(Rect Rect, double Score, bool Selected)>();
            foreach (var selected in new[] { true, false })
            {
                var name = selected ? "hangout_selected" : "hangout_unselected";
                var (template, _) = GetTemplate(name, layoutScale, color: false, masked: true);
                foreach (var (coarse, _) in Match(name, coarseArea, 0.69, layoutScale / 2,
                    masked: true, limit: 10, image: small))
                {
                    var area = new Rect(coarse.X * 2 - 5, coarse.Y * 2 - 5, template.Width + 10, template.Height + 10);
                    foreach (var (icon, score) in Match(name, area, 0.84, layoutScale, masked: true))
                    {
                        var textWidth = icon.Right < w / 2 ? icon.Left - (w * 0.02)
                            : icon.Left >= w / 2 ? (w * 0.98) - icon.Right : 0;
                        if (textWidth < w / 8d)
                            continue;
                        candidates.Add((icon, score, selected));
                    }
                }
            }
            foreach (var (icon, _, selected) in candidates.OrderByDescending(candidate => candidate.Score))
            {
                if (result.Hangout.Any(previous => Math.Abs(previous.X - icon.X) < icon.Width / 2 &&
                    Math.Abs(previous.Y - icon.Y) < icon.Height / 2))
                    continue;
                result.Hangout.Add(Box.From(icon, selected));
            }

            if (result.Hangout.Count == 0)
                result.Skip = ToBox(Find("hangout_skip", new Rect(0, 0, w / 5, h / 8), atScale: layoutScale, threshold: 0.86));
        }
    }

    /// <summary>在已有的白色掩码内复核三点的上下留白，不限制回复位置，也不改变服务图标识别。</summary>
    private static bool HasBubbleFill(Mat white, Rect dots, Rect search)
    {
        var x = dots.X - search.X;
        var y = dots.Y - search.Y;
        var thickness = Math.Max(2, dots.Height / 2);
        if (y < thickness || y + dots.Height + thickness > white.Height)
            return false;

        // 每侧单独判断，允许圆角与抗锯齿损失少量像素，排除贯穿空隙的细笔画和单条横线。
        using var above = new Mat(white, new Rect(x, y - thickness, dots.Width, thickness));
        using var below = new Mat(white, new Rect(x, y + dots.Height, dots.Width, thickness));
        var minimum = dots.Width * thickness * 0.70;
        return Cv2.CountNonZero(above) >= minimum && Cv2.CountNonZero(below) >= minimum;
    }

    /// <summary>以圆形手柄按键为锚点截取右侧短提示，避开右下角的账号文字。</summary>
    private static Rect? FindContinueLabel(Mat gray, int centerY, double scale)
    {
        var startY = Math.Max(0, centerY - (int)(44 * scale));
        var endY = Math.Min(gray.Height, centerY + (int)(44 * scale));
        var region = new Rect(gray.Width * 4 / 5, startY, gray.Width / 5, endY - startY);
        using var strip = new Mat(gray, region);
        using var lit = strip.Threshold(24, 255, ThresholdTypes.Binary);
        Cv2.FindContours(lit, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        foreach (var contour in contours)
        {
            var key = Cv2.BoundingRect(contour);
            if (key.Width < 40 * scale || key.Width > 68 * scale || Math.Abs(key.Width - key.Height) > 6 * scale ||
                Math.Abs(region.Y + key.Y + key.Height / 2 - centerY) > 16 * scale ||
                Cv2.ContourArea(contour) < key.Width * key.Height * 0.61)
                continue;

            // 按键内须有明亮的字母。文字范围只覆盖按键所在行，不接受空白或单独的圆标。
            using var button = new Mat(strip, key);
            using var glyph = button.Threshold(85, 255, ThresholdTypes.Binary);
            if (Cv2.CountNonZero(glyph) < 20 * scale * scale)
                continue;
            var left = region.X + key.Right + (int)(3 * scale);
            var width = Math.Min(gray.Width - left, (int)(175 * scale));
            if (width < 42 * scale)
                continue;
            var label = new Rect(left, region.Y + key.Y, width, key.Height);
            using var text = new Mat(gray, label);
            using var letters = text.Threshold(175, 255, ThresholdTypes.Binary);
            if (Cv2.CountNonZero(letters) >= 60 * scale * scale)
                return label;
        }
        return null;
    }

    /// <summary>缩放变化时保留少量模板，避免调整窗口尺寸导致缓存持续增长。</summary>
    private (Mat Image, Mat? Mask) GetTemplate(string name, double scale, bool color, bool masked)
    {
        scale = Math.Round(scale, 3);
        var key = (name, scale, color, masked);
        if (_templates.TryGetValue(key, out var cached))
            return cached;
        if (_templates.Count >= 96)
            Dispose();

        using var source = Cv2.ImRead(Path.Combine(directory, name + ".png"), color ? ImreadModes.Color : ImreadModes.Grayscale);
        if (source.Empty())
            throw new FileNotFoundException("缺少自动剧情识别模板", name);
        var image = source.Resize(default, scale, scale, scale < 1 ? InterpolationFlags.Area : InterpolationFlags.Linear);
        Mat? mask = null;
        if (masked)
        {
            using var gray = color ? image.CvtColor(ColorConversionCodes.BGR2GRAY) : image.Clone();
            mask = gray.Threshold(8, 255, ThresholdTypes.Binary);
        }

        _templates.Add(key, (image, mask));
        return (image, mask);
    }

    /// <summary>识别物品表单的浅色输入框，按从左到右、从上到下返回。</summary>
    private static IEnumerable<Box> FindGoods(Mat color, double scale)
    {
        using var mask = color.InRange(new Scalar(230, 226, 217), new Scalar(236, 232, 223));
        using var kernel = Cv2.GetStructuringElement(MorphShapes.Rect, new Size(5, 5));
        Cv2.MorphologyEx(mask, mask, MorphTypes.Close, kernel, iterations: 2);
        Cv2.FindContours(mask, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        return contours.Select(Cv2.BoundingRect).Where(box =>
                box.Width >= 100 * scale && box.Height >= 20 * scale && box.Width < color.Width / 3
                && box.Height < color.Height / 4 && box.Y > color.Height / 8 && box.Bottom < color.Height * 5 / 6)
            .OrderBy(box => box.Y / 15).ThenBy(box => box.X).Take(4).Select(box => Box.From(box)).ToArray();
    }

    /// <summary>检验回复行左侧轮廓是否为朝右的三角焦点。</summary>
    private static bool IsRightSelector(Point[] contour, double scale)
    {
        var box = Cv2.BoundingRect(contour);
        if (box.Width < 5 * scale || box.Width > 25 * scale || box.Height < 9 * scale || box.Height > 38 * scale)
            return false;

        var corners = Cv2.ApproxPolyDP(contour, 0.08 * Cv2.ArcLength(contour, closed: true), closed: true);
        if (corners.Length != 3)
            return false;

        var right = corners.MaxBy(point => point.X);
        return Math.Abs(right.Y - (box.Top + box.Height / 2.0)) < box.Height * 0.23 &&
            corners.Count(point => point.X <= box.Left + box.Width * 0.28) == 2;
    }

    /// <summary>识别弹出道具页底部的黄色和蓝色三角形。</summary>
    private static Box? FindTriangle(Mat frame, double scale)
    {
        var size = new Size(Math.Max(12, (int)(42 * scale)), Math.Max(34, (int)(105 * scale)));
        var roi = new Rect(frame.Width / 2 - size.Width / 2, frame.Height - size.Height, size.Width, size.Height);
        using var area = new Mat(frame, roi);
        using var hsv = area.CvtColor(ColorConversionCodes.BGR2HSV);
        using var yellow = hsv.InRange(new Scalar(0, 240, 229), new Scalar(25, 255, 255));
        using var blue = hsv.InRange(new Scalar(90, 156, 145), new Scalar(99, 208, 253));
        Cv2.BitwiseOr(yellow, blue, yellow);
        Cv2.FindContours(yellow, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        foreach (var contour in contours)
        {
            var areaSize = Cv2.ContourArea(contour) / (scale * scale);
            if (areaSize is < 10 or > 55)
                continue;
            var triangle = Cv2.ApproxPolyDP(contour, 0.04 * Cv2.ArcLength(contour, true), true);
            if (triangle.Length == 3)
            {
                var box = Cv2.BoundingRect(triangle);
                return Box.From(new Rect(box.Location + roi.Location, box.Size));
            }
        }
        return null;
    }

    /// <summary>识别初见角色横幅的双色矩形和画面占比。</summary>
    private static bool IsCharacterPopup(Mat frame)
    {
        using var reduced = frame.Resize(new Size(480, 270));
        // 与原版一致，补上被立绘遮挡的横幅边缘。
        Cv2.Rectangle(reduced, new Rect(60, 99, 75, 12), new Scalar(229, 241, 245), -1);
        Cv2.Rectangle(reduced, new Rect(73, 165, 52, 10), new Scalar(101, 82, 74), -1);
        using var hsv = reduced.CvtColor(ColorConversionCodes.BGR2HSV);
        using var light = hsv.InRange(new Scalar(18, 16, 234), new Scalar(27, 19, 250));
        using var dark = hsv.InRange(new Scalar(101, 57, 95), new Scalar(118, 85, 106));
        using var combined = new Mat();
        using var kernel = Cv2.GetStructuringElement(MorphShapes.Rect, new Size(5, 5));
        Cv2.BitwiseOr(light, dark, combined);
        Cv2.MorphologyEx(combined, combined, MorphTypes.Close, kernel);
        Cv2.MorphologyEx(combined, combined, MorphTypes.Open, kernel);
        Cv2.FindContours(combined, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        foreach (var box in contours.Select(Cv2.BoundingRect))
        {
            if (box.Height == 0 || box.Width * box.Height / (480d * 270) is <= 0.24 or >= 0.30 ||
                box.Width / (double)box.Height is < 5.6 or > 7.2 || box.Y <= 81 || box.Bottom >= 189)
                continue;
            using var lightPart = new Mat(light, box);
            using var darkPart = new Mat(dark, box);
            if (Cv2.CountNonZero(lightPart) > 0 && Cv2.CountNonZero(darkPart) > 0)
                return true;
        }
        return false;
    }

    /// <summary>释放缓存的原生图像。</summary>
    public void Dispose()
    {
        foreach (var (image, mask) in _templates.Values)
        {
            image.Dispose();
            mask?.Dispose();
        }
        _templates.Clear();
    }
}
