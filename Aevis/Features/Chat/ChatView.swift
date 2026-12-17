import Combine
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
#endif

struct ChatView: View {
    @EnvironmentObject private var personaStore: PersonaStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var chat: ChatStore

    /// 用来在用户换字体/调字号时重新渲染。
    @ObservedObject private var fonts = FontStore.shared

    /// 快捷指令送来的信号（要问的话、要弹的界面）在这里等着被取走。
    @ObservedObject private var bridge = BridgeInbox.shared
    /// 表情包（输入框左边那个笑脸面板用；消息气泡那边也有自己的引用）。
    @ObservedObject private var emoji = EmojiPack.shared

    @State private var draft = ""
    /// 滚动节流：见 `onChange(of: chat.messages.last?.text)`。
    @State private var scrollPending = false
    @State private var isSending = false
    @State private var errorText: String?
    @State private var toolNote: String?
    /// 她这次回答的「思考过程」—— 推理模型流式吐出来的 `reasoning`，拼起来显示。
    ///
    /// ⚠️ 这是**临时状态**（不是聊天记录），所以不进 `ChatStore`：下次一发送就清掉。
    @State private var reasoningText = ""
    /// 「她想了一下」那块展开着没有。正文一开始流式输出就**自动收起**，但仍可点开。
    @State private var reasoningExpanded = true
    /// 正文开始了没有 —— 开始了就不再往思考区块里塞新内容（也不重复收起）。
    @State private var bodyStarted = false
    /// 这次回答里她动过的每一次手（每条留一条轻量记录，互不覆盖）。
    @State private var toolTraces: [String] = []
    /// 底下那个「更多」面板（微信的加号）开没开。
    @State private var showMorePanel = false
    /// 表情面板（输入框左边的笑脸点开）—— 用户 2026-09-30 要「我也能发表情包」。
    @State private var showEmojiPanel = false
    /// 右上角「TA 的资料」开没开。
    @State private var showPersona = false
    /// 点头像弹出的那个列表（2026-11-14 用户：「点下对方的头像，然后再弹出就是列表，让我们再去选」）。
    @State private var showAvatarMenu = false
    /// 从上面那个列表里进「听点东西」。
    @State private var showMusicSheet = false
    /// 顶栏那个「打电话」按钮 —— 用户 2026-10-01：
    /// 「就是右上角，你要就是有一个让他打电话」。
    /// 点下去直接进通话页（`router.startCall()`），系统来电界面那一步在
    /// `CallService.start()` 里自己做，界面这边不用管。
    @State private var showDialer = false
    @State private var sendTask: Task<Void, Never>?
    @State private var didLaunchTest = false
    /// 群表。**必须 observe** —— 否则在群设置里改名 / 换头像 / 删群之后，
    /// 聊天页的顶栏还是旧名字（`activeGroup` 是现算的，但视图不会因为
    /// `GroupStore` 变了而重绘）。
    @ObservedObject private var groups = GroupStore.shared
    /// 进来的时候是不是群聊。用来判断"群被删了"要不要自动退出
    /// （不能用 `activeGroup == nil` 直接判：一对一聊天里它本来就是 nil）。
    @State private var wasGroupChat = false
    /// 顶上那颗「群设置」打开的那一页。存**群本身**而不是 id：
    /// 群设置里改名/换头像后要立刻反映到这一页，存 id 还得再查一次。
    @State private var groupForSettings: ChatGroup?
    /// 顶栏「更多 → 清空聊天记录」的二次确认。
    @State private var confirmClearGroup = false

    /// 设置 / 朋友圈 / 一起听 / 通话这几个面板提到了**根视图**上 ——
    /// 聊天页现在是二级页面，截图自检要在它还没出现时就打开那些面板。
    @ObservedObject private var router = AppRouter.shared

    /// 从会话列表点进来之后，靠它退回去。
    @Environment(\.dismiss) private var dismiss

    // 附件：拍照 / 选图 → OCR → 塞进输入框
    //
    // ⚠️ **「文件」入口 2026-09-28 撤掉了**（用户原话：「加号的话，文件的话，
    //    你也是发不出去的啊，就只能按相册和拍照」）。说明白点：选了文件也只是
    //    读文字塞进输入框，他试过几次都发不出去，所以直接不给这个入口。
    //    `AttachmentService` 那条读文件的链路还留着（别的入口可能用得上）。
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var showCamera = false
    @State private var attaching = false
    @State private var showScreenPanel = false
    /// 加号里的「转发朋友圈」面板。
    @State private var shareToMoments = false
    // ⚠️ 2026-10-31 下线：加号里的「转账 / 红包」（虚拟钱包）连同它的面板一起摘掉。
    //    用户原话「虚拟钱包现在也关吧…等于所有的口都取消掉」。
    /// 点开的那条转账气泡（看详情）。
    @State private var transferDetail: ChatMessage?
    @FocusState private var composerFocused: Bool

    private var persona: Persona { personaStore.persona }

    /// ⭐ 当前这个会话是不是**群聊**；是的话返回那个群。
    ///
    /// 群和联系人**共用一套会话机制**（`ChatStore` 拿 id 当 key），所以这里靠
    /// `GroupStore` 认一下：这个 id 在群表里 → 就是群。
    private var activeGroup: ChatGroup? {
        GroupStore.shared.group(for: chat.currentContactID)
    }

    /// 顶栏的状态小字：群显示成员数，单人显示「正在输入…/在线」。
    /// 视觉上不再画出来（参考图是一颗单行胶囊），但读屏和"点开后的第一句话"还用它。
    private var headerSubtitle: String {
        if let group = activeGroup { return "\(group.memberCount) 个成员" }
        return statusText
    }

    /// 左上胶囊里的字：群名 / 对方名字（参考截图里就是对方的备注名）。
    private var headerTitle: String {
        if let group = activeGroup { return group.displayName }
        let name = persona.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "聊天" : name
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 她在动手的时候，这里会变成「她看了眼时间…」，比干等一个「正在输入」有信息量。
    private var statusText: String {
        if let toolNote { return toolNote + "…" }
        return isSending ? "正在输入…" : "在线"
    }

    var body: some View {
        ZStack {
            // ⭐ 聊天页自己的底 —— 用「聊天背景」那套（**独立于开始页**）。
            //    底下这层铺满整屏，上面的内容浮在它之上。
            AevisBackground(scope: .chat)

            VStack(spacing: 0) {
                header
                messageList
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    // 微信那个加号下面的面板：点开才出来，收起就没了
                    if showMorePanel {
                        morePanel
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    // 表情面板（输入框左边笑脸点开）
                    if showEmojiPanel {
                        EmojiPanelView(theme: settings.chatTheme) { item in
                            sendEmoji(item)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    // ⭐ 一起听的**歌词浮条**（2026-12 用户点名要的）：
                    //   从播放器退回聊天页之后，这一条要留着 —— 当前那句歌词
                    //   随进度滚动，点一下能回到播放器。没在一起听时它什么都不画。
                    ListenLyricBar()
                    composer
                }
                // 面板和输入栏**共用**这一层背景，而且一直铺到屏幕最下沿 ——
                // 之前输入框下面留白，就是背景没铺到底。
                .background(
                    Rectangle()
                        .fill(.bar)
                        .ignoresSafeArea(edges: .bottom)
                )
            }
        }
        // 顶栏是我们自己画的（微信那种：返回 + 头像 + 名字），
        // 所以把系统的导航栏藏掉，不然会顶着两个头。
        .toolbar(.hidden, for: .navigationBar)
        // 进了聊天就把底下那四个 tab 收掉 —— 微信也是这个行为，聊天页占满整屏。
        // 用户的原话：「我进入聊天了的话，下面那四个栏你就不用带上了。」
        .toolbar(.hidden, for: .tabBar)
        .onDisappear {
            sendTask?.cancel()
        }
        .onAppear {
            // 截图自检：把「更多」面板直接打开，否则截不到它。
            // （设置 / 朋友圈 / 一起听那几个开关搬到根视图了 ——
            //   它们要在聊天页还没出现的时候就能打开。）
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-aevisOpenMore") {
                showMorePanel = true
            }
            #endif
            wasGroupChat = activeGroup != nil
            drainBridgeInbox()
            // 录屏扩展在另一个进程里攒着文字，进聊天页先拉一次 ——
            // 这样你刚看完抖音回来问她，她就已经知道了。
            ScreenCompanion.shared.refreshFromExtension()
            runLaunchTestIfNeeded()
        }
        // 群被删了（在群设置里删的、或者别处删的）—— 退回会话列表。
        // 不这么做的话，页面上还留着这个群的聊天记录，而"当前会话"已经
        // 指向一个不存在的群：再发一句话就落进一个没人认领的 id 里。
        .onChange(of: groups.groups.count) { _, _ in
            guard wasGroupChat, activeGroup == nil else { return }
            dismiss()
        }
        // 一开始打字就把「更多」面板收掉 —— 微信也是这个行为
        .onChange(of: composerFocused) { _, focused in
            if focused, showMorePanel {
                withAnimation(.snappy(duration: 0.22)) {
                    showMorePanel = false
                }
            }
            if focused, showEmojiPanel {
                withAnimation(.snappy(duration: 0.22)) {
                    showEmojiPanel = false
                }
            }
        }
        // 快捷指令可能是在 App 已经开着的时候发回来 —— 那就靠变化来触发。
        .onChange(of: bridge.ask) { _, _ in drainBridgeInbox() }
        .onChange(of: bridge.openCall) { _, _ in drainBridgeInbox() }
        .onChange(of: bridge.openListen) { _, _ in drainBridgeInbox() }
        .onChange(of: pickedPhotos) { _, items in
            handlePickedPhotos(items)
        }
        #if canImport(UIKit)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                attach(from: image, source: "照片")
            }
            .ignoresSafeArea()
        }
        #endif
        // 「转发朋友圈」的选消息面板（加号里那个）。
        .sheet(isPresented: $shareToMoments) {
            ShareToMomentsSheet()
                .environmentObject(chat)
                .environmentObject(personaStore)
        }
        // 点头像弹出的列表 —— 跟这个人有关的事都从这儿进
        .confirmationDialog(
            "和 \(persona.name) 一起",
            isPresented: $showAvatarMenu,
            titleVisibility: .visible
        ) {
            Button("听点东西") { showMusicSheet = true }
            Button("一起听") { router.showPlayer = true }
            Button("看看 \(persona.name) 的资料") { showPersona = true }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showMusicSheet) {
            MusicSearchSheet()
        }
        // 点开一条转账看详情
        .sheet(item: $transferDetail) { message in
            TransferDetailSheet(message: message)
        }
        .sheet(isPresented: $showScreenPanel) {
            screenPanel
        }
        // 右上角那个头像按钮开的页 —— 只放"和这个人有关"的东西
        .sheet(isPresented: $showPersona) {
            PersonaSheet()
                .environmentObject(personaStore)
                .environmentObject(settings)
        }
        // 群设置（群名 / 群头像 / 成员 / 群公告 / 清空 / 删群）。
        // ⚠️ 用 `fullScreenCover` 而不是 `.sheet`：这一页上已经挂着 6 个 sheet，
        //    本项目实测「同视图多个 sheet 只认最后一个」；群设置又是整页形态
        //    （自己带顶栏和返回），用全屏呈现正好。
        .fullScreenCover(item: $groupForSettings) { group in
            GroupSettingsView(groupID: group.id)
        }
        // 顶栏「更多 → 清空聊天记录」的二次确认
        .confirmationDialog("清空这个群的聊天记录？",
                            isPresented: $confirmClearGroup,
                            titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                if let group = activeGroup { chat.clear(for: group.id) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("群里所有消息都会消失，这个操作不能撤销。")
        }
        // 顶栏那个电话按钮 —— 直接进通话页。
        //
        // 🔴 **2026-10-01 真机实测之后改的**：以前这里弹一个两选项的对话框
        //    （「打给她（用苹果的来电界面）」/「直接打」）。但**探针实测的结论是
        //    「苹果那套界面弹不出来」** —— 全能签重签用的描述文件里没有
        //    `aps-environment`，`LiveCommunicationKit` 要的正是它。
        //
        //    留着一个**明知不通**的选项是骗人：老板点了它，看到的是
        //    "进了自己的通话页、灵动岛什么也没发生" —— 还以为是我们写坏了。
        //    所以那个选项**删掉**，对话框也一并删掉（只剩一条路，没得选）。
        //
        // ⚠️ 想恢复那个选项的唯一前提：**换一份带通话资格的描述文件**
        //    （要么买了开发者账号自己签，要么全能签那边认了这条）。
        //    在那之前，这里不再显示任何"苹果来电界面"的字样。
        //
        // ⚠️ 那句解释**只在真的失败之后**弹 —— 判据是 `SystemCall.lastFailure`。
        //    顺序是：点按钮 → 直接进通话页 → `CallService.start()` 去调系统界面
        //    → 成功就什么都不弹，失败才把原因摆出来，**不预先下结论**。
        .onChange(of: SystemCall.callFailureTick) { _, _ in
            if SystemCall.lastFailure != nil { showDialer = true }
        }
        .alert(
            "苹果那套来电界面用不了",
            isPresented: $showDialer
        ) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(SystemCall.lastFailure
                 ?? "这台手机上，签名没给通话资格（全能签重签时"
                     + "「通话」那条权限没带过来），所以灵动岛/锁屏上的"
                     + "苹果来电界面调不出来。\n\n"
                     + "声音、计时、免提、打字都正常，只差灵动岛上那张卡。")
        }
    }

    // MARK: - 附件
    //
    // 取出的文字**直接放进输入框**，不是偷偷发出去。
    // 用户能在后面接着写"帮我总结一下"，发出去的是「内容 + 指令」——
    // 她收到的是一段能读的文字，不是一张她看不见的图。

    private func handlePickedPhotos(_ items: [PhotosPickerItem]) {
        guard let item = items.first else { return }
        pickedPhotos = []
        Task { @MainActor in
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                errorText = "这张图读不出来，换一张试试。"
                return
            }
            attach(from: image, source: "图片")
        }
    }

    private func attach(from image: UIImage, source: String) {
        attaching = true
        Task { @MainActor in
            defer { attaching = false }
            // 认字用原图（字大一点更容易认出来）；显示用的那份先压好。
            let picture = AttachmentService.compressed(image)
            let text = await AttachmentService.recognizeText(in: image)

            guard picture != nil || !text.isEmpty else {
                errorText = "这张图读不出来，换一张试试。"
                return
            }
            errorText = nil

            // 图留在聊天里显示，她拿到的是从图里认出来的文字。
            // 没认出字也要说一句 —— 不然她会以为收到了一张空图，转头胡猜。
            let block = text.isEmpty
                ? "（我发了一张图片，但里面没认出文字。）"
                : AttachmentService.composerBlock(text, source: source)
            send(text: block, image: picture)
        }
    }

    /// 启动时自动测一次连接。不通就直接说出来 ——
    /// 免得用户对着一句没反应的对话框猜是哪里坏了。
    private func runLaunchTestIfNeeded() {
        guard !didLaunchTest else { return }
        didLaunchTest = true
        guard settings.autoTestOnLaunch, settings.isConfigured else { return }

        let config = settings.llm
        Task { @MainActor in
            do {
                _ = try await LLMService.probe(config: config)
            } catch {
                errorText = "启动自检没连上：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - 顶部
    //
    // 2026-12 按参考截图改成**完全自绘**：
    //   · 左上「‹ 名字」磨砂胶囊（点它返回）；
    //   · 右上两颗圆形磨砂按钮（单人是电话 / 资料，群是群设置 / 更多）。
    //
    // ⚠️ 这一条**不在 ScrollView 里**（body 里是 `VStack { header; messageList }`），
    //    所以下滑时它固定在顶部不动。系统导航栏在 body 里已经 `.toolbar(.hidden)`。
    // ⚠️ 不要再往这里贴 `Rectangle().fill(.bar)`：参考图那层顶栏是"透"的，
    //    只有按钮/胶囊有磨砂，整条底不铺材质。

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                HStack(spacing: 6) {
                    IcChevron(color: .primary, size: 12)
                    Text(headerTitle)
                        .font(.aevis(15.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let group = activeGroup {
                        Text("\(group.memberCount)")
                            .font(.aevis(11))
                            .foregroundStyle(V2.dim(0.42))
                    } else if isSending {
                        // 「正在输入」不再占一行字，缩成胶囊里一颗呼吸的小点。
                        Circle()
                            .fill(settings.accentColor)
                            .frame(width: 6, height: 6)
                    }
                }
                .padding(.horizontal, 15)
                .frame(height: 40)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .aevisGlassCapsule()
            .accessibilityLabel("返回")
            // 「正在输入… / 3 个成员」不再占一行字（参考图的顶栏就是一颗胶囊），
            // 但状态信息不能丢 —— 交给读屏；视觉上用胶囊里那颗小点表示。
            .accessibilityValue(headerTitle + " · " + headerSubtitle)

            Spacer(minLength: 8)

            HStack(spacing: 10) {
                if let group = activeGroup {
                    // 群聊：群设置（成员/群名/公告都在一起）+ 更多
                    AevisCircleButton(label: "群设置", action: {
                        composerFocused = false
                        groupForSettings = group
                    }) {
                        IcPeople(color: .primary, size: 18)
                    }

                    Menu {
                        Button {
                            groupForSettings = group
                        } label: {
                            Label("群设置", systemImage: "person.2")
                        }
                        Button {
                            groupForSettings = group
                        } label: {
                            Label("群公告", systemImage: "megaphone")
                        }
                        Button(role: .destructive) {
                            confirmClearGroup = true
                        } label: {
                            Label("清空聊天记录", systemImage: "trash")
                        }
                        Button {
                            dismiss()
                        } label: {
                            Label("退出群聊页面", systemImage: "arrow.left")
                        }
                    } label: {
                        IcEllipsis(color: .primary, size: 17)
                            .frame(width: 40, height: 40)
                            .contentShape(Circle())
                            .aevisGlassCircle()
                    }
                } else {
                    // 单人：打电话 / TA 的资料（跟以前一样，只换了皮肤）
                    //
                    // ⚠️ 能做的和不能做的（别在别处再写一遍，就记这儿）：
                    //    · **不能**：App 自己退回主界面（iOS 没有公开 API）。
                    // 🔴 2026-10-01 真机实测：苹果那套来电界面在侧载包上弹不出来
                    //    （签名没带 `aps-environment`），所以这里**直接进通话页**，
                    //    失败原因交给 `SystemCall.lastFailure` 那个 alert 说。
                    AevisCircleButton(label: "打电话", action: {
                        composerFocused = false
                        settings.systemCallUI = true
                        router.startCall()
                    }) {
                        IcPhone(color: settings.accentColor, size: 17)
                    }

                    // ⚠️ 这里以前是**全局设置**按钮 —— 用户明确说过不对：
                    // 「打开这个人的右上角，为什么跟设置一样的？联系人右上角应该是给对方
                    //  改头像、姓名、人设、背景图之类的呀」。
                    //
                    // 2026-12：顶栏改成参考图那样（左边只有「‹ 名字」，没有头像），
                    // 所以"点对方头像先弹一个列表"的那条路挪到这颗圆按钮上 ——
                    // 列表里仍然是「听点东西 / 一起听 / 看资料」，资料只是其中一项
                    // （2026-11-14 用户：「先弹出列表，让我们再去选」）。
                    AevisCircleButton(label: "和 TA 一起", action: {
                        composerFocused = false
                        showAvatarMenu = true
                    }) {
                        IcPerson(color: .primary, size: 18)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    // MARK: - 消息列表
    //
    // 气泡外观在这里取一份快照传下去 —— 气泡自己是纯渲染，
    // 不受观察机制影响，也就不会出现「改了设置这边不跟着变」。

    private var bubbleTheme: BubbleTheme {
        BubbleTheme(
            myLook: settings.myBubble,
            aiLook: settings.aiBubble,
            myColor: settings.bubbleColor(settings.myBubble),
            aiColor: settings.bubbleColor(settings.aiBubble),
            cornerScale: settings.cornerScale,
            fontColor: settings.fontColor,
            showMyAvatar: settings.showMyAvatar,
            showAiAvatar: settings.showAiAvatar,
            // 界面密度：只改留白，不改字号（字号是另一组开关）
            density: settings.densityScale,
            theme: settings.chatTheme,
            // 「聊天配置 → 气泡字号」：改完立刻生效（settings 是本视图的 EnvironmentObject）
            fontSize: settings.bubbleFontSize
        )
    }

    private var messageList: some View {
        // ⭐ 只在列表外层算**一次**（原来 `workAnchorID` 写在 `ForEach` 里面，
        //    对每条消息各算一遍 —— 它内部是 O(n) 的 `lastIndex`，整表 O(n²)，
        //    而流式回复时 body 每个 token 都会重算一次，长会话下就是肉眼可见的卡）。
        let workAnchor = workAnchorID
        // 同理：气泡主题 + 当前人设也只在外面取一次，不再让每条气泡各算一遍
        // （`bubbleTheme` 要读好几个 settings、`persona` 要 O(联系人数) 找一次）。
        let theme = bubbleTheme
        let face = persona
        // ⭐ 群聊：预先取好每个成员的「脸」，气泡按 speakerID 去查。
        let group = activeGroup
        var memberFaces: [UUID: ChatMemberFace] = [:]
        if let group {
            for id in group.memberIDs {
                if let contact = personaStore.contacts.first(where: { $0.id == id }) {
                    memberFaces[id] = ChatMemberFace(
                        name: contact.persona.name,
                        seed: contact.persona.avatarSeed,
                        image: personaStore.avatar(for: id)
                    )
                }
            }
        }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: (settings.simpleMode ? 16 : 12) * CGFloat(settings.densityScale)) {
                    if chat.messages.isEmpty {
                        emptyState
                    }

                    ForEach(chat.messages) { message in
                        // ⭐ 「她想了一下」+ 工具记录 —— 贴在她**这次回复的第一条**气泡前面。
                        //    这样看起来就是「先想了想 / 动了下手，再开口」，而不是飘在别处。
                        // 「她想了一下 / 工具记录」只在单人聊天贴 —— 群聊里没有
                        // 「用户那句话之后的第一条」这个锚点（AI 之间会互相接话），
                        // 贴上去会飘，所以群聊不显示过程块。
                        if group == nil, message.id == workAnchor {
                            workBlock
                        }
                        // ⭐ 每一条都套「进场上浮 + 淡入」，但**只播一次** ——
                        //    回去翻历史不会重播（`BubbleEntrance` 里那个 id 闸门）。
                        if message.kind == .call {
                            // 通话记录 —— 微信那种居中的一行小字，**不是气泡**。
                            // 做成气泡会让人以为她真发过这么一句话。
                            CallRecordBubble(text: message.text)
                                .aevisBubbleEntrance(message.id)
                                .id(message.id)
                        } else if message.kind == .transfer, let info = message.transfer {
                            // 转账 / 红包 —— 微信那种带图标的卡片。点开看详情。
                            TransferBubble(info: info, isMine: message.role == .user) {
                                transferDetail = message
                            }
                            .aevisBubbleEntrance(message.id)
                            .id(message.id)
                        } else if message.kind == .herPhone {
                            // ⭐ 她的小手机：她在自己手机上动了一下（打开了某个 App）。
                            //   画成一张小卡片，气质跟旁边的转账卡一致。
                            HerPhoneBubble(appName: message.herAppName ?? "",
                                           action: message.herAction ?? message.text)
                                .aevisBubbleEntrance(message.id)
                                .id(message.id)
                        } else if message.kind == .songShare, let share = message.song {
                            // ⭐ 我分享了正在听的一首歌（2026-12）：一张歌卡。
                            //    紧跟着的那条文本消息是普通气泡，走下面的分支 ——
                            //    两条是同一个动作产生的（见 `SongShareStore`）。
                            SongCardBubble(share: share,
                                           isMine: message.role == .user) {
                                router.showPlayer = true
                            }
                            .aevisBubbleEntrance(message.id)
                            .id(message.id)
                        } else {
                            let member = message.speakerID.flatMap { memberFaces[$0] }
                            MessageBubble(
                                message: message,
                                persona: face,
                                theme: theme,
                                simpleMode: settings.simpleMode,
                                speakerName: member?.name,
                                speakerSeed: member?.seed,
                                speakerImage: member?.image
                            )
                            .aevisBubbleEntrance(message.id)
                            .id(message.id)
                            // 长按气泡：重新生成 / 复制（用户 2026-11-12：「重新生成也没有」）
                            .contextMenu {
                                if message.role != .user {
                                    Button {
                                        regenerate(message)
                                    } label: {
                                        Label("重新生成", systemImage: "arrow.clockwise")
                                    }
                                }
                                if !message.text.isEmpty {
                                    Button {
                                        UIPasteboard.general.string = message.text
                                    } label: {
                                        Label("复制", systemImage: "doc.on.doc")
                                    }
                                }
                            }
                        }
                    }

                    if let errorText {
                        noticeBubble(errorText)
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
            // ⚠️⚠️ **这一行才是「打开就停在最新那条」的关键，别删**。
            //
            // 以前只有下面那几个 `onChange` 滚到底 —— 那**只在消息超过一屏时有用**。
            // 消息不满一屏时（刚装的、刚聊几句的）**根本滚不动**：ScrollView 把内容
            // 顶到最上面、下面留一大片空白，看起来就是"停在最上面"。
            // 用户反复提了很多次「打开要跳到最新的聊天记录」，就是这个。
            //
            // `.defaultScrollAnchor(.bottom)` 让内容**默认贴底**：
            // 不满一屏 → 贴着输入框（上面留白）；超过一屏 → 直接显示最新那条。
            // 跟微信一致。（iOS 17 API；部署目标正好是 17。）
            .defaultScrollAnchor(.bottom)

            // 手指一拖就收
            .scrollDismissesKeyboard(.immediately)
            // 点消息区任意位置也能收
            .onTapGesture {
                composerFocused = false
            }
            // ⚠️⚠️ **打开聊天必须主动滚到底**（用户反复提过好几次）。
            //
            // 下面三个 `onChange` 只在「消息变了」的时候才滚 —— 而打开一个
            // **已经有历史记录**的聊天时，一条新消息都没有，三个 onChange
            // 一个都不响 → 界面就停在最上面，看起来就是"没滑到最新那条"。
            //
            // 滚两次是**故意的**：第一次立刻滚（布局已好时一次到位）；历史记录
            // 多的时候 LazyVStack 还在铺，"bottom"那个锚点可能还没生成，滚了等于
            // 没滚 —— 所以隔一拍再滚一次兜底。少这一次就变成"有时能到底、
            // 有时不能"的玄学。
            .onAppear {
                proxy.scrollTo("bottom", anchor: .bottom)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            // 换了聊天对象（从别处切过来、路径没变、视图没重建）：
            // 两个联系人消息条数**正好一样**的话，上面那个 `count` 钩子不会响，
            // 所以再认一下"第一条消息换人了没有"。换人了就说明整段都换了 → 滚到底。
            .onChange(of: chat.messages.first?.id) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            // ⚠️ **这里不能带动画**（2026-10-31 用户报「一发消息就闪一下」）。
            //    带动画时，新消息一进来整段列表会"滑"到底 —— 一屏内容一起动，
            //    眼睛看到的就是闪。微信是**瞬间**贴底，没有过渡。
            .onChange(of: chat.messages.count) { _, _ in
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            // ⚠️ 流式回复时每吐一个 token 都会走到这里 —— 节流到「最多约 12 次/秒」。
            //    注意是**跳过排队中的**、不是取消重排：取消重排的话，token
            //    连续不停地来时永远等不到"最后一个 token"，就会一直不滚。
            .onChange(of: chat.messages.last?.text) { _, _ in
                guard !scrollPending else { return }
                scrollPending = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    scrollPending = false
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            .onChange(of: errorText) { _, _ in
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            // ⚠️⚠️ **键盘弹出来 / 收起来，都要重新贴到底**（用户 2026-09-28 原话：
            //   「点击输入法的话就跟微信一样，就聊天就都顶到最下面，然后取消输入法
            //    就顶到最下面嘛」）。
            //
            // `.defaultScrollAnchor(.bottom)` 只管**内容高度变化**时的贴底；
            // 键盘一出现，变的是**可视区高度**，滚动位置会跟着漂 —— 表现就是
            // "点开键盘以后消息被顶上去了一截"。所以这里在系统通知里再贴一次。
            //
            // 为什么滚两次：键盘动画约 0.25 秒，布局是**边动边算**的，
            // 通知刚到时新高度还没生效。第一次在 60ms（动画中段）稳住，
            // 第二次在 240ms（动画结束后）拍板。少一次就会"有时贴有时不贴"。
            .onReceive(NotificationCenter.default.publisher(
                for: UIResponder.keyboardWillShowNotification)) { _ in
                stickToBottom(proxy, delay: 60, thenAnother: 180)
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIResponder.keyboardWillHideNotification)) { _ in
                stickToBottom(proxy, delay: 60, thenAnother: 180)
            }
        }
    }

    /// 贴到底（带一次延迟补滚）。
    private func stickToBottom(_ proxy: ScrollViewProxy, delay: UInt64, thenAnother: UInt64) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: delay * 1_000_000)
            proxy.scrollTo("bottom", anchor: .bottom)
            try? await Task.sleep(nanoseconds: thenAnother * 1_000_000)
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            AevisOrb()
                .scaleEffect(0.72)
            if let group = activeGroup {
                // 群聊的空状态：别用"某个人在这儿"，那群是空的，容易让人以为进错了。
                Text(group.displayName)
                    .font(.aevis(settings.simpleMode ? 19 : 17, weight: .medium))
                    .foregroundStyle(.primary)
                Text("群里 \(group.memberCount) 个角色。发一句话，他们会挨个回你。")
                    .font(.aevis(settings.simpleMode ? 15 : 13.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
            } else {
                Text("\(Pronoun.spaced(persona.pronoun))在这儿。")
                    .font(.aevis(settings.simpleMode ? 19 : 17, weight: .medium))
                    .foregroundStyle(.primary)
                if settings.isConfigured {
                    Text("说点什么开始吧。TA 能看时间、翻日历、记提醒、算数、读写剪贴板。")
                        .font(.aevis(settings.simpleMode ? 15 : 13.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                } else {
                    Text("还差一步：右上角设置 →「模型」，填上你的 API Key，TA 才会说话。")
                        .font(.aevis(settings.simpleMode ? 15 : 13.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }
        }
        .padding(.top, 30)
        .padding(.bottom, 16)
    }

    private func noticeBubble(_ text: String) -> some View {
        HStack {
            Text(text)
                .font(.aevis(12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .aevisGlass(cornerRadius: AevisRadius.inner)
            Spacer(minLength: 30)
        }
    }

    // MARK: - 「过程」：她想了一下 + 她动了几下手
    //
    // 用户 2026-10-05：「先想再答、连续调工具、**过程看得见**」。
    // 这两块都是**临时状态**（不进聊天记录），贴在「她这次回复的第一条」气泡前面。

    /// 她这次回复的**第一条**气泡 —— 「她想了一下」和工具记录就贴在这条前面。
    ///
    /// 取「最后一条用户消息的下一条」。找不到（比如她还没开口、或回复被清空）⇒ nil，
    /// 这时过程块不显示（宁可少显示，也别飘到别的地方去）。
    private var workAnchorID: UUID? {
        guard let lastUser = chat.messages.lastIndex(where: { $0.role == .user }) else { return nil }
        let next = chat.messages.index(after: lastUser)
        guard next < chat.messages.endIndex else { return nil }
        return chat.messages[next].id
    }

    /// 这一轮的过程块：思考区块（若有）+ 每次工具调用的一条轻量记录（若有）。
    @ViewBuilder
    private var workBlock: some View {
        if !reasoningText.isEmpty || !toolTraces.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if !reasoningText.isEmpty {
                    reasoningBlock
                }
                // ⚠️ 用下标当 id：一次回答里同一个工具可能连着调两次，
                //    用内容当 id 会撞成同一个、少显示一条。
                ForEach(toolTraces.indices, id: \.self) { index in
                    toolTraceRow(toolTraces[index])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 「她想了一下」—— 灰字、小字、可折叠；默认展开，正文一开始流式输出就自动收起。
    private var reasoningBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    reasoningExpanded.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: reasoningExpanded ? "chevron.down" : "chevron.right")
                        .font(.aevis(9, weight: .semibold))
                    Text("她想了一下")
                        .font(.aevis(12, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(reasoningExpanded ? "收起她的思考" : "展开她的思考")

            if reasoningExpanded {
                Text(reasoningText.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.aevis(12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: AevisRadius.chip, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
            }
        }
    }

    /// 一次工具调用的轻量记录：一行小 pill（形如「🔧 看了眼时间」）。
    ///
    /// **故意不做成气泡** —— 那只是她动了下手，不是她说的一句话。
    /// 配色 / 字体 / 圆角全部照 `CallRecordBubble` 那套抄，不自造视觉语言。
    private func toolTraceRow(_ title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "wrench.and.screwdriver.fill")
                .font(.aevis(11))
            Text(title)
                .font(.aevis(12))
        }
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(
            Capsule().fill(Color.primary.opacity(0.06))
        )
    }

    // MARK: - 底部输入栏
    //
    // 三处修正（都是用户实测发现的）：
    // 1. 玻璃要整条加在容器上，不能加在 TextField 上（自带样式的控件不生效）
    // 2. 底下垫一条实底，消息不会从输入栏周围透上来
    // 3. 「收起」放在输入栏同一排，不再飘在键盘上方

    /// 输入栏 —— 按微信那样：一个输入框，右边一个「更多」或发送。
    ///
    /// 用户要求：「聊天界面就跟微信一样，你别的东西就堆在那个"更多"里。」
    /// 所以相册、拍照、文件、朋友圈、一起听、通话、设置**全收进下面那个面板**，
    /// 输入栏这一排只留最必要的控件，不再铺一排按钮。
    private var composer: some View {
        HStack(alignment: .bottom, spacing: 6) {
            // 表情入口（微信输入框左边那个笑脸）—— 点开表情面板。
            Button {
                composerFocused = false
                withAnimation(.snappy(duration: 0.22)) {
                    showEmojiPanel.toggle()
                    if showEmojiPanel { showMorePanel = false }
                }
            } label: {
                Image(systemName: showEmojiPanel ? "keyboard" : "face.smiling")
                    .font(.aevis(settings.simpleMode ? 20 : 18))
                    .frame(width: settings.simpleMode ? 38 : 34,
                           height: settings.simpleMode ? 38 : 34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.bottom, 1)

            TextField(placeholder, text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .font(.aevis(settings.simpleMode ? 17 : 15))
                .focused($composerFocused)
                .disabled(isSending)
                .padding(.vertical, settings.simpleMode ? 10 : 8)
                .padding(.horizontal, 12)

            if composerFocused {
                // 收键盘。微信里是点空白处，这里给个明确的按钮更省事。
                Button {
                    composerFocused = false
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.aevis(13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, 4)
            }

            // 有字才出现发送 —— 微信也是这个规矩
            if canSend || isSending {
                Button(action: send) {
                    Image(systemName: isSending ? "stop.fill" : "arrow.up")
                        .font(.aevis(settings.simpleMode ? 16 : 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: settings.simpleMode ? 38 : 34,
                               height: settings.simpleMode ? 38 : 34)
                        .background(
                            Circle().fill(isSending ? Color.gray.opacity(0.55) : settings.accentColor)
                        )
                        .contentShape(Circle())
                }
                .padding(.bottom, 1)
            }

            // 「更多」—— 微信里那个加号（TG 里是回形针，位置和用法一样）
            Button {
                composerFocused = false
                withAnimation(.snappy(duration: 0.22)) {
                    showMorePanel.toggle()
                }
            } label: {
                Image(systemName: showMorePanel ? "xmark" : "plus")
                    .font(.aevis(16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: settings.simpleMode ? 38 : 34,
                           height: settings.simpleMode ? 38 : 34)
                    // ⚠️ 这里**不套玻璃** —— 它已经在胶囊玻璃**里面**了，
                    //    玻璃套玻璃会糊成一团（两层半透明叠起来就没有边界了）。
                    //    用一层淡淡的实色底就够，跟 TG 那个圆钮一个观感。
                    .background(
                        Circle().fill(Color.primary.opacity(showMorePanel ? 0.12 : 0.07))
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.bottom, 1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        // 🫧 胶囊输入栏（用户 2026-10-31：TG/纸飞机那种胶囊，可以用玻璃）。
        //   ⚠️ 玻璃只到这一层为止 —— 聊天气泡是实色降级的，不许套玻璃。
        .aevisGlassCapsule()
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    // MARK: - 表情面板（用户 2026-09-30 要「我也能发表情包」）
    //
    // 面板本体抽到 `EmojiPanelView`（微信 8 列 / iMessage 4 列 + 搜索 + 分类）。
    // 这里只留「点一个表情就发出去」这一件事。

    /// 点一个表情就发出去。内置表情发 emoji 字符（气泡会放大显示）；
    /// 自定义图片表情发图（正文写 `[名字]`，模型能懂那是什么）。
    private func sendEmoji(_ item: EmojiPack.Item) {
        if let img = emoji.image(for: item), let data = img.pngData() {
            send(text: "[" + item.name + "]", image: data)
        } else {
            send(text: item.emoji, image: nil)
        }
        showEmojiPanel = false
    }

    // MARK: - 「更多」面板（微信那个加号下面的东西）
    //
    // 用户要求：「聊天界面就跟微信一样，你别的东西就堆在那个'更多'里。」
    // 所以原来铺在底下的那排按钮全撤了，改成点加号才展开的面板。
    //
    // 顺便保留那条修正：面板和输入栏**共用一个铺到屏幕最下沿的背景**
    // （在 body 里统一加），不然输入框下面会留一条白。

    private let moreColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    private var morePanel: some View {
        LazyVGrid(columns: moreColumns, spacing: 16) {
            PhotosPicker(selection: $pickedPhotos, maxSelectionCount: 3, matching: .images) {
                moreTile("相册", attaching ? "hourglass" : "photo.on.rectangle")
            }
            .disabled(attaching)

            #if canImport(UIKit)
            Button {
                showCamera = true
            } label: {
                moreTile("拍照", "camera")
            }
            .disabled(!AttachmentService.cameraAvailable)
            .opacity(AttachmentService.cameraAvailable ? 1 : 0.4)
            #endif

            // ⚠️ 这里以前有两个坑（用户 2026-09-28 提的）：
            //   ① 「文件」—— 选了也只是读出文字塞进输入框，他试几次都发不出去
            //      → 入口直接撤掉，只留相册和拍照。
            //   ② 「朋友圈」—— 点它是想**把聊天里的东西转过去**，不是想看朋友圈
            //      → 改成「转发朋友圈」，选一条消息发到朋友圈。
            Button {
                closeMorePanel()
                shareToMoments = true
            } label: {
                moreTile("转发朋友圈", "arrowshape.turn.up.right")
            }

            // 一起听 / 通话 默认不显示（见 `Experimental`）：这两个入口以前藏在
            // 「更多」面板里，买家点进去只会遇到"要订阅 / 要授权 / 连不上"。
            //
            // ⚠️ 2026-10-31 按用户截图10 补的：**「音乐」入口要在**
            //   （截图10 那个加号面板里就是：表情包 / 音乐 / 照片）。
            //   之前只有「网易云」那个（还要开 Experimental 才显示），
            //   用户在截图里点名要「音乐」这个位置，所以单独加一个**不依赖
            //   Experimental** 的入口 —— 它开的就是全屏播放器。
            Button {
                closeMorePanel()
                router.showPlayer = true
            } label: {
                moreTile("音乐", "music.note")
            }

            if Experimental.enabled {
                Button {
                    closeMorePanel()
                    // 一起听 → 直接开全屏播放器（它现在就是一起听的界面）
                    router.showPlayer = true
                } label: {
                    moreTile("网易云", "music.note")
                }

                Button {
                    closeMorePanel()
                    router.startCall()
                } label: {
                    moreTile("通话", "phone.arrow.up.right")
                }
            }

            // 「看屏幕」和「设置」已按 2026-11-06 要求从这里移除：
            //   · 看屏幕：旧的录屏入口先下线，之后按「录屏取帧 -> 模型识别 + OCR」重做
            //   · 设置：聊天页不该有设置入口，统一走「我的 - 设置」
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 20)
    }

    /// 「让她看屏幕」—— 从聊天里直接开录屏，不用绕到设置去。
    ///
    /// 为什么非得在这儿也放一个：用户报「她说看不到我的屏幕」，
    /// 而录屏按钮埋在「设置 → 陪伴」里，他压根没找到，就以为功能坏了。
    /// 这里把按钮、说明、诊断三样摆在一起，点一下就知道卡在哪。
    private var screenPanel: some View {
        let companion = ScreenCompanion.shared
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(ScreenCompanion.howToStart)
                        .font(.aevis(13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    BroadcastStartButton(width: 260)

                    if let problem = companion.extensionProblem {
                        Text(problem)
                            .font(.aevis(12.5))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Text(companion.diagnostics)
                        .font(.aevis(12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(ScreenCompanion.ocrLimit)
                        .font(.aevis(12))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .navigationTitle("让她看屏幕")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { ScreenCompanion.shared.refreshFromExtension() }
        }
    }

    private func closeMorePanel() {
        withAnimation(.snappy(duration: 0.22)) {
            showMorePanel = false
        }
    }

    /// 面板里的一格：一个玻璃方块 + 一行小字。
    private func moreTile(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.aevis(20, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 52, height: 52)
                .aevisGlass(cornerRadius: AevisRadius.tile)
            Text(title)
                .font(.aevis(11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private var placeholder: String {
        // 群里不写某个人的名字 —— 那句话是发给整群的，写"和 XX 说点什么"会让人
        // 以为是私聊（2026-12 群聊上线时补的）。
        if let group = activeGroup {
            return "在「\(group.displayName)」里说点什么…"
        }
        return persona.name.isEmpty ? "说点什么…" : "和 \(persona.name) 说点什么…"
    }

    // MARK: - 快捷指令送来的信号

    /// 快捷指令「打开 URL」之后，App 可能是**刚被拉起来的**（那时聊天页还没出现），
    /// 也可能本来就开着。所以 onAppear 和值变化时都看一眼 —— 谁先到都不会漏。
    private func drainBridgeInbox() {
        if let text = bridge.ask,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bridge.ask = nil
            draft = text
            send()
        }
        if bridge.openCall {
            bridge.openCall = false
            router.startCall()
        }
        if bridge.openListen {
            bridge.openListen = false
            // 一起听 = 全屏播放器（见 AppRouter.showPlayer 的说明）
            router.showPlayer = true
        }
    }

    // MARK: - 发送

    private func send() {
        if isSending {
            stopSending()
            return
        }

        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        draft = ""
        send(text: text, image: nil)
    }

    /// 打断她正在生成的那句。
    private func stopSending() {
        sendTask?.cancel()
        sendTask = nil
        isSending = false
        toolNote = nil
        chat.removeLastIfEmpty()
        SpeechService.shared.stop()
    }

    /// 真正干活的发送。
    ///
    /// `image` 只影响**显示**：聊天里出现一张图，而发给模型的是 `text`
    /// —— 从那张图里 OCR 出来的文字。用户要的就是这个：
    /// 「走的还是图片，只不过 TA 那边收到的是文字识别的东西。」
    /// 重新生成这条回复（长按 AI 气泡 → 重新生成）。
    ///
    /// 做法：把「这条之前最近的一条用户消息」之后的**全部**消息删掉（含旧答案），
    /// 再用那句话重跑一次，但 **不再 echo 用户消息** ——
    /// 否则列表里会出现两条一模一样的提问。
    private func regenerate(_ message: ChatMessage) {
        guard !isSending else { return }
        guard let idx = chat.messages.firstIndex(where: { $0.id == message.id }) else { return }
        guard let ui = chat.messages[..<idx].lastIndex(where: { $0.role == .user }) else { return }
        let user = chat.messages[ui]
        chat.truncate(after: user.id)
        send(text: user.text, image: user.imageData, echoUser: false)
    }

    private func send(text: String, image: Data?, echoUser: Bool = true) {        if isSending { stopSending() }

        errorText = nil
        toolNote = nil
        // 新一轮开始：把上一轮的「过程」清干净（思考 / 工具记录都是临时的）
        reasoningText = ""
        reasoningExpanded = true
        bodyStarted = false
        toolTraces = []
        SpeechService.shared.stop()

        // ⭐ 群聊：走另一条路 —— 不在这里自己流式，交给 `GroupChatService` 让成员轮流说。
        //    包在 `sendTask` 里是为了让用户能按「停止」把它取消（`stopSending` 会 cancel）。
        if let group = activeGroup {
            isSending = true
            let outgoing = text
            sendTask = Task { @MainActor in
                await GroupChatService.shared.run(userText: outgoing, group: group)
                isSending = false
                sendTask = nil
            }
            return
        }

        //  是「重新生成」用的：用户那句话已经在列表里了，
        // 再 append 一次就会变成连着两条一样的提问。
        if echoUser {
            chat.append(ChatMessage(role: .user, text: text, imageData: image))
        }
        chat.append(ChatMessage(role: .assistant, text: ""))

        let config = settings.llm
        let prompt = persona.systemPrompt
        // `goesToModel` 比原来那句「排除空文本的助手消息」更准：
        // 顺带把**通话记录**这类只给人看的系统消息挡在外面（她不该对着
        // 「通话时长 03:21」学说话）。
        let history = chat.messages.filter { $0.goesToModel }
        // 背景资料 = 长期记忆 +（快捷指令发过数据的话）屏幕使用时间 + 外面来的信息
        var context = settings.memoryInjectEnabled ? MemoryStore.shared.injectedLines() : []
        // 情侣空间（在一起多少天 / 倒数日）。
        // ⚠️ **不挂 `memoryInjectEnabled` 开关**：那个开关管的是"她自动提炼的长期记忆"，
        //    而这里是用户自己手填的硬事实 —— 关掉记忆就让她"忘了生日"，
        //    那不是省事，那是 bug。
        context.append(contentsOf: CoupleStore.shared.injectedLines())
        let screenTime = ScreenTimeInsight.shared.digest()
        if !screenTime.isEmpty { context.append(screenTime) }
        // 位置 / 电量 / 步数 / 天气这些是**用户主动用快捷指令喂进来的**，
        // 跟「长期记忆」不是一回事，所以不受上面那个开关影响。
        context.append(contentsOf: AmbientContext.shared.digest())
        // ⭐ 一起听的状态（2026-12 用户点名：「AI 侧要能读到当前在一起听 +
        //    当前这句歌词」）。这一行由 `ListenTogetherService.liveStateLine` 统一拼，
        //    跟聊天页底部那条歌词浮条**同一个来源** —— 用户看到的和模型知道的不会错位。
        //    没在一起听时是 nil，等于没加。
        if let live = ListenTogetherService.shared.liveStateLine {
            context.append(live)
        }
        let remember = settings.memoryEnabled
        let shouldSpeak = settings.speakerEnabled
        let ttsConfig = settings.tts
        let systemVoice = persona.voiceIdentifier
        // 她叫什么 —— 送灵动岛（Live Activity）时要显示的名字。
        // 在这算好、传进闭包，闭包里就别再读 `persona`（那是主线程隔离的计算属性）。
        let herName = persona.name.isEmpty ? "TA" : persona.name

        isSending = true
        sendTask = Task { @MainActor in
            // accumulated = 整段（念出来、提炼记忆都用它）
            // pending     = 还没定稿的这一条
            var accumulated = ""
            var pending = ""

            /// 她换行就等于换一条消息 —— 这样看起来才是一条一条发出来的。
            ///
            /// ⚠️ 这里**绝对不能**在流结束时再「强制定稿一次」。
            /// 踩过的坑：`pending` 一直是靠 `replaceLast` 实时显示在最后一条上的，
            /// 结束时再调一次 `finishStreamingLine(pending)`，它会发现最后一条已经
            /// 不是空的了，于是**又追加一条一模一样的内容** ——
            /// 表现就是她每句话都说两遍。
            ///
            /// ⚠️ `@MainActor` **不能省**：`chat` 是主线程隔离的属性，
            ///    而 Swift 里**局部函数不会自动继承外层 `Task { @MainActor }` 的隔离**，
            ///    不标的话编译器要警告"从非隔离上下文访问主线程属性"。
            ///    （只加 `@MainActor` 而不是把整段搬到别处：调用点就在同一个
            ///      MainActor 任务里，搬走反而要来回 hop。）
            @MainActor
            func flushLines() {
                while let index = pending.firstIndex(of: "\n") {
                    let line = String(pending[pending.startIndex..<index])
                    pending.removeSubrange(pending.startIndex...index)
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    guard !trimmed.isEmpty else { continue }
                    chat.finishStreamingLine(trimmed)
                }
                // 正在吐的这条实时显示在最后一条上
                if !pending.isEmpty {
                    chat.replaceLast(with: pending)
                }
            }

            do {
                for try await piece in LLMService.streamReply(
                    config: config,
                    systemPrompt: prompt,
                    history: history,
                    memory: context,
                    tools: DeviceTools.all(),
                    onToolActivity: { title in
                        Task { @MainActor in
                            toolNote = title
                            // ⭐ 每次工具调用都留一条痕（一次消息可能连着好几次），
                            //    显示的是**脱敏后的中文动作名**（如「看了眼时间」），
                            //    绝不带入参原文 —— 见 DeviceTools.summarize 那套。
                            toolTraces.append(title)
                        }
                    },
                    onReasoningDelta: { piece in
                        Task { @MainActor in
                            // 正文一旦开始，思考区块**不再往里塞新内容**
                            guard !bodyStarted else { return }
                            reasoningText += piece
                        }
                    }
                ) {
                    // 她开始说话了：把「她看了眼时间…」收掉，并把思考区块自动收起。
                    // ⚠️ 只在这一下收起一次 —— 之后用户手动点开不该被再次收掉。
                    if !bodyStarted {
                        bodyStarted = true
                        if !reasoningText.isEmpty { reasoningExpanded = false }
                    }
                    if toolNote != nil { toolNote = nil }
                    accumulated += piece
                    pending += piece
                    flushLines()
                }
                // 收尾：剩下的 pending 早就显示在最后一条上了，这里只要清掉
                // 多余的空占位就行 —— **不要再定稿一次**（见上面那段注释）。
                chat.removeLastIfEmpty()

                // ⭐ 她的「心里话」写在回复**最后一行**上 —— 流式过程中已经上屏了，
                //    这里在**定稿之前**把它剥掉，保证用户永远看不到那个标记。
                //    `consume` 一边剥、一边把心情落库（`MoodStore`）。
                let reply = accumulated
                let clean = MoodStore.shared.consume(reply)
                // 剥掉了东西 ⇒ 最后那条气泡里还残留着标记，用同一套解析补剥一次。
                if clean != reply,
                   let last = chat.messages.last,
                   last.role == .assistant {
                    chat.replaceLast(with: MoodStore.strippingMarker(from: last.text))
                    chat.removeLastIfEmpty()
                }

                chat.commit()

                // ⭐ 思考过程也进黑匣子 —— 每次回答**只记一条**（把整段增量拼好再记）。
                let thinking = reasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !thinking.isEmpty { BlackBox.reasoning(thinking) }

                // ⭐ 她这一整段话说完 → 送上**灵动岛**（Live Activity）。
                // ⚠️ 每次回复**只调一次**（不是每行一次，所以挂在这里、不挂在
                //    `flushLines` 里）。`accumulated` 是整段、可能很长 ——
                //    `LiveIslandCenter` 会**在意层截断**，别把整段塞进活动状态。
                // ⚠️ 只在真有内容时调；空回复不打扰灵动岛。
                // ⚠️ 送灵动岛的是**剥干净的**那份（`clean`）——
                //    别让那块屏上出现心里话标记。
                let said = clean.trimmingCharacters(in: .whitespacesAndNewlines)
                if !said.isEmpty {
                    LiveIslandCenter.shared.push(name: herName, text: said)
                }
            } catch {
                chat.removeLastIfEmpty()
                if (error as? CancellationError) == nil {
                    errorText = error.localizedDescription
                }
            }

            isSending = false
            toolNote = nil
            sendTask = nil

            // 聊够了就顺手提炼一次长期记忆。
            // 放在回复之后 —— 不挡着说话，失败也只进记忆库的状态行。
            if remember {
                await MemoryStore.shared.extractIfNeeded(
                    config: config,
                    messages: chat.messages,
                    persona: persona
                )
            }

            // ⭐ 她「说出口的」和「看到的」必须一致 —— 心里话标记只该留在屏幕的折叠区里，
            //    绝不能被念出来、也不该进语音条。这里再剥一次
            //    （纯剥、不落库 —— 落库在 `do` 里用 `consume` 做过了）。
            let spokenText = MoodStore.strippingMarker(from: accumulated)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if shouldSpeak, !spokenText.isEmpty {
                SpeechService.shared.speak(
                    spokenText,
                    config: ttsConfig,
                    systemVoiceIdentifier: systemVoice
                ) { message in
                    errorText = message
                }
            }

            // ⭐ 她发语音消息（2026-09-30）：文字之外再合成一条语音条（点一下播放）。
            //    只走外部 API 音色（系统音色导不出音频文件）；合成失败就静默跳过，
            //    文字已经在聊天里，不缺这一条。
            if settings.voiceMessageEnabled, !spokenText.isEmpty {
                let text = spokenText
                if !text.isEmpty {
                    do {
                        let audio = try await SpeechService.shared.synthesize(text, config: ttsConfig)
                        var message = ChatMessage(role: .assistant, text: "", kind: .voice)
                        message.voiceData = audio
                        message.voiceDuration = SpeechService.duration(of: audio)
                        chat.append(message)
                    } catch {
                        // 语音没合成出来也不挡，文字已经在了。
                    }
                }
            }
        }
    }
}
