import SwiftUI
// 2026-12-14：语音改成「AVAudioRecorder 录音 + 文件识别」，麦克风/会话都在
// `Core/VoiceRecorder.swift` / `Core/VoiceTranscriber.swift` 里，本文件不再直接用 AVFoundation / Speech。
// 2026-12-08「+」全屏面板：相册（PhotosPicker）+ 图片压缩（UIImage / UIGraphicsImageRenderer）
import PhotosUI
import UIKit
import Vision   // 2026-12-16：发图片时本地 OCR（VNRecognizeTextRequest），不把图片内容交给第三方识别

/// 聊天（2026-11-17 骨架；2026-11-22 升级为流式 SSE）。
///
/// 本地历史能看、能发、括号变浅、头像/字号跟设置；回复走 SSE 逐字显示，
/// 增量到达即刷新气泡并滚动贴底；网络/格式异常有兜底与「重发」。
struct ChatView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let persona: Persona
    #if DEBUG
    /// 137：CI 截图用的样例模式（不读写本地、不发请求）。Release 编不进去。
    var demo: Bool = false
    #endif

    /// 底部「对方发了一条动态　查看」悬浮胶囊的摘要文案。
    ///
    /// **传 nil（默认）= 没有未读动态，胶囊不渲染。**
    /// ⚠️ 数据源待接：`/v1` 目前**没有**「该人设是否有未读动态」的接口
    /// （`APIClient` 里没有任何 moment/feed 方法），所以这里不造假数据 ——
    /// 后端给出「有无未读动态 + 摘要 + 跳转 id」之后，把它传进来即可，UI 不用再改。
    var momentPrompt: String? = nil
    /// 点「查看」的动作。与 `momentPrompt` 成对出现。
    var onOpenMoment: (() -> Void)? = nil

    @State private var msgs: [Msg] = []
    @State private var input = ""
    /// 一条被引用消息的快照（截图验收：发送者 / 摘要 / 类型 / 缩略图 / 原消息 id）。
    /// 输入栏引用条与消息气泡里的引用块都用同一份；发送时写进 `Msg.quote*` 字段。
    private struct QuoteRef: Equatable {
        var sourceID = UUID()
        var sender: String
        var kind: String
        var summary: String
        var thumb: String
    }
    /// 定位原文请求（token 每次新生成，连点同一条也能再次触发滚动）。
    private struct LocateRequest: Equatable {
        let token = UUID()
        let target: UUID
    }

    @State private var sending = false
    @State private var error = ""
    /// 错误分类：决定错误条右侧给什么动作（重新登录 / 去充值 / 重发）。
    @State private var errorKind: ErrorKind = .none
    /// 流式时 msgs.count 不变、content 变，靠这个 tick 触发滚动贴底。
    @State private var scrollTick = 0
    /// 正在流式接收的 assistant 消息 id（nil = 当前没有进行中的流）。
    /// 流式期间这一条以单气泡实时渲染（不拆行、不等待整条收完），思考面板自动展开。
    @State private var streamingID: UUID? = nil
    /// 已经收完的 assistant 消息里，「深度思考」面板被用户手动展开的 id 集合（默认折叠）。
    @State private var thinkingOpen: Set<UUID> = []
    /// 流式增量写入时的节流时间戳：界面刷新 ≥60ms 一次、落盘 ≥1.2s 一次（避免每个 token 都刷盘）。
    @State private var lastStreamPaint: Date = .distantPast
    @State private var lastStreamSave: Date = .distantPast
    /// 消息时间分隔条（2026-12-14，微信式）：`msg.id → 这一条顶上要显示的时间文案`。
    ///
    /// **只在进页 / 消息数变化时构建一次**（`Self.buildTimeStamps`），`body` 里只做字典查表。
    /// 绝不在 `body` 内算日期：`LazyVStack` 滚动时 body 会反复求值，`DateFormatter` 很贵。
    /// 没有时间戳（老数据 `ts == 0`）的消息不在表里 → 不显示分隔条，不会拿假时间糊人。
    @State private var timeStamps: [UUID: String] = [:]

    // MARK: - 「当前状态」（2026-12-14）
    // 顶栏名字下面那行不是人设，是角色**此刻的状态**，每轮聊完由模型重新出一个。
    // 数据源：`/v1/llm/chat` 非流式返回的 `status`（服务端已剥离 <status> 标记并落库），
    // 进页时用 `GET /v1/chat/status?persona_id=` 取回上一次的。空串 = 还没出过状态。
    @State private var chatStatus = ""

    enum ErrorKind { case none, relogin, recharge, retry }

    @AppStorage("msgSize") private var msgSize = 1          // 0 小 / 1 标准 / 2 大
    @AppStorage("annotDim") private var annotDim = true
    @AppStorage("avatarMode") private var avatarMode = 0    // 0 双方 / 1 只角色 / 2 都不显示

    // MARK: - 每角色配置（模型/温度）：发送时读，UI 编辑在 CharacterSettingsView
    /// 该角色选择的模型 id；空 = 用服务端默认。按 persona.id 独立存（UserDefaults）。
    @State private var selectedModelID: String = ""
    /// 服务端下发的默认模型 id（2026-12-01：本地不再写死 `deepseek-flash`）。
    /// 空串 = 模型列表还没拉到；此时发送会明确提示「稍后重试」，而不是悄悄用某个写死的模型。
    @State private var modelDefaultID: String = ""
    /// 该角色的温度（0.0–2.0，默认 1.0），按角色存。
    @State private var temperature: Double = 1.0
    /// 2026-12-14：当前角色的聊天模式快照（`chat` 普通 / `narrative` 内心 OS）。
    ///
    /// 为什么要存成 @State 而不是每次渲染直接读 UserDefaults：
    /// ① 它是**渲染依据**（普通模式按行拆气泡、内心 OS 整段一个气泡），必须可观察，
    ///    在角色设置里切了模式后聊天页要当场重排；② 发送时以「发那一刻」的模式为准，
    ///    决定收完回复后是「整条弹出」还是「本地逐字」。
    /// 读入口唯一：`APIClient.outputStyle(for:)`；写入口唯一：`APIClient.setOutputStyle`。
    @State private var chatStyle: String = "chat"

    /// 「+」全屏面板（2026-12-08 按用户要求照微信改：全屏深色 + 顶部「×」+ 功能网格）。
    /// 表情包数据来自广场 `/v1/emoji/list`（先读硬缓存），不再静态占位。
    @State private var showPlusPanel = false
    /// 面板当前页：0 = 功能网格 / 1 = 表情包（从网格里点进去，顶部有返回）
    @State private var plusTab = 0
    /// 相册选图：选中后上传 `/v1/media`，落一条本地图片消息（与安卓「相册」同一行为）
    @State private var photoItem: PhotosPickerItem?
    /// 相册上传中（防止连点、给一行进度）
    @State private var photoBusy = false
    /// 相册处理阶段文案：识别文字 → 上传图片（进度行直接显示它）
    @State private var photoStage = "正在上传图片…"
    /// 面板底部提示（上传失败 / 没有表情包等），不弹 alert
    @State private var plusTip = ""
    /// 面板里「聊天背景」→ 主题配置（push，不另开半屏 sheet）
    @State private var showThemeSettings = false
    @State private var stickerPacks: [APIClient.EmojiPack] = []
    @State private var stickerLoading = false
    @State private var stickerTip = ""
    /// 人设改名后本地标题跟着变（不重建 ChatView）。
    @State private var titleName = ""
    /// 已经"弹"过（或本来就在）的气泡 id（2026-12-03 气泡弹跳）。
    ///
    /// 为什么要记这个集合：`LazyVStack` 滚出屏幕再滚回来会重建行、重新触发 `onAppear`，
    /// 不拦住就会「往上翻历史时每个气泡都重新弹一次」，非常廉价。
    /// 打开页面时先用已加载的历史把集合填满，只有之后新到/新发的 id 才走弹跳。
    /// 用 String 而不是 UUID：chat 模式一行一个气泡，稳定 id 是 `msgUUID-line-N`。
    @State private var poppedIDs: Set<String> = []
    /// 发送瞬间输入条的回弹开关（0.98 → 1）
    @State private var inputBounce = false

    // MARK: - 右上角三点 → 角色设置整页（2026-12-11 起不再有半屏二级菜单）
    @State private var showSettings = false
    @State private var showCallMenu = false
    @State private var showEditProfile = false
    @State private var showCreatePersona = false
    @State private var showRename = false
    @State private var renameText = ""
    @State private var chatToast = ""
    @State private var shareURL: URL?
    /// 多选批量「分享」：把所选消息拼成文本后交给系统分享面板。
    @State private var shareText: String?

    // MARK: - AI「想和你一起听」邀请（2026-12-14）
    //
    // 口径：**零服务层** —— 不做心跳、不做房间订阅。AI 只是在聊天里递一张卡，
    // 用户点了就在本机进播放器（详见 `Views/ListenInviteCard.swift` 顶部注释）。
    /// 点「一起听」后整页淡入播放器。
    ///
    /// 为什么不用 `fullScreenCover`：那条转场是系统**从底部上滑**，用户要的是「淡入」；
    /// 这里用同层 overlay + `.transition(.opacity)`，是真的一张图淡进来。
    @State private var showTogetherPlayer = false
    /// 本页已经接受过的邀请（消息 id）—— 按钮当场变「一起听着」并禁用，防重复点。
    /// 退出聊天页后靠 `ListenInviteAcceptance` 的本机标记兜住（见 `inviteAccepted(_:)`）。
    @State private var acceptedInvites: Set<UUID> = []

    // MARK: - 长按气泡菜单（2026-12-11：新增「记忆」「回溯」两个动作）
    /// 多选态：点其它气泡只切选中，不再走输入框；顶部浮条给「完成 / 删除所选」。
    @State private var multiSelect = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var showRecall = false
    @State private var recallMsg = ""
    @AppStorage("aevisBubbleCompact") private var bubbleCompact = false
    /// 气泡形状（2026-12-14 用户：「它这个气泡调节也可以做」）。
    /// 存的是**圆角半径**本身，不是档位索引 —— 渲染处直接 `CGFloat(bubbleRadiusStored)`，
    /// 老用户没这个键时默认 20 = 原来的 `AEGlass.bubbleRadius`，视觉零变化。
    @AppStorage("aevisBubbleRadius") private var bubbleRadiusStored = 20
    /// 「+」面板里的「气泡」→ 独立玻璃设置面板
    @State private var showBubbleSheet = false
    @AppStorage("aevisAutoTranslate") private var autoTranslate = false
    // 2026-12-18：气泡主题（颜色 / 模板 / 自定义底图 / 小配件）—— 读 ChatConfigView 里设的键
    @AppStorage(ChatCfgKey.peerColor) private var peerColorHex = ChatCfgKey.peerColorDefault
    @AppStorage(ChatCfgKey.myColor) private var myColorHex = ChatCfgKey.myColorDefault
    @AppStorage(ChatCfgKey.bubbleBgImage) private var bubbleBgImage = ""
    @AppStorage(ChatCfgKey.bubbleAccessory) private var bubbleAccessory = ""
    // MARK: - 长按菜单真实化（2026-12-16）
    /// 输入栏上方的「引用条」：长按引用后带出，发送时写进 `Msg.quote*`；nil = 没在引用。
    @State private var pendingQuote: QuoteRef?
    /// 正在编辑哪条消息（长按「编辑」）：输入栏上方出编辑条，发送时原位替换而不是追加一条。
    @State private var editingID: UUID?
    /// 正在翻译中的消息 id（防连点）。
    @State private var translatingIDs: Set<UUID> = []
    /// 用户手动收起的译文（再点「翻译」可切换显示，不必重新请求）。
    @State private var hiddenTranslations: Set<UUID> = []
    /// 「定位到原文位置」：滚动请求 + 高亮中的消息 id。
    @State private var locateRequest: LocateRequest?
    @State private var highlightID: UUID?

    // MARK: - 「+」面板 →「音乐」（2026-12-14）
    /// 在「音乐」页点了某一首歌 → 弹二级菜单（`ChatMusicActionCard`：分享给他 / 试听一下 / 取消）。
    /// nil = 没选中。二级菜单是整张 sheet 级别的浮层（不跟着列表滚走），见 `plusPanel`。
    @State private var musicPick: NeteaseSong?
    /// 二级菜单里「想对 TA 说点什么」的附言（每次点歌清空）
    @State private var musicPickNote = ""

    // MARK: - 语音消息（2026-12-14 整块重做）
    //
    // 旧的 `SpeechInput`（AVAudioEngine + 实时识别）只能把字打进输入框，**发不出语音**。
    // 现在：`AVAudioRecorder` 录 `.m4a` → 松手落文件 → 转写 → 两种模式二选一发出去：
    //   · 原声：气泡是语音条（可播放），`content` 仍是转写文本（AI 拿到的还是文字）；
    //   · 文字：气泡就是文字，音频文件转写完立刻删掉。
    /// 录音状态机（计时 / 波形 / 60 秒自动收尾）全在它里面。
    @StateObject private var recorder = VoiceRecorder()
    /// 输入栏在「键盘 / 语音」之间切。**默认文字态**：进聊天页就是可打字的输入框，
    /// 语音降级为左侧圆钮可切换的能力，不再一进来就强制「按住 说话」（2026-12-15 用户反馈）。
    @State private var voiceMode = false
    /// 手指正按在「按住 说话」上：一次按住只 `begin()` 一次（60 秒自动收尾后继续按住不会重录）。
    @State private var voiceHolding = false
    /// 手指当前落在哪个区：默认松手发语音 / 左「取消」/ 右「转文字」。
    @State private var voiceZone: VoiceHoldZone = .send
    /// 手指的全局坐标 + 按下点（命中判定；按钮坐标还没上报时用位移兜底）。
    @State private var voiceFinger: CGPoint?
    @State private var voiceHoldStart: CGPoint = .zero
    /// 浮层底部两枚区按钮的全局坐标（由 `VoiceHoldOverlay` 通过 `VoiceHoldZoneFrameKey` 上报）。
    @State private var voiceZoneRects: [VoiceHoldZone: CGRect] = [:]
    /// 正在转写 / 正在发（防连按、给一条进度）。
    @State private var voiceBusy = false
    /// 转写没拿到文字时的「手动输入」确认页。
    @State private var voiceDraft: VoiceDraft?
    /// 发送模式：`voice` = 发原声（语音条）/ `text` = 发文字。记住上次选择。
    @AppStorage("aevisVoiceSendMode") private var voiceSendMode = "voice"
    /// 文字输入框焦点（语音切回键盘 / 「转文字」回填后自动聚焦）。
    @FocusState private var inputFocused: Bool

    // MARK: - 微信式滚动（2026-11-24）
    /// 当前是否贴在底部附近。只有贴底时才自动跟随新消息，用户翻历史时绝不拽回。
    @State private var atBottom = true
    /// 首次进入是否已经做过「无动画定位到底」。
    @State private var didInitialScroll = false
    /// 2026-12-12：用户手动拖过列表、且还没真正回到底部。
    /// 为 true 时所有自动贴底一律停手 —— 上翻历史的人一秒都不该被拽回去。
    @State private var stickyPaused = false
    /// 输入栏顶边（全局坐标）。用来算「列表被输入栏/键盘盖住多少」，补到列表末尾。
    @State private var inputBarTopY: CGFloat = 0

    /// 贴底判定阈值：距底部哨兵 < 一个「自己发的气泡」的高度（约 120pt）就算贴底。
    /// 2026-12-12 用户口径：**以最后一条消息的底为底**，不是它的顶。
    private static let stickThreshold: CGFloat = 120
    /// 列表末尾哨兵的 id。滚动目标永远是它 —— 而不是 `msgs.last.id`：
    /// 发送后立即追加的那条空 assistant 占位是**不渲染**的（见 `isPendingAssistant`），
    /// `scrollTo(last.id)` 找不到这个 id 会整次静默失效，这就是「发完停在原地」的主因。
    private static let bottomAnchorID = "__BOTTOM__"

    /// 每角色独立的 UserDefaults key。
    private var modelKey: String { "aevisModel_\(persona.id)" }
    private var tempKey: String { "aevisTemp_\(persona.id)" }

    /// 发送时实际使用的模型 id：角色选过就用，否则用**服务端默认**。
    /// 2026-12-01：删掉 `"deepseek-flash"` 本地兜底 —— 模型全部接口驱动；
    /// 空串时发送会被明确拒绝（见 `streamReply`），不会偷偷换成别的模型。
    private var modelForPersona: String {
        let chosen = selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !chosen.isEmpty { return chosen }
        return modelDefaultID
    }

    /// 三档字号（与安卓 msgSize 一致；行高 = ×1.45）
    private var fontSize: CGFloat { AE.chatFont(msgSize) }

    /// 气泡圆角（2026-12-14 起可调）。
    ///
    /// `AEGlass.bubbleRadius` 是全局常量（20），别的地方还在用，**不改它**；
    /// 这里只在聊天页把「用户选的档位」翻译成同一个量：
    /// 24 柔和 / 20 标准（= 常量原值）/ 12 方正，其他任何值（脏数据）一律回落 20。
    private var bubbleRadius: CGFloat {
        bubbleRadiusStored == 24 || bubbleRadiusStored == 12 ? CGFloat(bubbleRadiusStored) : 20
    }

    /// 2.70：实时从 PersonaStore 取当前角色 —— 角色设置在别的页面改了名字/头像/人设，
    /// 回到聊天页要立刻反映（而不是拿着导航时捕获的旧 Persona）。
    private var livePersona: Persona {
        PersonaStore.get(id: persona.id) ?? persona
    }

    /// 本轮要带给服务端的人设（2026-12-03）。
    ///
    /// 2.70 起 Persona 本身带正文 `persona` 与关系 `relation`：
    /// - `name` 用 `titleName`（角色卡改过名就以本地为准，跟标题一致）；
    /// - `personality` 用正文，正文为空才回落到一句话标签；
    /// - `relation` 用角色自己的关系词，缺省即「恋人」。
    private var chatPersona: APIClient.ChatPersona {
        let p = livePersona
        // 2026-12-14：本地 `Persona` 只有一整段正文（persona），没有分字段的 appearance /
        // worldview —— 这两个保持空串，让 `systemPrompt` 走「未设定」兜底，绝不凭空造。
        // personality 就是正文（采纳广场人设时写入的是 long_text 全文），空时才退一句话标签。
        return APIClient.ChatPersona(
            id: p.id,
            name: titleName.isEmpty ? p.name : titleName,
            relation: p.relation.isEmpty ? "lover" : p.relation,
            personality: p.persona.isEmpty ? p.tagline : p.persona,
            appearance: "",
            worldview: ""
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // 2026-12-14：顶栏改自绘（照用户参考图）。系统导航栏整条藏掉，
            // 顶栏直接排在**真实安全区**里 —— 不手工加 44pt 去猜状态栏高度（灵动岛机型的坑）。
            // 做法与刚上线的 `ToolsView` 完全一致，别再改回 `.navigationTitle`。
            //
            // 2026-12-14 第二次改（用户：「人家上面那个是没有遮罩的，不会遮到，
            // 内容还是在的，只是按钮压在上面」）：顶栏不再占 VStack 一行把列表顶下去，
            // 改成 ScrollView 的 `.safeAreaInset(edge: .top)` —— 起手时列表自然从顶栏下方开始，
            // 往上滑时气泡**从胶囊底下穿过去**（顶栏本身没有背景、没有渐变蒙版），
            // 只有胶囊/圆按钮那一小块盖住内容。别再给它加 `.background` 或渐变。

            ScrollViewReader { proxy in
                // 用 GeometryReader 拿视口高度，配合底部哨兵算出「离底部多远」→ 判断是否贴底。
                // iOS 16 没有 onScrollGeometryChange，只能用坐标对比这一套。
                GeometryReader { geo in
                    // 列表底边被输入栏盖住多少（正常版式下输入栏占位不浮层 → 0）
                    let coverInset = bottomCoverInset(viewportBottom: geo.frame(in: .global).maxY)
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            // 2026-12-03「Q 弹」：列表插入/删除走同一条弹簧。
                            // 只跟 `msgs.count` 走 —— 流式增量时 count 不变，不会整列表重排。
                            ForEach(Array(msgs.enumerated()), id: \.element.id) { pair in
                                // 2026-12-08「AI 整条弹出」：流式过程中先不渲染空壳气泡，
                                // 等这一轮收完（content 落定）再整条进场，不做逐字挤出来的效果。
                                // `popSlot` = 离末尾第几条（0 = 最新），用来做 40–60ms 的轻微 stagger。
                                if !isPendingAssistant(pair.element) {
                                    // 2026-12-14 微信式时间分隔：间隔 ≥5 分钟才在**这一条上方**
                                    // 插一条居中灰字（`buildTimeStamps` 里算好，这里只查表）。
                                    VStack(spacing: 0) {
                                        if let stamp = timeStamps[pair.element.id] {
                                            timeStampBar(stamp)
                                        }
                                        // 长按气泡菜单（2026-12-16 重做）：挂到 `row` 里**每一颗气泡**上 ——
                                        // 拆行后的多行回复，按哪一行就复制/引用/翻译哪一行；
                                        // 歌卡、图片、语音、邀请卡也走同一个菜单（按消息种类裁剪动作）。
                                        row(pair.element, popSlot: msgs.count - 1 - pair.offset)
                                    }
                                    .id(pair.element.id)
                                }
                            }
                            .animation(.spring(response: 0.42, dampingFraction: 0.72),
                                       value: msgs.count)

                            if sending {
                                HStack {
                                    Text("正在输入…").font(.footnote).foregroundStyle(.secondary)
                                    Spacer()
                                }
                                .padding(.horizontal, 14)
                            }
                            // 2026-12-12 输入栏补偿：只有列表**真的**被输入栏/键盘盖住时才 >0。
                            // 正常版式里输入栏在 VStack 里占位、不浮层 → coverInset 恒为 0，不留空白；
                            // 一旦哪天改成 overlay（或系统把它压到列表上），这里自动补出对应高度，
                            // 保证「最后一条的底」始终露在输入栏上沿之上。
                            if coverInset > 0 {
                                Color.clear.frame(height: coverInset)
                            }
                            // 底部哨兵：滚动目标就是**它的底边**。
                            //   · 贴底：底边 ≈ 视口底 → 距离 ≈ 0（内容不足一屏时为负数）
                            //   · 上翻：底边被推到视口底之下 → 距离 = 上翻了多少
                            Color.clear
                                .frame(height: 1)
                                .id(Self.bottomAnchorID)
                                .background(
                                    GeometryReader { g in
                                        Color.clear.preference(
                                            key: BottomEdgeKey.self,
                                            value: g.frame(in: .named("chatScroll")).maxY
                                        )
                                    }
                                )
                        }
                        // 2026-12-14：底部再多留一段「安全区」（用户：「可以再往下滑，留点安全区，
                        // 不然每次都要滑才能点到最后一个」）—— 滚到最底时最后一条气泡和输入栏之间
                        // 有 28pt 呼吸，不会贴死在输入栏上沿。顶部 .padding(.top, 10) 保持原样。
                        .padding(.top, 10)
                        .padding(.bottom, 28)
                    }
                    // 2026-12-14：顶栏改成 safeAreaInset —— 不占布局行、无背景无蒙版，
                    // 列表往上滑时从胶囊下面穿过去；起手时内容仍从顶栏下方开始。
                    .safeAreaInset(edge: .top, spacing: 0) { topBar }
                    .coordinateSpace(name: "chatScroll")
                    // 用户手动拖列表（≥5pt）→ 立刻停掉所有自动贴底，绝不把他拽回底部。
                    // 只有真正回到「距底 < 16pt」时（见下面的 onPreferenceChange）才恢复跟随。
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 5)
                            .onChanged { _ in if !stickyPaused { stickyPaused = true } }
                    )
                    .onPreferenceChange(BottomEdgeKey.self) { bottomMaxY in
                        // 距底部哨兵的距离（0 = 正好贴住；负数 = 内容不足一屏）
                        let dist = bottomMaxY - geo.size.height
                        let stick = dist < Self.stickThreshold   // 120pt ≈ 一个自己发的气泡高
                        // 只在结论变化时写状态：滚动时这个回调每帧都来，
                        // 不判等的话整页 body 会跟着每帧重算。
                        if atBottom != stick { atBottom = stick }
                        if dist < 16 && stickyPaused { stickyPaused = false }  // 真贴住了才恢复跟随
                    }
                    // 键盘弹出/收起、错误条出现/消失 → 视口高度变了，贴底时重新钉一次（不动画）。
                    // 2026-12-12 编译修复：这一段必须挂在 GeometryReader 内部才有 `geo`；
                    // 放到外面（ScrollViewReader 层）会报 cannot find 'geo' in scope。
                    .onChange(of: geo.size.height) { _ in
                        guard atBottom, !stickyPaused else { return }
                        DispatchQueue.main.async { scrollToBottom(proxy, animated: false) }
                    }
                    // 长按「定位到原文位置」：滚到被引用消息并高亮（scrollTargetBehavior 是 iOS 17，这里仍用 scrollTo）
                    .onChange(of: locateRequest) { req in
                        guard let req else { return }
                        withAnimation(.easeInOut(duration: 0.26)) {
                            proxy.scrollTo(req.target, anchor: .center)
                        }
                    }
                }
                // 首次进入：钉到最后一条的底部，**不带动画**（用户明确不要「直接滑到底」的动效）
                .onChange(of: msgs.count) { _ in
                    if !didInitialScroll {
                        didInitialScroll = true
                        stickyPaused = false
                        // 历史还没完成布局，一次 scrollTo 会落短：三拍都非动画，一次到位
                        scrollToBottom(proxy, animated: false)
                        DispatchQueue.main.async { scrollToBottom(proxy, animated: false) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                            scrollToBottom(proxy, animated: false)
                        }
                    } else if atBottom && !stickyPaused {
                        // 2026-12-10：新消息滚到底走弹簧（不是 .linear 那种生硬平移）
                        settleToBottom(proxy, animated: true)
                    }
                }
                // 流式文本（msgs.count 不变、content 变）：只在贴底时才跟随，
                // 用户往上翻历史看的时候绝不把他拽回底部。
                .onChange(of: scrollTick) { _ in
                    guard atBottom, !stickyPaused else { return }
                    settleToBottom(proxy, animated: true)
                }
                // 「正在输入…」这一行出现/消失会改内容高度：贴底时补一拍，别让最后一条被顶下去。
                .onChange(of: sending) { _ in
                    guard atBottom, !stickyPaused else { return }
                    DispatchQueue.main.async { scrollToBottom(proxy, animated: false) }
                }
            }

            if !error.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: errorIcon)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Text(error).font(.caption).foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    actionButton
                }
                .padding(.horizontal, 14)
                .transition(.opacity)
            }

            // 语音提示条（2026-12-14 重做）：转写中 / 权限与设备错误。
            // 按住录音时的提示已移到全屏 `VoiceHoldOverlay`（遮罩 + 气泡 +「松手 发语音」），这里不再重复。
            if !voiceBanner.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: voiceBusy ? "ellipsis" : "exclamationmark.circle")
                        .font(.ae(size: 12))
                    Text(voiceBanner)
                        .font(.ae(size: 12))
                    Spacer()
                }
                .foregroundStyle(voiceBannerColor)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial)
                .transition(.opacity)
            }

            // 底部悬浮区（2026-11-25 按用户参考图）：**不贴屏幕底**，左右各留 12pt。
            // 输入栏是 22pt 连续圆角的白色玻璃条（white 0.72），不是贴边的一条 `.regularMaterial`。
            VStack(spacing: 8) {
                // 悬浮胶囊「对方发了一条动态　查看」——没有未读动态时不渲染（不造假数据）
                if let moment = activeMomentPrompt {
                    momentPill(moment)
                }

                // 引用条 / 编辑条：长按「引用」「编辑」后钉在输入栏上方，发送时消费掉；× 可取消
                composerBanners

                // 输入栏（2026-12-14 晚按零砚两张参考图重做为微信式）：
                //   常态：左圆形键盘/麦克风切换 · 中间宽胶囊「按住 说话」（文字态是输入框）· 右圆形笑脸 + 「+」
                //   按住：全屏 `VoiceHoldOverlay`（遮罩 + 绿色声波气泡 +「松手 发语音」+ 底部「取消 / 滑到这里 转文字」）
                HStack(spacing: 8) {
                    // 左：圆形「键盘 ⇄ 语音」切换按钮（语音态显示键盘图标，点一下切回文字输入）
                    modeSwitchButton

                    if voiceMode {
                        holdToTalkCapsule
                    } else {
                        TextField("发消息", text: $input, axis: .vertical)
                            .lineLimit(1...4)
                            .textFieldStyle(.plain)
                            .focused($inputFocused)
                    }

                    if !voiceMode && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        // 有内容：右侧换成发送键（微信式，不多占一个位置）
                        Button { Task { await send() } } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.ae(size: 26))
                        }
                        // 按下 0.92、松手回 1（2026-12-03 用户要的「Q 弹」）
                        .buttonStyle(PressScaleButtonStyle())
                        .disabled(sending)
                        .accessibilityLabel("发送")
                    } else {
                        // 右：圆形笑脸（表情包快捷入口，点一下直接出表情包页）+ 最右圆形「+」（深底浅描边）
                        roundBarButton(icon: "face.smiling", label: "表情包") {
                            inputFocused = false
                            plusTip = ""
                            plusTab = 1          // 1 = 表情包页（见 plusPanel）
                            showPlusPanel = true
                        }
                        // 2026-12-14：面板展开时这颗按钮变「✕」——同一个位置开/关，
                        // 和面板头部（plusHeader）里的关闭键行为一致。
                        if showPlusPanel {
                            roundBarButton(icon: "xmark", label: "关闭面板") {
                                showPlusPanel = false
                            }
                        } else {
                            roundBarButton(icon: "plus", label: "打开更多面板") {
                                inputFocused = false
                                plusTab = 0
                                plusTip = ""
                                showPlusPanel = true
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                // 2026-12-15（输入栏玻璃重做）：这条输入栏原来是一块**浅灰/深蓝厚实底**
                // （tint 深 0x232630 / 浅白 + fill 0.72 / dark 0.90）—— 0.72 ≥ denseThreshold(0.30)，
                // 老系统一律退回 `.regularMaterial`（七成白），iOS 26 之外看着就是纯色实板，
                // 正是用户截图里「玻璃效果没有了、配色太雷」的来源。
                // 现在 tint 交回组件默认（浅白/深黑自适应低饱和膜），膜量降到卡片级 0.10 / 0.32：
                // 老系统走 `.ultraThinMaterial` 真磨砂（能透出背后聊天背景）；
                // iOS 26+ 这一支的 tint/fill 本就被忽略，`AEGlassSurface` 走 `.glassEffect` 液态玻璃，
                // 厚膜已移除，不会再盖死折射。圆角 22 / 内边距 / 高度不变。
                .glassSurface(
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous),
                    fillOpacity: AEGlass.cardFillOpacity,       // 0.10（原 0.72）
                    darkFillOpacity: AEGlass.cardDarkFillOpacity) // 0.32（原 0.90）
                // 发送瞬间输入条轻微回弹 0.98 → 1（2026-12-03 用户要的「Q 弹」）
                .scaleEffect(inputBounce ? 0.98 : 1)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            // 2026-12-12：量一把输入栏顶边（全局坐标）。列表若被它盖住，
            // `bottomCoverInset` 会把这段高度补到列表末尾，保证最后一条的底露在它上沿之上。
            .background(
                GeometryReader { g in
                    Color.clear.preference(
                        key: InputBarTopKey.self,
                        value: g.frame(in: .global).minY
                    )
                }
            )
        }
        // 按住说话的全屏浮层（2026-12-14 晚，参考图 2）：遮罩 + 绿色声波气泡 +「松手 发语音」
        // + 底部「取消 / 滑到这里 转文字」。只在真录起来那一刻出现（首次授权弹框时不盖屏）。
        // 浮层内部 `.allowsHitTesting(false)`：手势始终挂在下面那颗「按住 说话」胶囊上，不会被浮层截走。
        .overlay {
            if recorder.isRecording {
                VoiceHoldOverlay(levels: recorder.levels, zone: voiceZone)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: recorder.isRecording)
        // 浮层底部两枚区按钮的全局坐标 → 手势命中判定（坐标晚一帧到也没关系，到了会按当前手指位置补判）。
        .onPreferenceChange(VoiceHoldZoneFrameKey.self) { rects in
            voiceZoneRects = rects
            updateVoiceZone()
        }
        // 输入栏顶边变化 → 重算列表底部补偿（只在真的被盖住时才补）。
        .onPreferenceChange(InputBarTopKey.self) { top in
            // 2026-12-12 编译修复：本文件 1440 行有个 `private func abs(_ path: String) -> String`
            // 会遮蔽 Swift 全局 `abs` → 这里必须显式写 `Swift.abs`，否则报 String/Double 类型错误。
            if Swift.abs(top - inputBarTopY) > 0.5 { inputBarTopY = top }
        }
        // 与主页**同一张**全局背景图（2026-12-11：去掉「聊天背景单独设置」后不再有第二套），
        // 只有膜更薄（AEGlass.veilChat）；改背景请走面板里的「聊天背景」→ 同一个 ThemeSettingsView。
        // 2026-12-12：`ChatBackground()` 收敛成统一的 `.appBackground()`（膜强度都是 0，画面完全一致），
        // 这样 19 个二级页共用一个入口，不再一页一个写法。
        .appBackground()
        // 聊天页白膜压得轻：背景图看得清，文字靠气泡承载
        .appBackgroundIntensity(AEGlass.veilChat)
        // 2026-12-14：**不再有系统导航栏** —— 标题/返回/菜单全在自绘 `topBar` 里
        // （参考图：左边两行磨砂胶囊，右边一颗圆形玻璃按钮 —— 狗头那颗已按用户要求删掉）。
        // 原来这里的 `.navigationTitle` + `.navigationBarTitleDisplayMode(.inline)` 已删，
        // 顶栏排在安全区内，所以不会被灵动岛/状态栏压住。
        .hidesCapsuleDock()
        // 进聊天详情时收起底部 Dock：系统原生 tab bar 在 push 时不会自动隐藏，
        // 必须由被 push 的目的页声明；加在 ChatListView / 外层会把列表根页的 Dock 也藏掉。
        .toolbar(.hidden, for: .tabBar)
        // 2.9 返回键：系统返回箭头在部分机型/主题下不显示或点了没反应，
        // 这里给一个显式返回按钮直接调 dismiss()。**不禁用** interactivePopGesture，
        // 系统侧滑照常可用（navigationBarBackButtonHidden 只影响箭头，不影响手势）。
        .navigationBarBackButtonHidden(true)
        // 顶栏改自绘后，系统导航栏整条藏掉（否则会留一条 44pt 空白 + 压住胶囊）。
        .toolbar(.hidden, for: .navigationBar)
        // 2026-12-11：原「三点 → 自绘二级菜单（ConvMenuSheet）」整块删除。
        // 用户口径：三点直接跳角色设置整页，不要在聊天页再套一层半屏菜单。
        // 清空会话 / 置顶 / 重命名 / 导出这些仍在「聊天列表左滑」里（ChatListView 用的同一个
        // ConvMenuSheet），聊天内只保留「角色设置」这一条主路径。
        // 现在入口是 topBar 右侧那颗圆形玻璃按钮（三横线）。
        .sheet(isPresented: Binding(
            get: { shareURL != nil },
            set: { if !$0 { shareURL = nil } }
        )) {
            if let url = shareURL { ActivityView(items: [url]) }
        }
        // 多选批量「分享」：系统分享面板收纯文本（ActivityView.items 是 [Any]）
        .sheet(isPresented: Binding(
            get: { shareText != nil },
            set: { if !$0 { shareText = nil } }
        )) {
            if let text = shareText { ActivityView(items: [text]) }
        }
        .navigationDestination(isPresented: $showSettings) {
            CharacterSettingsView(persona: persona)
        }
        .navigationDestination(isPresented: $showEditProfile) {
            CharacterSettingsView(persona: persona, startInProfileEdit: true)
        }
        .navigationDestination(isPresented: $showCreatePersona) {
            PersonaCreateView { _ in
                Task { await reloadPersonaConfig() }
            }
            .environmentObject(session)
        }
        .alert("重命名备注", isPresented: $showRename) {
            TextField("给她起个名字", text: $renameText)
            Button("保存") {
                LocalStore.setAlias(persona.id, renameText)
                chatToast = "已保存备注"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只改本机显示名，不影响角色本身。")
        }
        // 多选浮条（顶部：取消/计数/全选/完成）：只在长按「多选」后出现，不占用输入栏空间。
        .overlay(alignment: .top) {
            if multiSelect {
                HStack(spacing: 10) {
                    Button("取消") { exitMultiSelect() }
                        .foregroundStyle(AE.textSecondary)
                    Spacer(minLength: 6)
                    Text("已选 \(selectedIDs.count) 条")
                        .font(.ae(size: 12.5))
                        .foregroundStyle(AE.textSecondary)
                    Spacer(minLength: 6)
                    Button("全选") { selectedIDs = Set(msgs.map { $0.id }) }
                        .foregroundStyle(AE.accent)
                    Button("完成") { exitMultiSelect() }
                        .foregroundStyle(AE.accent)
                }
                .font(.ae(size: 13, weight: .medium))
                .padding(.horizontal, 14).padding(.vertical, 10)
                // 2026-12-13：多选浮条原来是「白 0.94 实心胶囊」——浮层却是一块纯色。
                // 换成玻璃胶囊；膜量沿用 0.94（上面压着红色删除等动作，必须够实）。
                .glassSurface(
                    in: Capsule(),
                    tint: Color.adaptive(dark: Color.hex(0x262C3A), light: .white),
                    fillOpacity: 0.94,
                    darkFillOpacity: 0.94)
                .padding(.horizontal, 16)
                // 2026-12-14：顶栏改自绘后占 54pt（上 3 + 胶囊 46 + 下 5；胶囊原为 56/64），
                // 浮条原本的 56 是给系统导航栏留的，会正好压在胶囊上 → 让到顶栏下面。
                .padding(.top, 58)
            }
        }
        // 多选批量动作条（底部：复制 / 收藏 / 分享 / 删除）——截图验收要求的四项都要批量生效。
        .overlay(alignment: .bottom) {
            if multiSelect { multiSelectActionBar }
        }
        .overlay(alignment: .bottom) {
            if !chatToast.isEmpty {
                Text(chatToast)
                    .font(.ae(size: 12))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(AE.accentDeep.opacity(0.92)))
                    .padding(.bottom, 90)
                    .task {
                        try? await Task.sleep(nanoseconds: 1_600_000_000)
                        chatToast = ""
                    }
            }
        }
        // 「+」面板：2026-12-12 用户明确不要全屏（「你那个更多直接全屏了，聊天页背景还只在那里面显示」），
        // 改回半屏玻璃 sheet —— 底下的聊天页和背景图仍然看得见。
        .sheet(isPresented: $showPlusPanel) { plusPanel }
        // 「+」面板 →「气泡」：独立的半屏玻璃面板（形状 / 密度 / 字号三项都真的落到渲染处）
        .sheet(isPresented: $showBubbleSheet) { bubbleSettingsSheet }
        // 语音没转出文字 → 手动输入确认页（转不出来时宁可让用户补一句，也不发一条空语音）
        .sheet(item: $voiceDraft) { draft in
            voiceDraftSheet(draft)
                .presentationDetents([.height(360)])
                .presentationDragIndicator(.visible)
                // 只能走「取消 / 发送」：下滑关闭会绕过文件清理，留下一段没人认领的 m4a
                .interactiveDismissDisabled()
        }
        // 面板「聊天背景」→ 主题配置（push 进导航栈，不改全局设置页）
        .navigationDestination(isPresented: $showThemeSettings) {
            ThemeSettingsView()
        }
        // 长按「回溯」：调 /v1/context/recall 展示当时的几句原话 + 当时摘要/配置
        .sheet(isPresented: $showRecall) {
            ContextRecallSheet(msg: recallMsg)
                .environmentObject(session)
        }
        .onReceive(NotificationCenter.default.publisher(for: PersonaStore.changed)) { _ in
            // 角色设置在别处改了名字/头像/人设：把标题拉回最新，头像走 livePersona 自动刷新。
            let p = livePersona
            titleName = p.name
        }
        // 2026-12-14：角色设置里切了「聊天模式」（普通 ↔ 内心 OS）→ 当场刷新，不用退出重进。
        // 普通 = 一行一个气泡依次弹出（不逐字）；内心 OS = 整段一个气泡、本地逐字。
        .onReceive(NotificationCenter.default.publisher(for: .aevisChatStyleChanged)) { note in
            let pid = (note.object as? String) ?? ""
            guard pid.isEmpty || pid == persona.id else { return }
            let fresh = APIClient.outputStyle(for: chatPersona)
            guard fresh != chatStyle else { return }
            chatStyle = fresh
            // 拆行后气泡 id 会从 msgUUID 变成 msgUUID-line-N：先把它们全标成「已弹过」，
            // 否则切模式回来整屏历史气泡会重播一遍弹出动效。
            markAllPopped()
        }
        // 2026-12-13：换账号 —— 这一页可能还挂在导航栈里，先把内存里上一个人的消息换掉，
        // 重新从本机读（`LocalStore` 现在读的是当前账号目录下的 convs.json）。
        .onReceive(NotificationCenter.default.publisher(for: .aevisAccountScopeChanged)) { _ in
            msgs = LocalStore.load(pid: persona.id)
            poppedIDs = Set(msgs.map { $0.id.uuidString })
            // 换账号后消息整个换了一批（UUID 全新），时间条查表必须重算 ——
            // 只靠 `onChange(of: msgs.count)` 的话，条数恰好相同时会留着上一个人的表。
            timeStamps = Self.buildTimeStamps(msgs)
        }
        // 2026-12-11：对方主动找你（服务端 /v1/proactive/pending）会把那句话**写进本地会话**，
        // 但如果用户正停在这个聊天页，得当场把新消息接进来，不能等下次退出重进。
        .onReceive(NotificationCenter.default.publisher(for: ProactiveCenter.arrived)) { note in
            guard (note.userInfo?["pid"] as? String) == persona.id else { return }
            msgs = LocalStore.load(pid: persona.id)
            LocalStore.setUnread(persona.id, 0)
        }
        // 2026-12-13：在音乐页「分享这首歌」里点了这个角色 —— 卡片已经落盘，
        // 这里把会话重新读进来，再让 TA 就着这张卡片回一条（用户要的「卡片 + 一条消息」）。
        .onReceive(NotificationCenter.default.publisher(for: .aevisCallRecorded)) { _ in
            msgs = LocalStore.load(pid: persona.id)
        }
        .onReceive(NotificationCenter.default.publisher(for: MusicShareInbox.arrived)) { note in
            guard (note.userInfo?["pid"] as? String) == persona.id else { return }
            msgs = LocalStore.load(pid: persona.id)
            LocalStore.setUnread(persona.id, 0)
            // 已经当场接住了，别让后面的「补一次」再发一轮
            UserDefaults.standard.set(false, forKey: "aevisMusicSharePending_\(persona.id)")
            // appendText: false —— 用户那句话（如果有）分享面板已经落盘了，这里不能再插一条空消息
            Task { await performSend(text: "", appendText: false) }
        }
        // 录音到 60 秒被自动收尾：界面把这段送出去（否则文件会烂在磁盘上没人发）
        .onChange(of: recorder.autoFinishTick) { _ in
            // 60 秒自动收尾：手指还按着也不能再触发一次 begin()（`voiceHolding` 一并复位）
            voiceHolding = false
            voiceZone = .send
            voiceFinger = nil
            guard let clip = recorder.takeAutoClip() else { return }
            Task { await deliverVoice(clip) }
        }
        // 录音中途退到后台 / 被来电打断：别停在「录音中」，能收尾就收尾（文件不丢）
        .onChange(of: scenePhase) { phase in
            guard phase != .active, recorder.isRecording else { return }
            // 退后台时系统会掐掉手势，`onEnded` 不一定回来 → 这里必须复位，否则回来后再按不响
            voiceHolding = false
            voiceZone = .send
            voiceFinger = nil
            recorder.refreshInterrupted()
            if let clip = recorder.takeAutoClip() {
                Task { await deliverVoice(clip) }
            } else {
                // 还没真正断掉（系统只是压了 App）：主动收尾，回来时不会是一条半截录音
                if let clip = recorder.finish() {
                    Task { await deliverVoice(clip) }
                }
            }
        }
        // 2026-12-14：AI 邀请「一起听」→ 播放页**淡入**（整页一起听 = `MusicView`/`MusicPlayerView`）。
        //
        // 为什么是 `fullScreenCover` 而不是同层 overlay：播放页里的 X 走的是 `dismiss`，
        // 塞进 overlay 的话那个 dismiss 会**把聊天页一起弹掉**（用户点 X 直接退回会话列表），
        // 必须让它是一个真正的 presentation。上滑转场由系统决定，所以「淡入」由
        // `TogetherPlayerCover` 在内容层再做一遍（滑上来的过程中画面渐显）。
        // 全 App 只有这一条「从聊天进播放页」的路径，不再另造第二个播放页。
        .fullScreenCover(isPresented: $showTogetherPlayer) {
            TogetherPlayerCover()
        }
        .onAppear {
            // 记录「当前角色」：打开聊天清未读角标；并标记「正停在这个角色聊天页」。
            UserDefaults.standard.set(persona.id, forKey: "aevisLastPersonaID")
            LocalStore.setUnread(persona.id, 0)
            PushCenter.shared.setChatVisible(persona.id)
            reloadPersonaConfig()
            // 2026-12-12：进聊天页 = 切到这个人设 → 人设正文 + 聊天记录各推一次云。
            // QQ 机器人只认服务端的人设正文和 chat_backup，不推就永远是旧人设/旧对话。
            PersonaCloudSync.shared.onOpenPersona(livePersona, token: session.token)
        }
        .onDisappear {
            PushCenter.shared.clearChatVisible(persona.id)
            // 离开聊天页：正在录的丢掉（别把麦克风会话带出这个页面），正在放的语音停掉
            if recorder.isRecording { recorder.cancel() }
            voiceHolding = false
            voiceZone = .send
            voiceFinger = nil
            inputFocused = false
            VoicePlayer.shared.stop()
        }
        // 时间分隔条（2026-12-14）：消息数一变（新发 / 新收 / 回溯截断 / 换账号重载）
        // 就重算一次查表。流式增量只改 content 不改 count，所以不会每帧重算。
        .onChange(of: msgs.count) { _ in
            timeStamps = Self.buildTimeStamps(msgs)
        }
        .task {
            titleName = livePersona.name
            #if DEBUG
            if demo {
                let now = Date().timeIntervalSince1970
                var d1 = Msg(role: "user", content: "在吗")
                d1.ts = now - 3 * 3600
                var d2 = Msg(role: "assistant", content: "（她抬眼看你）在的，刚泡了杯茶。今天想聊点什么？")
                d2.ts = now - 3 * 3600 + 120
                var d3 = Msg(role: "user", content: "随便聊聊，今天有点累")
                d3.ts = now - 20 * 60
                var d4 = Msg(role: "assistant",
                             content: "那就别硬撑了。（把椅子往你这边挪了挪）先说说，是身体累还是心里累？")
                d4.ts = now - 20 * 60 + 90
                msgs = [d1, d2, d3, d4]
            } else {
                msgs = LocalStore.load(pid: persona.id)
            }
            #else
            msgs = LocalStore.load(pid: persona.id)
            #endif
            // 一次性构建时间分隔条（`onChange` 只在**变化后**触发，首屏得在这里算）。
            timeStamps = Self.buildTimeStamps(msgs)
            // 历史消息全部标记为"已弹过"：打开聊天页时不能让一屏气泡同时弹，
            // 那看起来像抽搐。只有这之后新到/新发的才播进场动效。
            // 2026-12-14：拆行气泡的 id 是 `msgUUID-line-N`，也要一起标掉（以前漏了）。
            markAllPopped()
            reloadPersonaConfig()
            // 2026-12-14：进页先把「当前状态」拿来（先本机缓存秒开，再拉 `GET /v1/chat/status`）。
            await loadChatStatus()
            // 2026-12-14 用户要求「每次从云端拉取，看有没有推送」：
            // 进某个角色的聊天页 = 一次独立的拉取时点（除了冷启动 / 回前台 / bootstrap 指令）。
            // 主动消息可能是在别的页面、锁屏、或后台保活没开时产生的 —— 本地记录不会自己变。
            // 必须在 `msgs` 加载**之后**拉：`ProactiveCenter` 拉到后写盘并广播 `arrived`，
            // 本页的 `onReceive` 会再把 `msgs` 读一遍，新消息当场进列表。
            Task { await ProactiveCenter.shared.poll() }
            // 2026-12-13 补一次：分享卡片是在音乐页发生的，那会儿这个聊天页可能不在（通知收不到）。
            // 面板留了一个 pending 标记，进页面时补上那一轮回复；标记当场清掉，不会重复。
            let pendingKey = "aevisMusicSharePending_\(persona.id)"
            if UserDefaults.standard.bool(forKey: pendingKey) {
                UserDefaults.standard.set(false, forKey: pendingKey)
                Task { await performSend(text: "", appendText: false) }
            }
        }
    }

    // MARK: - 「当前状态」（2026-12-14）

    /// 每角色独立的本机缓存键（先显示上次状态，网络回来再覆盖）。
    private var statusStoreKey: String { "aevisChatStatus_\(persona.id)" }

    /// 顶栏第二行：优先「当前状态」，没出过状态才退回角色签名（`tagline`）。
    private var topBarSubtitle: String {
        let s = chatStatus.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? livePersona.tagline : s
    }

    /// 把一轮回复里带来的状态写进界面 + 本机缓存。空串不动（后端没出状态时保留旧值）。
    @MainActor
    private func applyChatStatus(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        chatStatus = s
        UserDefaults.standard.set(s, forKey: statusStoreKey)
    }

    /// 进页时取状态：先本机缓存秒开，再 `GET /v1/chat/status?persona_id=` 拿最新的。
    @MainActor
    private func loadChatStatus() async {
        if chatStatus.isEmpty,
           let cached = UserDefaults.standard.string(forKey: statusStoreKey), !cached.isEmpty {
            chatStatus = cached
        }
        guard let token = session.token else { return }
        if let fresh = try? await APIClient.chatStatus(token: token, personaID: persona.id) {
            applyChatStatus(fresh)
        }
    }

    /// 「不定时打电话」开关：读 `/v1/push/autocall/self` 当前值 → 取反 → 写回。
    private func toggleAutocall() {
        guard let token = session.token, !token.isEmpty else {
            chatToast = "请先登录"
            return
        }
        Task {
            do {
                let cur = try await APIClient.request("/v1/push/autocall/self", token: token)
                let d = (cur["data"] as? [String: Any]) ?? cur
                let now = !((d["enabled"] as? Bool) ?? false)
                _ = try await APIClient.request("/v1/push/autocall/self", method: "POST",
                                                body: ["enabled": now], token: token)
                await MainActor.run {
                    chatToast = now ? "已开启：AI 会不定时给你打电话" : "已关闭：不定时来电"
                }
            } catch {
                await MainActor.run { chatToast = "开关失败：\(error.localizedDescription)" }
            }
        }
    }

    // MARK: - 顶栏（2026-12-14 按用户参考图自绘）
    //
    // 参考图口径（用户原话）：「人家的上面和下面，左边的是表情包按钮（快捷）」。
    // 上面 = 左边一颗**两行磨砂玻璃胶囊**（‹ 角色名 / 角色状态），右边**一颗圆形玻璃按钮**；
    // 系统导航栏整条藏掉（见 body 上的 `.toolbar(.hidden, for: .navigationBar)`），
    // 顶栏排在真实安全区内 —— 与刚上线的 `ToolsView.topBar` 同一套做法。
    //
    // 两个按钮的分工（别串了）：
    //   · 左胶囊（整颗可点）→ dismiss()，回会话列表；
    //   · 右① 三横线 → 角色设置整页（`showSettings`），原三点菜单的位置。
    //
    // 2026-12-14（用户原话「聊天框上面的那个狗头就不要了」）：原来右边是**两颗**
    // 圆形玻璃按钮（狗头 + 三横线），狗头那颗已删掉 —— 表情包入口仍然在
    // 输入栏左边的猫头、「+」面板的「表情包」块里，没有少能力，只是顶栏不再重复摆一个。
    private var topBar: some View {
        HStack(spacing: 8) {
            // 主标题沿用原有优先级：本地备注名优先，没备注才用角色本名。
            // 副标题 = 「当前状态」（每轮由模型重新出，见 `chatStatus`），不是人设签名；
            // 还没出过状态（新角色 / 首次打开）时才退回 `Persona.tagline` 兜底，
            // 两者都为空时 `AEBackPillTwoLine` 自己不渲染那一行 —— 不编默认文案。
            AEBackPillTwoLine(
                title: titleName.isEmpty ? livePersona.name : titleName,
                subtitle: topBarSubtitle,
                accessibilityText: "返回聊天列表"
            ) { dismiss() }

            Spacer(minLength: 0)

            // 菜单 → 角色设置整页（原 `.ellipsis.circle` 的行为原样保留）
            // 语音通话（2026-12-18，用户口径）：
            //   · 电话图标 → 弹出选择：App 内直接通话 / 让 AI 给我打电话（系统来电）
            //   · 三横线 → 直接进「角色设置」（不定时打电话在角色设置里）
            ChatTopCircleButton(action: { showCallMenu = true }) {
                Image(systemName: "phone.fill")
                    .font(.ae(size: 16, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
            }
            .accessibilityLabel("语音通话")
            .confirmationDialog("怎么打这通电话？", isPresented: $showCallMenu, titleVisibility: .visible) {
                Button("在 App 内直接通话") {
                    CallSession.shared.start(persona: livePersona)
                }
                Button("让 AI 打电话给我（系统来电）") {
                    CallSession.shared.startVoIPCallback(persona: livePersona)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("「让 AI 打电话给我」会退到桌面，几秒后弹出系统来电。")
            }

            ChatTopCircleButton(action: { showSettings = true }) {
                Image(systemName: "line.3.horizontal")
                    .font(.ae(size: 16, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
            }
            .accessibilityLabel("角色设置")
        }
        // 2026-12-14：胶囊从 56 收到 46、右边少一颗按钮，上下留白跟着收一点。
        .padding(.horizontal, 14)
        .padding(.top, 3)
        .padding(.bottom, 5)
    }

    // MARK: - 滚到底（2026-12-12：修「发完消息没到最底」）
    //
    // 用户口径：「发消息的话你要到最底，以**最后一条消息的底**为标准，不是上面那个底」。
    // 三处根治：
    //   1. 滚动目标从 `msgs.last.id` 换成底部哨兵 —— 发送后立刻追加的空 assistant 占位
    //      是**不渲染**的（`isPendingAssistant`），`scrollTo(last.id)` 命不中 id，整次静默失效；
    //   2. 哨兵上方留出「输入栏盖住的高度」（正常版式下为 0），滚到哨兵底边 = 最后一条完整可见；
    //   3. 三拍贴底（立刻 + 下一 runloop + 160ms），解决新行/长文本还没布局完就滚、落短的问题。

    /// 滚到「最后一条消息的底部」。
    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool, fast: Bool = false) {
        let go = { proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom) }
        if animated {
            withAnimation(.spring(response: fast ? 0.22 : 0.36,
                                  dampingFraction: fast ? 0.95 : 0.86)) { go() }
        } else {
            go()
        }
    }

    /// 三拍贴底。每一拍之前都看 `stickyPaused`：用户这期间动手往上翻，
    /// 后两拍直接放弃 —— 宁可少贴一次，也不能把人从历史里拽回来。
    private func settleToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        scrollToBottom(proxy, animated: animated)
        DispatchQueue.main.async {
            guard !stickyPaused else { return }
            scrollToBottom(proxy, animated: animated, fast: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            guard !stickyPaused else { return }
            scrollToBottom(proxy, animated: animated, fast: true)
        }
    }

    /// 列表底部被输入栏/键盘盖住的高度。
    /// 正常版式：输入栏在 `VStack` 里占位、不浮层 → 返回 0（不会凭空多出一块空白）。
    /// 只有真的压在列表上时（改成 overlay / 系统压上来）才返回覆盖高度，最多 320pt 兜底。
    private func bottomCoverInset(viewportBottom: CGFloat) -> CGFloat {
        guard inputBarTopY > 0 else { return 0 }
        let overlap = viewportBottom - inputBarTopY
        guard overlap > 1 else { return 0 }
        return min(overlap, 320)
    }

    // MARK: - 每角色配置读取

    /// 把所有现存消息（含普通模式拆行后的 `msgUUID-line-N` 气泡 id）标记为「已弹过」。
    /// 打开聊天页 / 切换聊天模式重排时调用：历史不重播进场动效，只有新消息才弹。
    @MainActor
    private func markAllPopped() {
        var ids = Set(msgs.map { $0.id.uuidString })
        for m in msgs where m.role == "assistant" {
            // 按实际行数预标记（普通模式才会拆行）；多标 1 个兜底即可，不必硬塞 64 个。
            let n = m.content.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            for i in 0..<n { ids.insert("\(m.id.uuidString)-line-\(i)") }
        }
        poppedIDs = ids
    }

    /// 从 UserDefaults 读该角色选的模型与温度（角色设置页保存后返回会重新触发）。
    @MainActor
    private func reloadPersonaConfig() {
        selectedModelID = UserDefaults.standard.string(forKey: modelKey) ?? ""
        // 2026-12-14：聊天模式也一起刷新（普通 / 内心 OS）。
        chatStyle = APIClient.outputStyle(for: chatPersona)
        // 温度：没存过用 1.0（object 判空，避免把 0 当成未设置）
        if let t = UserDefaults.standard.object(forKey: tempKey) as? Double {
            temperature = t
        } else {
            temperature = 1.0
        }
        // 拉一次模型默认值（公开接口，失败就用 deepseek-flash 兜底，不阻塞聊天）
        Task {
            if let list = try? await APIClient.llmModels() {
                await MainActor.run { modelDefaultID = list.defaultID }
            }
        }
    }

    // MARK: - 「+」半屏面板（2026-12-12：从全屏 cover 改回半屏玻璃 sheet）
    //
    // 用户原话：「聊天页点击加号的话，你那个更多直接全屏了，聊天页背景还只在那里面显示」——
    // 所以不再用整屏深色铺满，改成 `GlassBackdrop()` 磨砂玻璃 + 400pt 半屏。
    // 版式：玻璃背板 → 顶部「更多 + ×」→ 功能网格（自适应 4 列）→ 底部安全区留白。
    // 第 2 页是表情包、第 3 页是音乐（都从网格里点进去，顶部出现返回键）；
    // 表情包数据走广场 `/v1/emoji/list`，音乐数据走本机播放器 + 网易云已有接口（见 `ChatMusic.swift`）。
    // 网格里只摆客户端**已经具备**的能力：相册（`/v1/media` 上传）、表情包、音乐、语音、聊天背景、气泡。
    // 配色一律走 `AE.*` 语义色，不再硬编码 `.white` —— 半屏后面是浅色聊天页时白字会看不见。

    /// 当前会话角色的显示名（标题名优先），「分享给他」/ 提示文案用。
    private var chatDisplayName: String {
        let n = titleName.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? livePersona.name : n
    }

    @ViewBuilder
    private var plusPanel: some View {
        ZStack {
            GlassBackdrop()
            VStack(spacing: 0) {
                plusHeader
                ScrollView(showsIndicators: false) {
                    if plusTab == 0 {
                        plusGrid
                    } else if plusTab == 1 {
                        stickerGallery
                    } else {
                        // 「+」→「音乐」：点某首歌 → onPick 弹下面的二级菜单（不会一点就直发）
                        ChatMusicPickerView(personaName: chatDisplayName) { song in
                            musicPickNote = ""
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                                musicPick = song
                            }
                        }
                    }
                }
            }
            // 二级菜单（分享给他 / 试听一下 / 取消）：盖在整张面板之上，不跟着歌曲列表滚走
            if let song = musicPick {
                ChatMusicActionCard(song: song,
                                    personaName: chatDisplayName,
                                    note: $musicPickNote,
                                    onShare: { shareSongToChat(song, note: musicPickNote) },
                                    onPreview: { previewSongInChat(song) },
                                    onCancel: {
                                        withAnimation(.easeInOut(duration: 0.18)) { musicPick = nil }
                                    })
            }
        }
        // 半屏 + 清底：`presentationBackground(.clear)` 才能让上面的 GlassBackdrop 透出后面的聊天页
        .presentationDetents([.height(400)])
        .presentationDragIndicator(.visible)
        // `.presentationBackground` 是 iOS 16.4+，走工程里的兼容包装，禁止裸调用（run 173 炸过）
        .sheetClearBackground()
        .task { await loadStickerPacks() }
        // 相册选完图：立刻上传，成功就落一条图片消息；失败只在面板里写一行提示，不打断
        .onChange(of: photoItem) { item in
            guard let item else { return }
            Task { await sendPhoto(item) }
        }
        // 面板被关掉（× / 下滑 / 选完分享自动收）：清掉二级菜单状态，下次打开是干净的
        .onDisappear {
            musicPick = nil
            musicPickNote = ""
        }
    }

    /// 顶部一行：左标题（表情包 / 音乐页多一个返回），右侧「×」关闭 —— 微信那种明确的关闭键。
    private var plusHeader: some View {
        HStack(spacing: 8) {
            if plusTab != 0 {
                Button {
                    plusTab = 0
                    musicPick = nil
                    musicPickNote = ""
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.ae(size: 16, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回功能面板")
            }
            Text(plusTab == 0 ? "更多" : (plusTab == 1 ? "表情包" : "音乐"))
                .font(.ae(size: 17, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Spacer(minLength: 0)
            Button { showPlusPanel = false } label: {
                Image(systemName: "xmark")
                    .font(.ae(size: 14, weight: .bold))
                    .foregroundStyle(AE.accent)
                    .frame(width: 34, height: 34)
                    // 2026-12-13：`Circle().fill(accent 0.12)` 实心小圆 → 玻璃圆钮。
                    .glassSurface(in: Circle(), tint: AE.accent, fillOpacity: 0.12,
                                  glassTint: AE.accent, interactive: true)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 6)
    }

    /// 功能网格：图标（圆角方块）+ 小字，`adaptive` 让 4 列在不同机型上自动落成 4 / 5 列。
    private var plusGrid: some View {
        VStack(spacing: 14) {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 72, maximum: 108), spacing: 14)],
                spacing: 18
            ) {
                // 相册：走系统选图（PhotosPicker），选中后上传 /v1/media，与安卓「相册」同一行为
                PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                    plusTile(icon: "photo.on.rectangle", label: "相册")
                }
                .buttonStyle(.plain)

                Button { plusTab = 1 } label: {
                    plusTile(icon: "face.smiling", label: "表情包")
                }
                .buttonStyle(.plain)

                // 音乐（2026-12-14 用户：「加号处再加一个音乐，可以在里面直接点内容分享给他」）：
                // 点进去是本面板的第 3 页（`ChatMusicPickerView`）—— 列歌单 / 搜歌，点歌弹二级菜单。
                Button {
                    musicPick = nil
                    musicPickNote = ""
                    plusTab = 2
                } label: {
                    plusTile(icon: "music.note", label: "音乐")
                }
                .buttonStyle(.plain)

                Button {
                    showPlusPanel = false
                    // 这里是用户**主动点「语音」磁贴**（确有进语音态的语义），故保留 true。
                    // 默认入口已在 :158 改为文字态，两者不冲突：进来默认文字，点语音才进语音。
                    voiceMode = true
                } label: {
                    plusTile(icon: "mic", label: "语音")
                }
                .buttonStyle(.plain)

                Button {
                    // 先收面板再 push，避免「正要关闭又被导航顶出来」；
                    // 0.28s ≈ sheet 收起时长（比原来的全屏 cover 快），用户视觉上就是「点进去」。
                    showPlusPanel = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                        showThemeSettings = true
                    }
                } label: {
                    plusTile(icon: "paintbrush", label: "聊天背景")
                }
                .buttonStyle(.plain)

                // 气泡设置（2026-12-14 用户：「加号，那个就是聊天气泡也要在那的」）：
                // 和「聊天背景」同一套「先收面板再开下一个」的做法，避免 sheet 套 sheet。
                Button {
                    showPlusPanel = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                        showBubbleSheet = true
                    }
                } label: {
                    plusTile(icon: "bubble.left.and.bubble.right", label: "气泡")
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)

            if photoBusy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(photoStage).font(.ae(size: 12))
                }
                .foregroundStyle(AE.textSecondary)
            }
            if !plusTip.isEmpty {
                Text(plusTip)
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 28)
    }

    /// 单个功能块：60×60 圆角方块底 + SF Symbol + 下方小字（微信加号面板的形态）。
    ///
    /// 2026-12-13（液态玻璃补全）：底板原来是 `RoundedRectangle(16).fill(accent 0.12)` ——
    /// 加号面板里四块全是一样的扁平紫灰方块。改成玻璃底座（图标从 `overlay` 变成直接坐在
    /// 玻璃上，热区 / 尺寸 / 圆角 16 完全不变）。
    private func plusTile(icon: String, label: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.ae(size: 22, weight: .regular))
                .foregroundStyle(AE.accent)
                .frame(width: 60, height: 60)
                .glassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous),
                              tint: AE.accent, fillOpacity: 0.12,
                              glassTint: AE.accent, interactive: true)
            Text(label)
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    // MARK: - 「气泡」设置面板（2026-12-14）
    //
    // 用户原话：「你最好是分开来，和那个玻璃也要做一下，它这个气泡调节也可以做」——
    // 所以不塞进「更多」网格里就地展开，而是**独立**一块半屏玻璃面板（430pt），
    // 材质/清底/圆钮完全照 `plusPanel` 抄（`GlassBackdrop()` + `sheetClearBackground()`），
    // 不另造一套玻璃。三项全部是真设置，分别落在：
    //   · 形状 → `bubbleRadiusStored`（渲染处 `bubbleRadius`，本文件气泡 4 处圆角）
    //   · 密度 → `bubbleCompact`（渲染处内边距 9/6 ↔ 12/9）
    //   · 字号 → `msgSize`（渲染处 `fontSize` = `AE.chatFont`）
    // 顶部那条预览用的就是同一套 圆角 / 内边距 / 字号，改哪个都能当场看见。

    @ViewBuilder
    private var bubbleSettingsSheet: some View {
        ZStack {
            GlassBackdrop()
            VStack(spacing: 0) {
                bubbleHeader
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        bubblePreview
                        bubbleSection("气泡形状", options: ["柔和", "标准", "方正"],
                                      index: bubbleRadiusIndex)
                        bubbleSection("气泡密度", options: ["紧凑", "标准"],
                                      index: bubbleCompactIndex)
                        bubbleSection("字号", options: ["小", "标准", "大"],
                                      index: $msgSize)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                }
            }
        }
        .presentationDetents([.height(430)])
        .presentationDragIndicator(.visible)
        // 同 `plusPanel`：`.presentationBackground(.clear)` 是 16.4+，只能走兼容包装
        .sheetClearBackground()
    }

    /// 顶部一行：左「气泡」+ 右侧玻璃「×」（形态照 `plusHeader`）。
    private var bubbleHeader: some View {
        HStack(spacing: 8) {
            Text("气泡")
                .font(.ae(size: 17, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Spacer(minLength: 0)
            Button { showBubbleSheet = false } label: {
                Image(systemName: "xmark")
                    .font(.ae(size: 14, weight: .bold))
                    .foregroundStyle(AE.accent)
                    .frame(width: 34, height: 34)
                    .glassSurface(in: Circle(), tint: AE.accent, fillOpacity: 0.12,
                                  glassTint: AE.accent, interactive: true)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 6)
    }

    /// 实时预览：一条对方发来的假消息，圆角 / 内边距 / 字号与聊天页**同一套表达式**。
    private var bubblePreview: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("今天几点回来？")
                .font(.ae(size: fontSize))
                .lineSpacing(fontSize * 0.45)
                .padding(.horizontal, bubbleCompact ? 9 : 12)
                .padding(.vertical, bubbleCompact ? 6 : 9)
                .background(RoundedRectangle(cornerRadius: bubbleRadius, style: .continuous)
                    .fill(bubbleFill(mine: false)))
                .clipShape(RoundedRectangle(cornerRadius: bubbleRadius, style: .continuous))
                .animation(.spring(response: 0.28, dampingFraction: 0.85), value: bubbleRadiusStored)
                .animation(.spring(response: 0.28, dampingFraction: 0.85), value: bubbleCompact)
                .animation(.easeInOut(duration: 0.2), value: msgSize)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        // 预览底板：一层玻璃卡（浅 0.06），让半透气泡有东西可透，不悬空。
        .glassSurface(cornerRadius: 18, tint: AE.accent, fillOpacity: 0.06,
                      darkFillOpacity: 0.10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("气泡预览：今天几点回来？")
    }

    /// 一块设置：13pt 灰标题 + 一排玻璃胶囊选项。
    private func bubbleSection(_ title: String, options: [String], index: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.ae(size: 13))
                .foregroundStyle(AE.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            bubbleOptionRow(options, index: index)
        }
    }

    /// 选项胶囊（`SettingsSegment` 的形态）：玻璃槽 + 白色滑块，滑块是指示器所以保持实色。
    private func bubbleOptionRow(_ options: [String], index: Binding<Int>) -> some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                let on = index.wrappedValue == i
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        index.wrappedValue = i
                    }
                } label: {
                    Text(options[i])
                        .font(.ae(size: 13.5, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? AE.textPrimary : AE.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.adaptive(dark: Color.hex(0x3C4256), light: .white))
                                    .shadow(color: Color.black.opacity(0.07), radius: 3, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .glassSurface(cornerRadius: 12, tint: AE.accent, fillOpacity: 0.16,
                      darkFillOpacity: 0.22)
    }

    /// 圆角三档 → 写回**半径本身**（24 / 20 / 12），脏数据在 `bubbleRadius` 里兜 20。
    /// 显式写 `Binding<Int>` + get 用单表达式：多语句闭包容易触发
    /// 「unable to infer complex closure return type」，这里不留这个坑。
    private var bubbleRadiusIndex: Binding<Int> {
        Binding<Int>(
            get: { bubbleRadiusStored == 24 ? 0 : (bubbleRadiusStored == 12 ? 2 : 1) },
            set: { i in bubbleRadiusStored = i == 0 ? 24 : (i == 2 ? 12 : 20) }
        )
    }

    /// 密度两档 ↔ 现有 `bubbleCompact`（0 = 紧凑 9/6，1 = 标准 12/9）。
    private var bubbleCompactIndex: Binding<Int> {
        Binding<Int>(
            get: { bubbleCompact ? 0 : 1 },
            set: { i in bubbleCompact = (i == 0) }
        )
    }

    /// 表情包页：仍是广场数据（先硬缓存后服务端），点一下直接发到聊天里。
    @ViewBuilder
    private var stickerGallery: some View {
        VStack(spacing: 12) {
            if stickerLoading && stickerPacks.isEmpty {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在读取表情包…")
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
            } else if stickerPacks.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "face.smiling")
                        .font(.ae(size: 34))
                        .foregroundStyle(AE.textSecondary)
                    Text("还没有下载的表情包")
                        .font(.ae(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                    Text("表情包来自表情包广场，下载后就能在这里发。")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                    Button { openStickerPlaza() } label: {
                        Text("去表情包广场下载")
                            .font(.ae(size: 12.5, weight: .semibold))
                            // 白字是刻意的：底是实色 `AE.accentDeep` 深墨靛蓝，浅色模式下也必须白
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 16).frame(height: 36)
                            .background(AE.accentDeep, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
            } else {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(stickerPacks) { pack in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                CachedRemoteImage(
                                    url: APIClient.mediaURL(pack.cover),
                                    scope: "pack:\(pack.id)"
                                ) {
                                    RoundedRectangle(cornerRadius: 6).fill(AE.textSecondary.opacity(0.12))
                                }
                                .frame(width: 24, height: 24)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                Text(pack.name)
                                    .font(.ae(size: 13, weight: .semibold))
                                    .foregroundStyle(AE.textPrimary)
                                Spacer(minLength: 0)
                            }
                            LazyVGrid(
                                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5),
                                spacing: 8
                            ) {
                                ForEach(Array(pack.items.enumerated()), id: \.offset) { pair in
                                    Button { sendSticker(pair.element) } label: {
                                        CachedRemoteImage(
                                            url: APIClient.mediaURL(pair.element),
                                            scope: "pack:\(pack.id):\(pair.offset)"
                                        ) {
                                            RoundedRectangle(cornerRadius: 10).fill(AE.textSecondary.opacity(0.12))
                                        }
                                        .frame(height: 54)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    }
                                    .buttonStyle(AevisPressStyle(scale: 0.94))
                                    .accessibilityLabel("发送表情")
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 14)
            }

            if !stickerTip.isEmpty {
                Text(stickerTip)
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 28)
    }

    /// 相册选图 → 压到长边 1080 → **本地 Vision OCR 识别文字** → 上传 `/v1/media` → 落一条图片消息。
    ///
    /// 2026-12-16（用户：「发图片……本地转 OCR 上传」）：后端 `/v1/llm/chat` 只稳定收纯文本正文，
    /// 所以图片先在**本机**用苹果 Vision 认出文字（`Self.recognizeText`）：
    ///   · 图片本身照旧上传 `/v1/media`（气泡要显示这张图，和原来一样）；
    ///   · 识别到的文字写进 `Msg.ocr`，发给模型时由 `modelContent` 展开成 `[图片] 识别文字`；
    ///   · 有文字 → 立刻走一轮 `performSend`（`appendText: false`，不重复插文本消息）让 TA 回话；
    ///   · 识别失败 / 没文字 → **回退原流程**：只落一条图片消息，不拿「[图片]」去打扰模型。
    @MainActor
    private func sendPhoto(_ item: PhotosPickerItem) async {
        defer { photoItem = nil }
        guard let token = session.token, !token.isEmpty else {
            plusTip = APIError.userFacingMessage(code: 4401) + "后再发图片"
            return
        }
        photoBusy = true
        photoStage = "正在识别图片文字…"
        defer { photoBusy = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let raw = UIImage(data: data) else {
                plusTip = "这张图片读不出来，换一张试试"
                return
            }
            let small = Self.shrunk(raw, maxSide: 1080)
            guard let jpg = small.jpegData(compressionQuality: 0.82) else {
                plusTip = "图片压缩失败，换一张试试"
                return
            }
            // 本地 OCR（Vision，后台队列；失败/无文字返回空串，不影响后面的上传）
            let ocr = await Self.recognizeText(in: small)
            let recognized = ocr.trimmingCharacters(in: .whitespacesAndNewlines)
            photoStage = "正在上传图片…"
            let path = try await APIClient.uploadImage(
                token: token, data: jpg, filename: "chat.jpg")
            var m = Msg(role: "user", content: "[图片]")
            m.img = abs(path)
            if !recognized.isEmpty { m.ocr = recognized }
            msgs.append(Self.stamped(m))
            LocalStore.save(pid: persona.id, msgs: msgs)
            atBottom = true
            stickyPaused = false
            plusTip = ""
            showPlusPanel = false
            if recognized.isEmpty {
                // 回退原流程：没识别到文字就只发图（本地图片消息），不把「[图片]」发给模型
                chatToast = "图片里没识别到文字，已发送图片"
            } else {
                // 正文由 modelContent 展开成 OCR 文字，这一轮不用再插一条用户文本
                await performSend(text: "", allowLineRetry: true, appendText: false)
            }
        } catch {
            plusTip = "图片上传失败，请重试"
        }
    }

    /// 本地 OCR（2026-12-16）：苹果 Vision `VNRecognizeTextRequest`，识别图片里的文字。
    ///
    /// 口径 / 设备差异：
    /// - `recognitionLevel = .accurate` + `usesLanguageCorrection = true`，语言 `zh-Hans` + `en-US`；
    /// - 在后台队列（`DispatchQueue.global(qos: .userInitiated)`）跑 `VNImageRequestHandler`，不阻塞主线程；
    /// - 结果按 `boundingBox.midY` 从大到小排（Vision 坐标原点在左下）后按行拼接；
    /// - **模拟器**：Vision 文本识别依赖宿主系统 / 语言包，部分模拟器首次会慢或不支持中文，
    ///   `perform` 抛错时这里直接返回空串，调用方回退「只发图」原流程；真机（A12 及以上）走
    ///   端上模型，中文/英文正常，1080px 图通常 0.3–1.5s；
    /// - 识别不到文字同样返回空串，绝不抛错打断发图。
    private static func recognizeText(in image: UIImage) async -> String {
        guard let cg = image.cgImage else { return "" }
        return await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "en-US"]
                request.usesLanguageCorrection = true
                let handler = VNImageRequestHandler(cgImage: cg, options: [:])
                do {
                    try handler.perform([request])
                    let lines: [String] = (request.results ?? [])
                        .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
                        .compactMap { $0.topCandidates(1).first?.string }
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    cont.resume(returning: lines.joined(separator: "\n"))
                } catch {
                    // 模拟器语言包缺失 / 识别器不可用等：返回空串走回退
                    cont.resume(returning: "")
                }
            }
        }
    }

    /// 长边缩到 `maxSide`（相册原图动辄十几 MB，聊天里最大只显示 120pt）。
    private static func shrunk(_ img: UIImage, maxSide: CGFloat) -> UIImage {
        let w = img.size.width, h = img.size.height
        let longest = max(w, h)
        guard longest > maxSide, longest > 0 else { return img }
        let k = maxSide / longest
        let size = CGSize(width: w * k, height: h * k)
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            img.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// 广场表情包：先读硬缓存（预加载已落盘），再拿服务端最新结果覆盖；失败留旧值。
    private func loadStickerPacks() async {
        await MainActor.run { stickerLoading = true }
        var packs = APIClient.cachedJSON(.emojiPacks)
            .map(APIClient.parseEmojiPacks) ?? []
        if let fresh = try? await APIClient.emojiPacks(token: session.token) { packs = fresh }
        await MainActor.run {
            stickerPacks = packs
            stickerLoading = false
        }
    }

    /// 没有下载包时给一个明确入口，而不是空壳。用通知让主页切到广场表情包 tab。
    private func openStickerPlaza() {
        showPlusPanel = false
        NotificationCenter.default.post(
            name: CharacterSettingsView.openStickerPlaza,
            object: nil
        )
    }

    /// 点表情 → 作为一条图片消息落盘并出现在聊天里。
    /// 后端 SSE 目前只收文本，所以这是本地插入并说明；不假装已发到云端。
    @MainActor
    private func sendSticker(_ raw: String) {
        guard let url = APIClient.mediaURL(raw) else {
            stickerTip = "这个表情没有可用地址，暂时发不了"
            return
        }
        var m = Msg(role: "user", content: "[表情]")
        m.img = url.absoluteString
        msgs.append(Self.stamped(m))
        LocalStore.save(pid: persona.id, msgs: msgs)
        showPlusPanel = false
        atBottom = true
        stickyPaused = false
    }

    /// 这一轮 AI 回复还一个字都没出（占位气泡 content / reasoning 都为空、也没在流式）→ 列表里先不渲染。
    /// 2026-12-30（build 178）：改成真正流式显示 —— 已经收到思考或正文增量、或正在接收中的那条，
    /// 不再隐藏，边到边显示（之前的「本地逐字回放」已取消）。
    private func isPendingAssistant(_ m: Msg) -> Bool {
        m.role == "assistant"
            && m.invite.isEmpty
            && m.call.isEmpty
            && m.id != streamingID
            && m.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && m.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - 时间分隔条（2026-12-14，微信式）

    /// 相邻两条消息间隔 ≥ 5 分钟才插一条时间（微信的规则）。
    static let timeStampGap: TimeInterval = 5 * 60

    /// 12pt 灰字、居中、上下留白。颜色走 `AE.textSecondary`（浅 #6B7183 / 深 #9EA2AE，
    /// 浅色白底 4.87:1，两套模式都读得清），不加底色 —— 和微信一样是一条纯文字。
    @ViewBuilder
    private func timeStampBar(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 12))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 2)
            .padding(.bottom, 4)
            .accessibilityLabel("消息时间 \(text)")
    }

    /// 预计算「哪几条消息要显示时间、显示什么」。O(n)，只在进页 / 消息数变化时跑一次。
    ///
    /// 规则：
    /// - 第一条**有时间戳**的消息总是显示；
    /// - 之后每条与上一条间隔 ≥5 分钟才显示（同一天连着说的短间隔消息不重复）；
    /// - `ts <= 0`（升级前的老数据，没有 `t` 字段）一律不显示，绝不编时间。
    static func buildTimeStamps(_ msgs: [Msg], now: Date = Date()) -> [UUID: String] {
        guard !msgs.isEmpty else { return [:] }
        var out: [UUID: String] = [:]
        var prev: Double = 0
        var firstStamped = true
        for m in msgs {
            let ts = m.ts
            if ts > 0 {
                let need = firstStamped || prev <= 0 || ts - prev >= timeStampGap
                if need { out[m.id] = timeStampText(ts, now: now) }
                firstStamped = false
            }
            // 未知时间戳（0）也写回 prev：下一条会强制显示一条时间，帮助用户重建时间感
            prev = ts
        }
        return out
    }

    /// 今天 `HH:mm` / 昨天 `昨天 HH:mm` / 今年 `M月d日 HH:mm` / 更早 `yyyy年M月d日 HH:mm`。
    static func timeStampText(_ ts: Double, now: Date = Date()) -> String {
        let d = Date(timeIntervalSince1970: ts)
        let cal = Calendar.current
        if cal.isDateInToday(d) { return StampFormat.clock.string(from: d) }
        if cal.isDateInYesterday(d) { return "昨天 " + StampFormat.clock.string(from: d) }
        if cal.component(.year, from: d) == cal.component(.year, from: now) {
            return StampFormat.monthDay.string(from: d)
        }
        return StampFormat.yearMonthDay.string(from: d)
    }

    /// 时间条用的三个 formatter（`DateFormatter` 构造很贵，别在循环里 new）。
    private enum StampFormat {
        static let clock: DateFormatter = make("HH:mm")
        static let monthDay: DateFormatter = make("M月d日 HH:mm")
        static let yearMonthDay: DateFormatter = make("yyyy年M月d日 HH:mm")

        private static func make(_ format: String) -> DateFormatter {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = format
            return f
        }
    }

    /// 给内存里的消息补一个「写入本机」的秒级时间戳。
    ///
    /// `LocalStore.save` 只给**磁盘行**补 `t`，内存里的 `Msg.ts` 还是 0 ——
    /// 时间分隔条读的是内存数组，所以新发 / 新收的消息必须在 append 时就带上，
    /// 否则要退出重进（重新从磁盘加载）才看得到时间。已有值的消息不覆盖。
    static func stamped(_ m: Msg) -> Msg {
        guard m.ts <= 0 else { return m }
        var c = m
        c.ts = Date().timeIntervalSince1970
        return c
    }

    @ViewBuilder
    private func row(_ m: Msg, popSlot: Int = 0) -> some View {
        // 2026-12-31：通话记录由自身方向决定归属——我拨出的当「我方消息」排右侧（右上角、我这边），
        // 对方打来的仍按 assistant 排左侧（左上角、角色头像旁）。
        let mine = m.role == "user" || isOutboundCall(m)
        // 2.71：chat 模式下 assistant 的一行一句拆成多个气泡；只改渲染层。
        // narrative 保持整段一个气泡；我的消息、表情包都不拆。
        let lines = bubbleLines(m, mine: mine)
        // 单气泡文案（我发的是原文；对方走 cleanGlyphs 清不可见字符）
        let singleText = mine ? m.content : Self.cleanGlyphs(m.content)
        let bubbleAlign: HorizontalAlignment = mine ? .trailing : .leading
        // 头像与气泡之间 8pt（2026-12-10 按用户要求收窄，原来 10pt 显得两团各说各话）
        HStack(alignment: .top, spacing: 8) {
            if !mine && avatarMode != 2 {
                // 对方头像：统一走 PersonaAvatar（local:// 本地文件 → 远程 → 哈希色占位）。
                // 同一条回复拆出的多行共用这一个头像，视觉上仍是一组。
                PersonaAvatar(persona: livePersona, size: Self.avatarSize,
                              scope: "persona:\(persona.id)")
            }
            if mine { Spacer(minLength: 40) }

            // 2026-12-16：气泡 / 引用块 / 译文栏竖排成一组；长按菜单挂在**每一颗气泡**上，
            // 拆行后的回复按哪一行就复制/引用/翻译哪一行（之前整条消息一个菜单，按行对不上）。
            VStack(alignment: bubbleAlign, spacing: 5) {
                // 2026-12-30（build 178）：深度思考过程（reasoning_content）。
                // 流式接收中自动展开、实时显示；收完后折叠成一行「已深度思考」，点开可看回放。
                // 仅当这条消息真的有思考内容、或它正在流式中才显示。
                if !mine && (!m.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             || m.id == streamingID) {
                    thinkingPanel(m)
                }
                if lines.count > 1 {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { pair in
                            bubble(m, text: pair.element, mine: mine,
                                   bubbleID: "\(m.id.uuidString)-line-\(pair.offset)",
                                   popSlot: popSlot + pair.offset)
                                .contextMenu {
                                    bubbleActionMenu(for: m, text: pair.element)
                                }
                        }
                    }
                } else if !singleText.isEmpty || m.id != streamingID {
                    // 流式中正文还没到（只有思考）时不画空气泡；思考面板自己说明进度。
                    bubble(m, text: singleText, mine: mine,
                           bubbleID: m.id.uuidString, popSlot: popSlot)
                        .contextMenu {
                            bubbleActionMenu(for: m, text: singleText)
                        }
                }

                // 截图验收：被引用的原文以小块贴在消息气泡下方：`昵称: [内容/缩略图]`
                if !m.quote.isEmpty { quoteCard(for: m) }

                if !m.translation.isEmpty && !hiddenTranslations.contains(m.id) {
                    translationBar(m.translation)
                } else if translatingIDs.contains(m.id) {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.small)
                        Text("翻译中…")
                            .font(.ae(size: 11))
                            .foregroundStyle(AE.textSecondary)
                    }
                    .padding(.horizontal, 4)
                }
            }

            if !mine { Spacer(minLength: 40) }
            if mine && avatarMode == 0 {
                // 「我」的头像：本机选的（`local://`）读文件，老服务端路径走远程硬缓存；
                // 都没有就按账号哈希出稳定色占位。
                avatar(session.avatar, name: sessionDisplayName,
                       seed: session.email.isEmpty ? "me" : session.email,
                       scope: "avatar:me")
            }
        }
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(highlightID == m.id
                      ? AE.accent.opacity(0.28)
                      : (multiSelect && selectedIDs.contains(m.id)
                         ? AE.accent.opacity(0.20) : Color.clear))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard multiSelect else { return }
            if selectedIDs.contains(m.id) { selectedIDs.remove(m.id) }
            else { selectedIDs.insert(m.id) }
        }
    }

    /// 引用块（截图3）：贴在消息气泡下方的小块，`发送者: [内容/缩略图]`。
    /// 图片/歌卡引用显示 26pt 缩略图，文字引用显示最多两行摘要。
    private func quoteCard(for m: Msg) -> some View {
        HStack(alignment: .center, spacing: 7) {
            VStack(alignment: .leading, spacing: 1) {
                Text(m.quoteSender.isEmpty ? "引用" : m.quoteSender + "：")
                    .font(.ae(size: 10.5, weight: .semibold))
                    .foregroundStyle(AE.accent)
                    .lineLimit(1)
                Text(m.quote)
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            if let url = quoteThumbURL(m) {
                CachedRemoteImage(url: url, scope: "quote:\(m.id.uuidString)") {
                    RoundedRectangle(cornerRadius: 5).fill(AE.accentSoft)
                }
                .frame(width: 26, height: 26)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .frame(maxWidth: 250, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(AE.accentSoft.opacity(0.95)))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(AE.accent.opacity(0.55))
                .frame(width: 3)
                .padding(.vertical, 4)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("引用：" + (m.quoteSender.isEmpty ? "" : m.quoteSender + "：") + m.quote)
    }

    /// 引用块的缩略图 URL：图片/歌卡/一起听引用才有；老数据没有 `qt` 时按文字引用渲染。
    private func quoteThumbURL(_ m: Msg) -> URL? {
        guard !m.quoteThumb.isEmpty else { return nil }
        return URL(string: m.quoteThumb)
    }

    /// 译文栏（长按「翻译」/ 自动翻译后显示在气泡下方；只本机存，不上云）。
    private func translationBar(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("译文")
                .font(.ae(size: 10, weight: .semibold))
                .foregroundStyle(AE.accent)
            Text(text)
                .font(.ae(size: 12.5))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: 260, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(AE.accent.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(AE.accent.opacity(0.22), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("译文：\(text)")
    }

    // MARK: - 长按气泡菜单（2026-12-16 截图验收：逐项真功能）
    @ViewBuilder
    private func bubbleActionMenu(for m: Msg, text: String) -> some View {
        let source = menuText(for: m, fallback: text)
        let isPlainText = m.img.isEmpty && m.music.isEmpty && m.invite.isEmpty && !m.isVoice
        let hasOCR = !m.img.isEmpty && !m.ocr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let canTranslate = isPlainText || m.isVoice || hasOCR
        let canEdit = isPlainText && !source.isEmpty
        let canRegenerate = m.role == "assistant" && isPlainText
        VStack(spacing: 6) {
            HStack(spacing: 2) {
                bubbleMenuButton("quote.bubble", "引用") { quoteMessage(m, source: source) }
                bubbleMenuButton("doc.on.doc", "复制") { copyMessage(source) }
                if canEdit {
                    bubbleMenuButton("pencil", "编辑") { beginEdit(m) }
                } else if canRegenerate {
                    bubbleMenuButton("arrow.clockwise", "重新生成") { regenerateMessage(m) }
                }
                if canTranslate {
                    bubbleMenuButton("character.bubble", translateTitle(for: m)) { translateOrToggle(m) }
                }
                if !m.music.isEmpty, let info = MusicCardInfo.decode(m.music) {
                    // 歌卡也走同一套菜单（原来自带的两项 contextMenu 会把这套顶掉）
                    bubbleMenuButton("person.2", "邀请一起听") { askListenInvite(info) }
                }
                bubbleMenuButton("translate", autoTranslate ? "关闭自动翻译" : "自动翻译") {
                    toggleAutoTranslate()
                }
            }
            HStack(spacing: 2) {
                bubbleMenuButton("bubble.left.and.bubble.right",
                                 bubbleCompact ? "气泡·紧凑" : "气泡·标准") {
                    toggleBubbleStyle()
                }
                bubbleMenuButton("brain", "记忆") { markMessage(source) }
                bubbleMenuButton("checkmark.rectangle.stack", "多选") { enterMultiSelect(m) }
                bubbleMenuButton("clock.arrow.circlepath", "回溯") { recallMessage(source) }
                bubbleMenuButton("trash", "删除") { deleteMessage(m) }
            }
            if !m.quote.isEmpty {
                HStack(spacing: 2) {
                    bubbleMenuButton("location.viewfinder", "定位到原文位置") { locateOriginal(of: m) }
                }
            }
        }
    }

    private func bubbleMenuButton(_ icon: String, _ title: String,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.ae(size: 17))
                    .foregroundStyle(AE.accent)
                Text(title)
                    .font(.ae(size: 10))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .frame(width: 54, height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    /// 一条消息在当前操作里当「文字」用：图片用本地 OCR（没有就 `[图片]`），
    /// 歌卡/邀请卡用卡片标题，语音用转写正文，普通消息用被按那一行的文字。
    private func menuText(for m: Msg, fallback: String) -> String {
        let ocr = m.ocr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !m.img.isEmpty { return ocr.isEmpty ? "[图片]" : ocr }
        if !m.music.isEmpty, let info = MusicCardInfo.decode(m.music) {
            return "[歌曲] " + info.caption
        }
        if let invite = ListenInviteInfo.decode(m.invite) {
            return "[一起听] " + invite.caption
        }
        let t = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? m.content.trimmingCharacters(in: .whitespacesAndNewlines) : t
    }

    // MARK: - 引用
    /// 长按「引用」：带出输入栏引用条（发送者/摘要/类型/缩略图/原消息 id）。
    /// 发送时由 `performSend(quote:)` 写进 `Msg.quote*`，并在气泡下方渲染引用块。
    private func quoteMessage(_ m: Msg, source: String) {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            chatToast = "这条消息没有可引用的内容"
            return
        }
        let summary = trimmed.count > 160 ? String(trimmed.prefix(160)) + "…" : trimmed
        let kind: String
        var thumb = ""
        if !m.img.isEmpty {
            kind = "image"
            thumb = m.img
        } else if !m.music.isEmpty {
            kind = "music"
            thumb = MusicCardInfo.decode(m.music)?.cover ?? ""
        } else if !m.invite.isEmpty {
            kind = "invite"
            thumb = ListenInviteInfo.decode(m.invite)?.coverUrl ?? ""
        } else if m.isVoice {
            kind = "voice"
        } else {
            kind = "text"
        }
        pendingQuote = QuoteRef(sourceID: m.id,
                                sender: m.role == "user" ? "我" : chatDisplayName,
                                kind: kind, summary: summary, thumb: thumb)
        editingID = nil
        voiceMode = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { inputFocused = true }
        chatToast = "已引用，输入回复"
    }

    /// 从一条带引用的历史消息还原 QuoteRef（「重发」时保留引用，不丢元数据）。
    private static func quoteRef(from m: Msg) -> QuoteRef? {
        guard !m.quote.isEmpty else { return nil }
        return QuoteRef(sourceID: UUID(uuidString: m.quoteID) ?? UUID(),
                        sender: m.quoteSender, kind: m.quoteKind.isEmpty ? "text" : m.quoteKind,
                        summary: m.quote, thumb: m.quoteThumb)
    }

    /// 「定位到原文位置」：按 quoteID 精确找；找不到再按摘要匹配。
    /// 都不在（已删除 / 没加载）就明确提示，绝不静默什么都不做。
    private func locateOriginal(of m: Msg) {
        var target: Msg?
        if let id = UUID(uuidString: m.quoteID) {
            target = msgs.first { $0.id == id }
        }
        if target == nil && !m.quote.isEmpty {
            target = msgs.first { $0.content.contains(m.quote) || Self.cleanGlyphs($0.content).contains(m.quote) }
        }
        guard let hit = target else {
            chatToast = "原消息不在当前会话（已删除或还没加载）"
            return
        }
        let id = hit.id
        highlightID = id
        locateRequest = LocateRequest(target: id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if self.highlightID == id { self.highlightID = nil }
        }
    }

    private func copyMessage(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { chatToast = "这条消息没有可复制的文字"; return }
        UIPasteboard.general.string = t
        chatToast = "已复制"
    }

    // MARK: - 编辑 / 重新生成 / 删除
    private func beginEdit(_ m: Msg) {
        let raw = m.content
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            chatToast = "这条消息没有可编辑的文字"
            return
        }
        editingID = m.id
        pendingQuote = nil
        input = raw
        voiceMode = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { inputFocused = true }
        chatToast = "正在编辑消息"
    }

    private func cancelEdit() {
        editingID = nil
        input = ""
    }

    /// 真编辑原消息：原位替换 `content` 并落盘 + 推云备份。
    /// 用户消息：砍掉这条之后的旧回复，按新文案重新让 TA 回一轮；
    /// 助手消息：只改本地正文（不动请求），同样落盘 + 推云。
    @MainActor
    private func submitEdit(id: UUID, newText: String) async {
        guard let i = msgs.firstIndex(where: { $0.id == id }) else {
            chatToast = "原消息已经不在了"
            return
        }
        let role = msgs[i].role
        msgs[i].content = newText
        msgs[i].translation = ""
        if role == "assistant" {
            LocalStore.save(pid: persona.id, msgs: msgs)
            syncAfterLocalChange()
            LocalStore.notifyConvsChanged()
            chatToast = "已保存修改"
            return
        }
        if i + 1 < msgs.count { msgs = Array(msgs.prefix(through: i)) }
        LocalStore.save(pid: persona.id, msgs: msgs)
        syncAfterLocalChange()
        await performSend(text: "", allowLineRetry: true, appendText: false)
    }

    /// 重新生成：丢掉这条 AI 回复（及其后残骸），从最近一条用户消息重开一轮请求。
    private func regenerateMessage(_ m: Msg) {
        guard !sending else { chatToast = "正在回复中，稍后再试"; return }
        guard m.role == "assistant" else { return }
        guard let i = msgs.firstIndex(where: { $0.id == m.id }),
              let ui = msgs[..<i].lastIndex(where: { $0.role == "user" }) else {
            chatToast = "没有可重新生成的提问"
            return
        }
        msgs = Array(msgs.prefix(through: ui))
        LocalStore.save(pid: persona.id, msgs: msgs)
        atBottom = true
        stickyPaused = false
        chatToast = "正在重新生成…"
        Task { await performSend(text: "", allowLineRetry: true, appendText: false) }
    }

    private func deleteMessage(_ m: Msg) {
        guard msgs.contains(where: { $0.id == m.id }) else { return }
        msgs.removeAll { $0.id == m.id }
        if editingID == m.id { editingID = nil; input = "" }
        if highlightID == m.id { highlightID = nil }
        LocalStore.save(pid: persona.id, msgs: msgs)
        removeVoiceFileIfUnused(m)
        selectedIDs.remove(m.id)
        syncAfterLocalChange()
        LocalStore.notifyConvsChanged()
        chatToast = "已删除"
    }

    /// 删消息时顺手清理它的音频文件（只在没有别的消息还指着它时）。
    private func removeVoiceFileIfUnused(_ m: Msg) {
        guard m.isVoice, !m.audio.isEmpty else { return }
        guard !msgs.contains(where: { $0.audio == m.audio }) else { return }
        VoiceStore.remove(m.audio)
    }

    /// 本地会话变了就按现有链路推一次云备份（沿用 30s 节流，不新增后端接口）。
    private func syncAfterLocalChange() {
        PersonaCloudSync.shared.onMessageSent(token: session.token)
    }

    // MARK: - 翻译 / 自动翻译
    private func toggleAutoTranslate() {
        autoTranslate.toggle()
        chatToast = autoTranslate ? "已开启自动翻译" : "已关闭自动翻译"
    }

    private func toggleBubbleStyle() {
        bubbleCompact.toggle()
        chatToast = bubbleCompact ? "已切换到紧凑气泡" : "已切换到标准气泡"
    }

    private func translateTitle(for m: Msg) -> String {
        if m.translation.isEmpty { return "翻译" }
        return hiddenTranslations.contains(m.id) ? "显示译文" : "隐藏译文"
    }

    /// 已有译文时切换显示/隐藏；没有才真发请求。
    private func translateOrToggle(_ m: Msg) {
        if !m.translation.isEmpty {
            if hiddenTranslations.contains(m.id) {
                hiddenTranslations.remove(m.id)
                chatToast = "已显示译文"
            } else {
                hiddenTranslations.insert(m.id)
                chatToast = "已隐藏译文"
            }
            return
        }
        translateMessage(m)
    }

    private func translateSource(for m: Msg) -> String {
        let ocr = m.ocr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !m.img.isEmpty, !ocr.isEmpty { return ocr }
        if !m.music.isEmpty, let info = MusicCardInfo.decode(m.music) {
            let lyric = String((info.lyric ?? "").prefix(800))
            return lyric.isEmpty ? info.caption : info.caption + "\n歌词：" + lyric
        }
        return m.content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func translateMessage(_ m: Msg) {
        let raw = translateSource(for: m)
        guard !raw.isEmpty else { chatToast = "这条消息没有可翻译的文字"; return }
        guard !translatingIDs.contains(m.id) else { return }
        chatToast = "正在翻译…"
        Task { await runTranslate(id: m.id, source: raw, announce: true) }
    }

    @MainActor
    private func resolvedModel() async -> String {
        if !modelForPersona.isEmpty { return modelForPersona }
        if let list = try? await APIClient.llmModels() { modelDefaultID = list.defaultID }
        return modelForPersona
    }

    @MainActor
    private func runTranslate(id: UUID, source: String, announce: Bool) async {
        guard !translatingIDs.contains(id) else { return }
        translatingIDs.insert(id)
        defer { translatingIDs.remove(id) }
        do {
            let model = await resolvedModel()
            let out = try await Self.requestTranslation(source: source,
                                                        token: session.token, model: model)
            if let i = msgs.firstIndex(where: { $0.id == id }) {
                msgs[i].translation = out
                hiddenTranslations.remove(id)
                LocalStore.save(pid: persona.id, msgs: msgs)
                syncAfterLocalChange()
            }
            if announce { chatToast = "已翻译" }
        } catch {
            if announce { chatToast = "翻译失败：\(error.localizedDescription)" }
        }
    }

    /// 后端没有 `/v1/translate`（见报告接口缺口），复用现有 `/v1/llm/chat` 做一次内部翻译请求：
    /// `persona: nil` + `internal: true` 让后端跳过人设玩法块/内容审核，只按 system 指令输出译文。
    /// 这是一轮正常计费的模型调用，不是假装本地翻译；失败会明确 toast。
    private static func requestTranslation(source: String, token: String?, model: String) async throws -> String {
        guard let token, !token.isEmpty else { throw APIError.http(4401, "请先登录") }
        guard !model.isEmpty else { throw APIError.decode("模型列表还没加载完成，请稍后再试") }
        let target = containsCJK(source) ? "英文" : "中文"
        let system = "你是翻译器。把用户文本完整翻译成\(target)。只输出译文，不要解释、不要外层引号、不要复述原文；保留原意和语气，不要添加括号旁白。"
        let turn = try await APIClient.sendChatTurn(
            token: token, model: model,
            messages: [["role": "system", "content": system],
                       ["role": "user", "content": "把下面文字翻译成\(target)：\n" + source]],
            temperature: 0.2, persona: nil, env: nil,
            extra: ["internal": true], systemExtra: nil)
        var out = turn.reply.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["译文：", "译文:", "翻译：", "翻译:"] {
            if out.hasPrefix(prefix) {
                out = String(out.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if out.count >= 2, let f = out.first, let l = out.last,
           (f == "\"" && l == "\"") || (f == "「" && l == "」") || (f == "“" && l == "”") {
            out = String(out.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return out
    }

    private static func containsCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains {
            (0x3400...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value)
        }
    }

    // MARK: - 记忆 / 回溯
    /// 长按「记忆」：POST /v1/context/mark，把这条消息标成重要记忆，成功/失败都有状态反馈。
    private func markMessage(_ text: String) {
        Task {
            do {
                _ = try await APIClient.contextMark(token: session.token,
                                                    msg: text, personaID: persona.id)
                await MainActor.run { chatToast = "已记为重要记忆" }
            } catch {
                await MainActor.run { chatToast = "标记失败：\(error.localizedDescription)" }
            }
        }
    }

    /// 长按「回溯」：POST 不存在，走现有 GET /v1/context/recall 展示当时上下文（ContextRecallSheet）。
    private func recallMessage(_ text: String) {
        recallMsg = text.trimmingCharacters(in: .whitespacesAndNewlines)
        showRecall = !recallMsg.isEmpty
        if recallMsg.isEmpty { chatToast = "这条消息没有可回溯的文字" }
    }

    // MARK: - 多选批量动作（截图验收：复制 / 收藏 / 分享 / 删除）
    private func enterMultiSelect(_ m: Msg) {
        multiSelect = true
        selectedIDs = [m.id]
        inputFocused = false
        chatToast = "已选 1 条"
    }

    private func exitMultiSelect() {
        multiSelect = false
        selectedIDs.removeAll()
    }

    private func selectedMessages() -> [Msg] {
        msgs.filter { selectedIDs.contains($0.id) }
    }

    private func copySelected() {
        let rows = selectedMessages()
        guard !rows.isEmpty else { chatToast = "先选几条消息"; return }
        UIPasteboard.general.string = rows
            .map { menuText(for: $0, fallback: $0.content) }
            .joined(separator: "\n")
        chatToast = "已复制 \(rows.count) 条消息"
    }

    /// 「收藏」复用现有重要记忆接口（/v1/context/mark），逐条标记并给总数反馈。
    private func bookmarkSelected() {
        let rows = selectedMessages()
        guard !rows.isEmpty else { return }
        Task {
            var done = 0
            for row in rows {
                let text = menuText(for: row, fallback: row.content)
                guard !text.isEmpty else { continue }
                if (try? await APIClient.contextMark(token: session.token,
                                                     msg: text, personaID: persona.id)) != nil {
                    done += 1
                }
            }
            await MainActor.run {
                chatToast = done > 0 ? "已收藏 \(done) 条到重要记忆" : "收藏失败，请稍后再试"
            }
        }
    }

    private func shareSelected() {
        let rows = selectedMessages()
        guard !rows.isEmpty else { return }
        shareText = rows.map {
            (($0.role == "user") ? "我" : chatDisplayName) + "：" + menuText(for: $0, fallback: $0.content)
        }.joined(separator: "\n")
    }

    private func deleteSelected() {
        let rows = selectedMessages()
        guard !rows.isEmpty else { exitMultiSelect(); return }
        let goneVoices = rows
        msgs.removeAll { selectedIDs.contains($0.id) }
        if let eid = editingID, selectedIDs.contains(eid) { editingID = nil; input = "" }
        if let hid = highlightID, selectedIDs.contains(hid) { highlightID = nil }
        LocalStore.save(pid: persona.id, msgs: msgs)
        for v in goneVoices { removeVoiceFileIfUnused(v) }
        selectedIDs.removeAll()
        multiSelect = false
        syncAfterLocalChange()
        LocalStore.notifyConvsChanged()
        chatToast = "已删除 \(rows.count) 条消息"
    }

    @ViewBuilder
    private var multiSelectActionBar: some View {
        HStack(spacing: 22) {
            multiSelectAction(icon: "doc.on.doc", title: "复制") { copySelected() }
            multiSelectAction(icon: "bookmark", title: "收藏") { bookmarkSelected() }
            multiSelectAction(icon: "square.and.arrow.up", title: "分享") { shareSelected() }
            multiSelectAction(icon: "trash", title: "删除", destructive: true) { deleteSelected() }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .glassSurface(in: Capsule(style: .continuous),
                      tint: Color.adaptive(dark: Color.hex(0x262C3A), light: .white),
                      fillOpacity: 0.94, darkFillOpacity: 0.94)
        .padding(.bottom, 84)
    }

    private func multiSelectAction(icon: String, title: String, destructive: Bool = false,
                                   action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.ae(size: 16, weight: .medium))
                Text(title)
                    .font(.ae(size: 10.5))
            }
            .foregroundStyle(destructive ? Color.red : AE.textPrimary)
            .frame(width: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(selectedIDs.isEmpty)
        .opacity(selectedIDs.isEmpty ? 0.45 : 1)
        .accessibilityLabel(title)
    }

    // MARK: - 输入栏上方：引用条 / 编辑条
    @ViewBuilder
    private var composerBanners: some View {
        if editingID != nil {
            HStack(spacing: 8) {
                Image(systemName: "pencil")
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.accent)
                Text("正在编辑原消息（发送后替换，不新增一条）")
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button { cancelEdit() } label: {
                    Image(systemName: "xmark")
                        .font(.ae(size: 10, weight: .bold))
                        .foregroundStyle(AE.textPrimary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(AE.accentSoft))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消编辑")
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .glassSurface(in: RoundedRectangle(cornerRadius: 13, style: .continuous),
                          fillOpacity: 0.26, darkFillOpacity: 0.34)
            .padding(.horizontal, 12)
        } else if let q = pendingQuote {
            HStack(spacing: 8) {
                if q.kind == "image" || q.kind == "music" || q.kind == "invite",
                   let url = URL(string: q.thumb) {
                    CachedRemoteImage(url: url, scope: "quote:input") {
                        RoundedRectangle(cornerRadius: 5).fill(AE.accentSoft)
                    }
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(q.sender.isEmpty ? "引用" : q.sender + "：")
                        .font(.ae(size: 11, weight: .semibold))
                        .foregroundStyle(AE.accent)
                    Text(q.summary)
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button { pendingQuote = nil } label: {
                    Image(systemName: "xmark")
                        .font(.ae(size: 10, weight: .bold))
                        .foregroundStyle(AE.textPrimary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(AE.accentSoft))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消引用")
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .glassSurface(in: RoundedRectangle(cornerRadius: 13, style: .continuous),
                          fillOpacity: 0.26, darkFillOpacity: 0.34)
            .padding(.horizontal, 12)
        }
    }

    /// 2026-12-14：清掉模型偶发吐出的不可见/修饰符垃圾字符（U+02E1「ˡ」、U+200C ZWNJ 等）。
    /// 这些字符夹在每个汉字前后，气泡里看着像整句被一串怪引号/叹号包住；服务端出口已清洗，
    /// 这里兜底旧本地记录 + 老服务端。emoji ZWJ 组合（U+200D）保留，不影响 👨‍👩‍👧 这类表情。
    static func cleanGlyphs(_ s: String) -> String {
        guard !s.isEmpty else { return s }
        let dropped: Set<UInt32> = [0x02E1, 0x00AD, 0x034F, 0x180E, 0x200B, 0x200C, 0x2060,
                                     0xFEFF, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                                     0x2066, 0x2067, 0x2068, 0x2069, 0x200E, 0x200F]
        let scalars = Array(s.unicodeScalars)
        func emojiish(_ v: UInt32) -> Bool {
            (0x1F000...0x1FAFF).contains(v) || (0x2600...0x27BF).contains(v)
                || (0xFE00...0xFE0F).contains(v) || (0x1F3FB...0x1F3FF).contains(v)
                || v == 0x20E3 || v == 0x2640 || v == 0x2642
        }
        var out = String.UnicodeScalarView()
        for (i, sc) in scalars.enumerated() {
            let v = sc.value
            if dropped.contains(v) { continue }
            if v == 0x200D {
                let prev = i > 0 ? scalars[i - 1].value : 0
                let next = i + 1 < scalars.count ? scalars[i + 1].value : 0
                if !(emojiish(prev) && emojiish(next)) { continue }
            }
            out.append(sc)
        }
        return String(out)
    }

    /// chat 模式 assistant 按行拆气泡的文本列表。
    /// 只返回 [String]，不创建 Msg —— 落盘仍是一条 content 含 \n 的消息，
    /// 所以发给模型的上下文、LocalStore 备份格式和云备份都不受影响。
    /// 这条是不是「我拨出」的通话记录（气泡排在右边）。老记录缺省方向 = outbound。
    private func isOutboundCall(_ m: Msg) -> Bool {
        guard !m.call.isEmpty, let rec = CallRecordInfo.decode(m.call) else { return false }
        return rec.direction == .outbound
    }

    private func bubbleLines(_ m: Msg, mine: Bool) -> [String] {
        // 分享卡片（`m.music` 非空）/ 一起听邀请卡（`m.invite` 非空）/ 语音条整块就是一个气泡，不拆行；
        // 通话记录（`m.call` 非空，2026-12-31）：`content` 是给模型的整段通话原文，界面只画通话气泡，不拆行。
        guard m.music.isEmpty, m.invite.isEmpty, !m.isVoice, m.call.isEmpty, !mine, m.img.isEmpty,
              chatStyle == "chat", m.id != streamingID else { return [] }
        let lines = Self.cleanGlyphs(m.content).split(separator: "\n", omittingEmptySubsequences: true)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.count > 1 ? lines : []
    }

    // MARK: - 深度思考面板（2026-12-30，build 178）

    /// 模型流式下发的思考过程（`reasoning_content`）展示块。
    /// - 正在流式接收：自动展开、标题「正在思考… / 深度思考中…」（收到第一段思考后改后者）；
    /// - 已收完：默认折叠成「已深度思考 ▾」，点一下展开/收起全文（`thinkingOpen`）；
    /// - 没有任何思考内容也非流式中的消息：调用方不会走到这里。
    @ViewBuilder
    private func thinkingPanel(_ m: Msg) -> some View {
        let active = m.id == streamingID
        let hasText = !m.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let expanded = active || thinkingOpen.contains(m.id)
        VStack(alignment: .leading, spacing: 5) {
            Button {
                guard !active else { return }
                if thinkingOpen.contains(m.id) { thinkingOpen.remove(m.id) }
                else { thinkingOpen.insert(m.id) }
            } label: {
                HStack(spacing: 5) {
                    if active && !hasText {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "lightbulb.fill")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    Text(active ? (hasText ? "深度思考中…" : "正在思考…") : "已深度思考")
                        .font(.ae(size: 12, weight: .medium))
                    if !active {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                }
                .foregroundStyle(AE.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(active)
            .accessibilityLabel(active ? "正在深度思考" : "已深度思考，点按\(expanded ? "收起" : "展开")思考过程")

            if expanded && hasText {
                Text(Self.cleanGlyphs(m.reasoning))
                    .font(.ae(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineSpacing(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: 280, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AE.textSecondary.opacity(0.08))
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 流式显示时的「安全可见正文」：把还没收完（或收完但尚未最终剥离）的协议标记整段藏起来，
    /// 避免 `<listen_invite>{…` / `<music_action>{…` 这类半截标签或 JSON 漏进气泡。
    /// 纯函数、无状态：
    /// - 找到最早出现的开标记（`<listen_invite`、`[[listen_invite`、`[listen_invite`、`<music_action`、`<status`）；
    /// - 若它后面已有对应闭标签，只隐藏到闭标签结束，后续正文照常显示；
    /// - 若还没有闭标签（正在流式接收），从开标记起全部截掉；
    /// - 末尾若是某个开标记的「真前缀」（如接收到一半的 `<lis`、`[[lis`），也先截掉，下一片到了会自然出现。
    static func streamVisible(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }
        let pairs: [(open: String, closes: [String])] = [
            ("<listen_invite", ["</listen_invite>"]),
            ("[[listen_invite", ["[[/listen_invite]]", "</listen_invite>"]),
            ("[listen_invite", ["[/listen_invite]", "</listen_invite>"]),
            ("<music_action", ["</music_action>"]),
            ("<status", ["</status>"]),
        ]
        var out = ""
        var cursor = raw.startIndex
        while cursor < raw.endIndex {
            var hit: (range: Range<String.Index>, closes: [String])?
            for p in pairs {
                guard let r = raw.range(of: p.open, range: cursor..<raw.endIndex) else { continue }
                if hit == nil || r.lowerBound < hit!.range.lowerBound {
                    hit = (r, p.closes)
                }
            }
            guard let found = hit else {
                out += String(raw[cursor...])
                break
            }
            out += String(raw[cursor..<found.range.lowerBound])
            var closeEnd: String.Index?
            for c in found.closes {
                guard let r = raw.range(of: c, range: found.range.upperBound..<raw.endIndex) else { continue }
                if let cur = closeEnd {
                    if r.upperBound < cur { closeEnd = r.upperBound }
                } else {
                    closeEnd = r.upperBound
                }
            }
            if let end = closeEnd {
                cursor = end
            } else {
                cursor = raw.endIndex
                break
            }
        }
        // 末尾的半截开标记（真前缀）先藏掉
        var changed = true
        while changed {
            changed = false
            for p in pairs {
                let tag = p.open
                let maxLen = min(tag.count - 1, out.count)
                if maxLen <= 0 { continue }
                var len = maxLen
                while len > 0 {
                    if out.hasSuffix(String(tag.prefix(len))) {
                        out.removeLast(len)
                        changed = true
                        break
                    }
                    len -= 1
                }
                if changed { break }
            }
        }
        return out
    }

    /// 单个气泡视图。bubbleID 对普通消息是 msgUUID，对拆行是 msgUUID-line-N。
    @ViewBuilder
    private func bubble(_ m: Msg, text: String, mine: Bool,
                        bubbleID: String, popSlot: Int) -> some View {
        if m.isVoice {
            // 语音条（2026-12-14）：点一下播放 / 暂停；文件丢了给一句 toast，不假装能播。
            VoiceBubble(message: m, mine: mine, fontSize: fontSize) {
                chatToast = "语音文件不在了（可能已被清理）"
            }
            .modifier(BubblePressFeedback())
            .modifier(BubblePopIn(id: bubbleID, isMine: mine, popped: $poppedIDs, popSlot: popSlot))
        } else if !m.call.isEmpty, let rec = CallRecordInfo.decode(m.call) {
            // 2026-12-31：方向由记录自身决定（我拨出 → 右上角；来电 → 左上角），不再看 `mine`。
            CallRecordBubble(info: rec) {
                CallSession.shared.start(persona: livePersona)
            }
            .modifier(BubblePressFeedback())
            .modifier(BubblePopIn(id: bubbleID, isMine: mine, popped: $poppedIDs, popSlot: popSlot))
        } else if let invite = ListenInviteInfo.decode(m.invite) {
            // AI「想和你一起听」邀请卡（2026-12-14）：点主按钮 = 本地进播放器，零服务层
            ListenInviteCard(info: invite, accepted: inviteAccepted(m)) {
                acceptListenInvite(m, invite)
            }
            .modifier(BubblePressFeedback())
            .modifier(BubblePopIn(id: bubbleID, isMine: mine, popped: $poppedIDs, popSlot: popSlot))
        } else if let info = MusicCardInfo.decode(m.music) {
            // 网易云分享卡片（2026-12-13）：整块点击 = 直接播这首歌
            MusicCardBubble(info: info, mine: mine) { playSharedSong(info) }
                .modifier(BubblePressFeedback())
                .modifier(BubblePopIn(id: bubbleID, isMine: mine, popped: $poppedIDs, popSlot: popSlot))
                // 长按歌卡菜单统一走 row 上的 bubbleActionMenu（含「邀请一起听」/引用/删除等），
                // 原来这里另挂一套只有两项的 .contextMenu，会把完整菜单顶掉。
        } else if !m.img.isEmpty, let imgURL = URL(string: m.img) {
            // 表情包图片消息：走同一套硬缓存；没有缓存时显示占位，不转圈。
            CachedRemoteImage(url: imgURL, scope: "sticker:\(m.id.uuidString)") {
                ZStack {
                    AE.accentSoft
                    Image(systemName: "face.smiling").foregroundStyle(AE.textSecondary)
                }
            }
            .frame(width: 120, height: 120)
            .clipShape(RoundedRectangle(cornerRadius: bubbleRadius, style: .continuous))
            .background(RoundedRectangle(cornerRadius: bubbleRadius, style: .continuous)
                .fill(bubbleFill(mine: mine)))
            .modifier(BubblePressFeedback())
            .modifier(BubblePopIn(id: bubbleID, isMine: mine, popped: $poppedIDs, popSlot: popSlot))
        } else {
            Text(annotated(text))
                .font(.ae(size: fontSize))
                .lineSpacing(fontSize * 0.45)
                // 长按「气泡」切换紧凑/标准：只改内边距，不动字体和颜色。
                .padding(.horizontal, bubbleCompact ? 9 : 12)
                .padding(.vertical, bubbleCompact ? 6 : 9)
                // 气泡（2026-11-25 二次校准，按用户参考图定妆）：
                // 底 white.opacity(0.70)（暗色 0.62 深灰），圆角 20 连续圆角，**无描边**。
                // 参考图的气泡上没有高光框 —— 之前那圈白描边撤掉了（`AEGlass.strokeOpacity` 统一控制）。
                .foregroundStyle(bubbleTextColor(mine: mine))
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: bubbleRadius, style: .continuous)
                            .fill(bubbleFill(mine: mine))
                        if !bubbleBgImage.isEmpty, let img = bubbleBgUIImage() {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                                .clipShape(RoundedRectangle(cornerRadius: bubbleRadius, style: .continuous))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: bubbleRadius, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if !bubbleAccessory.isEmpty {
                        Text(bubbleAccessory)
                            .font(.system(size: 16))
                            .offset(x: 10, y: -10)
                    }
                }
                .modifier(BubblePressFeedback())
                .modifier(BubblePopIn(id: bubbleID, isMine: mine, popped: $poppedIDs, popSlot: popSlot))
        }
    }

    /// 2026-12-18：气泡颜色改成用户选的（ChatConfigView @AppStorage 那两把键），
    /// 并按底色明暗自动选文字色（深底白字 / 浅底深字）。底图 + 小配件在下面两个函数里。
    private func bubbleTextColor(mine: Bool) -> Color {
        Self.isDarkHex(mine ? myColorHex : peerColorHex) ? .white : Color.hex(0x1E2D45)
    }

    private func bubbleBgUIImage() -> UIImage? {
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        return UIImage(contentsOfFile: dir.appendingPathComponent(bubbleBgImage).path)
    }

    static func isDarkHex(_ hex: String) -> Bool {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count >= 6, let v = UInt32(s.prefix(6), radix: 16) else { return false }
        let r = Double((v >> 16) & 0xFF) / 255.0
        let g = Double((v >> 8) & 0xFF) / 255.0
        let b = Double(v & 0xFF) / 255.0
        return 0.299 * r + 0.587 * g + 0.114 * b < 0.55
    }

    /// 气泡底色：半透明，让全屏背景透上来（数值见 `AEGlass`，参考图定妆 0.70 / 0.62）。
    /// - 我：浅色偏白 + 一点点品牌靛蓝（可辨识但不刺眼）；深色用深靛蓝半透。
    /// - 对方：中性半透白 / 深灰。
    /// 两边都不超过 0.72 不透明度 —— 再高就变成实心板，背景等于没了。
    private func bubbleFill(mine: Bool) -> Color {
        // 2026-12-18：用户自己选的气泡色（模板/自定义颜色都在 ChatConfigView 里设）
        return Color(aevisHex: mine ? myColorHex : peerColorHex)
    }

    // MARK: - 发给模型的正文（分享卡片要展开）

    /// 一条消息**发给模型**时该用哪段正文。
    ///
    /// 默认就是 `m.content`。唯一的例外是网易云分享卡片（`m.music` 非空）：
    /// 它的 `content` 只有「[分享了歌曲] 《X》 - Y」这一句给列表预览看的短句，
    /// 模型收到这句只能顺着歌名瞎聊 —— 用户点名「分享过去 TA 应该真的知道这首歌」。
    /// ⇒ 这里展开成 歌名 / 歌手 / 时长 / 歌词，**歌词最多 1200 字**。
    ///
    /// ⚠️ 只改 payload，**不改落盘的 `content`**：
    ///    预览、会话列表、云端同步读的都是 `content`，那条必须是短的。
    /// ⚠️ 1200 字的帽是**安全阀**（网易云部分歌词带逐字时间轴，能到几千字），
    ///    超出就截断 —— 宁可少给几句，也不能让一次请求把上下文撑爆。
    private func modelContent(for m: Msg) -> String {
        // 2026-12-14：发给模型的历史也清掉 ˡ / ZWNJ 垃圾字符，免得模型照着旧消息继续吐。
        let base = Self.cleanGlyphs(rawModelContent(for: m))
        // 2026-12-16：后端 /v1/llm/chat 只认 messages[].content，没有 quote 字段；
        // 所以把「引用了谁 + 原摘要」拼进正文给模型看，结构化 quote* 仍留在本地 Msg 里。
        guard !m.quote.isEmpty else { return base }
        let who = m.quoteSender.isEmpty ? "" : m.quoteSender + "："
        return "（引用了\(who)\(Self.cleanGlyphs(m.quote))）\n" + base
    }

    private func rawModelContent(for m: Msg) -> String {
        // 2026-12-31 通话记录：`Msg.content` 存的是整通电话的原始对话文本（标题行 + 「用户：… / 对方：…」逐句，
        // 由 CallSession.transcriptText 生成），这里原样交给模型 —— 通话内容因此在上下文里。
        // 放在最前面：通话记录没有图片/语音/邀请/歌卡，content 就是最终文本；空通话（未接通/已取消且无对话）也返回标题行。
        if !m.call.isEmpty { return m.content }
        // 2026-12-16 图片：后端这条链路只稳定收纯文本，所以发图时把本机 Vision OCR 出来的文字
        // 当作正文给模型；没识别到文字就仍用 `[图片]`（调用方此时不发起新一轮，见 sendPhoto）。
        if !m.img.isEmpty {
            let ocr = m.ocr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ocr.isEmpty { return "[图片] 图片里识别出的文字：\n" + ocr }
            return m.content.isEmpty ? "[图片]" : m.content
        }
        // 语音（2026-12-14）：AI 收到的就是转写文字，但要**知道这是语音**（用户口径：
        // 「AI 也知道你发的这是语音，但它拿到的东西还是文字」）。
        // 用正文前缀最稳：不依赖后端理解新字段，模型在上下文里直接读到这一行；
        // 同时请求体顶层还带了 `is_voice` / `msg_type`（见 `streamReply`），后端上线后可按需接管。
        if m.isVoice {
            let secs = max(1, Int(m.duration.rounded()))
            let stamp = String(format: "%d:%02d", secs / 60, secs % 60)
            return "[语音消息 \(stamp)] " + m.content
        }
        // 邀请卡：给模型一句「我已经邀请过 TA 一起听这首歌」，别让它再邀请一遍。
        if let invite = ListenInviteInfo.decode(m.invite) {
            var text = "[我邀请 TA 一起听] \(invite.caption)"
            let reason = invite.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reason.isEmpty { text += "，我当时说：\(reason)" }
            let body = m.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return body.isEmpty ? text : text + "\n" + body
        }
        guard !m.music.isEmpty, let info = MusicCardInfo.decode(m.music) else { return m.content }

        var text = "[分享了歌曲] \(info.caption)"
        if let d = info.duration, d > 0 {
            let total = Int(d.rounded())
            text += "，时长 \(total / 60) 分 \(total % 60) 秒"
        }
        let lyric = (info.lyric ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !lyric.isEmpty {
            let body = lyric.count > 1200 ? String(lyric.prefix(1200)) + "…" : lyric
            text += "\n歌词：\n\(body)"
        }
        return text
    }

    // MARK: - 点分享卡片直接放歌（2026-12-13）

    /// 卡片上点一下：把这首歌拼成 `NeteaseSong` 塞进播放器队列，从第一首开始放。
    /// 没有网易云 id 的卡片（理论上不会有）给一句明确提示，不假装在播。
    @MainActor
    private func playSharedSong(_ info: MusicCardInfo) {
        // 2026-12-16 多音源：带上卡片的来源音源（老卡片 source == nil → 网易云）
        guard let song = makeSong(id: info.id, name: info.name,
                                  artist: info.artist, cover: info.cover,
                                  source: info.sourceOrNetease,
                                  sourceID: info.sourceOrNetease == .netease ? "" : info.resolvedSourceID) else {
            chatToast = "这首歌没有可播放的地址"
            return
        }
        Task { await MusicPlayer.shared.playInQueue([song], startAt: 0) }
    }

    /// 卡片 / 邀请卡 → `NeteaseSong`（两处共用，别再各写一遍 cover 清洗）。
    /// 2026-12-29：非网易云的卡片 id 是负数摘要，可播放判据改成「网易云看 id>0；其它看源内 sourceID」。
    private func makeSong(id: Int64, name: String, artist: String, cover raw: String,
                          source: MusicSource = .netease, sourceID: String = "") -> NeteaseSong? {
        let sid = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        if source == .netease {
            guard id > 0 else { return nil }
        } else {
            guard !sid.isEmpty else { return nil }
        }
        var cover = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cover.hasPrefix("http://") {
            cover = "https://" + cover.dropFirst("http://".count)
        }
        var song = NeteaseSong(id: id,
                           name: name.isEmpty ? "这首歌" : name,
                           artist: artist,
                           album: "",
                           durationMs: 0,
                           cover: URL(string: cover),
                           fee: 0,
                           source: source)
        song.sourceID = sid
        return song
    }

    // MARK: - AI「想和你一起听」（2026-12-14，零服务层）

    /// 这张邀请卡的按钮是否已经是「一起听着」：
    /// 本页点过（`@State`）或者本机标记过（退出重进仍然认）。
    private func inviteAccepted(_ m: Msg) -> Bool {
        guard let info = ListenInviteInfo.decode(m.invite) else { return false }
        return acceptedInvites.contains(m.id)
            || ListenInviteAcceptance.isAccepted(persona: persona.id, song: info.songId)
    }

    /// 点「一起听」：**本地**进播放器 —— 不请求服务端、不建房间、不同步状态。
    ///
    /// 顺序有讲究：
    /// 1. 先把按钮状态钉住（立刻变「一起听着」并禁用，连点也只会进一次）；
    /// 2. 收起键盘（键盘在的话整屏 overlay 会被它顶住）；
    /// 3. 播放器「一起听模式 + 当前角色」写进 AppStorage（`MusicPlayerView` 读这两个键）；
    /// 4. 这首歌进队列、从 0 开始放（`playInQueue` 内部就是「加载地址 → play」）；
    /// 5. 最后淡入播放页。
    @MainActor
    private func acceptListenInvite(_ m: Msg, _ info: ListenInviteInfo) {
        acceptedInvites.insert(m.id)
        ListenInviteAcceptance.markAccepted(persona: persona.id, song: info.songId)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
        UserDefaults.standard.set(true, forKey: "aevisMusicTogether")
        UserDefaults.standard.set(persona.id, forKey: "aevisMusicPersonaID")
        if let song = makeSong(id: info.songId, name: info.songName,
                               artist: info.artist, cover: info.coverUrl,
                               source: info.source, sourceID: info.sourceID) {
            Task { await MusicPlayer.shared.playInQueue([song], startAt: 0) }
        } else {
            chatToast = "这首歌没有可播放的地址"
        }
        withAnimation(.easeInOut(duration: 0.26)) { showTogetherPlayer = true }
    }

    /// 本地触发入口（后端 `listen_invite` 还没上线时的兜底链路）：
    /// 长按歌卡 →「让 TA 邀请我一起听」= 以 TA 的身份当场补一条邀请卡。
    ///
    /// TODO(后端)：后端在 AI 回复里补上 `<listen_invite>{…}</listen_invite>` 之后，
    /// 正常路径是 `performSend` 收尾处解析（见那里的 `ListenInviteMarkup.split`），
    /// 这个入口仍然保留 —— 用户主动索要邀请本来就该有。
    @MainActor
    private func askListenInvite(_ info: MusicCardInfo) {
        guard info.hasPlayableTarget else {
            chatToast = "这首歌没有可播放的地址"
            return
        }
        let invite = ListenInviteInfo(songId: info.id,
                                      songName: info.name,
                                      artist: info.artist,
                                      coverUrl: info.cover,
                                      reason: "",
                                      source: info.sourceOrNetease,
                                      sourceID: info.sourceOrNetease == .netease ? "" : info.resolvedSourceID)
        var card = Msg(role: "assistant", content: "（把另一只耳机递过来）这首，一起听吧。")
        card.invite = invite.encoded()
        msgs.append(Self.stamped(card))
        LocalStore.save(pid: persona.id, msgs: msgs)
        LocalStore.notifyConvsChanged()
        chatToast = "TA 发出了「一起听」邀请"
    }

    /// 当前正在听什么（作为本轮 **system 附加段**，见 `performSend` / `turnReply`）。
    ///
    /// 只要「在一起听」模式且播放器里有歌就带上；歌词取**当前这一句**（`MusicLRC.index`），
    /// 让 TA 知道你在听哪句，而不是只知道歌名。**只改 payload，不改落盘的 content。**
    ///
    /// 2026-12-14：从 user 消息挪进 system，原因是 337 字指令污染用户语义
    /// （线上实测每条 user 消息 340+ 字里只有 2~6 字是用户说的，模型开始旁白 / 答非所问）。
    /// 同时删掉「顺着这个语境接话，别反问我是不是在听」这类指令，只留**状态本身**；
    /// `listen_invite` 的 JSON 样例挪到 `musicToolGuide()`（那里有真实 song_id）。
    /// 状态句总长控制在 120 字以内。
    @MainActor
    private func listeningContextLine() -> String? {
        let player = MusicPlayer.shared
        guard let song = player.song else { return nil }
        // 个人听模式不带：只有「一起听」才是两个人共享的语境
        guard UserDefaults.standard.object(forKey: "aevisMusicTogether") as? Bool ?? true else {
            return nil
        }
        // 一起听是「和某个角色」的：播放器里选的是别的角色时，别对这个角色谎称「和你一起听」
        let togetherPID = UserDefaults.standard.string(forKey: "aevisMusicPersonaID") ?? ""
        if !togetherPID.isEmpty && togetherPID != persona.id { return nil }
        let artist = song.artist.isEmpty ? "未知歌手" : song.artist
        var line = "（此刻你正和用户一起听《\(song.name)》- \(artist)"
        let sec = Int(player.elapsed.rounded())
        if sec > 0 {
            line += "，已放到 \(sec / 60):" + String(format: "%02d", sec % 60)
        }
        let lyric = currentLyricLine(songID: song.id)
        if !lyric.isEmpty {
            // 只给当前这一句，过长截断：system 段要短，别把整段歌词塞进来
            let clipped = lyric.count > 40 ? String(lyric.prefix(40)) + "…" : lyric
            line += "，正唱到「\(clipped)」"
        }
        line += player.isPlaying ? "，正在播放" : "，现在是暂停的"
        line += "。）"
        return line
    }

    /// 本轮 system 附加段 = 「一起听」状态 + 音乐工具协议（协议实现见 `ChatMusic.swift`）。
    /// 两段都只进 system（`APIClient.messagesWithPersona(extra:)` 并进 system 消息），
    /// 绝不拼到 user 消息后面。
    @MainActor
    private func musicSystemExtra() -> String {
        var parts: [String] = []
        if let line = listeningContextLine() { parts.append(line) }
        parts.append(musicToolGuide())
        return parts.joined(separator: "\n")
    }

    /// 给模型的「音乐工具」说明（只进 system，每次聊天都带）。
    ///
    /// 用户原话：「他也能试听，一起听啊，这些工具都没给他」。
    /// 格式沿用工程里已跑通的 `<listen_invite>{…}</listen_invite>` 标签协议：
    /// 模型在回复里单独放一行标记 → 客户端 `ChatMusicMarkup` 剥掉并本地执行
    /// （试听 / 暂停 / 继续 / 下一首 / 上一首 / 切到和对方一起听），标记不会漏进气泡。
    /// 样例里必须写**合法 JSON + 真实 song_id**（不能写占位符，否则解析失败或标记漏出）。
    private func musicToolGuide() -> String {
        var rows: [String] = []
        rows.append("【音乐工具 · 用户看不到这些标记：标记单独占一行，正文不要提到或复述标记】")
        rows.append("· 暂停/继续/下一首/上一首：<music_action>{\"action\":\"pause\"}</music_action>（action 可换成 resume / next / prev）")
        rows.append("· 试听一首歌：<music_action>{\"action\":\"preview\",\"keyword\":\"歌名 歌手\"}</music_action>")
        rows.append("· 切到和对方一起听（正在放歌时）：<music_action>{\"action\":\"together\"}</music_action>")
        if let song = MusicPlayer.shared.song, song.id > 0 {
            // 样例必须**合法 JSON + 真实 song_id**（占位符会让 `ListenInviteMarkup.split`
            // 解不出来、标记漏进气泡）；显式标 `[String: Any]` 让混合类型字面量能推出来。
            let sample: [String: Any] = ["song_id": song.id, "name": song.name, "artist": song.artist]
            if let data = try? JSONSerialization.data(withJSONObject: sample, options: [.sortedKeys]),
               let json = String(data: data, encoding: .utf8), !json.isEmpty {
                rows.append("· 邀请对方一起听（会弹「TA 想和你一起听」卡片，对方点了才算开始，没点之前别说已经在听了）：<listen_invite>\(json)</listen_invite>")
            }
        }
        return rows.joined(separator: "\n")
    }

    // MARK: - 「+」→「音乐」→ 点歌二级菜单（分享给他 / 试听一下）

    /// 二级菜单主按钮「分享给他」：与 `MusicShareSheet.send(to:)` 同一条落盘格式
    /// （`Msg.music` = 卡片 JSON，`content` = 给列表预览 / 模型看的短句），
    /// 卡片接进当前会话后立刻走一轮 `performSend` 让 TA 回一条（和音乐页分享完全一致）。
    @MainActor
    private func shareSongToChat(_ song: NeteaseSong, note: String) {
        // 2026-12-29：酷狗 / QQ / 汽水 的 id 是稳定负摘要，旧判断 `song.id > 0` 把这三家全拒了
        // （用户：「酷狗也分享不了」）。改判源内字符串 id；卡片带上 sourceID，点开/播放按 source 路由。
        guard song.sourceIDOrID.isEmpty == false else {
            chatToast = "这首歌没有可分享的歌曲 id"
            return
        }
        // 显式标类型：三目里出现 nil 时要有上下文类型才推得动（同 MusicShareSheet.send）
        let snapDuration: Double? = song.durationMs > 0 ? Double(song.durationMs) / 1000 : nil
        let sid = song.sourceIDOrID
        let info = MusicCardInfo(id: song.id,
                                 name: song.name.isEmpty ? "这首歌" : song.name,
                                 artist: song.artist,
                                 cover: song.cover?.absoluteString ?? "",
                                 duration: snapDuration,
                                 lyric: nil,
                                 source: song.source,
                                 sourceID: song.source == .netease ? nil : sid)
        var list = LocalStore.load(pid: persona.id)
        var card = Msg(role: "user", content: "[分享了歌曲] \(info.caption)")
        card.music = info.encoded()
        list.append(card)
        let tail = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { list.append(Msg(role: "user", content: tail)) }
        LocalStore.save(pid: persona.id, msgs: list)
        LocalStore.notifyConvsChanged()
        msgs = LocalStore.load(pid: persona.id)
        musicPick = nil
        musicPickNote = ""
        showPlusPanel = false
        atBottom = true
        stickyPaused = false
        chatToast = "已分享给 \(chatDisplayName)"
        Task { await performSend(text: "", appendText: false) }
    }

    /// 二级菜单「试听一下」：直接把这首塞进播放器队列开始放（不落消息、不打扰 TA）。
    @MainActor
    private func previewSongInChat(_ song: NeteaseSong) {
        guard !song.sourceIDOrID.isEmpty else { return }
        musicPick = nil
        musicPickNote = ""
        chatToast = "正在试听《\(song.name)》"
        Task { await MusicPlayer.shared.playInQueue([song], startAt: 0) }
    }

    /// 当前这一句歌词（没有歌词文件 / 还没唱到第一句 → 空串）。
    @MainActor
    private func currentLyricLine(songID: Int64) -> String {
        let lines = MusicStore.shared.lines(for: songID)
        guard !lines.isEmpty,
              let i = MusicLRC.index(in: lines, at: MusicPlayer.shared.elapsed),
              lines.indices.contains(i) else { return "" }
        return lines[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 底部悬浮区（2026-11-25）

    /// 生产环境只认 `momentPrompt`；CI 的 `-demo` 截图给一份样例，
    /// 这样版式能在打包前被真实截图验证，又不会在线上编造「对方发了动态」。
    private var activeMomentPrompt: String? {
        if let moment = momentPrompt, !moment.isEmpty { return moment }
        #if DEBUG
        return demo ? "对方发了一条动态" : nil
        #else
        return nil
        #endif
    }

    /// 悬浮胶囊「对方发了一条动态　查看」。
    /// 参考图：`white.opacity(0.75)`、全圆角；「查看」用强调色 semibold，其余常规字重。
    private func momentPill(_ text: String) -> some View {
        Button {
            onOpenMoment?()
        } label: {
            HStack(spacing: 6) {
                Text(text)
                    .font(.ae(size: 13, weight: .regular))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                Text("查看")
                    .font(.ae(size: 13, weight: .semibold))
                    .foregroundStyle(AE.accent)
            }
            .padding(.horizontal, 14)
            .frame(height: 32)
            // 2026-12-13：原来是 `Capsule().fill(白 0.75 / 深 0x2A2D36 0.75)` 一块半透纯色胶囊。
            // 换成玻璃胶囊（可点），膜色 / 膜量沿用原值，观感不变、多了模糊与边缘反光。
            .glassSurface(
                in: Capsule(),
                tint: Color.adaptive(dark: Color.hex(0x2A2D36), light: .white),
                fillOpacity: 0.75,
                darkFillOpacity: 0.75,
                interactive: true)
        }
        .buttonStyle(.plain)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityLabel("\(text)，查看")
    }

    // MARK: - 输入栏（2026-12-14 晚按零砚两张参考图重做：微信式「按住 说话」）

    /// 输入栏左侧圆形按钮：语音态显示键盘（点一下切回文字输入），文字态显示麦克风（点一下回到按住说话）。
    private var modeSwitchButton: some View {
        roundBarButton(icon: voiceMode ? "keyboard" : "mic",
                       label: voiceMode ? "切换到键盘" : "切换到语音") {
            if voiceMode {
                // 切回键盘时把正在录的那段扔掉（文件也删），别留半条
                if recorder.isRecording { recorder.cancel() }
                voiceHolding = false
                voiceZone = .send
                voiceFinger = nil
                voiceMode = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { inputFocused = true }
            } else {
                inputFocused = false
                voiceMode = true
            }
        }
    }

    /// 圆形操作按钮（键盘 / 笑脸 / 加号）：统一走玻璃底座——iOS 26 液态玻璃、
    /// 老系统超薄磨砂；图标改自适应正文色（浅深都看得清），不再手搓深蓝实底 + 纯白描边。
    /// 与 `AEGlassCircleButton` 同一配方（`.glassSurface(in: Circle(), interactive: true)`），
    /// 但保留本工程自己的 `PressScaleButtonStyle` 按压 Q 弹与无障碍标签。
    private func roundBarButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.ae(size: 16, weight: .semibold))
                .foregroundStyle(Color.adaptive(dark: AE.textPrimary.opacity(0.92),
                                                light: AE.textPrimary.opacity(0.86)))
                .frame(width: 38, height: 38)
                .glassSurface(in: Circle(), interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
    }

    /// 常态「按住 说话」宽胶囊：玻璃底（iOS 26 液态玻璃 / 老系统超薄磨砂）+ 居中自适应正文色文字。
    ///
    /// 手势 `minimumDistance: 0` = 按下即触发；用**全局坐标**是为了判断手指落在浮层底部
    /// 哪枚区按钮上（左「取消」/ 右「滑到这里 转文字」/ 其它 = 默认发送）。
    private var holdToTalkCapsule: some View {
        Text("按住 说话")
            .font(.ae(size: 15, weight: .medium))
            .foregroundStyle(AE.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            // 2026-12-15：复用统一玻璃底座，描边/高光交给组件，不再手搓白线与深蓝实底。
            .glassSurface(in: Capsule(style: .continuous), interactive: true)
            .scaleEffect(voiceHolding ? 0.98 : 1)
            .opacity(voiceHolding ? 0.88 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.72), value: voiceHolding)
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { v in
                        if !voiceHolding {
                            // 转写中 / 手动确认页开着时不接新的录音
                            guard !voiceBusy, voiceDraft == nil else { return }
                            voiceHolding = true
                            voiceZone = .send
                            voiceHoldStart = v.startLocation
                            voiceFinger = v.location
                            recorder.clearError()
                            recorder.begin()
                        }
                        voiceFinger = v.location
                        updateVoiceZone()
                    }
                    .onEnded { _ in endVoiceGesture() }
            )
            .accessibilityLabel("按住 说话")
            .accessibilityHint("按住录音，松手发送；向左滑到取消，向右或向上滑到转文字")
    }

    /// 手指全局坐标 → 所在区。
    /// 优先用浮层上报的按钮真实坐标（外扩一圈好命中）；没命中任何按钮就退回「按下点位移」兜底：
    /// 左移 50pt = 取消，右移 50pt = 转文字，上滑 50pt 且纵向为主 = 转文字（微信口径，2026-12-15 补）。
    private func updateVoiceZone() {
        guard voiceHolding, let p = voiceFinger else { return }
        var next: VoiceHoldZone = .send
        // ① 浮层按钮坐标优先：手指落在「取消 / 转文字」按钮上（外扩一圈）就直接采用。
        for z in [VoiceHoldZone.cancel, VoiceHoldZone.toText] {
            if let r = voiceZoneRects[z], r.insetBy(dx: -12, dy: -34).contains(p) {
                next = z
                break
            }
        }
        // ② 没命中按钮 → 位移兜底（浮层坐标还没上报时也生效，上滑同样能转文字）。
        if next == .send {
            let dx = p.x - voiceHoldStart.x
            let dy = p.y - voiceHoldStart.y   // 全局坐标向上为负
            if dy < -50 && Swift.abs(dy) > Swift.abs(dx) {
                next = .toText               // 上滑转文字（纵向为主，优先于左右判定）
            } else if dx < -50 {
                next = .cancel
            } else if dx > 50 {
                next = .toText
            }
        }
        if next != voiceZone { voiceZone = next }
    }

    /// 松手结算：左「取消」丢弃（删文件）；右「转文字」转成文字**填进输入框**；默认发语音。
    private func endVoiceGesture() {
        voiceHolding = false
        voiceFinger = nil
        let zone = voiceZone
        voiceZone = .send
        // 没真正开录（首次授权弹框 / 设备不可用 / 已到 60 秒自动收尾）就什么都不做，别发空语音
        guard recorder.isRecording else { return }
        switch zone {
        case .cancel:
            recorder.cancel()
        case .toText:
            guard let clip = recorder.finish() else { return }
            Task { await transcribeToInput(clip) }
        case .send:
            guard let clip = recorder.finish() else { return }
            Task { await deliverVoice(clip) }
        }
    }

    /// 右侧「滑到这里 转文字」松手：走现有识别链路（`VoiceTranscriber`：后端 ASR 未上线 → 系统识别），
    /// 把文字**填进输入框**并切到键盘态，由用户自己决定改不改、发不发 —— 不直接发消息。
    @MainActor
    private func transcribeToInput(_ clip: VoiceClip) async {
        voiceBusy = true
        let text = await VoiceTranscriber.transcribe(url: clip.url, token: session.token)
        voiceBusy = false
        // 转成文字就不留音频文件了（没进消息，留着就是垃圾）
        VoiceStore.remove(VoiceStore.relative(clip.url))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            // 识别没结果（没权限 / 没听清）：明确告诉用户，不装死
            chatToast = "没听清，再说一次试试"
            return
        }
        input = trimmed
        voiceMode = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { inputFocused = true }
    }

    /// 顶部提示条：按住录音的提示已经移到全屏浮层里，这里只留错误（没权限 / 太短）与转写进度。
    private var voiceBanner: String {
        if recorder.isRecording { return "" }
        if voiceBusy { return "正在把语音转成文字…" }
        return recorder.errorText
    }

    private var voiceBannerColor: Color {
        if voiceBusy { return AE.textSecondary }
        return Color.red
    }

    // MARK: - 语音发送（转写 → 落消息 → 同一轮 SSE）

    /// 一段录音的下游：转写 → 有文字就直接发，没文字就弹「手动输入」确认页。
    ///
    /// 降级链路写在 `VoiceTranscriber` 里（后端 ASR 未上线 → 系统识别 → 手输）。
    /// 这里只负责：拿不到文字时**不装死**，明确让用户补一句。
    @MainActor
    private func deliverVoice(_ clip: VoiceClip) async {
        guard session.token != nil else {
            VoiceStore.remove(VoiceStore.relative(clip.url))
            errorKind = .relogin
            withAnimation { error = APIError.userFacingMessage(code: 4401) + "后再发送。" }
            return
        }
        if !NetState.isOnline {
            VoiceStore.remove(VoiceStore.relative(clip.url))
            errorKind = .retry
            withAnimation { error = "当前处于离线状态，语音发送需要联网。请检查网络后重试。" }
            return
        }

        voiceBusy = true
        let text = await VoiceTranscriber.transcribe(url: clip.url, token: session.token)
        voiceBusy = false

        let mode: VoiceDraft.Mode = voiceSendMode == "text" ? .text : .voice
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            // 降级方案：转不出来就让用户自己敲字（原声模式仍可先试听这段录音）
            voiceDraft = VoiceDraft(url: clip.url, duration: clip.duration,
                                    mode: mode, text: "")
            return
        }
        await sendVoice(clip: clip, text: trimmed, mode: mode)
    }

    /// 真正落消息并让 AI 回一条。
    ///
    /// **两种模式发给 AI 的都是 `text`**（用户口径：「AI 拿到的东西还是文字」）：
    /// · 原声 → 先插一条语音气泡（`audio` + `duration` + `isVoice`），再 `appendText: false`
    ///   让这一轮只发请求、不重复插一条文本消息；
    /// · 文字 → 音频文件立刻删掉，走普通 `performSend`（消息里只有 `text`）。
    @MainActor
    private func sendVoice(clip: VoiceClip, text: String, mode: VoiceDraft.Mode) async {
        if mode == .text {
            VoiceStore.remove(VoiceStore.relative(clip.url))
            await performSend(text: text)
            return
        }
        var mine = Msg(role: "user", content: text)
        mine.id = UUID()
        mine.audio = VoiceStore.relative(clip.url)
        mine.duration = clip.duration
        mine.isVoice = true
        msgs.append(Self.stamped(mine))
        LocalStore.save(pid: persona.id, msgs: msgs)
        await performSend(text: "", appendText: false, voice: true)
    }

    /// 手动输入确认页里点「发送」。
    private func sendVoiceDraft() {
        guard let d = voiceDraft else { return }
        let text = d.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        VoicePlayer.shared.stop()
        voiceDraft = nil
        Task { await sendVoice(clip: VoiceClip(url: d.url, duration: d.duration),
                               text: text, mode: d.mode) }
    }

    /// 取消这段语音：删文件，不留垃圾。
    private func cancelVoiceDraft() {
        if let d = voiceDraft { VoiceStore.remove(VoiceStore.relative(d.url)) }
        VoicePlayer.shared.stop()
        voiceDraft = nil
    }

    /// 手动输入确认页（只在「转不出文字」时出现）。
    ///
    /// 原声模式会先放一个可试听的小条：用户能确认录的是不是自己想说的那段；
    /// 文字模式没这个必要（反正只发文字）。
    private func voiceDraftSheet(_ draft: VoiceDraft) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("这段语音没转出文字")
                    .font(.ae(size: 17, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text(draft.mode == .voice
                     ? "补一句文字就能发：消息里是语音条，TA 收到的仍然是这段文字。"
                     : "补一句文字就能发。")
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if draft.mode == .voice {
                // 试听这段录音：原声模式下用户得能确认「录的是不是我想说的那段」
                VoicePreviewRow(id: draft.id,
                                url: VoiceStore.resolve(VoiceStore.relative(draft.url)),
                                duration: draft.duration)
            }

            ZStack(alignment: .topLeading) {
                if (voiceDraft?.text ?? "").isEmpty {
                    Text("比如：今天好累，想早点睡")
                        .font(.ae(size: 14))
                        .foregroundStyle(AE.textSecondary.opacity(0.75))
                        .padding(.horizontal, 5).padding(.vertical, 8)
                }
                TextEditor(text: Binding(
                    get: { voiceDraft?.text ?? "" },
                    set: { voiceDraft?.text = $0 }
                ))
                .font(.ae(size: 14))
                .frame(height: 96)
                .scrollContentBackground(.hidden)
                .background(Color.clear)
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AE.accentSoft))

            HStack(spacing: 12) {
                Button("取消") { cancelVoiceDraft() }
                    .font(.ae(size: 14))
                    .foregroundStyle(AE.textSecondary)
                Spacer()
                Button { sendVoiceDraft() } label: {
                    Text("发送")
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 20).frame(height: 36)
                        .background(AE.accentDeep, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled((voiceDraft?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity((voiceDraft?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AE.card)
    }

    /// 括号内容变浅：`（）()【】[]` 六种括号，用正文色 55% 透明度（与安卓 `chatAnnotated` 同一套）。
    /// 括号本身也淡（包括不成对的单边闭括号）；`annotDim` 关闭时全部恢复正文色。
    private func annotated(_ text: String) -> AttributedString {
        var out = AttributedString()
        var depth = 0
        for ch in text {
            let s = String(ch)
            let isOpen = (s == "（" || s == "(" || s == "【" || s == "[")
            let isClose = (s == "）" || s == ")" || s == "】" || s == "]")
            if isOpen { depth += 1 }
            var piece = AttributedString(s)
            if annotDim && (isOpen || isClose || depth > 0) {
                piece.foregroundColor = AE.textPrimary.opacity(0.55)
            }
            if isClose && depth > 0 { depth -= 1 }
            out.append(piece)
        }
        return out
    }

    // MARK: - 错误条动作

    private var errorIcon: String {
        switch errorKind {
        case .relogin: return "person.crop.circle.badge.exclamationmark"
        case .recharge: return "creditcard.trianglebadge.exclamationmark"
        default: return "exclamationmark.triangle.fill"
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch errorKind {
        case .relogin:
            Button("重新登录") { session.signOut() }
                .font(.caption).buttonStyle(.borderedProminent)
        case .recharge:
            // 去充值引导：额度不足时给重发不解决问题，主按钮仍是「重发」让用户补足后重试。
            // 商城入口在主页（MainTabView 全屏），此处不跨模块跳转，避免与其它 worker 冲突。
            Button("重发") { Task { await resend() } }
                .font(.caption).buttonStyle(.borderedProminent)
                .disabled(sending)
        case .retry, .none:
            Button("重发") { Task { await resend() } }
                .font(.caption).buttonStyle(.bordered)
                .disabled(sending)
        }
    }

    /// 头像边长：32–36 之间取 34pt（2026-12-10 用户要求，原 40pt 把气泡压得太窄）。
    private static let avatarSize: CGFloat = 34

    /// 头像：硬缓存（磁盘 + 条件请求 304），AsyncImage 会每次重新下载且断网就没了。
    /// 没有 URL 就走**哈希色占位**（按 uid / persona.id 取稳定色 + 首字），绝不留空白圆圈。
    @ViewBuilder
    private func avatar(_ raw: String, name: String, seed: String, scope: String) -> some View {
        if LocalAvatarStore.resolve(raw) != nil {
            UserAvatarImage(raw: raw, scope: scope) {
                avatarPlaceholder(name, seed: seed)
            }
            .frame(width: Self.avatarSize, height: Self.avatarSize)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1))
        } else {
            avatarPlaceholder(name, seed: seed)
        }
    }

    /// 矢量感头像占位：哈希色渐变圆底 + 首字。
    ///
    /// 颜色由 `seed`（自己的邮箱 / 对方 persona.id）经 FNV-1a 定格 —— 同一个人
    /// 在任何设备、任何次启动都是同一个色，一眼能认出「这是我/这是 TA」。
    private func avatarPlaceholder(_ name: String, seed: String) -> some View {
        let tint = Self.avatarTint(seed)
        return ZStack {
            Circle().fill(
                LinearGradient(
                    colors: tint,
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
            Text(Self.avatarInitial(name))
                .font(.ae(size: 15, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: Self.avatarSize, height: Self.avatarSize)
        .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1))
        .shadow(color: AE.shadowColor, radius: 2, y: 1)
    }

    /// 占位首字：昵称第一个字符；昵称为空用品牌字「A」，不留空。
    private static func avatarInitial(_ name: String) -> String {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = t.first { return String(c) }
        return "A"
    }

    /// 稳定哈希（FNV-1a 64 位）：`String.hashValue` 每次进程启动都会变，
    /// 拿它取色会导致「同一个人头像颜色随机跳」，必须用自己算的。
    private static func stableHash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return h
    }

    /// 8 组低饱和双色渐变：够区分，又不会在暗色背景上炸眼。
    private static let avatarPalette: [[Color]] = [
        [Color.hex(0x4C6EF5), Color.hex(0x22B8CF)],
        [Color.hex(0x7048E8), Color.hex(0xE64980)],
        [Color.hex(0x0CA678), Color.hex(0x66A80F)],
        [Color.hex(0xE8590C), Color.hex(0xF08C00)],
        [Color.hex(0x1C7ED6), Color.hex(0x5F3DC4)],
        [Color.hex(0xC2255C), Color.hex(0x862E9C)],
        [Color.hex(0x1098AD), Color.hex(0x0B7285)],
        [Color.hex(0x495057), Color.hex(0x212529)]
    ]

    private static func avatarTint(_ seed: String) -> [Color] {
        let key = seed.isEmpty ? "Aevis" : seed
        let idx = Int(stableHash(key) % UInt64(avatarPalette.count))
        return avatarPalette[idx]
    }

    /// 「我」在 UI 上的显示名：邮箱前缀（没有就用「我」）—— 占位头像上显示它的首字。
    private var sessionDisplayName: String {
        let mail = session.email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = mail.firstIndex(of: "@"), at != mail.startIndex else {
            return mail.isEmpty ? "我" : mail
        }
        return String(mail[mail.startIndex..<at])
    }

    private func abs(_ path: String) -> String {
        if path.isEmpty { return "" }
        if path.hasPrefix("http") { return path }
        if path.hasPrefix("/") { return APIClient.base + path }
        return APIClient.base + "/" + path
    }

    /// 输入框发送。
    /// ⚠️ 旧版这里 `guard session.token != nil else { return }` 静默返回，用户看到
    /// "点发送没反应"。现在：token 缺失 → 明确提示「登录已过期」+ 重新登录入口。
    @MainActor
    private func send() async {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard session.token != nil else {
            errorKind = .relogin
            withAnimation { error = APIError.userFacingMessage(code: 4401) + "后再发送。" }
            return
        }

        // 2026-12-18：违禁词（本地先查，云端再查一次）。云控 app_censor_enabled 可关。
        if (UserDefaults.standard.object(forKey: "aevisCensorEnabled") as? Bool ?? true) {
            let words = UserDefaults.standard.stringArray(forKey: "aevisCensorWords") ?? []
            let low = text.lowercased()
            if let hit = words.first(where: { !$0.isEmpty && low.contains($0.lowercased()) }) {
                errorKind = .retry
                withAnimation { error = "消息包含违禁词「\(hit)」，发不出去。" }
                return
            }
        }
        // 离线只读骨架（2026-12-01）：网络层已经会拦住写操作，这里提前拦一次是为了
        // 不让输入框先被清空、再弹一句"发送失败"——用户会以为字丢了。
        // 用 `NetState` 而不是 `AppGate.requireOnline`：这条路径在非 MainActor 上下文里，
        // `NetState` 是线程安全的纯静态，不需要 actor 跳转，也不会引入 await。
        if !NetState.isOnline {
            errorKind = .retry
            withAnimation { error = "当前处于离线状态，发送消息需要联网。请检查网络后重试。" }
            return
        }
        // 2026-12-16 长按「编辑」：发送时改原消息而不是再追加一条
        if let eid = editingID {
            input = ""
            editingID = nil
            atBottom = true
            stickyPaused = false
            await submitEdit(id: eid, newText: text)
            return
        }
        // 2026-12-16 长按「引用」：发送前把引用快照挂到这条消息上，随后清空引用条
        let quote = pendingQuote
        pendingQuote = nil
        input = ""
        atBottom = true                     // 用户主动发送 → 允许回到底部跟随
        stickyPaused = false                // 主动发送也解除「用户在上翻」的暂停
        // 输入条回弹：先压到 0.98，下一个 runloop 再用 0.18s 的弹簧弹回 1
        inputBounce = true
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.18, dampingFraction: 0.75)) {
                inputBounce = false
            }
        }
        await performSend(text: text, allowLineRetry: true, quote: quote)
    }

    /// 失败后重发：把**最后一轮**重来一遍。
    ///
    /// 普通文本：删掉那条 user 及其后的回复，把原文重新送一遍（一直是这么做的）。
    ///
    /// 分享卡片（2026-12-13 用户报「发送了这个的话，它说分享卡片不能重发一次」）：
    /// 这里以前是 `guard lastUser.music.isEmpty else { error = "分享卡片不能重发…" }`。
    /// 拦截的理由本身没错 —— 卡片的 `content` 是**给模型看的说明文字**（`[分享了歌曲] 歌名 · 歌手`），
    /// 拿它当用户原话再发一遍等于让用户把这句话说两次；但结论不该是「不能重发」：
    /// 首轮正好赶上 `/v1/llm/chat` 返 400 4003 失败时，用户就**永远发不出去**了。
    ///
    /// 正确做法是换一种方式重发（和分享面板当时走的是同一条路）：
    ///   1. 卡片气泡**留在原地**：`Msg.music` 那份 payload 就是卡片本身，
    ///      既不需要重建、也绝不能新建第二条（否则会「两条卡片」）；
    ///   2. 只砍掉卡片之后这一轮的残骸：空占位已经由 `reportFailure` 撤掉，
    ///      半截回复（尾巴带「回复中断」那句）留着会让新一轮回复挂在它下面；
    ///   3. `appendText: false` 重开一轮 —— 不往会话里插任何文本，
    ///      上下文里卡片那条 `content` 仍然只出现一次（`performSend` 里 `dropLast` 掉新占位）。
    @MainActor
    private func resend() async {
        guard session.token != nil else {
            errorKind = .relogin
            withAnimation { error = APIError.userFacingMessage(code: 4401) + "后再发送。" }
            return
        }
        // 正在收上一轮时不允许再开一轮（错误条按钮已 disabled，这里再兜一次）
        guard !sending else { return }
        guard let lastUserIdx = msgs.lastIndex(where: { $0.role == "user" }) else { return }
        let lastUser = msgs[lastUserIdx]

        // 语音（2026-12-14）：气泡和音频文件都留着，只砍掉这一轮的残骸重开一轮。
        // `content` 就是转写文本，重发仍按「语音」走（payload 顶层还带 is_voice）。
        if lastUser.isVoice {
            msgs = Array(msgs.prefix(through: lastUserIdx))
            LocalStore.save(pid: persona.id, msgs: msgs)
            await performSend(text: "", allowLineRetry: true, appendText: false, voice: true)
            return
        }

        if !lastUser.music.isEmpty {
            // 卡片（`content` 是给模型的说明，`music` 是界面载荷）：卡片保留，只清掉这一轮的回复。
            msgs = Array(msgs.prefix(through: lastUserIdx))
            LocalStore.save(pid: persona.id, msgs: msgs)
            await performSend(text: "", allowLineRetry: true, appendText: false)
            return
        }

        if !lastUser.img.isEmpty {
            // 2026-12-16 图片：气泡与 /v1/media 地址保留，OCR 文字仍由 modelContent 展开；
            // 只砍掉这一轮残骸重开一轮，绝不能把 `[图片]` 当用户原话再插一条。
            msgs = Array(msgs.prefix(through: lastUserIdx))
            LocalStore.save(pid: persona.id, msgs: msgs)
            await performSend(text: "", allowLineRetry: true, appendText: false)
            return
        }

        let text = lastUser.content
        let quote = Self.quoteRef(from: lastUser)   // 重发不丢引用元数据
        msgs = Array(msgs.prefix(upTo: lastUserIdx))
        LocalStore.save(pid: persona.id, msgs: msgs)
        await performSend(text: text, allowLineRetry: true, quote: quote)
    }

    /// 发送一段文本：落盘用户消息 → SSE 逐字收增量 → 落盘完整回复。
    /// 线路回落（直连→北京）已内置在 `APIClient.sendChatStream` 里，
    /// 这里不再做二次换线重试（否则已出字时会重复内容）。`allowLineRetry` 仅为兼容旧调用保留。
    ///
    /// `appendText`（2026-12-13）：`false` = **不再往会话里插这句文本**，只走后面的
    /// 「占位 assistant → payload → SSE → 收尾」。分享卡片用的就是这条路：
    /// 卡片（和用户附言）已经在 `MusicShareSheet.send(to:)` 里落盘了，这里只需要让 TA 回一条，
    /// 所以 `text` 是空串也不能提前 return。
    /// `quote`（2026-12-16）：长按引用后带过来的快照，写进这条 `Msg` 的 `quote*` 字段；
    /// 后端 `/v1/llm/chat` 没有独立 quote 字段，模型侧由 `modelContent` 拼进正文（不假装服务端已支持）。
    @MainActor
    private func performSend(text: String, allowLineRetry: Bool = true,
                             appendText: Bool = true, voice: Bool = false,
                             quote: QuoteRef? = nil) async {
        guard let token = session.token else {
            errorKind = .relogin
            withAnimation { error = APIError.userFacingMessage(code: 4401) + "后再发送。" }
            return
        }
        if appendText {
            var mine = Msg(role: "user", content: text)
            mine.id = UUID()
            if let quote {
                mine.quote = quote.summary
                mine.quoteID = quote.sourceID.uuidString
                mine.quoteSender = quote.sender
                mine.quoteKind = quote.kind
                mine.quoteThumb = quote.thumb
            }
            msgs.append(Self.stamped(mine))
            LocalStore.save(pid: persona.id, msgs: msgs)
        }

        #if DEBUG
        if demo {
            // 截图模式：假的延时回一句，保持非流式（CI 截图靠它）
            sending = true
            try? await Task.sleep(nanoseconds: 300_000_000)
            msgs.append(Self.stamped(Msg(role: "assistant", content: "（她笑了笑）我在听。")))
            LocalStore.save(pid: persona.id, msgs: msgs)
            sending = false
            return
        }
        #endif

        // 先插一条空 assistant 占位（滚动 / 落盘都靠这个 id），但**不渲染**它
        // （见列表里的 `isPendingAssistant` 过滤）—— 2026-12-30（build 178）起改为真流式：
        // 第一片思考或正文一到，`streamingID` 让它立刻以单气泡实时显示（不再等整条收完再本地回放）。
        let assistantID = UUID()
        var placeholder = Msg(role: "assistant", content: "")
        placeholder.id = assistantID
        msgs.append(Self.stamped(placeholder))

        sending = true
        error = ""
        errorKind = .none
        streamingID = assistantID
        thinkingOpen.remove(assistantID)
        // 只带最近 20 条；dropLast 去掉刚插入的空 assistant，别把空内容发给模型
        // 2026-12：分享卡片的 `content` 是短句（列表预览用），发给模型时换成**完整版**
        // （见 `modelContent(for:)`）—— 界面短、模型全，两不耽误。
        let payload: [[String: String]] = msgs.dropLast().suffix(20).map {
            ["role": $0.role, "content": modelContent(for: $0)]
        }
        // 2026-12-14：正在一起听什么 + 音乐工具协议，**只进 system 段**（见 `turnReply` 的 `systemExtra`）。
        // 以前是拼到最后一条 user 消息后面 —— 线上实测用户只说 2~6 字，其余 337 字全是注入，
        // 模型被这段指令带跑（第三人称旁白、凭空换场景）。user 消息现在必须是纯用户语义。
        let musicExtra = musicSystemExtra()

        do {
            // 2026-12-30（build 178）：真流式 —— 每轮请求 `stream:true`，思考增量与正文增量
            // 边到边回调（见 `turnReplyStream` / `APIClient.sendChatStreamWithTools`）。
            // 服务端对 delta.content 实时剥离 `<status>`；其它标记（听歌邀请、音乐动作）在
            // `applyStreamContent` 里用 `streamVisible` 藏住半截，收尾再按完整文本统一剥离。
            let turn = try await turnReplyStream(token: token, payload: payload,
                                                 voice: voice, systemExtra: musicExtra,
                                                 assistantID: assistantID)
            // 当前状态：每轮更新顶栏第二行（服务端已落库，下次进页 GET 也能取到）。
            applyChatStatus(Self.cleanGlyphs(turn.status))
            // 2026-12-14：AI 回复里可能带着「想和你一起听」的指令块（`<listen_invite>{…}</listen_invite>`）。
            // 当场剥出来：正文照常落 `content`，载荷落 `invite` —— 界面渲染成卡片，不是一坨 JSON。
            // （后端 `/v1/llm/chat` 只透传文本，这套标签协议两端天然对齐，无需服务端改动。）
            let parsed = ListenInviteMarkup.split(turn.reply)
            // 音乐动作（试听 / 暂停 / 切歌 / 一起听）：`<music_action>{…}</music_action>`，
            // 同样剥掉 → 正文干净，动作本地执行（见 `ChatMusic.swift`）。
            let musicParsed = ChatMusicMarkup.split(parsed.text)
            let finalText = Self.cleanGlyphs(musicParsed.text)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // 整条收完 → 「正在输入…」收掉 → 按**发送那一刻的聊天模式**播动效（纯客户端，服务端不管动效）：
            //   · 普通对话（chat）：不逐字。整条文本一次落定 → `bubbleLines` 按行拆成多个气泡
            //     → `BubblePopIn` 的 popSlot 让它们一条条「弹」出来（微信那种一条条消息弹出来）；
            //   · 内心 OS（narrative）：保留本地逐字（一个字一个字冒出来，整段一个气泡）。
            let styleAtSend = APIClient.outputStyle(for: chatPersona)
            chatStyle = styleAtSend
            streamingID = nil
            sending = false
            // 先执行模型发起的音乐动作（最多 3 条）：结果只弹一行 toast，不落盘、不进气泡。
            var musicNote = ""
            if !musicParsed.actions.isEmpty {
                musicNote = await ChatMusicRunner.run(musicParsed.actions, personaID: persona.id)
            }
            // （流式已把正文实时显示完，不再走本地逐字回放 `revealText`。）
            // 收尾：用完整文本校准，落盘 + 触发云备份
            await MainActor.run {
                if let i = msgs.firstIndex(where: { $0.id == assistantID }) {
                    // 只用剥完标记的正文：纯邀请卡时它是空串（气泡靠 `invite` 渲染），
                    // 绝不能把原来的 `full`（里面还带着 JSON 指令）落盘。
                    msgs[i].content = finalText
                    msgs[i].reasoning = turn.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "" : turn.reasoning
                    if let invite = parsed.invite {
                        msgs[i].invite = invite.encoded()
                    }
                    // 纯音乐动作（没正文、也没邀请卡）→ 不留空气泡
                    if finalText.isEmpty && parsed.invite == nil {
                        msgs.remove(at: i)
                    }
                    scrollTick += 1
                }
                if !musicNote.isEmpty { chatToast = musicNote }
                LocalStore.save(pid: persona.id, msgs: msgs)
                // 2026-12-12：改成 30 秒节流（原来 pushIfNeeded 是 2 秒去抖，等于每条都推）。
                // 推的是同一份「本地全量 → 云端整包覆盖」，语义没变，只是少打几十次请求。
                PersonaCloudSync.shared.onMessageSent(token: token)
                // 最终完整回复落库后发一次本地通知（流式中不弹）。
                // 纯动作 / 纯邀请卡（正文为空）不推空白通知：邀请卡用卡片文案兜底，纯动作不推。
                if finalText.isEmpty && parsed.invite == nil {
                    // 只有音乐动作、没有正文：不推通知
                } else if finalText.isEmpty, let invite = parsed.invite {
                    notifyAssistantReply("想和你一起听《\(invite.songName)》")
                } else {
                    notifyAssistantReply(Self.cleanGlyphs(musicParsed.text))
                }
                // 2026-12-16：「自动翻译」开启时，对方每轮回复落库后自动补一条译文
                // （仍走 /v1/llm/chat 的正常计费请求，不是造假本地译文；失败静默、不打断聊天）。
                if autoTranslate && !finalText.isEmpty {
                    let aid = assistantID
                    let src = finalText
                    Task { await runTranslate(id: aid, source: src, announce: false) }
                }
            }
        } catch {
            // 流式中途失败：已经显示出来的半段正文保留（尾巴标「回复中断」）；
            // 尚未吐正文但已有思考过程时，保留思考面板，不做成空气泡。
            streamingID = nil
            let partial: String = {
                guard let cur = msgs.first(where: { $0.id == assistantID }) else { return "" }
                return Self.cleanGlyphs(Self.streamVisible(cur.content))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }()
            await reportFailure(error, assistantID: assistantID, partial: partial)
        }
        streamingID = nil
        sending = false
    }

    // MARK: - 流式增量写入（2026-12-30，build 178）

    /// 收到一段正文增量后的界面刷新：`raw` 是本轮已累积的原始正文（未截标记），
    /// 先经 `streamVisible` 藏掉半截协议标记再写进占位消息的 `content`；
    /// 节流刷新滚动（≥60ms）与落盘（≥1.2s）。
    @MainActor
    private func applyStreamContent(_ raw: String, id: UUID) {
        guard streamingID == id, let i = msgs.firstIndex(where: { $0.id == id }) else { return }
        msgs[i].content = Self.cleanGlyphs(Self.streamVisible(raw))
        let now = Date()
        if now.timeIntervalSince(lastStreamPaint) >= 0.06 {
            lastStreamPaint = now
            scrollTick += 1
        }
        if now.timeIntervalSince(lastStreamSave) >= 1.2 {
            lastStreamSave = now
            LocalStore.save(pid: persona.id, msgs: msgs)
        }
    }

    /// 收到一段思考增量（`reasoning_content`）：实时追加进 `reasoning`，边思考边可见。
    @MainActor
    private func applyStreamReasoning(_ piece: String, id: UUID) {
        guard streamingID == id, let i = msgs.firstIndex(where: { $0.id == id }) else { return }
        msgs[i].reasoning += piece
        let now = Date()
        if now.timeIntervalSince(lastStreamPaint) >= 0.06 {
            lastStreamPaint = now
            scrollTick += 1
        }
    }

    /// 工具执行完、下一轮模型请求开始前：清空本轮正文（过渡性的话不留），思考后面补一个空行分段。
    @MainActor
    private func applyStreamRoundReset(id: UUID) {
        guard let i = msgs.firstIndex(where: { $0.id == id }) else { return }
        msgs[i].content = ""
        if !msgs[i].reasoning.isEmpty && !msgs[i].reasoning.hasSuffix("\n\n") {
            msgs[i].reasoning += "\n\n"
        }
        scrollTick += 1
    }

    /// 本地逐字显示（2026-12-14）：整条正文已经到手，这里只在界面上「一个字一个字冒出来」。
    /// - 只有界面在变，不产生任何请求；
    /// - 长文按长度提步长（1/2/4 字一拍），避免 2000 字要等半分钟；
    /// - 每吐一次 `scrollTick += 1`，贴底时列表跟着往下滑；
    /// - 气泡被删 / 切走会话时直接返回，不报错。
    @MainActor
    private func revealText(_ full: String, id: UUID) async {
        let chars = Array(full)
        guard !chars.isEmpty else { return }
        let step: Int
        let interval: UInt64
        if chars.count > 900 { step = 4; interval = 12_000_000 }
        else if chars.count > 320 { step = 2; interval = 15_000_000 }
        else { step = 1; interval = 22_000_000 }
        var shown = 0
        while shown < chars.count {
            if Task.isCancelled { break }
            shown = min(shown + step, chars.count)
            guard let i = msgs.firstIndex(where: { $0.id == id }) else { return }
            msgs[i].content = String(chars[0..<shown])
            scrollTick += 1
            if shown < chars.count {
                try? await Task.sleep(nanoseconds: interval)
            }
        }
    }

    /// AI 最终回复落库后发本地通知。
    /// A. App 不在前台 → 一定发；B. 前台但不在这个角色聊天页 → 发；
    /// C. 前台且正停在这个角色聊天页 → 不发（消息就在眼前）。
    @MainActor
    private func notifyAssistantReply(_ full: String) {
        #if DEBUG
        if demo { return }
        #endif
        let isForeground = scenePhase == .active
        if isForeground && PushCenter.shared.currentOpenPersonaID == persona.id { return }
        let body = Self.notificationPreview(full)
        guard !body.isEmpty else { return }
        let n = LocalStore.unread(persona.id) + 1
        LocalStore.setUnread(persona.id, n)
        let name = titleName.isEmpty ? persona.name : titleName
        PushCenter.shared.notify(title: name, body: body, personaID: persona.id,
                                 personaName: name, badge: n)
    }

    /// 通知正文：去掉 markdown / 括号动作，压成一行，最多 60 字。
    private static func notificationPreview(_ raw: String) -> String {
        var s = raw
        for pattern in [#"（[^）]*）"#, #"\([^)]*\)"#, #"[*_`#>~]"#] {
            s = s.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { s = raw.trimmingCharacters(in: .whitespacesAndNewlines) }
        return String(s.prefix(60))
    }

    /// 发一轮**流式**请求（带本地工具循环），返回完整正文 + 当前状态 + 思考过程。
    /// 2026-12-30（build 178）：恢复真流式（SSE）——每个思考/正文增量实时写进消息并显示。
    /// 线路回落由 `APIClient.streamRoundWithFailover` 内部按 orderedLines 做（直连→北京）。
    /// model 用**该角色**选中的模型（modelForPersona）；temperature 用该角色温度设置。
    @MainActor
    private func turnReplyStream(
        token: String, payload: [[String: String]],
        voice: Bool = false,
        systemExtra: String? = nil,
        assistantID: UUID
    ) async throws -> APIClient.ChatTurn {
        let model = modelForPersona
        guard !model.isEmpty else {
            throw APIError.decode("模型列表还没加载完成，请稍后重发")
        }
        let env = APIClient.timeAwareEnabled(for: chatPersona)
            ? await EnvContext.shared.snapshot(maxWait: 1.5) : nil
        // 本轮已收到的原始正文（未截标记）；闭包捕获它累积，收尾以接口返回的完整 reply 为准。
        var rawContent = ""
        lastStreamPaint = .distantPast
        lastStreamSave = .distantPast
        return try await APIClient.sendChatStreamWithTools(
            token: token, model: model, messages: payload,
            temperature: temperature,
            persona: chatPersona,
            env: env,
            extra: voice ? (["is_voice": true, "msg_type": "voice"] as [String: Any]) : nil,
            systemExtra: systemExtra,
            onContent: { piece in
                rawContent += piece
                self.applyStreamContent(rawContent, id: assistantID)
            },
            onReasoning: { piece in
                self.applyStreamReasoning(piece, id: assistantID)
            },
            onRoundReset: {
                rawContent = ""
                self.applyStreamRoundReset(id: assistantID)
            })
    }

    /// 发一轮**非流式**请求，返回正文 + 当前状态。
    /// （旧入口，保留兼容；聊天页现在走 `turnReplyStream`。）
    @MainActor
    private func turnReply(
        token: String, payload: [[String: String]],
        voice: Bool = false,
        // 本轮 system 附加段（「一起听」状态）。nil = 这一段都不加，行为与以前一致。
        systemExtra: String? = nil
    ) async throws -> APIClient.ChatTurn {
        // 模型 id 现在完全来自服务端（`/v1/llm/models` 的 default 或用户选择）。
        // 还没拉到列表时**不能**瞎猜一个模型发出去 —— 那等于客户端替服务端做计费决策，
        // 而且用户会看到一条「用错模型」的回复却查不出原因。宁可让他点一次重发。
        let model = modelForPersona
        guard !model.isEmpty else {
            throw APIError.decode("模型列表还没加载完成，请稍后重发")
        }
        // 2.70：发送前取一次环境（城市 / 天气 / 时间）。最多等 1.5 秒：
        // 有缓存立即返回，超时就退回旧缓存 / nil —— **绝不能因为天气把消息卡住**。
        // 2026-12-11：角色设置里的「时间感知」关掉后，这一轮就不带环境段。
        let env = APIClient.timeAwareEnabled(for: chatPersona)
            ? await EnvContext.shared.snapshot(maxWait: 1.5) : nil
        // 2026-12-30（build 176）：走带本地工具的对话循环（/v1/llm/chat 透传 tools）。
        // 没有开启任何工具时内部直接退回 sendChatTurn，行为与以前完全一致。
        return try await APIClient.sendChatTurnWithTools(
            token: token, model: model, messages: payload,
            temperature: temperature,
            // 2026-12-03：**每轮都带人设**。不传的话 `/v1/llm/chat` 拿到的是一份
            // 没有 system 的裸对话，模型只能按自己的默认人格回答 —— 就是用户说的
            // 「聊天不带人设」。这里传的是"当前选中的这个人"，不是首条才传。
            persona: chatPersona,
            // 2.70：环境说明跟在人设后空一行，让模型能读到城市 / 天气 / 时间。
            env: env,
            // 2026-12-14 语音：请求体顶层带两个标记（**不塞进 messages** ——
            // `/v1/llm/chat` 会把 messages 原样转发上游，多出来的键可能直接 400）。
            // 后端接上后：`is_voice=true` 时可以在 system 里补一句「用户这条是语音说的，
            // 你收到的是转写文字，别把它当成打字」。客户端已经用正文前缀
            // `[语音消息 0:05]` 做了同样的提示（见 `modelContent`），不依赖后端也能生效。
            extra: voice ? (["is_voice": true, "msg_type": "voice"] as [String: Any]) : nil,
            // 2026-12-14：「一起听」状态并进 system 段（人设 → 环境 → 这段），不碰 user 消息。
            systemExtra: systemExtra)
    }

    /// 归类错误并撤/标记空气泡。`partial` 是已经收下的正文（非流式下恒为空串）。
    @MainActor
    private func reportFailure(_ error: Error, assistantID: UUID, partial: String) {
        let (msg, kind) = Self.classify(error)
        withAnimation {
            self.error = msg
            self.errorKind = kind
        }
        if let i = msgs.firstIndex(where: { $0.id == assistantID }) {
            let kept = partial.trimmingCharacters(in: .whitespacesAndNewlines)
            if kept.isEmpty {
                if !msgs[i].reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // 2026-12-30（build 178）：只收下了思考过程、正文还没来 —— 保留这一条，
                    // 思考面板可回看，正文位给出中断提示（而不是连思考一起删掉）。
                    msgs[i].content = "（回复中断，可点「重发」）"
                    LocalStore.save(pid: persona.id, msgs: msgs)
                } else {
                    msgs.remove(at: i)      // 一个字都没出：撤掉空气泡，可点「重发」
                }
            } else {
                // 已经吐出来的半段照样整条弹出，尾巴补一句可重发
                msgs[i].content = partial + "\n（回复中断，可点「重发」）"
                LocalStore.save(pid: persona.id, msgs: msgs)
            }
        }
        // 封禁 / 冻结 / 注销（4113/4114/4115）：不留在聊天页让用户点「重试」，
        // 直接清登录态回登录页，由登录页顶部说明真实原因（见 LoginView.signOutBanner）。
        // 放在空气泡清理之后：根视图切走时 msgs 已经落盘干净，下次进来不会留一条空回复。
        session.signOutIfAccountStatusBlocked(error)
    }

    /// 错误 → (人话提示, 动作类型)。覆盖：401/4401/403 掉签、4113/4114/4115 账号状态、
    /// 402/额度不足、SSL/网络、其它。服务端给了 msg 的一律走 `APIError.userFacingMessage`
    /// （全工程唯一口径，本文件不另写一套）；只有**服务端连 msg 都没给**时，
    /// 这里补一句「状态码 + 这一轮没发出去 + 可以重发」—— 不糊成「网络不太稳定」。
    static func classify(_ error: Error) -> (String, ErrorKind) {
        if let api = error as? APIError {
            switch api {
            case let .http(code, msg):
                if APIError.isReloginCode(code) {
                    return (APIError.userFacingMessage(code: code, serverMessage: msg) + "。", .relogin)
                }
                if code == 402 || code == 4020 || code == 4021 || code == 4022 {
                    return ("本周额度已用完，请充值墨点或开通会员。", .recharge)
                }
                // 服务端给了人话就原样用它（`userFacingMessage` 的同一套口径：服务端 msg 优先）。
                // `attemptChatStream` 非 2xx 时 msg 恒为空串（它只抛状态码），
                // 以前这里补的是「请求失败（400）」—— 纯技术话术，用户不知道发生了什么、
                // 也不知道下一步做什么（2026-12-13 用户报分享卡片发不出去就是这个 400）。
                // 现在空 msg 时给出「状态码 + 这一轮没发出去 + 可以重发」三件事。
                if !msg.isEmpty { return (msg, .retry) }
                let head = code > 0 ? "服务端返回 \(code)" : "线路暂不可用"
                return (head + "，这一轮没有发出去，可点「重发」再试一次。", .retry)
            case let .decode(m):
                return ("数据解析失败：\(m)", .retry)
            case .offline:
                return ("当前处于离线状态，该操作需要联网后才能完成。", .retry)
            }
        }
        // URLError：SSL 失败（自签证书不在 ATS 例外内 / 证书链问题）、断网、超时
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorServerCertificateUntrusted,
                 NSURLErrorSecureConnectionFailed,
                 NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorClientCertificateRejected:
                return ("线路证书校验失败，已尝试切换线路，请重试。", .retry)
            case NSURLErrorNotConnectedToInternet:
                return ("网络未连接，请检查网络后重试。", .retry)
            case NSURLErrorTimedOut:
                return ("连接超时，请重试。", .retry)
            default:
                return (error.localizedDescription, .retry)
            }
        }
        return (error.localizedDescription, .retry)
    }

    /// 是否「线路级」错误（值得换一条线路重试）：SSL 失败 / 连不上 / 超时 / 5xx。
    static func isLineLevelError(_ error: Error) -> Bool {
        if let api = error as? APIError, case let .http(code, _) = api {
            return code == 0 || (500...599).contains(code)
        }
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        switch ns.code {
        case NSURLErrorServerCertificateUntrusted,
             NSURLErrorSecureConnectionFailed,
             NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid,
             NSURLErrorClientCertificateRejected,
             NSURLErrorCannotConnectToHost,
             NSURLErrorTimedOut,
             NSURLErrorNetworkConnectionLost:
            return true
        default:
            return false
        }
    }
}

/// 底部哨兵的位置偏好键（判断「是否贴底」用）。
private struct BottomEdgeKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// 输入栏顶边（全局坐标）偏好键：用来判断列表有没有被输入栏/键盘盖住。
private struct InputBarTopKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - 气泡进场动效（2026-12-03 起；2026-12-08 改成「整条弹出」）

/// SSE 增量缓冲。
///
/// 为什么需要：`onDelta` 在 URLSession 后台线程串行回调，以前直接把 delta 追加到气泡的
/// `content` 上 —— 用户看到的就是「一个字一个字挤出来」。现在先攒在缓冲里，这一轮收完
/// 一次性写进消息模型，气泡再整条弹出（用户原话：「不是逐字，对方也要弹出来个动效」）。
/// 只有单一写者、收完才读，不需要加锁（标记 `@unchecked Sendable` 是为了跨到
/// URLSession 的回调线程时不出并发告警）。
private final class StreamBuffer: @unchecked Sendable {
    var text = ""
}

/// 新气泡进场：**整条**从下方轻微上浮 + 淡入 + 轻微缩放。
///
/// 参数（2026-12-08 定稿）：
/// - 对方（AI）：`scale 0.92 → 1.0`、`offset y 14 → 0`、`opacity 0 → 1`，
///   `.spring(response: 0.3, dampingFraction: 0.8)`（≈0.25s 落定，微信那种「弹出来」）；
/// - 自己：保持原样，只从右侧 14pt 滑入 + 淡入，不做缩放（用户只要求对方要弹）；
/// - `popSlot`：离末尾第几条，每条多等 50ms（40–60ms 区间取中），连续多条不会同时炸开；
/// - 减弱动效（`accessibilityReduceMotion`）开启时直接到位，不播任何位移/缩放/淡入。
///
/// 三条老约束（都是踩过的坑）：
/// 1. **只对新的那条做**。滚动复用时 `LazyVStack` 会重建行、重新触发 `onAppear`，
///    所以用 `popped` 集合挡住 —— 里面已经有这个 id 就直接把 `shown` 置 true，不播动画。
/// 2. **锚点跟着对齐方向**：对方贴左，锚在 `.bottomLeading`；锚错边会像从远处甩出来。
/// 3. 动画放到下一个 runloop 起：和首帧布局在同一个事务里改状态，SwiftUI 会跳过动画，
///    变成"啪"地出现 —— 这是这类 `onAppear` 动效最常见的失效原因。
private struct BubblePopIn: ViewModifier {
    let id: String
    let isMine: Bool
    @Binding var popped: Set<String>
    /// 离末尾第几条（0 = 最新到的那条，0 延迟立即弹）
    var popSlot: Int = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    /// 2026-12-10：错峰 40–60ms 取 **55ms**，最多叠 3 条（>165ms 就像卡顿而不是动效）。
    private var staggerDelay: Double {
        Double(min(max(popSlot, 0), 3)) * 0.055
    }

    /// 条目入场弹簧：0.42s 落定、阻尼 0.72 —— 有回弹但不抖，微信那种「弹出来」。
    private static let popAnimation: Animation = .spring(response: 0.42, dampingFraction: 0.72)

    func body(content: Content) -> some View {
        content
            // 2026-12-10 三件套一起走：淡入 + 从 0.86 弹到 1.0 + 12pt 位移。
            // 锚点贴气泡内侧角（自己右下 / 对方左下），像从对话那一侧"蹦"出来。
            .opacity(shown || reduceMotion ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : 0.86,
                         anchor: isMine ? .bottomTrailing : .bottomLeading)
            .offset(x: shown || reduceMotion ? 0 : (isMine ? 12 : -12),
                    y: shown || reduceMotion ? 0 : 12)
            .onAppear {
                // 减弱动效：直接到位，连"先藏后显示"都不做
                if reduceMotion || popped.contains(id) {
                    shown = true
                    return
                }
                popped.insert(id)
                if staggerDelay <= 0 {
                    DispatchQueue.main.async {
                        withAnimation(Self.popAnimation) { shown = true }
                    }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + staggerDelay) {
                        withAnimation(Self.popAnimation) { shown = true }
                    }
                }
            }
    }
}

/// 气泡按压反馈（2026-12-10）：按下缩到 0.97，松手弹回。
///
/// 用 `simultaneousGesture` 而不是 `onLongPressGesture`：后者会抢手势、
/// 让聊天列表在气泡上起手时滚不动；simultaneous 只旁听按压状态，滚动不受影响。
private struct BubblePressFeedback: ViewModifier {
    @GestureState private var pressed = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(pressed ? 0.97 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.8), value: pressed)
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.12)
                    .updating($pressed) { value, state, _ in state = value }
            )
    }
}


/// 按下缩小、松手回弹的按钮样式（2026-12-03「Q 弹」）。
///
/// `.plain` 的按钮按下去只有一点点系统高亮，聊天发送键几乎没反馈；
/// 这里给到 0.92 的按下缩放 + 一条短弹簧，手感才跟得上气泡动效。
private struct PressScaleButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.92

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.7),
                       value: configuration.isPressed)
    }
}

// MARK: - 顶栏圆形玻璃按钮（2026-12-14 按用户参考图）

/// 聊天顶栏右侧的 40×40 圆形玻璃按钮。
///
/// 玻璃数值**整套抄 `AEBackPill`**（`Views/GlassComponents.swift`），一个都不另发明：
/// - 底：`Circle` + `.ultraThinMaterial`，其上再压白膜（浅 0.45 / 深 0.10）——
///   ⚠️ 顺序不能反，材质必须在最底采样真实背景（2026-12-12 踩过）；
/// - 描边白 1pt（浅 0.55 / 深 0.18），阴影 black 6% / radius 8 / y 2；
/// - 按压走 `AEPressScaleStyle`（0.96 缩放，全 App 玻璃按钮统一手感）。
///
/// 与 `AEBackPill` 的唯一差别是形状：`Capsule` → `Circle`。
/// 只在聊天页用，所以留在本文件（不往 GlassComponents 塞一次性组件）。
private struct ChatTopCircleButton<Label: View>: View {
    var size: CGFloat = 40
    let action: () -> Void
    let label: Label

    init(size: CGFloat = 40,
         action: @escaping () -> Void,
         @ViewBuilder label: () -> Label) {
        self.size = size
        self.action = action
        self.label = label()
    }

    @Environment(\.colorScheme) private var scheme

    private var isDark: Bool { scheme == .dark }

    var body: some View {
        Button(action: action) {
            label
                .frame(width: size, height: size)
                .background {
                    ZStack {
                        Circle().fill(.ultraThinMaterial)                        // 最底：真模糊
                        Circle().fill(Color.white.opacity(isDark ? 0.10 : 0.45)) // 其上：薄膜只压亮度
                    }
                }
                .overlay {
                    Circle().stroke(Color.white.opacity(isDark ? 0.18 : 0.55), lineWidth: 1)
                }
                .clipShape(Circle())
                .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 2)
                .contentShape(Circle())
        }
        .buttonStyle(AEPressScaleStyle())
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - 「一起听」邀请 → 播放页（2026-12-14）

/// 从邀请卡点进播放页的转场外壳。
///
/// 用户口径是「**淡入**切到播放器页」，但 `fullScreenCover` 的转场是系统写死的上滑 ——
/// 所以这里只做一件事：内容 0.26s 渐显（上滑过程中画面淡进来，收尾是干净的整屏）。
/// 减弱动态效果时直接到位，不做多余的淡入。
private struct TogetherPlayerCover: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        // 播放页本身仍然是工程里**唯一**那一个（`MusicView` = `MusicPlayerView`，含一起听）
        MusicView()
            .opacity(appeared || reduceMotion ? 1 : 0)
            .onAppear {
                if reduceMotion { appeared = true; return }
                withAnimation(.easeOut(duration: 0.26)) { appeared = true }
            }
    }
}

// MARK: - 语音草稿（2026-12-14）

/// 「转不出文字」时的手动输入确认页数据。
///
/// 三种来源都落在这里：后端 ASR 没上线 / 系统识别失败 / 用户说的太轻。
/// `url` 是录音文件的绝对路径（还没决定发原声还是发文字，所以文件先留着）；
/// 发文字或取消时由 `ChatView.sendVoiceDraft` / `cancelVoiceDraft` 删掉，不留孤儿文件。
private struct VoiceDraft: Identifiable {
    enum Mode: String {
        /// 发原声：消息里是语音条，AI 收到转写文字
        case voice
        /// 发文字：只发文字，音频文件转写完即删
        case text
    }

    let id = UUID()
    var url: URL
    var duration: Double
    var mode: Mode
    var text: String
}
