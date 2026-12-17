import Combine
import Foundation
import SwiftUI

/// 一起听。
///
/// ## 形态选择器已经删掉了（2026-10-02 用户拍板）
///
/// 用户原话：「一点进去，不是有一个ta控制，然后网易云一起听吗？那个就不要了」
/// —— 说的是播放器里那个「同步听 / ta控制 / 一起听房间」的分段控件。
///
/// 删掉是对的：那三个形态本来就不是三种体验，而是**同一个体验的三个完成度**
/// （「一起听房间」压根没接，界面上还写着"还没接"；「ta控制」只是把ta的歌词
/// 碎碎念关掉）。真正该有的一直只有一种：
///
/// > **歌在这儿放，ta跟着听、跟着说，而且ta想切歌就切。**
///
/// 所以 `ListenTogetherMode` 这个枚举、`AppSettings.listenTogetherMode` 这个设置
/// **全部删掉**。留着它们只会有一种下场：某天有人在某个角落里又把它读出来，
/// 于是ta莫名其妙不说话了（旧的 `herControl` 分支就是这么写的 ——
/// `guard mode == .sync else { return }`，选中"ta控制"就等于让ta闭嘴）。
///
/// ## 为什么能真的"一起"
/// 播放器里已经算出了**当前唱到哪一句**（`MusicPlayer.currentLyricLine`），
/// 所以ta知道你听到哪儿了 —— ta的话是接着这一句说的，不是随便说。
///
/// 刻意不自动念出来：音乐正在放，ta再说话会把人声盖掉。
/// 所以ta的反应先落在面板上，想听就点旁边的小喇叭。
///
/// ⚠️ `@MainActor`（2026-09-26 补的）：它读 `MusicPlayer.shared` 的 `@Published`
/// 和 `current` / `currentLyricLine`，而 `MusicPlayer` 现在是 `@MainActor` 的 ——
/// 不加这个，编译直接报「main actor-isolated property cannot be accessed
/// from outside of the actor」。它的调用方全是视图（本来就在主线程），
/// 加上没有任何副作用。
@MainActor
final class ListenTogetherService: ObservableObject {
    static let shared = ListenTogetherService()

    @Published private(set) var active = false
    /// ta的实时反应（新的在前）
    @Published private(set) var herLines: [String] = []
    @Published private(set) var thinking = false
    @Published var statusLine: String?

    /// 每几句歌词说一次。太少会吵，太多就没参与感。
    @Published var linesPerComment: Int = 3
    /// 两次开口之间至少隔多久（秒）—— 就算歌词刷得快，也不会连珠炮。
    @Published var minimumGap: Double = 25

    private var cancellable: AnyCancellable?
    private var lyricCount = 0
    private var lastSpokeAt = Date.distantPast

    private var persona = Persona()
    /// 这一场「一起听」属于谁 —— **开唱时**定好（不是每次开口再取当前联系人）。
    private var owner: UUID?
    private var config = LLMConfig(baseURL: "", apiKey: "", model: "")
    private var memory: [String] = []

    private init() {}

    var currentTrackTitle: String {
        MusicPlayer.shared.current.map { $0.display } ?? "还没放歌"
    }

    /// 「此刻你们正一起听什么、唱到哪一句」—— **一行**，给模型和界面共用。
    ///
    /// ## 为什么要有它（2026-12 用户点名）
    /// 用户要的是：「退出一起听页之后，聊天里还留着一条歌词浮条，
    /// **AI 侧也要能读到『当前在一起听 + 当前这句歌词』这个状态**」。
    ///
    /// 以前这个状态只在播放器内部（`MusicPlayer.currentLyricLine`）算，
    /// 聊天页拼提示词时压根不知道你们在听歌 —— 于是回到聊天页问「这首歌怎么样」，
    /// ta 一脸茫然。现在聊天页把这一行塞进背景资料（见 `ChatView.send`），
    /// 界面上那条浮条也读它，两处口径**同一份**。
    ///
    /// 没在放歌 / 没在一起听 → nil（聊天页就不用塞了）。
    var liveStateLine: String? {
        guard active, let track = MusicPlayer.shared.current else { return nil }
        let line = MusicPlayer.shared.currentLyricLine ?? ""
        var text = "你们此刻正**一起听歌**：《\(track.title)》"
        if !track.artist.isEmpty { text += " - \(track.artist)" }
        if line.isEmpty {
            text += "（这一会儿没有歌词，可能是前奏或纯音乐）"
        } else {
            text += "，刚唱到「\(line)」这一句"
        }
        text += "。用户此刻可能不在播放器里，但歌还在放、你们还在一起听。"
        return text
    }

    // MARK: - 开始 / 结束

    func start(persona: Persona, config: LLMConfig, memory: [String]) {
        self.persona = persona
        // ⭐ 把「这一场属于谁」定在开唱这一刻：ta后面跟歌词说的话、打字聊的话
        //    都算这个人的（免得中途切人时写错心情）。
        self.owner = ChatStore.shared.currentContactID
        self.config = config
        self.memory = memory
        herLines = []
        lyricCount = 0
        lastLineSeen = ""
        lastSpokeAt = Date.distantPast
        active = true
        statusLine = nil
        // 一起听默认打开外放语音？不 —— 音乐在放，让ta念会盖住歌。
        observeLyrics()
        startHeartbeat()
    }

    func stop() {
        active = false
        owner = nil
        cancellable?.cancel()
        cancellable = nil
        stopHeartbeat()
        lyricCount = 0
        lastLineSeen = ""
        // 「结束一起听」= 这一场散了，口头聊的那些也清掉。
        // ⚠️ 只是**界面上**清掉 —— 两边的话都已经进了正式聊天记录
        //    （见 `send`），所以什么都不会丢。
        chatLines = []
    }

    // MARK: - 定时自动说一句（用户 2026-10-31 要求）

    /// 上一版只有两种开口方式：**跟着歌词说** 和 **手戳一下「让ta说一句」**。
    /// 用户点名把那个按钮取消掉、改成「要不就定时说一句，AI 自己自动说」——
    /// 因为他听的多半是纯音乐 / 前奏很长的歌，纯靠歌词的话整场没声音，
    /// 看着就像一起听没生效。
    ///
    /// 所以加一条**兜底心跳**：只要在放歌、且上一句已经过去 `autoSpeakGap` 秒，
    /// 就自己开口。跟歌词那条**共用 `lastSpokeAt`**，不会两边抢着说。
    @Published var autoSpeakEnabled = true

    /// 两句之间至少隔多久（秒）。别小 —— 音乐在放，人一直说话是噪音。
    var autoSpeakGap: Double = 75

    private var heartbeat: Timer?

    private func startHeartbeat() {
        stopHeartbeat()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.heartbeatTick() }
        }
    }

    private func stopHeartbeat() {
        heartbeat?.invalidate()
        heartbeat = nil
    }

    /// 回到前台时把「一起听」这套东西重新拉起来（2026-12）。
    ///
    /// ## 它修的是哪两个"静默掉线"
    /// 1. **心跳计时器**：`Timer` 在 App 进后台时会被系统挂起，理论上回前台会续上，
    ///    但只要在后台期间被内存回收 / 计时器被 invalidate，回来就永远不响了 ——
    ///    表现是「还在听，ta 再也没说过话」，而且**一句报错都没有**。
    /// 2. **音频会话**：回来那一下可能被别人（来电 / Siri / 别的播放器）改掉，
    ///    不改回来，锁屏控件是空的、甚至歌停了。`AudioSession.reassertIfPlaying()`
    ///    只保证"在放就重新声明"，这里再补一次「还在放就确保真的在放」。
    ///
    /// 由 `RootView` 的 `scenePhase == .active` 那条路调（跟 `AudioSession` 同一处）。
    func reviveAfterBackground() {
        guard active else { return }
        if heartbeat == nil { startHeartbeat() }
        // 观察歌词的那条订阅也可能在后台被断（很少见，但重建一次很便宜）。
        if cancellable == nil { observeLyrics() }
        // 歌还在放 → 把会话抢回来。
        // ⚠️ **故意不自动 `resume()`**：用户可能就是在后台自己停的，
        //    回来被"自己又响了"吓一跳比掉线更糟。只保证"还在放的那条路不被打断"。
        if MusicPlayer.shared.current != nil, MusicPlayer.shared.isPlaying {
            AudioSession.activateForPlayback()
        }
    }

    private func heartbeatTick() {
        guard active, autoSpeakEnabled else { return }
        // 没歌、暂停、正在想、正在打字回你 —— 都不插嘴。
        guard MusicPlayer.shared.current != nil,
              MusicPlayer.shared.isPlaying,
              !thinking,
              !replying else { return }
        guard Date().timeIntervalSince(lastSpokeAt) >= autoSpeakGap else { return }
        // 有歌词就接着当前这句说，没有（纯音乐/前奏）就说"这首歌"，
        // 让模型知道自己在什么场景里。
        let line = MusicPlayer.shared.currentLyricLine ?? ""
        Task { await react(to: line.isEmpty ? "（这段没有歌词）" : line) }
    }

    /// ta说的话要不要顺带念出来。只有用户主动点才念。
    func speak(_ line: String) {
        SpeechService.shared.speak(
            line,
            config: AppSettings.shared.tts,
            systemVoiceIdentifier: persona.voiceIdentifier
        )
    }

    // MARK: - 跟着歌词走

    /// 上一句"看见过"的歌词。用来判断**是不是换了新的一句**。
    ///
    /// ⚠️ 这个变量是 2026-12 那条状态同步修复的核心，见 `observeLyrics`。
    private var lastLineSeen = ""

    /// 盯着"唱到哪一句"。
    ///
    /// ## 2026-12 修的真 bug
    /// 以前订阅的是 `MusicPlayer.$lyric` —— 那是**整份歌词文本**，
    /// 而它一首歌只变**一次**（歌词拉到的时候）。于是 `lyricCount` 一首歌只加 1，
    /// 「每 3 句说一次」实际变成了「每 3 首说一次」：放着同一首歌，
    /// ta 要么整场一声不吭、要么只在切歌那一瞬间冒一句 ——
    /// 用户看到的就是「一起听没生效 / ta 不知道我听到哪儿了」。
    ///
    /// 现在改成订阅进度（0.5 秒一跳），自己按 `currentLyricLine` **去重**：
    /// 只有真的换了一句才算"一句"。这条同时给 item 4 供数据 ——
    /// 聊天页那条歌词浮条和 `liveStateLine` 读的都是同一个 `currentLyricLine`。
    private func observeLyrics() {
        cancellable?.cancel()
        cancellable = MusicPlayer.shared.$progress
            .sink { [weak self] _ in
                // ⚠️ 必须跳一次。`.sink` 的闭包不是 `@MainActor` 隔离的，
                // 直接在这里读 `self.active` 这些属性，
                // Swift 会报「main actor-isolated property cannot be accessed
                // from outside of the actor」（build-61 就死在这上面）。
                Task { @MainActor in self?.handleLyricTick() }
            }
    }

    /// 进度动了一下 —— 看看是不是换了一句新歌词。**跑在主 actor 上**。
    private func handleLyricTick() {
        guard active else { return }
        let line = (MusicPlayer.shared.currentLyricLine ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.count >= 2, line != lastLineSeen else { return }
        lastLineSeen = line

        lyricCount += 1
        // 形态选择器删掉之后这里没有分支了 —— ta**永远**参与。
        // （旧代码这里是 `guard mode == .sync else { return }`，
        //   选中「ta控制」就等于让ta整场闭嘴。那个坑跟着枚举一起删了。）
        guard lyricCount % max(1, linesPerComment) == 0 else { return }
        guard Date().timeIntervalSince(lastSpokeAt) >= minimumGap else { return }

        Task { await react(to: line) }
    }

    /// ta接着这一句歌词说一句。
    private func react(to lyric: String) async {
        guard !thinking else { return }
        guard !config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            statusLine = "还没填 API Key，\(Pronoun.current)没法跟着说。"
            return
        }

        thinking = true
        lastSpokeAt = Date()
        defer { thinking = false }

        let track = MusicPlayer.shared.current
        let trackLine = track.map { $0.display } ?? "一首歌"

        let instruction = """
        你们在一起听歌。
        正在放：\(trackLine)
        刚唱到这句：「\(lyric)」

        用一两句话说说你现在的感觉，就像真的在旁边一起听一样。
        可以提这句歌词给你的感觉，也可以顺着说点别的。短一点，别超过 30 个字。
        直接输出内容，不要引号，不要解释。

        ⚠️ 工具是给你**备着**的，不是让你现在就动手：除非他明确说想换歌、
        想听什么、或者让你收藏，否则不要自己切歌 / 暂停 / 收藏。
        """

        var collected = ""
        do {
            for try await piece in LLMService.streamReply(
                config: config,
                systemPrompt: persona.systemPrompt,
                history: [ChatMessage(role: .user, text: instruction)],
                memory: memory,
                // ⚠️ **这句以前是没有的**，是一处"假装完成"的温床：
                //    ta对着一句歌词说「给你换首安静的」，听起来像做了，
                //    其实手上一个工具都没有，什么都没发生。
                //    用户点名要的就是"给ta切歌的权限"，所以这里必须给全。
                tools: DeviceTools.all(),
                onToolActivity: { [weak self] title in
                    Task { @MainActor in self?.statusLine = title }
                }
            ) {
                // ta开始说话了，把「ta翻了翻网易云…」那行收掉 ——
                // 不然工具提示会压在ta的话上面。
                if collected.isEmpty, statusLine != nil, piece.isEmpty == false {
                    statusLine = nil
                }
                collected += piece
                if collected.count > 200 { break }
            }
        } catch {
            statusLine = "\(Pronoun.current)这次没接上话：\(error.localizedDescription)"
            return
        }

        // ⭐ ta跟着歌词说的这句要显示在面板上（还可能被点小喇叭念出来）——
        //    先剥掉末尾的心情标记，跟聊天页一个口径（顺便把心情落库）。
        //    ⚠️ owner = 开唱时定好的那个人，不是此刻的当前联系人。
        let text = MoodStore.shared.consume(collected, owner: owner)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        herLines.insert(text, at: 0)
        if herLines.count > 30 { herLines.removeLast() }
        statusLine = nil
    }

    /// 手动让ta说一句（不想等歌词的时候）。
    func pokeHer() async {
        let line = MusicPlayer.shared.currentLyricLine ?? "（还没到歌词）"
        await react(to: line)
    }

    // MARK: - 打字聊天（用户 2026-09-30 要的）

    /// 一起听时你们打出来的字。
    ///
    /// 用户原话：「我们不能两个人互相打字聊天，要加一个输入框，能互相打字聊天的」。
    ///
    /// 为什么单独一份、不直接读 `ChatStore`：ta跟着歌词插的话（`herLines`）
    /// 是**播放器里才看得到**的碎碎念，不该塞进正式聊天记录；而这里打出来的字
    /// 是正经对话，要两边都留（见 `send` 里那段镜像）。
    struct Line: Identifiable, Equatable {
        let id = UUID()
        var mine: Bool
        var text: String
    }

    @Published private(set) var chatLines: [Line] = []
    @Published private(set) var replying = false

    /// 打一句话给ta，等ta回。
    ///
    /// ## 三条口径
    /// 1. **两边都落进正式聊天记录**（`ChatStore`）—— 关掉播放器之后这段
    ///    不该凭空消失。ta下次在聊天页里也该记得刚才聊过什么。
    ///    这跟 QQ 机器人那条是同一条规矩（见 `QQBotService.replyText`）。
    /// 2. **工具照给**（`DeviceTools.all()`）—— ta说"给你放首安静的"、
    ///    "现在几点了"，在这儿也得能做。少给一份工具就是"假装完成"的温床。
    /// 3. **带上"正在听什么"**。不然ta不知道自己在什么场景里说话，
    ///    回出来的话跟歌完全没关系，那就不叫一起听了。
    ///
    /// ## 分享一首歌时（2026-12 加的 `share` / `echoUser`）
    /// 「分享给 AI」是**一次动作产生两条气泡**：卡片 + 文本（见 `SongShareStore`）。
    /// 卡片那条已经由 `SongShareStore.append` 落进 `ChatStore`，所以这里
    /// 传 `echoUser: false`，**别再把这句文本写第二遍**；
    /// `share` 则把「歌名 / 歌手 / 专辑 / 时长 / 进度 / 整首歌词」整段喂给模型。
    func send(_ raw: String, share: SongShare? = nil, echoUser: Bool = true) async {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // 上一条还在吐字 —— 不排队，直接说要等（排队会把ta的话憋成两段）
        guard !replying else { return }

        // 先把"之前聊过什么"抓下来，再把自己这句放进去 —— 顺序反了
        // 这句会在历史里出现两次（一次作为上下文、一次作为临时指令）。
        let prior = chatLines.filter { !$0.text.isEmpty }

        chatLines.append(Line(mine: true, text: text))
        // `echoUser == false` = 这条已经由调用方（`SongShareStore`）写进聊天记录了，
        // 再 append 一次就会变成两句一模一样的「《歌名》- 歌手」。
        if echoUser {
            ChatStore.shared.append(ChatMessage(role: .user, text: text))
        }
        trimChat()

        guard !config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            statusLine = "还没填 API Key，\(Pronoun.current)没法回你。"
            return
        }

        replying = true
        defer { replying = false }

        // 先占一条空位，ta的字**流式**长在这条上 —— 不然要等整段生成完才出现
        let placeholder = Line(mine: false, text: "")
        chatLines.append(placeholder)
        let slot = chatLines.count - 1

        let trackLine = MusicPlayer.shared.current.map { $0.display } ?? "一首歌"
        let lyric = MusicPlayer.shared.currentLyricLine ?? "（还没到歌词）"

        // 分享的那首歌要把**完整信息**带上（含整首歌词）。
        // 只给「正在听《X》」的话，ta 只能顺着歌名瞎聊 —— 用户点名不要那种。
        let shareBlock = share.map { "\n\n" + $0.modelContext } ?? ""

        var history = prior.map {
            ChatMessage(role: $0.mine ? .user : .assistant, text: $0.text)
        }
        history.append(ChatMessage(role: .user, text: """
        你们正在一起听歌，歌是「\(trackLine)」，刚唱到「\(lyric)」。\(shareBlock)
        对方刚跟你说：「\(text)」

        就像面对面聊天那样回他一句。短一点（15 个字以内），
        直接说内容，不要引号，不要解释，不要加动作描写。
        如果真的用上了歌词里的内容，说人话就行，别把时间轴念出来。
        """))

        var collected = ""
        do {
            for try await piece in LLMService.streamReply(
                config: config,
                systemPrompt: persona.systemPrompt,
                history: history,
                memory: memory,
                tools: DeviceTools.all(),
                // ta调工具的那几秒界面上不能是死的 —— 和聊天页同一条口径。
                onToolActivity: { [weak self] title in
                    Task { @MainActor in self?.statusLine = title }
                }
            ) {
                collected += piece
                if chatLines.indices.contains(slot) {
                    chatLines[slot].text = collected
                }
                if collected.count > 200 { break }
            }
        } catch {
            if chatLines.indices.contains(slot) { chatLines.remove(at: slot) }
            statusLine = "\(Pronoun.current)这次没接上话：\(error.localizedDescription)"
            return
        }

        // ⭐ 收尾剥掉末尾的心情标记 —— 跟ta打字的这条也要镜像进正式聊天记录，
        //    不能把标记带进去（顺带把心情落库，跟主链路一致）。
        //    ⚠️ owner = 开唱时定好的那个人，不是此刻的当前联系人。
        let reply = MoodStore.shared.consume(collected, owner: owner)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty else {
            if chatLines.indices.contains(slot) { chatLines.remove(at: slot) }
            return
        }

        chatLines[slot].text = reply
        herLines.insert(reply, at: 0)
        if herLines.count > 30 { herLines.removeLast() }
        ChatStore.shared.append(ChatMessage(role: .assistant, text: reply))
        trimChat()
        statusLine = nil
    }

    /// 聊得再久也不留一长串在内存里 —— 播放器上那个列表不是聊天页。
    private func trimChat() {
        if chatLines.count > 60 { chatLines.removeFirst(chatLines.count - 60) }
    }

    #if DEBUG
    /// 截图自检用：假装一起听开着，而且ta已经说过两句。
    ///
    /// 真机上「两个人的头像」那一行要等ta真的开口（得有 API Key）才出现，
    /// 模拟器里永远等不到 —— 那就截不到用户点名要看的那一块。
    /// **只在 Debug 生效。**
    func seedDemo() {
        active = true
        thinking = false
        statusLine = nil
        herLines = [
            "这句我从初中听到现在",
            "副歌前面那四小节最好听"
        ]
        // 「打字聊」那一层也要能截到 —— 空着进去只有一句提示，看不出界面长什么样。
        chatLines = [
            Line(mine: true, text: "你还记得第一次听这首歌是什么时候吗"),
            Line(mine: false, text: "记得，你上次在车里放过"),
            Line(mine: true, text: "那时候你还没理我呢"),
            Line(mine: false, text: "现在理你了，够不够")
        ]
        replying = false
    }
    #endif
}
