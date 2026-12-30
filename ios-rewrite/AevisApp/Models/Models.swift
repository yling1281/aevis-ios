import Foundation
import SwiftUI
import UIKit

/// 视觉常量（2026-11-22 视觉重做）：与安卓 `V2` 一一对应，改这里就够，别在 View 里写魔法数。
/// 配色：去掉旧紫，改用「高级中性色 + 深墨靛蓝」的克制强调色；明暗两套各自好看。
enum AE {
    // MARK: - 品牌色
    /// 主强调色（文字/图标/描边）：浅色深墨靛蓝 #2F3A56，深色提亮成 #A9B7D8 保证可读（替代旧紫）
    static let accent = Color.adaptive(dark: Color.hex(0xA9B7D8), light: Color.hex(0x2F3A56))
    /// 强调色高光：实色渐变用，固定值，增加质感
    static let accentLift = Color.hex(0x4A5676)
    /// 强调色实底：按钮/头图等白字场景固定深墨靛蓝，避免深色模式糊成一片。
    /// ⚠️ 全 App 大量把它当「白字按钮的深底」用，故意不改成 adaptive —— 改浅会毁掉对比度。
    static let accentDeep = Color.hex(0x2F3A56)

    // MARK: - 会员页语义色（R2.10 夜间配色，集中收敛此处）
    // 会员卡原来写死 0xF2E2A8 / 0x8C8A80 / 0xE08A2E，文字直接用 accentDeep；
    // 深色下淡黄底 + 深墨字会糊成一片。这里统一改为 Color.adaptive，浅色值保持原 hex 不回退。
    /// 会员档位名 / 现价文字（accentDeep 在会员卡里的深色适配替代）
    static let memberAccent = Color.adaptive(dark: Color.hex(0xF0D48A), light: Color.hex(0x2F3A56))
    /// 选中档位卡的淡黄磨砂底（深色改为暖褐，不刺眼）
    static let memberCardTint = Color.adaptive(dark: Color.hex(0x4A4026), light: Color.hex(0xF2E2A8))
    /// 选中档位卡描边
    static let memberCardStroke = Color.adaptive(dark: Color.hex(0x6F6A57), light: Color.hex(0x8C8A80))
    /// 「推荐」徽章底
    static let memberBadge = Color.adaptive(dark: Color.hex(0xE8A353), light: Color.hex(0xE08A2E))

    // MARK: - 商城/支付卡语义色（R6 夜间配色，替代 ShopView/MemberView 里的裸色值）
    /// 未选中卡片描边：浅色白、深色暖灰，避免夜间白边像发光框
    static let cardStroke = Color.adaptive(dark: Color.hex(0x3A404E), light: .white)
    /// 支付宝品牌色（深色提亮一档，保持辨识度又不刺眼）
    static let payAlipay = Color.adaptive(dark: Color.hex(0x5AA0FF), light: Color.hex(0x1677FF))
    /// 支付成功页的强调色：和网页结果页 `--accent:#1677FF` 同一个值，保证 App 与 H5 观感一致。
    /// ⚠️ 只给支付结果用，别扩散成全站主色。
    static let payAccent = Color.adaptive(dark: Color.hex(0x5AA0FF), light: Color.hex(0x1677FF))
    /// 微信支付品牌色（深色提亮一档）
    static let payWechat = Color.adaptive(dark: Color.hex(0x5FD07A), light: Color.hex(0x1AAD19))
    /// 强调色柔和底：卡片内分组 / 未读胶囊 / 头像底
    static let accentSoft = Color.adaptive(dark: Color.hex(0x2B3346), light: Color.hex(0xEAEDF4))
    /// 卡片背景：浅色纯白 / 深色 #1E2028
    static let card = Color.adaptive(dark: Color.hex(0x1E2028), light: .white)
    /// 主文字
    static let textPrimary = Color.adaptive(dark: Color.hex(0xF2F1EC), light: Color.hex(0x1C2231))
    /// 次文字
    ///
    /// 2026-12-12 浅色提亮：`#73798A` → **`#6B7183`**。原值在纯白上只有 4.35:1（< 4.5），
    /// 玻璃卡压 0.10 白膜后掉到 4.15 —— 这条灰字从来就没真正达标过。
    /// 新值实测：纯白 **4.87**、浅色玻璃卡面 `#FBFAF7` **4.65**、页面底 `#F7F5F0` **4.47**、
    /// `accentSoft #EAEDF4` 上 **4.15**（后两处仍差一点点，再往下压就会伤到「次要」的层级感，
    /// 留作已知项）。深色值 `#9EA2AE` **一个字没动**（6.37 已达标）。
    static let textSecondary = Color.adaptive(dark: Color.hex(0x9EA2AE), light: Color.hex(0x6B7183))
    /// 暖色点缀（只用于未读小圆点等极少处）
    static let warm = Color.hex(0xC9743F)
    /// 柔和阴影
    static let shadowColor = Color.adaptive(dark: Color.black.opacity(0.32), light: Color.black.opacity(0.07))

    // MARK: - 品牌色（登录页专用；对齐官网 icon-new.svg / 安卓 V2 / 小程序）
    // 只新增，不覆盖上面任何常量——ChatView / SettingsView 仍在用旧的墨靛蓝体系。
    /// 奶油底 #FFF8EC（官网 logo 底色）；深色模式落到暖黑，不再是阴冷的深蓝黑
    static let brandCream = Color.adaptive(dark: Color.hex(0x1E1B24), light: Color.hex(0xFFF8EC))
    /// 主柔紫 #9B8AF0（= 安卓 V2.accent / 小程序 btn-primary），按钮与链接统一用它
    static let brandPurple = Color.hex(0x9B8AF0)
    /// 柔紫浅底 #F1EAFF（logo 狗耳填充 / 分组胶囊底）；深色模式降为深紫
    static let brandLilac = Color.adaptive(dark: Color.hex(0x2E2A3E), light: Color.hex(0xF1EAFF))
    /// 暖橙 #FFC6A6（logo 暖色光晕点缀）
    static let brandPeach = Color.hex(0xFFC6A6)
    /// 墨色描边/主文字 #1F2D3F（官网 logo 同色）；深色模式提亮保证可读
    static let brandInk = Color.adaptive(dark: Color.hex(0xF5F2EC), light: Color.hex(0x1F2D3F))
    /// 输入格暖灰底 #F5F0E6（≈ 安卓 V2.wellLight #F2EDE3）
    static let brandWell = Color.adaptive(dark: Color.hex(0x2A2733), light: Color.hex(0xF5F0E6))
    /// 登录页卡片：浅色纯白 / 深色暖黑（比旧的 #1E2028 少一分蓝）
    static let brandCard = Color.adaptive(dark: Color.hex(0x262230), light: .white)

    /// 浅色底 #F7F5F0（更干净的奶油底）
    static let bgLight = Color.hex(0xF7F5F0)
    /// 深色底 #141416
    static let bgDark = Color.hex(0x141416)

    static let cardRadius: CGFloat = 20
    static let bubbleRadius: CGFloat = 16
    static let buttonRadius: CGFloat = 14
    static let sheetRadius: CGFloat = 28

    static let cardPadding: CGFloat = 16
    static let rowHeight: CGFloat = 76
    static let groupGap: CGFloat = 12

    static let title: CGFloat = 17
    static let body: CGFloat = 15
    static let caption: CGFloat = 11
    /// 页面大标题
    static let heroTitle: CGFloat = 34
    /// 分组卡片标题
    static let sectionTitle: CGFloat = 16

    /// 聊天三档字号（与安卓 msgSize 对齐）
    static func chatFont(_ size: Int) -> CGFloat {
        switch size { case 0: return 13.5; case 2: return 17; default: return 15 }
    }
}

extension Color {
    /// `#7664E2` → Color（144 用得多，集中一处）
    static func hex(_ v: UInt32, alpha: Double = 1) -> Color {
        Color(
            .sRGB,
            red: Double((v >> 16) & 0xFF) / 255,
            green: Double((v >> 8) & 0xFF) / 255,
            blue: Double(v & 0xFF) / 255,
            opacity: alpha
        )
    }

    /// 明暗自适应：浅色用 light，深色用 dark（跟随系统）
    static func adaptive(dark: Color, light: Color) -> Color {
        Color(UIColor { trait in
            trait.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
    }

    /// 页面底色（144：浅 #F7F5F0 / 深 #141416）
    static var paper: Color {
        adaptive(dark: Color.hex(0x141416), light: Color.hex(0xF7F5F0))
    }
}

/// 数据模型（2026-11-17，134 骨架）——字段名与安卓**完全对齐**：
/// 网络层用 `role/content/img/w/skip/quote`，本地落盘也一样，方便以后两端互导。

/// 角色。现在是**纯本地对象**（2026-12-10 2.70 云端人设广场彻底下线）：
/// - `avatar`：`local://<personaID>`（本机头像）或历史远程 URL；
/// - `persona`：人设正文（性格 / 身份 / 说话方式），聊天时拼进 system；
/// - `relation`：lover / friend / mentor / family / rival / colleague。
///
/// `Codable` 向后兼容：老版本 JSON 没有 `persona` / `relation`，解码时缺字段落空串，
/// 绝不让一条老数据把整个角色列表解码失败。
struct Persona: Identifiable, Equatable, Codable {
    var id: String
    var name: String
    var tagline: String
    var avatar: String
    var persona: String
    var relation: String

    enum CodingKeys: String, CodingKey {
        case id, name, tagline, avatar, persona, relation
    }

    init(id: String, name: String, tagline: String, avatar: String,
         persona: String = "", relation: String = "") {
        self.id = id
        self.name = name
        self.tagline = tagline
        self.avatar = avatar
        self.persona = persona
        self.relation = relation
    }

    /// 本地创建专用：兼容字段置空，只给名字 / 头像 / 正文。
    init(id: String, name: String, avatar: String,
         persona: String, relation: String = "") {
        self.init(id: id, name: name, tagline: "", avatar: avatar,
                  persona: persona, relation: relation)
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, !id.isEmpty else { return nil }
        self.id = id
        self.name = json["name"] as? String ?? "未命名角色"
        self.tagline = (json["tagline"] as? String) ?? ""
        self.avatar = (json["avatar_url"] as? String) ?? (json["avatar"] as? String) ?? ""
        self.persona = (json["persona"] as? String) ?? (json["personality"] as? String) ?? ""
        self.relation = (json["relation"] as? String) ?? ""
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名角色"
        tagline = try c.decodeIfPresent(String.self, forKey: .tagline) ?? ""
        avatar = try c.decodeIfPresent(String.self, forKey: .avatar) ?? ""
        persona = try c.decodeIfPresent(String.self, forKey: .persona) ?? ""
        relation = try c.decodeIfPresent(String.self, forKey: .relation) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(tagline, forKey: .tagline)
        try c.encode(avatar, forKey: .avatar)
        try c.encode(persona, forKey: .persona)
        try c.encode(relation, forKey: .relation)
    }
}

/// 一条消息在界面上到底是什么气泡（2026-12-14）。
///
/// 以前只有 `role` 字符串 + 各载荷字段（`img` / `music`），渲染层靠「哪个字段非空」猜。
/// 现在补一个显式的种类枚举，`ChatView.bubble()` 按种类分支，新种类只加 case 不动旧逻辑。
///
/// ⚠️ 只影响**渲染**：`Msg.content` 仍是给模型 / 预览 / 云备份看的正文，
///    落盘格式没有变（新类别的载荷各占一个短键，见 `Msg.invite`）。
enum MsgKind: String, Codable {
    /// 普通文字气泡（含表情包 `img`、群聊 `who`）
    case text
    /// 网易云分享歌卡（`Msg.music` 非空）
    case musicCard
    /// AI「想和你一起听」邀请卡（`Msg.invite` 非空）
    case listenInvite
    /// 用户发的语音（`Msg.isVoice == true`）：气泡是语音条，`content` 仍是转写文本
    case voice
}

struct Msg: Identifiable, Codable, Equatable {
    var id = UUID()
    var role: String        // user / assistant
    var content: String
    var who: String = ""    // 群聊发言人
    var img: String = ""    // 图片地址（本地或服务端相对路径）
    var skip: Bool = false  // 从上下文移除
    /// 引用的原消息（2026-12-16 长按「引用」重做）。空串 = 没有引用。
    /// 客户端落盘键 `q`、气泡里渲染成引用条；发给模型时拼进 content（后端无 quote 字段）。
    var quote: String = ""
    /// 引用元数据（2026-12-16 截图验收）：被引用消息的本地 id / 发送者名 / 类型 / 缩略图。
    /// 落盘 `qi`/`qn`/`qk`/`qt`；`quoteID` 用于长按「定位到原文位置」。
    var quoteID: String = ""
    var quoteSender: String = ""
    var quoteKind: String = ""      // text / image / music / voice / invite
    var quoteThumb: String = ""     // 图片或歌卡封面的绝对 URL，空 = 纯文字引用
    /// 图片本地 OCR 文本（2026-12-16）。空串 = 不是图片 / 没识别到文字。
    /// 只在本机识别/保存，发给模型时由 `ChatView.modelContent` 展开（后端只认纯文本正文）。
    var ocr: String = ""
    /// 译文（2026-12-16 长按「翻译」/ 自动翻译）。空串 = 还没翻译。只本机存，气泡下方显示译文栏。
    var translation: String = ""
    /// 写入本机的时间（秒级时间戳，2026-12-12 新增）。
    ///
    /// 用途只有一个：角色设置页推算「加好友天数」——取这里**最早**的一条当关系起点。
    /// 老数据（没有 `t` 字段）加载后是 0，不参与计算；下次 `LocalStore.save` 会给 0 的行
    /// 补上当时的写入时间，所以升级后新产生的消息一定有值。
    var ts: Double = 0
    /// 网易云分享卡片。存 JSON 字符串，空串 = 普通消息。
    /// 形如 `{"id":2071234567,"name":"失恋99天","artist":"江辰/小凌","cover":"https://..."}`
    /// （编码/解码在 `Views/MusicShareCard.swift` 的 `MusicCardInfo`）
    var music: String = ""
    /// AI「想和你一起听」邀请卡（2026-12-14）。存 JSON 字符串，空串 = 不是邀请卡。
    /// 形如 `{"song_id":2071234567,"name":"…","artist":"…","cover":"https://…","reason":"…"}`
    /// （编码/解码在 `Views/ListenInviteCard.swift` 的 `ListenInviteInfo`）
    ///
    /// TODO(后端)：AI 回复里的 `<listen_invite>{…}</listen_invite>` 由
    /// `ListenInviteMarkup.split` 剥出来写进这里；后端字段还没上线，
    /// 本地触发入口见 `ChatView.askListenInvite(_:)`（歌卡长按）。
    var invite: String = ""
    /// 通话记录气泡（2026-12-18）：JSON 串 {status, seconds}；空串 = 普通消息。
    var call: String = ""
    /// 深度思考过程（2026-12-30）：模型流式下发的 reasoning_content。
    /// 只在本机保存并展示（落盘键 `rs`）；不回传给模型当历史上下文。
    var reasoning: String = ""

    // MARK: - 语音消息（2026-12-14）
    //
    // 口径（用户原话）：「发送原文语音其实也就是转文字后给 AI……AI 拿到的东西还是文字，
    // 它只是知道了你这个状态是语音。」所以三件事分开：
    //   · `audio`    —— 只是**本机回放**用的文件，永远不上行；
    //   · `content`  —— 转写文本，两种模式发给 AI 的**都是它**；
    //   · `isVoice`  —— 只影响渲染（语音条）+ 请求体标记（AI 知道「用户是语音说的」）。
    //
    /// 本机音频文件的**相对**路径，形如 `voice/v-<uuid>.m4a`；空串 = 不是语音消息。
    ///
    /// ⚠️ 不能存绝对路径：iOS 每次升级/重装，沙盒容器 UUID 会变，历史语音会全部失效。
    /// 读取统一走 `VoiceStore.resolve(_:)`（拼回当前账号目录，换账号天然隔离）。
    /// 文字模式的消息**不留** `audio`（文件转写完就删，不给磁盘攒垃圾）。
    var audio: String = ""
    /// 语音时长（秒）。只在 `isVoice` 时有意义，气泡按它画宽度和 `0:05`。
    var duration: Double = 0
    /// 这条是「用户发的语音」。
    var isVoice: Bool = false

    /// 这条消息渲染成哪种气泡（见 `MsgKind`）。
    var kind: MsgKind {
        if isVoice { return .voice }
        if !invite.isEmpty { return .listenInvite }
        if !music.isEmpty { return .musicCard }
        return .text
    }

    enum CodingKeys: String, CodingKey {
        case role, content
        case who = "w"
        case img = "i"
        case skip = "x"
        case quote = "q"
        case quoteID = "qi"
        case quoteSender = "qn"
        case quoteKind = "qk"
        case quoteThumb = "qt"
        case ocr = "oc"
        case translation = "tl"
        case ts = "t"
        case music = "mu"
        case invite = "iv"
        case call = "cl"
        case audio = "au"
        case duration = "du"
        case isVoice = "v"
        case reasoning = "rs"
    }

    init(role: String, content: String, img: String = "") {
        self.role = role
        self.content = content
        self.img = img
    }

    /// 手写 decode：老文件没有 `t`（ts）字段，缺字段按 0 处理，不能整条丢。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = UUID()
        role = try c.decode(String.self, forKey: .role)
        content = try c.decode(String.self, forKey: .content)
        who = try c.decodeIfPresent(String.self, forKey: .who) ?? ""
        img = try c.decodeIfPresent(String.self, forKey: .img) ?? ""
        skip = try c.decodeIfPresent(Bool.self, forKey: .skip) ?? false
        quote = try c.decodeIfPresent(String.self, forKey: .quote) ?? ""
        quoteID = try c.decodeIfPresent(String.self, forKey: .quoteID) ?? ""
        quoteSender = try c.decodeIfPresent(String.self, forKey: .quoteSender) ?? ""
        quoteKind = try c.decodeIfPresent(String.self, forKey: .quoteKind) ?? ""
        quoteThumb = try c.decodeIfPresent(String.self, forKey: .quoteThumb) ?? ""
        ocr = try c.decodeIfPresent(String.self, forKey: .ocr) ?? ""
        translation = try c.decodeIfPresent(String.self, forKey: .translation) ?? ""
        ts = try c.decodeIfPresent(Double.self, forKey: .ts) ?? 0
        music = try c.decodeIfPresent(String.self, forKey: .music) ?? ""
        invite = try c.decodeIfPresent(String.self, forKey: .invite) ?? ""
        call = try c.decodeIfPresent(String.self, forKey: .call) ?? ""
        // 语音（2026-12-14）：老数据没有这三个键 → 按「不是语音」处理，不整条丢
        audio = try c.decodeIfPresent(String.self, forKey: .audio) ?? ""
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        isVoice = try c.decodeIfPresent(Bool.self, forKey: .isVoice) ?? false
        reasoning = try c.decodeIfPresent(String.self, forKey: .reasoning) ?? ""
    }
}

/// 本地会话存储：`Documents/u-<账号>/convs.json`，`{pid: [Msg]}`。
/// 骨架阶段没有 Core Data，够用且好排查。
///
/// 2026-12-13：从「全局单文件」改成**按登录账号分目录**（`AccountScope`）——
/// 以前 A 的聊天 B 登录后照样能看到，用户明确报障过。
enum LocalStore {
    private static var url: URL {
        // 换账号后第一次读写前把老数据搬进新目录（幂等，迁过就立刻返回）。
        AccountScope.migrateIfNeeded()
        return AccountScope.file(AccountScope.convsFile)
    }

    static func load(pid: String) -> [Msg] {
        guard let data = try? Data(contentsOf: url),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: [[String: Any]]],
              let rows = dict[pid] else { return [] }
        return rows.compactMap { row in
            guard let role = row["role"] as? String,
                  let content = row["content"] as? String else { return nil }
            var m = Msg(role: role, content: content)
            m.who = row["w"] as? String ?? ""
            m.img = row["i"] as? String ?? ""
            m.skip = (row["x"] as? String) == "1"
            m.quote = row["q"] as? String ?? ""
            m.quoteID = row["qi"] as? String ?? ""
            m.quoteSender = row["qn"] as? String ?? ""
            m.quoteKind = row["qk"] as? String ?? ""
            m.quoteThumb = row["qt"] as? String ?? ""
            // 本地 OCR / 译文（2026-12-16）：老行没有 `oc` / `tl`，空串即没有
            m.ocr = row["oc"] as? String ?? ""
            m.translation = row["tl"] as? String ?? ""
            // 老文件没有 `t`：按 0 处理（不参与「加好友天数」，等下次写盘补）
            m.ts = (row["t"] as? NSNumber)?.doubleValue
                ?? (row["t"] as? Double) ?? 0
            // 音乐卡片（2026-12-13）：老行没有 `mu`，空串即普通消息
            m.music = row["mu"] as? String ?? ""
            // AI 一起听邀请卡（2026-12-14）：老行没有 `iv`，空串即普通消息
            m.invite = row["iv"] as? String ?? ""
            m.call = row["cl"] as? String ?? ""
            // 语音（2026-12-14）：`au` 相对路径 / `du` 时长 / `v` = "1"。老行三个键都没有。
            m.audio = row["au"] as? String ?? ""
            m.duration = (row["du"] as? NSNumber)?.doubleValue
                ?? (row["du"] as? Double) ?? 0
            m.isVoice = (row["v"] as? String) == "1"
            // 思考过程（2026-12-30）：老行没有 `rs`，空串即没有
            m.reasoning = row["rs"] as? String ?? ""
            return m
        }
    }

    static func save(pid: String, msgs: [Msg]) {
        let now = Date().timeIntervalSince1970
        var dict = (try? Data(contentsOf: url))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        dict[pid] = msgs.map { m -> [String: Any] in
            var row: [String: Any] = ["role": m.role, "content": m.content, "w": m.who]
            if !m.img.isEmpty { row["i"] = m.img }
            if m.skip { row["x"] = "1" }
            if !m.quote.isEmpty { row["q"] = m.quote }
            if !m.quoteID.isEmpty { row["qi"] = m.quoteID }
            if !m.quoteSender.isEmpty { row["qn"] = m.quoteSender }
            if !m.quoteKind.isEmpty { row["qk"] = m.quoteKind }
            if !m.quoteThumb.isEmpty { row["qt"] = m.quoteThumb }
            if !m.ocr.isEmpty { row["oc"] = m.ocr }
            if !m.translation.isEmpty { row["tl"] = m.translation }
            // 音乐卡片载荷（JSON 串）；普通消息不写这个键，保持老格式干净
            if !m.music.isEmpty { row["mu"] = m.music }
            // 邀请卡载荷（JSON 串）；同样只在是邀请卡时才出现这个键
            if !m.invite.isEmpty { row["iv"] = m.invite }
            if !m.call.isEmpty { row["cl"] = m.call }
            // 思考过程（2026-12-30）：只有真的思考过才落盘，老格式不变
            if !m.reasoning.isEmpty { row["rs"] = m.reasoning }
            // 语音（2026-12-14）：只有语音消息才写这三个键，普通消息保持老格式干净
            if m.isVoice {
                row["v"] = "1"
                row["au"] = m.audio
                row["du"] = m.duration
            }
            // 写入时间：已有就沿用（内存里的老行可能是从磁盘加载的），没有就记「现在」。
            // 只给缺的补，保证同一条消息反复写盘时间戳不会被刷新。
            row["t"] = m.ts > 0 ? m.ts : now
            return row
        }
        if let data = try? JSONSerialization.data(withJSONObject: dict) {
            try? data.write(to: url)
        }
        // 列表行的时间：记录该会话最后一次写入的时刻（安卓是 convAt）
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "convAt_\(pid)")
    }

    /// 该会话最后活跃时间（没有就 0）。
    static func lastAt(_ pid: String) -> Date? {
        let t = UserDefaults.standard.double(forKey: "convAt_\(pid)")
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    /// 该会话**最早**一条消息的写入时间（2026-12-12）。
    ///
    /// 用来推算「加好友天数」：用户加好友第一件事就是发消息 / 收到开场问候，
    /// 所以本地最早的那条消息时间最接近「加好友」这个时刻。
    /// 老数据（升级前写的行）没有时间戳 → 返回 nil，调用方退回 `aevisFirstSeen_<pid>`。
    static func firstMessageAt(_ pid: String) -> Date? {
        let t = load(pid: pid).map(\.ts).filter { $0 > 0 }.min() ?? 0
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    /// 「TA 找你了」未读数（主动消息用）。
    static func unread(_ pid: String) -> Int {
        UserDefaults.standard.integer(forKey: "unread_\(pid)")
    }

    static func setUnread(_ pid: String, _ n: Int) {
        UserDefaults.standard.set(n, forKey: "unread_\(pid)")
    }
}
