namespace BetterFI.Mac.Recognition.GameTask.I18n;

/// <summary>游戏画面文字的键。与 Swift 中用于展示识别结果的界面文案分开维护。</summary>
internal static class GameTextKeys
{
    /// <summary>七圣召唤的阶段横幅和角色选择提示。</summary>
    public static class Tcg
    {
        /// <summary>对局胜利。</summary>
        public const string Victory = "Tcg.Victory";
        /// <summary>对局失败。</summary>
        public const string Defeat = "Tcg.Defeat";
        /// <summary>技能支付栏中的使用提示。</summary>
        public const string UseSkill = "Tcg.UseSkill";
        /// <summary>指定角色、支援牌或召唤物的目标选择横幅。</summary>
        public const string SelectTarget = "Tcg.SelectTarget";
        /// <summary>角色目标。</summary>
        public const string Character = "Tcg.Character";
        /// <summary>召唤物目标。</summary>
        public const string Summon = "Tcg.Summon";
        /// <summary>支援牌目标。</summary>
        public const string Support = "Tcg.Support";
        /// <summary>对方先手。</summary>
        public const string OpponentFirst = "Tcg.OpponentFirst";
        /// <summary>投掷阶段横幅，尚未出现骰子。</summary>
        public const string RollStart = "Tcg.RollStart";
        /// <summary>切换出战角色。</summary>
        public const string SwitchCharacter = "Tcg.SwitchCharacter";
        /// <summary>选择圣遗物装备目标。</summary>
        public const string EquipArtifact = "Tcg.EquipArtifact";
        /// <summary>技能详情下方的查看提示。</summary>
        public const string ViewSkill = "Tcg.ViewSkill";
        /// <summary>首发角色选择按钮。</summary>
        public const string SetActive = "Tcg.SetActive";
    }

    /// 手牌页的标题与操作提示。仅精确命中支持的牌名才考虑打出。
    public static class Hand
    {
        /// <summary>群玉阁。</summary>
        public const string JadeChamber = "Tcg.Hand.JadeChamber";
        /// <summary>立本。</summary>
        public const string Liben = "Tcg.Hand.Liben";
        /// <summary>常九爷。</summary>
        public const string Chang = "Tcg.Hand.Chang";
        /// <summary>提米。</summary>
        public const string Timmie = "Tcg.Hand.Timmie";
        /// <summary>桓那兰那。</summary>
        public const string Vanarana = "Tcg.Hand.Vanarana";
        /// <summary>凯瑟琳。</summary>
        public const string Katherine = "Tcg.Hand.Katherine";
        /// <summary>刘苏。</summary>
        public const string LiuSu = "Tcg.Hand.LiuSu";
        /// <summary>寻宝仙灵。</summary>
        public const string Seelie = "Tcg.Hand.Seelie";
        /// <summary>璃月港口。</summary>
        public const string LiyueHarbor = "Tcg.Hand.LiyueHarbor";
        /// <summary>望舒客栈。</summary>
        public const string WangshuInn = "Tcg.Hand.WangshuInn";
        /// <summary>西风大教堂。</summary>
        public const string Cathedral = "Tcg.Hand.Cathedral";
        /// <summary>参量质变仪。</summary>
        public const string Parametric = "Tcg.Hand.Parametric";
        /// <summary>田铁嘴。</summary>
        public const string Tian = "Tcg.Hand.Tian";
        /// <summary>派蒙。</summary>
        public const string Paimon = "Tcg.Hand.Paimon";
        /// <summary>运筹帷幄。</summary>
        public const string Strategize = "Tcg.Hand.Strategize";
        /// <summary>最好的伙伴！</summary>
        public const string Companion = "Tcg.Hand.Companion";
        /// <summary>展开手牌时左下角的己方回合标志。</summary>
        public const string Acting = "Tcg.Hand.Acting";
        /// <summary>打出手牌。</summary>
        public const string Play = "Tcg.Hand.Play";
        /// <summary>返回。</summary>
        public const string Return = "Tcg.Hand.Return";
        /// <summary>取消。</summary>
        public const string Cancel = "Tcg.Hand.Cancel";
        /// <summary>确定。</summary>
        public const string Ok = "Tcg.Hand.Ok";
        /// <summary>确认。</summary>
        public const string Confirm = "Tcg.Hand.Confirm";
        /// <summary>元素调和。</summary>
        public const string Tuning = "Tcg.Hand.Tuning";
        /// <summary>支付页的出牌标题前缀。</summary>
        public const string Playing = "Tcg.Hand.Playing";
    }
}
