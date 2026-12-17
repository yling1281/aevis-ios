import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 底下那四个 tab。
///
/// 用户的要求：「进去是联系人，底下有聊天、通讯录、发现、我」。
/// 所以整个 App 从「一进去就是一对一聊天」改成了
/// 「先进通讯录 / 会话，点某个人再进聊天」—— 跟微信一样。
enum MainTab: String, CaseIterable, Identifiable {
    case chats
    case contacts
    case discover
    case me

    var id: String { rawValue }

    var title: String {
        // 多语言（2026-11-14）：走共享词表，中文时原样返回
        switch self {
        case .chats: return L.t("聊天")
        case .contacts: return L.t("通讯录")
        case .discover: return L.t("发现")
        case .me: return L.t("我")
        }
    }

    var symbol: String {
        switch self {
        case .chats: return "message"
        case .contacts: return "person.2"
        case .discover: return "safari"
        case .me: return "person.crop.circle"
        }
    }

    /// 设置里存的是 rawValue（字符串）—— 认不出来就回「通讯录」，
    /// 不会因为改过枚举名而崩。
    static func named(_ raw: String) -> MainTab {
        MainTab(rawValue: raw) ?? .contacts
    }
}

struct MainTabView: View {
    @EnvironmentObject private var personaStore: PersonaStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var chat: ChatStore

    @ObservedObject private var router = AppRouter.shared
    /// ta主动提的申请（打电话 / 看屏幕 / 一起听）—— 你要点一下才会真的开始。
    @ObservedObject private var companionRequest = CompanionRequest.shared
    /// ta 操作用的浏览器（真打开淘宝/京东这些站）。ta 一动它，这片浏览器就从底下推上来，
    /// 你看着它在点哪；付款那一步要你自己点（见 `BrowserSession`）。
    @ObservedObject private var browser = BrowserSession.shared
    /// 「这一通被系统那边挂断了」的信号。
    ///
    /// ⚠️ **别图省事直接观察 `CallService`** —— 通话中 `listeningText`
    ///    每秒发几十次实时转写，这个视图是整棵 Tab 树的根，
    ///    观察它等于让整个 App 在通话中一直重画。`CallEndSignal` 只发这一个数。
    @ObservedObject private var callEnd = CallEndSignal.shared

    @Environment(\.horizontalSizeClass) private var sizeClass

    /// 首屏落在哪个 tab —— 个人中心式直接给「我」。
    @State private var tab: MainTab = AppSettings.shared.isPersonalHome ? .me : .chats
    /// 语言变了就换 id，让整棵树重建一次（文案散在各页里，不重建只有当前页会变）。
    @State private var langId = L.lang

    /// 热更新检测（2026-10-31）。启动 / 回前台各查一次，服务端 6 小时节流。
    @StateObject private var updateCenter = AppUpdateCenter.shared

    var body: some View {
        Group {
            if usesSplitLayout {
                splitLayout
            } else {
                phoneTabs
            }
        }
        .task { await updateCenter.checkIfNeeded() }
        .id(langId)
        .onReceive(NotificationCenter.default.publisher(for: .aevisLanguageChanged)) { _ in
            langId = L.lang
        }
        // 🔴 2026-11-12 用户：「真正的 UI 还没做，只是切换做了」——
        //    根因之一就是这里：`tab` 是 `@State` 初始化的，只在**启动那一刻**
        //    按 `isPersonalHome` 算一次。用户在设置里把样式改了，开关变了、
        //    首屏纹丝不动，看起来就是"只有切换、没有效果"。
        //    现在切换当场落到对应首屏：个人中心 → 「我」，微信式 → 「聊天」。
        .onChange(of: settings.homeStyle) { _, _ in
            // 切换风格时既要换首屏，也要防「当前 tab 在新风格里不存在」——
            // 比如正在通讯录（微信式）切到个人中心式，而那边只有「我 / 聊天」。
            let vis = visibleTabs
            let want: MainTab = settings.isPersonalHome ? .me : .chats
            tab = vis.contains(want) ? want : (vis.first ?? .chats)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            Task { await updateCenter.checkIfNeeded() }
        }
        // 强制更新不可关闭（interactiveDismissDisabled 在 UpdateSheet 内已设置）
        .sheet(isPresented: Binding(get: { updateCenter.shouldPrompt },
                                    set: { _ in })) {
            UpdateSheet(center: updateCenter)
        }
        // 这几个面板提到根上，二级页面和根视图都能触发（截图自检也靠它）
        .sheet(isPresented: $router.showSettings, onDismiss: { router.settingsFocus = nil }) {
            // `focus` 只为一件事存在：ta申请看屏幕、你点了同意之后，
            // 要直接落到「陪伴」那张卡（系统的录屏按钮只在那儿）。
            SettingsView(focus: router.settingsFocus)
                .aevisScreen("设置")
                .environmentObject(personaStore)
                .environmentObject(settings)
                .environmentObject(chat)
        }
        // ⚠️ 朋友圈**特意不用 fullScreenCover**。
        // 用户要的是微信那种「从右边滑进来的一整页」，而 fullScreenCover 的转场
        // 是固定的"从下往上弹"，SwiftUI 改不了方向。所以这里自己做一层 overlay
        // 配 `.move(edge: .trailing)`，关闭由 MomentsView 的 onClose 回调触发
        // （自定义呈现下 `@Environment(\.dismiss)` 是失效的）。
        // ⚠️ 一起听**不再有独立面板**了（2026-10-01）：以前这里是
        // `.sheet { TogetherView() }`，现在所有「一起听」入口都直接开下面的
        // 全屏播放器 —— 用户原话「把一起听砍掉，做成官网那样的界面」。
        .fullScreenCover(isPresented: $router.showCall) {
            CallView()
                .aevisScreen("通话")
                .environmentObject(personaStore)
        }
        // 系统那边（锁屏 / 灵动岛上的通话卡）把电话挂了 —— 这个页面也得关掉。
        //
        // ⚠️ 用户 2026-10-02 报的「打电话点击静音和挂断，就是 APP 同步不了」：
        //    系统挂断以前只把 `CallService.state` 置回 `.idle`，而这个通话页是
        //    挂在 `showCall` 这个 `fullScreenCover` 上的 —— 没人去碰它，
        //    于是"电话已经挂了，页面还杵在屏幕上"。
        .onChange(of: callEnd.tick) { _, _ in
            router.showCall = false
        }
        // 全屏播放器（仿网易云那个）。点一首歌就弹它；「一起听」也开它。
        .fullScreenCover(isPresented: $router.showPlayer) {
            PlayerView()
                .aevisScreen("播放器")
        }
        // 朋友圈：右滑进、右滑出（微信的手感）。放在 overlay 里，
        // 所以它盖在 tab 栏之上，是一整页。
        .overlay {
            if router.showMoments {
                MomentsView(onClose: { router.showMoments = false })
                    .aevisScreen("朋友圈")
                    .environmentObject(personaStore)
                    .transition(.move(edge: .trailing))
                    .zIndex(30)
            }
        }
        .animation(.easeInOut(duration: 0.28), value: router.showMoments)
        // ta 操作用的那片浏览器：从底下推上来一整页，盖在底栏之上。
        //
        // ⚠️ 为什么**不用 `.sheet`**：这条修饰链上已经挂着设置面板的 `.sheet`，
        //    而本项目实测「同一个视图叠两个 `.sheet` 只认最后一个」——
        //    再叠一个的结果是浏览器面板可能根本弹不出来，而且不报错。
        //    ⚠️ 把 sheet 挂到里层节点（`phoneTabs` / `splitLayout`）**也不可靠**：
        //       `Group` 是透明的，它会把自己的修饰符转发给内容，
        //       展开后链上仍然是两个 sheet 修饰符 —— 算不算"不同节点"没有文档保证。
        //       `.overlay` 只走普通视图合成，完全不碰 SwiftUI 的呈现系统，
        //       "谁认谁"这个问题根本不存在。朋友圈那条也是同样的理由。
        .overlay {
            if browser.isPresented {
                NavigationStack {
                    InAppBrowserView(engine: browser.engine, title: browser.titleHint)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("收起") { browser.close() }
                            }
                        }
                }
                .transition(.move(edge: .bottom))
                .zIndex(40)
            }
        }
        .animation(.easeInOut(duration: 0.28), value: browser.isPresented)
        // 底栏切换也记一笔（用户点名要的：「我切换了聊天、切换了发现、切换了我的」）。
        .onChange(of: tab) { _, now in
            BlackBox.tap("底栏 · \(now.title)")
        }
        // ta主动提的申请 —— 从顶上滑进来一条，但**不挡你手上的事**
        //（不点它照样能继续打字、翻朋友圈）。
        //
        // ⚠️ 打电话**单独走一张更大的「来电卡」**（见 `IncomingCallCard`）：
        //    它在任何页面都会盖上来，因为"ta打过来"这件事不该因为你正好不在
        //    聊天页就消失。
        // ⚠️ 一起听（2026-12）**也改成一张完整的卡**（见 `ListenInviteCard`）：
        //    接受之后整屏播放器会盖上来，用那条小条撑不起这个动作 ——
        //    用户点完会一脸茫然"刚才那个去哪了"。剩下「看屏幕」还是用小条。
        .overlay(alignment: .top) {
            if let request = companionRequest.pending {
                if request.kind == .call {
                    IncomingCallCard(
                        reason: request.reason,
                        persona: personaStore.persona,
                        onAccept: { accept(request.kind) },
                        onDecline: { companionRequest.decline() }
                    )
                    .padding(.top, 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(45)
                } else if request.kind == .listenTogether {
                    ListenInviteCard(
                        reason: request.reason,
                        persona: personaStore.persona,
                        song: request.song,
                        onAccept: {
                            // 先收卡、再进房间（跟下面那条同一个规矩）。
                            companionRequest.accept()
                            accept(request.kind)
                        },
                        onDecline: { companionRequest.decline() }
                    )
                    .padding(.top, 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(45)
                } else {
                    CompanionRequestBar(
                        item: request,
                        onAccept: {
                            // ⚠️ **先收条，再执行**（用户 2026-11-12：
                            //    「点用了它就会弹一个新弹窗，但是你也要收回去」）。
                            //    以前这里只调 `accept(kind)`，没清 `pending` ——
                            //    通话页弹出来了，那条申请还挂在下面，关掉通话就露出来，
                            //    看起来像"点了同意反而多了一个窗"。
                            companionRequest.accept()
                            accept(request.kind)
                        },
                        onDecline: { companionRequest.decline() }
                    )
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(40)
                }
            }
        }
        .animation(.easeOut(duration: 0.26), value: companionRequest.pending)
        .onAppear(perform: applyLaunchOptions)
        .onAppear {
            // 录屏的进度要**全程**刷新，不能只在设置页里刷。
            // 早先只有 `CompanionCard` 在轮询：用户在聊天界面眼巴巴等着ta
            // 「看到屏幕」，界面却永远停在进设置那一刻的样子，
            // 于是反馈就变成了「录屏还是不行」。
            ScreenCompanion.shared.startPolling()
        }
    }

    // MARK: - 两种布局（iPhone 底栏 / iPad 分栏）
    //
    // 2026-09-28 用户要求：「iPad 上现在只是 iPhone 布局拉伸」→ 做真布局。
    //
    // 做法是**只换外层容器，页面本身一个字不动** ——
    // 四个页面各自都带着自己的 `NavigationStack`，塞进分栏的详情区正好，
    // 再包一层反而会变成嵌套导航（push 两次、返回按钮叠两层）。

    /// 要不要用 iPad 那种「左边一列、右边内容」的布局。
    ///
    /// ⚠️ `idiom == .pad` **和** size class 是 regular，**两个都要**：
    /// - 只看 size class 的话，**iPhone 横屏也是 regular**（Plus / Max 那几款），
    ///   手机会莫名其妙变成 iPad 布局；
    /// - 只看 idiom 的话，iPad 分屏到很窄（Slide Over）也硬要分栏，
    ///   左边那一列挤掉小半个屏，右边内容窄得没法看。
    private var usesSplitLayout: Bool {
        guard sizeClass == .regular else { return false }
        #if canImport(UIKit)
        return UIDevice.current.userInterfaceIdiom == .pad
        #else
        return false
        #endif
    }

    /// iPhone：底栏 tab。**数量跟着「首页样式」走** ——
    ///
    /// - `wechat`（微信式）：聊天 / 通讯录 / 发现 / 我，四个
    /// - `personal`（个人中心式）：**只有两个** —— 我 / 聊天，「我」在第一格
    ///
    /// 🔴 2026-11-12 用户：「切换之后下面四个还在」——
    ///    以前这个 TabView 把四个 tab 写死了，`homeStyle` 只改首屏落在哪一页，
    ///    tab 数量纹丝不动。所以看着就是"只有开关、没有效果"。
    private var visibleTabs: [MainTab] {
        settings.isPersonalHome ? [.me, .chats] : [.chats, .contacts, .discover, .me]
    }

    private var phoneTabs: some View {
        TabView(selection: $tab) {
            // ⚠️ `page(for:)` 里那四行 `.aevisScreen` 是**全量操作埋点**的一半，
            // 别删 —— 底栏页面 + 那几个弹层全是从这一处呈现的，
            // 挂在那里 = 一种布局改完两种布局都覆盖
            //（用户要求「不管点了哪个按键都要记起来」）。
            ForEach(visibleTabs) { item in
                page(for: item)
                    .tabItem { Label(item.title, systemImage: item.symbol) }
                    .tag(item)
            }
        }
        // 底栏选中色跟着主题色走（2026-11-01 v2：淡紫）。
        .tint(settings.accentColor)
    }

    /// iPad：左边一列导航、右边是选中的那一页。
    ///
    /// ⚠️ 侧边栏的选中态要**接回 `tab`**（而不是自己另存一份）——
    /// 这样「设置里选了默认进哪一页」「`-aevisOpenTab=` 截图参数」
    /// 和底栏那套逻辑是**同一份状态**，两边不会各说各话。
    // MARK: - iPad 侧边玻璃胶囊 Dock（2026-11-15 重做）

    /// iPad：**浮在侧边的玻璃胶囊 Dock**。
    ///
    /// 用户：「平板端我记得不是可以去左边或者右边，不是有一个小圆圈吗？
    /// 而不是像那个，就是设置那样子」「我也想要那种胶囊一样的 Dock 栏…
    /// 放到右边或者左边，然后也是那种玻璃一样的那种」。
    ///
    /// 以前这里是 `NavigationSplitView + List(.sidebar)` —— 就是系统"设置"
    /// 那种左边灰底列表，用户明确否掉了。
    ///
    /// 现在的做法：
    ///   · 内容占满，左侧留 74pt 给 Dock（**不是**系统分栏，没有分隔线）
    ///   · Dock 是一条 `.ultraThinMaterial` 胶囊，垂直居中浮着
    ///   · 里面四个圆形图标，选中的那格变成填充胶囊并染色
    private var splitLayout: some View {
        // 2026-11-15 用户：「肯定要可以切换的呀」——
        // 左右由 `settings.padDockSide` 决定，内容缩进和 Dock 定位都跟着翻过来。
        let onRight = settings.padDockOnRight
        let edge: Edge.Set = onRight ? .trailing : .leading
        return ZStack(alignment: onRight ? .trailing : .leading) {
            // 兜底背景：内容缩进后那一条不该露系统底色
            Color(uiColor: .systemBackground).ignoresSafeArea()

            page(for: tab)
                .padding(edge, 74)

            padDock
                .padding(edge, 12)
        }
    }

    /// 竖排的玻璃胶囊。四个圆形按钮，选中的填充。
    private var padDock: some View {
        VStack(spacing: 4) {
            ForEach(visibleTabs) { item in
                let on = (tab == item)
                Button {
                    guard tab != item else { return }
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                        tab = item
                    }
                    #if canImport(UIKit)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    #endif
                } label: {
                    ZStack {
                        if on {
                            Capsule(style: .continuous)
                                .fill(settings.accentColor.opacity(0.17))
                                .frame(width: 46, height: 46)
                        }
                        Image(systemName: item.symbol)
                            .font(.system(size: 19, weight: on ? .semibold : .regular))
                            .foregroundStyle(
                                on ? settings.accentColor
                                   : Color.primary.opacity(0.52)
                            )
                            .frame(width: 46, height: 46)
                            .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(7)
        .background(.ultraThinMaterial, in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
        )
        .shadow(color: .black.opacity(0.10), radius: 16, y: 5)
    }

    private var padSelection: Binding<MainTab?> {
        Binding(get: { tab },
                set: { if let picked = $0 { tab = picked } })
    }

    /// 四个主页面。**两种布局共用** —— 埋点只写一遍。
    @ViewBuilder
    private func page(for item: MainTab) -> some View {
        switch item {
        case .chats:
            ChatListView().aevisScreen("聊天列表")
        case .contacts:
            ContactsView().aevisScreen("通讯录")
        case .discover:
            DiscoverView().aevisScreen("发现")
        case .me:
            MeView().aevisScreen("我")
        }
    }

    /// ta申请的事你点了同意 —— 到这里才真的去执行。
    ///
    /// ⚠️ 「看屏幕」只能把你**送到陪伴卡前面**，不能替你开始录屏 ——
    /// iOS 规定录屏必须用户本人点系统那个按钮（状态栏要亮红点，得让你知情）。
    /// 这是能做到的极限，申请条上也照实写了。
    private func accept(_ kind: CompanionRequest.Kind) {
        switch kind {
        case .call:
            router.startCall()
        case .listenTogether:
            // ⚠️ **不能只 `showPlayer = true`**（2026-12 改）：用户设的
            //    「放歌就一起听」开关可能是关的，那样点了「一起听」只会
            //    打开播放器、一起听却永远不开始 —— 看起来就是"点了没反应"。
            //    `startListenTogether()` 会置一次性标志，`PlayerView` 读到就
            //    强制开始（见 `AppRouter.listenInviteAccepted`）。
            router.startListenTogether()
        case .screenShare:
            router.settingsFocus = "companion"
            router.showSettings = true
        }
    }

    /// 进哪个 tab 是**用户设的**（出厂状态是「通讯录」）。
    /// 截图自检可以用 `-aevisOpenTab=xxx` 指定。
    private func applyLaunchOptions() {
        tab = MainTab.named(settings.defaultTab)

        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        let prefix = "-aevisOpenTab="
        for argument in args where argument.hasPrefix(prefix) {
            tab = MainTab.named(String(argument.dropFirst(prefix.count)))
        }
        // 截图自检要在**启动时**就看到这些面板 —— 聊天页这时还没出现，
        // 所以从根上弹（这几个开关以前挂在聊天页里，搬家了）。
        if args.contains("-aevisOpenSettings") { router.showSettings = true }
        if args.contains("-aevisOpenMoments") { router.showMoments = true }
        if args.contains("-aevisOpenTogether") { router.showPlayer = true }
        if args.contains("-aevisOpenPlayer") { router.showPlayer = true }
        // 通话页那一张（免提按钮 + 打字输入框）。配合 `CallService.previewStart()`
        // —— 模拟器里真起电话必然失败，失败就没有那一层，截图等于白截。
        if args.contains("-aevisOpenCall") { router.startCall() }
        #endif

        // 兜底：设的默认页 / 截图参数可能指向当前风格里不存在的 tab
        //（个人中心式只有「我 / 聊天」两格），落到第一格，别让 TabView 空着。
        if !visibleTabs.contains(tab) { tab = visibleTabs.first ?? .chats }
    }
}
