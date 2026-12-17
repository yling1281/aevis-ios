import SwiftUI

struct RootView: View {
    @EnvironmentObject private var personaStore: PersonaStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    /// 授权门禁。**没授权的时候，它挡住整个 App**（2026-09-25 用户明确要求）。
    @StateObject private var gate = DeviceGate.shared
    /// 账号状态 —— 退出登录之后要立刻退回登录页，所以得盯着它。
    @ObservedObject private var account = AccountService.shared
    /// 网页授权登录（2026-11-13）：浏览器跳 `aevis://weblogin?t=…` 时弹确认框。
    @ObservedObject private var webLogin = WebLoginService.shared
    /// 快捷指令回传来的那一句话，在顶上飘一下就消失。
    @State private var bridgeNote: String?
    /// 上次崩了 → **整个屏幕报错误码**（用户 2026-09-26 明确要求）。
    @State private var showCrash = RootView.shouldShowCrashReport
    /// 「换设备自动恢复」这辈子只试一次 —— 见下面那个 `.task`。
    @State private var didTryRestore = false
    /// ⭐ 2026-10-04：登录之后那条「把东西存到你自己的网盘」的引导（只弹一次）。

    /// 崩了要不要弹那一屏。
    ///
    /// ⚠️ 演示/截图跑的时候**必须跳过** —— 否则 30 多张截图全是这一屏
    ///（门禁页刚踩过同样的坑，见 `-aevisShowGate`）。
    private static var shouldShowCrashReport: Bool {
        guard BlackBox.crashedLastRun else { return false }
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-aevisDemo") || args.contains("-aevisSkipGate")
            || args.contains("-aevisSelfCheck") {
            return false
        }
        #endif
        return true
    }

    var body: some View {
        ZStack {
            // ⭐ 这是整个 App 的底（门禁 / 登录 / 主界面共用）→ 用「开始页背景」那套。
            AevisBackground(scope: .start)
            content

            if let bridgeNote {
                VStack {
                    Text(bridgeNote)
                        .font(.aevis(13))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .aevisGlass(cornerRadius: 16)
                        .padding(.horizontal, 24)
                        .padding(.top, 8)
                    Spacer(minLength: 0)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { self.bridgeNote = nil }
            }
        }
        .animation(.easeOut(duration: 0.22), value: bridgeNote)
        // 上次崩了就先报码 —— **盖在门禁页上面**：
        // 没授权的时候人本来就卡在门禁页，而崩溃码是当下更该看到的东西。
        .fullScreenCover(isPresented: $showCrash) {
            CrashReportView { showCrash = false }
        }
        // 网页要授权登录（`aevis://weblogin?t=…`）：弹一张卡让用户点允许。
        // 页面上必须同时出现**设备**和**四位验证码**，用户才能确认
        // 「这是我刚才在电脑上点的那一次」，而不是别人塞过来的链接。
        .sheet(item: $webLogin.prompt) { p in
            WebLoginSheet(prompt: p,
                          busy: webLogin.busy,
                          onAllow: { Task { await webLogin.allow() } },
                          onDeny: { Task { await webLogin.deny() } })
        }
        .onChange(of: webLogin.notice) { _, note in
            guard let note else { return }
            bridgeNote = note
            webLogin.notice = nil
        }
        // ⚠️ 2026-10-31 下线：百度网盘引导（授权没拿到，功能已关）。
        //    这块原来会在登录后弹「把东西存到你的网盘」—— 留着就是骗人。
        // 授权通过的那一刻：门禁页淡出、主界面淡入。
        // ⚠️ 盯的是 `gate.authorized` 而不是 `isBlocking` —— 后者是计算属性，
        // 不是 `@Published`，在这里不会触发刷新。
        .animation(.easeInOut(duration: 0.3), value: gate.authorized)
        // 登录 / 退出登录也一样要淡：退出之后退回登录页，不能"啪"一下硬切。
        .animation(.easeInOut(duration: 0.3), value: account.isSignedIn)
        // 快捷指令最后一步「打开 URL」打开的就是这里 ——
        // 这是我们唯一能把数据收回来的通道（run-shortcut 没有返回值）。
        .onOpenURL { url in
            // ⭐ 网页登录的回跳（`aevis://login?token=…`）走这条路 —— 老板要的
            //    「点登录 → 跳 Safari → 登完自动跳回 App」就靠它收尾。
            //    它要 `await`（拿 token 去服务器换资料），而 `onOpenURL` 是**同步闭包**
            //    ⇒ 起一个 Task 交给 `AccountService`，别在这里阻塞。
            //    ⚠️ 不能塞进 `AevisBridge.handle`：那个是同步的，而且 `login`
            //       在它的 switch 里是 `default`（会被当成"不认识的指令"丢掉）。
            if AevisBridge.isLoginCallback(url) {
                Task { @MainActor in
                    if let problem = await account.receiveWebLogin(url) {
                        bridgeNote = problem
                    }
                }
                return
            }
            // ⭐ 网页要授权登录（`aevis://weblogin?t=…`）：
            //    浏览器那边已经开好一张票在轮询，这里只是问用户「同不同意」。
            //    同意之后浏览器自己就能拿到登录态，不需要我们再回跳。
            if AevisBridge.isWebLoginRequest(url) {
                let ticket = AevisBridge.parse(url)?.params["t"] ?? ""
                Task { @MainActor in
                    await webLogin.begin(ticket: ticket)
                }
                return
            }
            // ⭐ 充值回跳（`aevis://pay?order=…`）：易支付收银台付完把浏览器
            //    带回 App。立刻查一次这一单，到账就给一句提示 —— 不然用户
            //    付完回到 App 什么都看不见，会以为没成功。
            if url.scheme == "aevis" && url.host == "pay" {
                Task { @MainActor in
                    // `try?` 已经把 `Int??` 压成 `Int?`，这里直接绑一次就够
                    if let pts = try? await PointsService.shared.checkPending() {
                        bridgeNote = "充值到账：\(pts) 积分"
                    } else {
                        await PointsService.shared.refresh()
                    }
                }
                return
            }
            bridgeNote = AevisBridge.handle(url)
        }
        .onChange(of: bridgeNote) { _, note in
            guard note != nil else { return }
            Task {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                bridgeNote = nil
            }
        }
        // 主题色跟着头像走：头像换了就重算一次主色。
        // **只在这里算** —— 放到 accentColor 那个属性里现算会把界面拖死。
        .onAppear {
            settings.refreshAvatarTint(from: personaStore.avatarImage)
            // ⚠️ 2026-10-31：QQ 桥接 / 微信机器人已下线，这里不再重连。
            //    （服务实现本身留着，见 `ToolCategory.isRetired` 的说明。）
            // 她"弹出来过但还没进聊天"的那几句话，补进聊天记录
            // （用户 2026-09-29：「弹窗出来的消息是要联动到消息里面去的」）。
            Task { await ProactiveService.shared.deliverPendingToChat() }
        }
        .onChange(of: personaStore.avatarImage) { _, image in
            settings.refreshAvatarTint(from: image)
        }
        .onChange(of: personaStore.activeID) { _, _ in
            settings.refreshAvatarTint(from: personaStore.avatarImage)
        }
        .onChange(of: scenePhase) { _, phase in
            // 进后台 / 失去活跃就算「这一轮正常结束了」—— 黑匣子靠这一行区分
            //「正常退出」和「真的崩了」。
            //
            // ⚠️ **`.inactive` 也要算**（2026-09-26 加的）：用户**上滑划掉** App 之前
            // 一定会先经过 inactive，而以前只有 `.background` 才打标记 ——
            // 于是每次手动划掉都被记成"崩溃"，后台被假报告灌满。
            // 代价是"在非活跃状态下崩"会漏掉，那种极少，比天天误报值。
            if phase == .background || phase == .inactive {
                BlackBox.markCleanExit()
                // ⭐ 「每次退出 App 就把聊天记录存到百度网盘」（2026-10-03 老板要的）。
                //
                // ⚠️ **只认 `.background`，不认 `.inactive`。** 两者都会走到上面这一行，
                //    但 `.inactive` 是"被打断"（下拉通知中心、来电话弹窗、切到多任务预览），
                //    一天能发生几十次 —— 每次都传一份包纯属浪费，而且会占满
                //    `beginBackgroundTask` 的后台额度，真到退出那一刻反而要不到时间。
                //    `.background` 才是"人真的走了"。
                if phase == .background {
                    AutoSync.shared.syncNow(reason: "退出前")
                }
                return
            }

            // 每次回到前台，为接下来 24 小时重排一次「不定时」消息 ——
            // 本地通知只能在排程时定下时间，这是能做到的最接近随机的办法。
            guard phase == .active else { return }

            // 顺手重算一次"现在能不能同步聊天记录"：用户可能刚在设置页点完
            // 「连接百度网盘」，也可能刚退出登录 —— 这两种变化都不会落消息，
            // 不主动刷一下，状态行会一直停在旧值上（用户会以为坏了）。
            AutoSync.shared.refresh()

            // ⭐ **回到前台先把音频会话抢回来。**
            //
            // 用户 2026-09-30 报的：「我去后台的时候系统的灵动岛上面和播放音乐圈没有」。
            // 根因在音频类别（见 `AudioSession` 开头那段）—— 但就算类别对了，
            // 这一路也是必须的：离开 App 这段时间里，来电、Siri、耳机插拔、
            // 别的播放器都可能把会话改掉或让系统把"当前播放"判给别人。
            // 回来不重新声明一次，锁屏那一圈就会一直缺着，而用户看到的是
            // "刚才明明还有"。歌没在放时它是空操作。
            AudioSession.reassertIfPlaying()

            // ⭐ 一起听也要"回来补一次"（2026-12）。
            //    音频会话那一条只管声音；一起听还有一条**心跳**（定时让 ta 说一句）
            //    和一条**歌词订阅**，它们在后台可能被系统掐掉 ——
            //    表现是「还在听，ta 却再也不说话了」，而且一句报错都没有。
            //    没在一起听时它是空操作。
            ListenTogetherService.shared.reviveAfterBackground()

            Task { await ProactiveService.shared.reschedule() }

            // 通知弹过、但那次没进聊天的那几句 —— 回前台补上。
            // 跟 onAppear 那次是**两条不同的路**：冷启动走 onAppear，
            // 从后台切回来走这里。少一个就有场景漏。
            Task { await ProactiveService.shared.deliverPendingToChat() }

            // ⭐ 回到前台拉一次聊天记录（多端同步，2026-10-31）。
            //    用户要的「聊天记录同步到云端、多端同步」—— 推是每发一条就推，
            //    拉只能在这些"人回来了"的时刻做，不然就得常驻轮询。
            Task { await ChatSyncService.shared.sync() }

            // 回到前台顺手问一句「我这个账号还在不在」——
            // 卖家在后台把账号删掉之后，这台设备就该**立刻退回未授权**，
            // 但**本地数据一条都不动**（人设、聊天、记忆全留着）。
            Task { await DeviceGate.shared.verifyAccountStillThere() }

            // 封禁：回到前台也立刻问一次，不等下面那轮 30 秒的。
            // 用户切回 App 的那一下，正是最该知道"我还能不能用"的时刻。
            Task { await DeviceGate.shared.refresh() }

            // 顺手看看她该不该发朋友圈了（后台跑不了模型，只能回到前台补）
            let persona = personaStore.persona
            guard persona.isComplete else { return }
            let config = settings.llm
            let memory = settings.memoryInjectEnabled ? MemoryStore.shared.injectedLines() : []
            Task {
                await MomentStore.shared.catchUpIfNeeded(
                    persona: persona,
                    config: config,
                    memory: memory
                )
            }
        }
        // ⚠️ **封禁轮询挂在根视图上，不是挂在门禁页上。**
        //
        // 挂门禁页看着更"就近"，但**一授权那页就消失了**，之后没人再查 ——
        // 这就是「后台封了设备、App 照用」的两个原因之一
        // （另一个是 `refresh()` 以前压根没读 `blocked` 字段）。
        // 两个叠一起，封禁等于没生效。
        //
        // 30 秒一次：封禁不需要秒级实时，但也不能拖到"下次启动才生效"。
        // 只在前台跑（`.task` 随视图消失自动取消），后台不耗电。
        .task {
            while !Task.isCancelled {
                await DeviceGate.shared.refresh()
                try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
            }
        }
        .onAppear {
            // 冷启动不会触发 scenePhase 的 active 变化，所以这里也补一次
            let persona = personaStore.persona
            guard persona.isComplete else { return }
            let config = settings.llm
            let memory = settings.memoryInjectEnabled ? MemoryStore.shared.injectedLines() : []
            Task {
                await MomentStore.shared.catchUpIfNeeded(
                    persona: persona,
                    config: config,
                    memory: memory
                )
            }
        }
        // ⭐ 「当你登录其他设备时，自动从百度网盘恢复你的聊天记录」（2026-10-03 老板要的）。
        //
        // 盯 `account.isSignedIn`：两道门（设备授权 + 账号登录）都过了才轮到这一步 ——
        // 没登录就恢复，等于绕过登录门把数据填进来。
        //
        // ⚠️ **只试一次**（`didTryRestore`）。这个 `.task` 会随着
        //    `isSignedIn` 变化重新跑（退出登录 → 再登录），而恢复是有破坏性的动作，
        //    不设闸的话"退出再登录"就会再恢复一遍、把用户刚聊的那几句顶掉。
        //    `AutoSync` 内部还有第二重门槛（本机必须一个人都没有），两层一起才安全。
        //
        // ⚠️ 恢复完 `personaStore` 变了，`normal` 那一层会自己从
        //    「造一个她」切到主界面 —— 不用我们手动跳。
        .task(id: account.isSignedIn) {
            // 设备码门禁 2026-11-12 已拆，这里不再看 gate；登录了就同步。
            guard account.isSignedIn else { return }

            // 登录后先拉一次聊天记录（换机第一次登录 since=0 → 全量）。
            // ⚠️ 这件事跟下面那个 `didTryRestore` 无关 —— 那个是一次性网盘恢复，
            //    同步是每次登录都该做的。
            await ChatSyncService.shared.sync()

            guard !didTryRestore else { return }
            didTryRestore = true
            if let what = await AutoSync.shared.autoRestoreIfNewDevice() {
                bridgeNote = "已从百度网盘恢复\(what)。"
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-aevisSelfCheck") {
            // CI 用：把自检结果画出来，截图里就能看到过没过
            SelfCheckView()
        } else {
            gated
        }
        #else
        gated
        #endif
    }

    /// 登录门（**唯一一道**）。
    ///
    /// 用户原话：「你一定要强制性登录的，去退出登录的话，就回到初始界面，就要登录账号」。
    ///
    /// 🔴 2026-11-12 用户：「这台设备你还是没有删，就是设备码这个东西你还是没有删」——
    ///    设备码门禁这一版**整条拆掉**：不再有「先填设备码、再登录」，
    ///    打开 App 只判登录态。`DeviceGate` 那套代码留着不删（后台/自检还在用），
    ///    但不再挡在首屏前面。
    ///
    /// 只拦"从没登录过"的：本地有 token（`isSignedIn`）就放行 ——
    /// 断网、服务器挂了照样进（`isSignedIn` 只看本地有没有 token，不联网）。
    @ViewBuilder
    private var gated: some View {
        if needsLogin {
            LoginView()
                .transition(.opacity)
        } else if needsEmailBind {
            // 2026-11-12 用户：「检测到微信登录成功、但没绑邮箱，再让他们绑定一下」。
            // 这一层在主界面之前：不绑邮箱进不去（左下角留了退出登录）。
            BindEmailView()
                .transition(.opacity)
        } else {
            normal
                .transition(.opacity)
        }
    }

    /// 要不要先登录账号（**第二道门**）。
    ///
    /// 用户原话：「你一定要强制性登录的，去退出登录的话，就回到初始界面，就要登录账号」。
    ///
    /// 两道刻意留的口子：
    ///  · **只拦"从没登录过"的**。本地有 token（`isSignedIn`）就放行 ——
    ///    断网、服务器挂了照样进（`isSignedIn` 只看本地有没有 token，不联网）。
    ///  · **截图自检要能跳过**：CI 那 36 张图全走 `-aevisDemo`，
    ///    被登录门拦住的话每张都会变成登录页。
    ///    `-aevisForceLogin` 是专门用来看登录页那张截图的。
    private var needsLogin: Bool {
        guard account.isConfigured else { return false }
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-aevisForceLogin") { return true }
        if args.contains("-aevisDemo") || args.contains("-aevisSkipGate") { return false }
        #endif
        return !account.isSignedIn
    }

    /// 要不要先补邮箱（微信登录建的号、账号上还没有真邮箱）。
    ///
    /// 跟 `needsLogin` 一样，截图自检（`-aevisDemo`）不能让这一层挡住，
    /// 否则 CI 那几十张图会全变成绑定页。
    private var needsEmailBind: Bool {
        guard account.isConfigured, account.isSignedIn else { return false }
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-aevisDemo") || args.contains("-aevisSkipGate") { return false }
        #endif
        return account.needsEmailBind
    }

    @ViewBuilder
    private var normal: some View {
        if personaStore.isEmpty {
            // 一个联系人都没有 —— 先把「她」造出来。
            // 建好之后落到主界面（默认进的是通讯录）。
            PersonaEditorView(isFirstRun: true)
        } else {
            MainTabView()
        }
    }
}
