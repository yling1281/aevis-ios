import SwiftUI
import UIKit

@main
struct AevisApp: App {
    @UIApplicationDelegateAdaptor(AevisAppDelegate.self) private var appDelegate
    @StateObject private var session = Session.shared
    /// 更新门禁：挂在 root 外层，force 时盖住登录页 / 主界面。
    /// shared 单例用 ObservedObject 即可（生命周期由单例自己管）。
    @ObservedObject private var update = AppUpdateCenter.shared
    /// 启动门禁 + 功能开关（2026-12-01「空壳 App + 服务器最大权限」）。
    /// `allowed == false` 时**整个 App 只渲染 `GateBlockerView`** —— 登录页、主界面、
    /// 深链、通知跳转全部到不了，这是硬要求，别在 `root` 里加例外。
    @ObservedObject private var gate = AppGate.shared

    /// 「回到 Aevis App」回跳（2026-12-02）：网页结果页按钮打开 `aevis://pay?order=…`。
    /// 本 App 此前**完全没接管**这个 scheme，点了没反应，用户以为没付成功。
    @ObservedObject private var payReturn = PayReturnCenter.shared
    /// 全量配置快照（2026-12-11）：功能开关 / 维护 / 更新 / 热配置全部来自 `/v1/app/bootstrap`。
    /// 前台 2 秒一次（维护期 1 秒），由 `scenePhase` 启停，进后台必须停。
    @ObservedObject private var boot = AppBootstrap.shared
    /// 自定义字体广播器（2026-12-13）：只在 `root` 里读 `version`，让换字体后整棵树重算。
    @ObservedObject private var fontCenter = FontCenter.shared

    /// 冷启动上飘动效：进程启动时 false → onAppear 弹到 true，只飘一次。
    /// 切后台回来 root 不重建，所以不会再飘。
    @State private var appeared = false

    /// 前后台状态（2026-11-24）：回到 `.active` 时再查一次更新，
    /// 这样用户从后台切回来也能看到「强制更新」，不必杀掉进程重开。
    @Environment(\.scenePhase) private var scenePhase

    /// CI 截图模式（-demo）下不检查更新、不弹窗，避免网络和弹窗干扰截图。
    private var isDemo: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-demo")
        #else
        return false
        #endif
    }

    /// 更新弹窗的显示绑定：完全由 `AppUpdateCenter.shouldPrompt` 驱动。
    ///
    /// 强制更新「进不去」的关键：`set` 故意留空 —— 忽略任何来自 UIKit 层的关闭请求
    /// （系统手势、代码 dismiss），只要 `shouldPrompt` 仍为 true，sheet 就保持显示。
    /// 配合 `UpdateSheet` 内的 `.interactiveDismissDisabled(true)`，用户无法绕过。
    /// 非强制更新点「稍后」会调 `center.dismiss()` 置 `dismissed = true`，
    /// `shouldPrompt` 随之变 false，sheet 自然关闭 —— 无需 onDismiss 重弹（避免闪烁）。
    /// 广场预热（2026-12-06）：启动就在后台拉一次，不打开广场也有缓存。
    /// 2026-12-11：实际调度在 `SilentPrefetch`（这里只是冷启动那一次触发，5 分钟节流）。
    private func warmPlazaIfNeeded() {
        PlazaCacheStore.warmUp()
    }

    @MainActor
    private var updateBinding: Binding<Bool> {
        Binding(
            get: { self.update.shouldPrompt && !self.isDemo },
            set: { _ in /* 强制关不掉；非强制由 center.dismiss() 改变状态 */ }
        )
    }

    /// 正常入口：**门禁优先**（服务器最大权限）→ 冷启动校验占位 → 没登录去登录页 → 主 TabBar。
    ///
    /// 顺序不能反：门禁没过时连登录页都不能出（登录接口本身也是被 gate 管的资源）。
    /// 也不允许「本地有缓存就直接放行」—— 那条路一旦存在，等于门禁形同虚设。
    @ViewBuilder private var root: some View {
        // 字体全局生效的「刷新开关」（2026-12-13）：`FontStore` 是纯静态 enum，换字体不会让任何
        // View 失效；这里读一次 `FontCenter.version`，字体一变 → App 根视图重算 → MainTabView /
        // LoginView 及其下每一层 body 重新求值，`.ae(...)` 才会取到新字体。
        // 不读这一行 = 用户选完字体得杀进程重开才看得到（正是用户说的「弄不好」）。
        let _ = fontCenter.version
        if !gate.allowed {
            GateBlockerView()
                .transition(.opacity)
        } else if session.validating {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.token == nil {
            // 2.71：第三方登录 need_email 要 push 一个完整二级页，登录页需要有 NavigationStack。
            // 只包登录页，不动已登录的 MainTabView（它自己管栈）。
            // 2026-12-14：注册 / 忘记密码 / 绑定邮箱同样是「藏系统导航栏 + 自绘胶囊」的二级页，
            // 边缘右滑返回靠 `AEPopGestureRevive` 复活系统识别器 —— 宿主必须挂在这条 stack 内部。
            NavigationStack {
                LoginView()
.onAppear { AEPopGestureGate.install() }
            }
        } else {
            MainTabView()
                // 冷启动上飘：只在这里（已登录根视图）挂，进程启动飘一次
                .offset(y: appeared ? 0 : 24)
                .opacity(appeared ? 1 : 0)
                .onAppear {
                    withAnimation(.spring(response: 0.55, dampingFraction: 0.8).delay(0.05)) {
                        appeared = true
                    }
                }
        }
    }

    // MARK: - 全局轻提示

    /// 离线 / 被拒时的顶部轻提示。2.6 秒自动消失，不阻断操作。
    ///
    /// 为什么不用 alert：离线点「发送」是高频场景，弹模态框会打断用户往上翻记录。
    /// 而且网络层已经把写操作挡住了，这里只需要一句人话解释「为什么没发出去」。
    @ViewBuilder private var toastBar: some View {
        if let text = gate.toast {
            Text(text)
                .font(.ae(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.hex(0x1C2231).opacity(0.92), in: Capsule())
                .padding(.horizontal, 24)
                .padding(.top, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { gate.toast = nil }
                .task(id: text) {
                    // id 用绑定 text：连续两条提示会重启计时，不会第二条只闪一下
                    try? await Task.sleep(nanoseconds: 2_600_000_000)
                    gate.toast = nil
                }
        }
    }

    /// 维护层（2026-12-11 重做）：数据源统一到 `/v1/app/bootstrap` 的全量快照。
    ///
    /// 规则（用户原话：「服务器维修阶段」要专门搞一个）：
    /// - `maintenance == true` → 整页覆盖，吞掉所有触摸，底层完全不可交互；
    /// - 文案可滚（`MaintenanceOverlay` 里的 ScrollView），`maintenance_ends_at` 空则不显示该行；
    /// - 变回 false → 自动收起，不等用户点；
    /// - 用户点「我知道了」后**同一轮**维护不再反复弹（`maintenanceDismissed`），
    ///   恢复后再次进入维护会重新弹（`AppBootstrap.apply` 里清零这个标记）。
    @ViewBuilder
    private var bootstrapMaintenanceLayer: some View {
        if boot.maintenanceVisible {
            MaintenanceOverlay(info: MaintenanceCenter.Info(
                title: boot.maintenanceTitle.isEmpty ? "服务器正在维修" : boot.maintenanceTitle,
                body: boot.maintenanceText,
                eta: boot.maintenanceEndsAt,
                contact: ""
            )) {
                boot.dismissMaintenance()
            }
            .transition(.opacity)
            .zIndex(20)
        }
    }

    #if DEBUG
    /// 截图模式：`-demo chat|list|login|settings|creator`
    private var demoMode: String {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-demo") else { return "chat" }
        let next = i + 1 < args.count ? args[i + 1] : ""
        return ["chat", "list", "login", "settings", "creator"].contains(next) ? next : "chat"
    }

    @ViewBuilder
    private func demoRoot(mode: String) -> some View {
        switch mode {
        case "list":
            ChatListView(demo: true)
        case "login":
            NavigationStack { LoginView() }
        case "settings":
            // 2026-12-04：CI 截图用（`-demo settings`），让团队看到真实设置页
            NavigationStack { SettingsView() }
                .environmentObject(session)
        case "creator":
            // 人设创作者页（`-demo creator`）
            NavigationStack { PersonaCreateView() }
                .environmentObject(session)
        default:
            NavigationStack {
                ChatView(
                    persona: Persona(
                        id: "demo_persona", name: "季焚时",
                        tagline: "你回来啦", avatar: ""
                    ),
                    demo: true
                )
            }
        }
    }
    #endif

    var body: some Scene {
        WindowGroup {
            // 全局背景（2026-11-25）：垫在**所有**页面最底层，登录页 / 主界面 /
            // 商城 / 会员 / 广场 / 聊天全都透出同一张图。之前只在 MainTabView 里挂了一份，
            // 登录页和部分全屏页没有背景，用户切页会看到「背景没了」。
            // 这里只负责铺背景，不加任何底色；页面内一律用 glassCard 半透明材质。
            AppBackgroundHost {
                // 零尺寸占位：只借它挂 onAppear，不参与布局
                Color.clear.frame(width: 0, height: 0)
                    .onAppear {
                        // 2.70：把旧版名字/头像 UserDefaults 覆盖合并进本地 Persona（一次性）。
                        PersonaStore.migrateLegacyOverridesIfNeeded()
                        warmPlazaIfNeeded()
                        // 冷启动清一次音乐灵动岛的残留卡片：上个进程被杀时系统可能还挂着一条，
                        // 用户没在放歌却一直显示。**只清不建** —— 真正起卡片在 `MusicPlayer.startLiveActivity`。
                        if #available(iOS 16.2, *) {
                            Task { await MusicLiveActivity.endAll() }
                        }
                    }
                Group {
                    // 2026-12-07：iPad **不再**自动进后台。
                    // 用户明确指出这是安全问题：别人拿同一个 App 装到 iPad 上，
                    // 打开就是后台登录页 —— 不能因为设备是 iPad 就暴露后台入口。
                    // 后台入口改成「设置 → 关于 → 连点版本号 7 次」才出现，见 SettingsView。
                    #if DEBUG
                    // CI 截图专用：带 `-demo` 启动时直接渲染聊天页（样例数据、不发请求）。
                    // Release 编译后这段物理上不存在；NSLog 供 CI 断言。
                    // 不要把 if/else 链拆到 #if/#else 两侧，Swift 会报
                    // "expected '}' at end of brace statement"（2026-11-17 实际踩过）。
                    // `-demo` 后面可选跟一个屏幕名：chat（默认）/ list / login。
                    // CI 就是靠它连拍三张图；Release 里整段不存在。
                    if ProcessInfo.processInfo.arguments.contains("-demo") {
                        demoRoot(mode: demoMode)
                            .onAppear { NSLog("AEVIS_DEMO_ON \(demoMode)") }
                    } else {
                        root
                    }
                    #else
                    root
                    #endif
                }
                // 全局字幕浮层（2026-12-12 音乐模块 spec §10）：挂在根 ZStack 的内容层最上面，
                // 所有页面共用一份；音乐模块自己的页面靠 `MusicPlayer.musicScreenVisible` 自动隐藏。
                // 它自身 `allowsHitTesting(false)`，不会挡住任何点击。
                .overlay { MusicSubtitleOverlay() }
            }
            // 回跳落地：`aevis://pay?order=<单号>`（网页「回到 Aevis App」按钮发的）。
            // 挂在最外层而不是商城页里 —— 用户可能已经关掉支付弹窗、甚至停在别的 tab，
            // 回跳后仍然要能弹成功动效，所以由根视图统一接。
            .onOpenURL { url in
            _ = QQNativeLogin.shared.handle(url)
                // 「用其他应用打开 / 拷贝到 Aevis」递进来的本地文件（2026-12-13）。
                // 先落进 ImportInbox 排队，导入页自己被通知后来取（见 ImportDeepSeekView
                // `consumeInboxIfAny`）。当时不在导入页也不丢：文件留在队列里，下次进来自动接上。
                if url.isFileURL {
                    do {
                        let saved = try ImportInbox.accept(url)
                        NSLog("[ImportInbox] accepted \(saved.lastPathComponent)")
                    } catch {
                        NSLog("[ImportInbox] accept failed: \(error.localizedDescription)")
                    }
                    NotificationCenter.default.post(name: .aevisImportArrived, object: nil)
                    return
                }
                PayReturnCenter.shared.handle(url)
                // 第三方授权回跳：`aevis://login?src=qq|wx|sina|douyin&token=…`（或失败时的
                // `qq_error` / `social_error` / `msg`）。ASWebAuthenticationSession 拿到 token 后
                // App 可能还没做完交接，系统仍会把 deep link 投递到这里；
                // 所以这里必须兜底登录，并由 LoginReturnCenter 去重。
                LoginReturnCenter.shared.handle(url) { msg in
                    AppGate.shared.toast = msg
                }
                // 统一深链（2026-12-13）：`aevis://shop?tab=recharge` / `aevis://chat?persona=…` /
                // `aevis://activity` / `aevis://member` / `aevis://me` / `aevis://notice` /
                // `aevis://route?key=mail.exhausted` 全部交给 `DeepLinkRouter`。
                //
                // 顺序放在最后是刻意的：`aevis://pay` 与 `aevis://login` 仍归上面两个中心
                // （它们要查单 / 换 token），`DeepLinkRouter.handle` 对这两个页面直接返回 false。
                //
                // 这里**不要求主界面已就绪**：未登录 / 冷启动 / 还在后台时收到的链接会被挂起，
                // 等 `MainTabView` 上屏或登录成功后自动执行一次（用户原话：「它在后台就要弹出来，
                // 而不是点进再点进前台再弹出来」）。
                _ = DeepLinkRouter.shared.handle(url)
            }
            // 成功卡：**只有 owner == "root" 时根视图才弹**。
            // 商城 / 会员是 fullScreenCover，根视图在 present cover 期间再弹 sheet 会被
            // UIKit 拒绝（"already presenting"），那正是「付完切回来什么都没有」的原因；
            // 所以那两个页面自己弹，这里只负责其余页面（首页/聊天/设置/深链）。
            .sheet(item: payReturn.successFor("root")) { info in
                PayReturnSuccessSheet(
                    info: info,
                    onDone: { PayReturnCenter.shared.success = nil }
                )
            }
            .environmentObject(session)
            // 固定浅色（2026-12-12 暗色模式已掐掉）——挂在根视图上，全 App 一起定
            .modifier(ThemeModeModifier())
            // 全局轻提示（离线点了写操作之类）。挂在最外层，任何页面都能看到。
            .overlay(alignment: .top) { toastBar }
            .animation(.easeInOut(duration: 0.2), value: gate.toast)
            // 「正在确认到账」弹窗（2026-12-03：改成与强制更新同款的半屏 sheet）。
            // 用 `Color.clear` 子视图承载，避免和上面两个 `.sheet` 抢同一个 presenter；
            // 全屏页（商城/会员）会各自再挂一份，因为 cover 会盖住根视图这一层。
            .background(PayWaitingSheetHost(who: "root"))
            // 重要公告（2026-12-12）：**全屏**真磨砂（用户当日两次纠正后的口径：
            // 「必须得是全屏，不是像苹果那样子的弹窗」，且旧版整屏一片白）。
            // 放在维护层之前 —— 维护时维护页永远压在上面。
            .overlay { NoticeSheetHost() }
            // 2026-12-11 用户：维护页要真的生效，且只认一份数据（`/v1/app/bootstrap`）。
            // 之前这行是注释掉的（2026-12-06 为了避开「两个维护页」），现在旧的那套
            // `/v1/app/maintenance` 遮罩已下线，这里就是唯一的维护层。
            .overlay { bootstrapMaintenanceLayer }
            .animation(.easeInOut(duration: 0.2), value: boot.maintenanceVisible)
            .task {
                guard !isDemo else { return }        // CI 截图模式不发网络请求
                // 恢复直连的一次性迁移：老用户 apiLineId=bj / apiFailedLines 含 direct 时，
                // 重置到直连并清掉旧失败标记（只做一次，之后用户手动选择优先）。
                APIClient.migrateToDirectIfNeeded()
                // 2026-11-27：4-4（101）重新做主线，北京降为备用 —— 把还钉在 bj 的老用户
                // 迁回主线路（同样只做一次，之后用户手动选择优先）。
                APIClient.migrateToMainLineIfNeeded()
                // 2026-11-27：整表清空线路失败标记（老版本把 "direct" 钉死成失败，
                // 而那条地址是已停监听的 103:54319）→ 装完这版第一次启动就重新试主线。
                APIClient.resetLineFailuresOnce()
                // **全量配置轮询先起**（2026-12-11）：`/v1/app/bootstrap` 2 秒一次，
                // 冷启动先读磁盘快照顶上第一帧，再发请求。放在门禁之前 ——
                // 维护 / 更新这些强阻断信息越早拿到越好，而且这个接口本身不被门禁拦。
                // 静默预拉的回调必须先挂上（配置指纹一变就后台重拉内容缓存）。
                SilentPrefetch.install()
                AppBootstrap.shared.start()
                // **先过门禁**（2026-12-01）。没拿到 `allow == true` 就停在占位页，
                // 下面所有请求都不会发生 —— 因为主界面根本没渲染出来。
                // 门禁本身只依赖 bootstrap 线路，不吃 `/v1/app/config`，所以不会成环。
                await gate.bootstrap()
                guard gate.allowed else { return }
                // 主动消息「冷启动第一拉」（2026-12-14）：**必须在公告 / 更新 / 协议热更之前**发出去。
                // 下面这几条都是网络请求（`NoticeCenter.check` 还要拉正文），串在一起可能压掉好几秒；
                // `ProactiveCenter.start()` 在更下面，等它拉完用户的「未读红点 + 通知」早被拖后了。
                // 没 token 时 `poll()` 自己会空跑，登录成功那条 `onChange(session.token)` 会补一刀。
                Task { await ProactiveCenter.shared.poll() }
                // 重要公告（2026-12-12）：过了门禁才起 —— 公告层是根视图 overlay，
                // 门禁没放行时不能盖在 `GateBlockerView` 上面。
                // 先挂配置变化监听，再立刻查一次 `/v1/app/notice`（正文为空绝不弹）。
                NoticeCenter.shared.start()
                await NoticeCenter.shared.check(force: true)
                // 主动消息：前台每 60 秒拉一次 pending；进后台且开了「后台保持在线」时
                // 由下方 scenePhase 改成每 20 秒一次（静音保活期间定时器照常跑）。
                ProactiveCenter.shared.start()
                // 深链路由表（2026-12-13）：`GET /v1/app/routes`，免登录、失败不阻塞任何启动流程。
                // 单独起 Task 是为了不把后面的更新检查 / 协议热更串在这条请求后面。
                Task { await DeepLinkRouter.shared.refresh() }
                // 过了门禁才有必要做下面这些：bootstrap 里已经拉过 `/v1/app/config`
                // （线路 + features），这里只补更新检查与协议热更。
                await update.checkIfNeeded(force: true)
                // 协议内容热更新：本地硬缓存先显示，云端有新版本才覆盖（失败保留旧缓存）。
                await AgreementContentStore.shared.checkAndUpdateAll()
                // 网络路径监听（2026-12-01）：WiFi（电信）↔ 蜂窝（移动）切换会改变
                // 「哪条线路最快」，必须在换网那一刻主动重测，而不是等它慢到 3 秒。
                // `NetPathMonitor.start` 内部幂等，视图重建不会装出第二个 monitor。
                NetPathMonitor.start { type in
                    NSLog("[NetPath] 接口类型变化 -> \(NetPathMonitor.name(type))")
                    Task { await APIClient.reevaluateLines(reason: "网络变化") }
                }
            }
            // 登录成功（token 落盘）→ 静默补拉「我的上传 / 我的表情包」这两条带 token 的。
            // 不拦登录、不刷 UI；登出把 token 置 nil 时这里直接跳过。
            .onChange(of: session.token) { token in
                guard !isDemo, let token, !token.isEmpty else { return }
                SilentPrefetch.afterLogin()
                // 2026-12-14：登录成功立刻向服务端拉一次主动消息（冷启动时 ProactiveCenter.start
                // 可能因为还没 token 而空跑；这里补一刀，不用等 60 秒定时器）。
                Task { await ProactiveCenter.shared.poll() }
                // 登录成功 = 深链的「已就绪」条件补上最后一条：登录前收到的 `aevis://chat?persona=…`
                // / `aevis://shop` 在这里一次性放行（路由内部自己判 ready，不 ready 就继续挂着）。
                DeepLinkRouter.shared.flushPending()
                Task { await DeepLinkRouter.shared.refresh() }
            }
            // 回到前台（含从后台切回）也查一次。
            // 门禁：受 60s 节流 + 5 分钟定时器双重覆盖（服务器随时可以收回权限）；
            // 更新检查：受 30 分钟节流约束，避免频繁请求；
            // 线路重评：受 180s 节流（锁屏/下拉通知中心都会触发 .active，不节流会变轮询）。
            // 连接器中心里切换「主动感知」开关（2026-12-31，build 182）：开 → 立刻恢复前台轮询；关 → 停掉定时器与拉取。
            .onReceive(NotificationCenter.default.publisher(for: ProactiveCenter.enabledChanged)) { _ in
                if ProactiveCenter.isEnabled {
                    if Session.shared.token != nil { ProactiveCenter.shared.start(background: false) }
                } else {
                    ProactiveCenter.shared.stop()
                }
            }
            .onChange(of: scenePhase) { phase in
                guard !isDemo else { return }
                if phase == .active {
                    BackgroundKeepAlive.shared.stop()
                    ProactiveCenter.shared.start(background: false)
                    // 全量配置：回前台立刻拉一次，并重新起 2 秒轮询（维护期自动降到 1 秒）。
                    AppBootstrap.shared.start()
                    Task { await AppBootstrap.shared.refreshNow() }
                    // 静默预拉：回前台补一次内容缓存（`SilentPrefetch` 内部 5 分钟节流）。
                    SilentPrefetch.onForeground()
                    // 云同步：回前台补推一次「本地人设 + 聊天记录」（内部 60 秒节流），
                    // 否则用户在 QQ 里聊天时，机器人的上下文还停在上次发消息那一刻。
                    PersonaCloudSync.shared.onForeground(token: session.token)
                    // 重要公告：回前台复查一次（`NoticeCenter` 内部 6 秒最小间隔 + 已读去重）。
                    NoticeCenter.shared.start()
                    Task { await NoticeCenter.shared.check() }
                    // 深链：回前台补两件事 —— ① 路由表可能是服务端刚改的（内部 300 秒节流）；
                    // ② 后台/锁屏时收到的深链如果还没执行过，这里放行一次。
                    Task { await DeepLinkRouter.shared.refresh() }
                    DeepLinkRouter.shared.flushPending()
                    Task { await gate.refreshIfNeeded() }
                    Task { await update.checkIfNeeded() }
                    Task { await APIClient.reevaluateLinesIfStale(reason: "回前台") }
                    // 上次下单没走完的：回前台自己对一次账。
                    // 微信里付完款多半是被拦回 App / 直接杀进程，深链根本走不通，
                    // 这条才是真能兜住的路（2026-12-02）。
                    PayReturnCenter.shared.checkPendingIfNeeded()
                } else if phase == .background {
                    // 退后台**必须停**全量配置轮询：2 秒一次的 JSON 不能在后台跑（省电 / 省流量）。
                    AppBootstrap.shared.stop()
                    // 公告在后台没有任何意义：一并停掉配置变化监听。
                    NoticeCenter.shared.stop()
                    // BGTask 兜底：即使静音音频被系统杀掉，也能隔一段时间被唤醒一次。
                    BackgroundRefresh.schedule()
                    if BackgroundKeepAlive.isEnabled {
                        // 用户开了「后台保持在线」：循环播近静音音频保活 + 每 20 秒拉一次主动消息。
                        BackgroundKeepAlive.shared.start()
                        ProactiveCenter.shared.start(background: true)
                    } else {
                        ProactiveCenter.shared.stop()
                    }
                }
            }
            .sheet(isPresented: updateBinding) {
                UpdateSheet(center: update)
                    // 2026-12-13：弹窗内容改成内嵌 H5（`UpdateWebView`）。
                    // 原来固定 `.medium`（半屏 ~400pt）装不下「logo + 版本行 + 强更指引 + 说明 + 双按钮」。
                    // 0.62 屏高（iPhone 14 上约 520pt）刚好把内容包住，说明多了还能拖到 `.large`。
                    .presentationDetents([.fraction(0.62), .large])
                    .presentationDragIndicator(.hidden)
                    // 磨砂玻璃弹窗：让 sheet 背景透明，背后聊天界面才能透出模糊感。
                    // H5 的卡片背景是透明的，靠这层材质 + `backdrop-filter` 一起做玻璃。
                    // 强制更新仍由 binding 的空 set + interactiveDismissDisabled 双重保证关不掉。
                    .glassSheetBackground()
            }
        }
    }
}

// MARK: - 「回到 Aevis App」回跳落地

/// 网页结果页点「回到 Aevis App」→ `aevis://pay?order=<单号>`（2026-12-02）。
///
/// 之前 App 只在 Info.plist 注册了 scheme、代码里**没有任何接管**，
/// 所以那个按钮按下去毫无反应 —— 用户看到的「支付成功但回不到 App」就是这个。
/// 现在的行为：收到链接自己用免鉴权接口查一次单，已付就弹 `PaySuccessView`，
/// 不管用户当时停在哪个页面、有没有关掉支付弹窗。
@MainActor
final class PayReturnCenter: ObservableObject {
    static let shared = PayReturnCenter()

    /// 非 nil 时对应层弹成功卡（sheet item 驱动）
    @Published var success: PayReturnInfo?

    /// **等待态**开关（2026-12-02 用户：跳浏览器回来要有个等待，不能干瞪着主界面）。
    /// true → 根视图 / 商城 / 会员页顶一层轻量遮罩，转圈「正在确认到账…」。
    @Published private(set) var checking = false
    /// 20 秒还没查到到账时的提示文案；非 nil 就把弹窗切成「重新检测」。
    @Published private(set) var failed: String?
    /// 等待弹窗是否显示（驱动 `PayWaitingSheetHost` 的 `.sheet`）。
    ///
    /// 2026-12-03 用户：「刷后台之后就不弹知道吗？」——所以这个开关**不是**由
    /// 「有没有未完成订单」决定，而是由 `leftAppForPay` 决定。只是切后台看别的 App
    /// 再回来，根本不会进等待态（静默对账，不打断）。
    @Published private(set) var showWaiting = false
    /// 成功卡版本号。`PayReturnInfo` 不是 `Equatable`，SwiftUI 的 `onChange` 吃不了；
    /// 每确认到账一次 +1，全屏页观察它来"消费"这张卡（消费后把 `success` 置 nil）。
    @Published private(set) var successTick = 0

    /// 成功卡该由**哪一层**弹：`root` / `shop` / `member`。
    ///
    /// 为什么需要这个：ShopView / MemberView 是 `fullScreenCover`，
    /// 从根视图上弹 `.sheet` 时根 VC 已经在 present cover 了，UIKit 会拒绝第二次
    /// presentation —— 表现就是「付完切回来什么都没有」。所以发起支付的那一层
    /// 自己弹卡片，卡片才能出现在用户**当下停留的页面**上。
    @Published private(set) var owner = "root"

    /// 同一单号只处理一次：微信里连点两下按钮不该连弹两个成功页
    private var handled: Set<String> = []
    /// 正在轮询的单号。防止「回前台」和「深链」同时触发两套轮询，把接口打成双倍。
    private var pollingOrderID: String?
    /// 等待窗口代号。每开一个新窗口 +1，旧循环发现代号变了就**什么都不写**退出 ——
    /// 否则用户在浏览器里待了 3 分钟切回来，旧循环的 20 秒早过期，会立刻把界面
    /// 打成「还没确认到账」，把刚起的新窗口顶掉。
    private var waitGeneration = 0

    /// **是不是为了付款才离开 App 的**（2026-12-03）。
    ///
    /// 用户原话：「刷后台之后就不弹知道吗？」——只在 `UIApplication.open(收银台)`
    /// 之后置 true；只有它为 true 时，回前台才弹「正在确认到账」。
    /// 取消 / 确认到账 / 用户切后台看别的 App 回来（非支付离开）都不会弹。
    private var leftAppForPay = false

    /// 等待态总时长上限（用户要求 20 秒）。
    static let waitTimeout: TimeInterval = 20
    /// 轮询间隔：太密打服务端，太疏用户以为卡死了。
    static let pollInterval: TimeInterval = 2.5

    /// 记账用的 key：下单时记一笔未完成订单，回前台自动对账。
    /// 这条**不依赖 aevis:// 深链**——微信拦 scheme、用户直接杀进程回桌面都能兜住。
    private let pendingKey = "aevisPendingOrderID"

    /// 下单成功（拿到单号）时调用。`owner` 只在支付入口调用时传。
    ///
    /// `owner` **不持久化**：它表达的是「这次是哪个全屏页在管线里」，只在本次进程内
    /// 有意义。以前存到 UserDefaults，冷启动后 owner 还是上一次的 "shop"，
    /// 而那个 fullScreenCover 根本不存在 → 没有任何一层去弹卡片，界面就永远静默。
    func rememberPending(_ orderID: String, owner: String? = nil) {
        guard !orderID.isEmpty else { return }
        UserDefaults.standard.set(orderID, forKey: pendingKey)
        if let owner, !owner.isEmpty { self.owner = owner }
    }

    /// 当前记着的那笔未完成订单号（没有则 nil）。
    var pendingOrderID: String? {
        let v = UserDefaults.standard.string(forKey: pendingKey) ?? ""
        return v.isEmpty ? nil : v
    }

    /// 回前台 / 启动时补查上次那笔未完成订单。
    ///
    /// 2026-12-02：不再是一次性 `confirm`，而是进入**等待态**并轮询到 20 秒 ——
    /// 用户从浏览器切回来时，钱可能正好还在路上，一次查不到不代表没付。
    func checkPendingIfNeeded() {
        guard success == nil else { return }
        guard let oid = pendingOrderID else { return }
        // 2026-12-03 用户：「刷后台之后就不弹知道吗？」——
        // 只有「为了付款离开过 App」才弹等待弹窗；单纯切后台看别的 App 再回来，
        // 静默对一次账就行，查到就更新（成功卡），没查到也绝不打断。
        guard leftAppForPay else {
            guard pollingOrderID == nil else { return }
            NSLog("[PayReturn] 回前台静默对账 \(oid)")
            Task { _ = await confirmOnce(oid) }
            return
        }
        NSLog("[PayReturn] 支付返回，进等待态 \(oid)")
        // 20 秒窗口按「回到 App 的那一刻」重新起算：用户可能在收银台待了几分钟，
        // 旧窗口早过期了。新旧窗口靠 `waitGeneration` 区分，旧循环不写任何终态。
        beginWaiting(oid)
    }

    /// 点「立即支付 → 跳浏览器」**之前**调用：只记账 + 打标记，不弹窗、不轮询。
    ///
    /// 为什么不在跳转前就 `beginWaiting`：那一瞬间弹窗会跟着 App 一起被切到后台，
    /// 回来时系统可能已经把 sheet 收掉了，观感是"闪一下"。等真的回到前台
    /// （`scenePhase == .active` → `checkPendingIfNeeded`）再进等待态才稳。
    func armForBrowser(_ orderID: String, owner: String) {
        guard !orderID.isEmpty else { return }
        rememberPending(orderID, owner: owner)
        leftAppForPay = true
    }

    /// 回到前台 / 收到深链时进入等待态：弹窗 + 每 2.5s 查一次 → 最多 20s。
    func beginWaiting(_ orderID: String, owner: String? = nil) {
        guard !orderID.isEmpty else { return }
        rememberPending(orderID, owner: owner)
        failed = nil
        checking = true
        // 真的为了付款离开过 App（`beginWaiting` 只在点「立即支付 → 跳浏览器」后调用）
        leftAppForPay = true
        showWaiting = true
        waitGeneration &+= 1
        let generation = waitGeneration
        pollingOrderID = orderID
        Task { await waitForArrival(orderID, generation: generation) }
    }

    /// 等待态卡片上的「重新检测」。
    func retryCheck() {
        guard let oid = pendingOrderID else { return }
        beginWaiting(oid)
    }

    /// 弹窗上的「取消」（2026-12-03 硬要求，任何状态都必须能点）。
    ///
    /// 语义：**立刻**关弹窗 + 停止轮询，但**不清**待对账订单 —— 用户只是不想现在等，
    /// 不代表这笔钱没付。取消之后 `leftAppForPay` 也清掉，所以下次切后台再回来
    /// 不会再弹；只有他重新点「立即支付」跳一次浏览器才会重新进等待态。
    func cancelWaiting() {
        waitGeneration &+= 1          // 让正在跑的那一轮轮询立刻作废（它不会写任何终态）
        pollingOrderID = nil
        checking = false
        failed = nil
        showWaiting = false
        leftAppForPay = false
        NSLog("[PayReturn] 用户取消等待，订单仍记账：\(pendingOrderID ?? "-")")
    }

    /// 发起支付的页面退出时调用：那一层没了，成功卡改由根视图弹，避免卡片永远不出现。
    func demoteOwner(_ who: String) {
        guard owner == who else { return }
        owner = "root"
    }

    /// 给某一层用的成功卡绑定：只有 `owner` 匹配才非 nil。
    /// 这样根视图和全屏页不会抢同一个 sheet（抢的结果是两边都不弹或闪一下）。
    func successFor(_ who: String) -> Binding<PayReturnInfo?> {
        Binding(
            get: { self.owner == who ? self.success : nil },
            set: { newValue in if newValue == nil { self.success = nil } }
        )
    }

    /// 给某一层用的**等待弹窗**绑定：只有 `owner` 匹配才为 true。
    /// 与 `successFor` 同一个路由思路 —— 否则根视图和全屏页会同时 present，谁都不出来。
    /// 下滑关闭等同于「取消」：先把轮询停掉，再让系统收掉 sheet。
    func waitingBinding(for who: String) -> Binding<Bool> {
        Binding(
            get: { self.owner == who && self.showWaiting },
            set: { newValue in
                if !newValue && self.owner == who && self.showWaiting { self.cancelWaiting() }
            }
        )
    }

    private func clearPending(_ oid: String) {
        if UserDefaults.standard.string(forKey: pendingKey) == oid {
            UserDefaults.standard.removeObject(forKey: pendingKey)
        }
    }

    func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "aevis" else { return }
        let host = (url.host ?? "").lowercased()
        let isPay = host == "pay" || url.absoluteString.contains("pay?order=")
        guard isPay else { return }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let oid = comps?.queryItems?.first(where: { $0.name == "order" })?.value ?? ""
        guard !oid.isEmpty, !handled.contains(oid) else { return }
        handled.insert(oid)
        NSLog("[PayReturn] 收到回跳 order=\(oid)")
        // 深链和「回前台」是同一条路的两个入口：谁先到谁起轮询，
        // 另一个被 `pollingOrderID` 挡掉，不会起两套。
        if pollingOrderID == nil { beginWaiting(oid) }
    }

    /// 等 20 秒：每 2.5 秒查一次，查到就弹卡，到点没查到就给「重新检测」。
    ///
    /// 为什么轮询而不是只查一次：用户刚付完那几秒，服务端（易支付 / 微信）的回调
    /// 可能还没落账 —— 一次查空就把等待态撤掉，用户会以为「付了但没到账」。
    private func waitForArrival(_ oid: String, generation: Int) async {
        let deadline = Date().addingTimeInterval(Self.waitTimeout)
        while Date() < deadline {
            // 被更新的窗口取代了：本轮什么都不写，直接退
            if generation != waitGeneration { return }
            if await confirmOnce(oid) { return }
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: UInt64(Self.pollInterval * 1_000_000_000))
        }
        guard generation == waitGeneration else { return }
        if pollingOrderID == oid { pollingOrderID = nil }
        // 到点还没结果：撤掉转圈换成「重新检测」，不要一直转下去
        if success == nil {
            checking = false
            failed = "还没收到到账确认。若已完成付款，请点「重新检测」。"
            NSLog("[PayReturn] \(oid) \(Int(Self.waitTimeout)) 秒内未确认到账")
        }
    }

    /// 查一次单。已付 → 返回 true 并弹卡；未付 / 出错 → false（调用方决定继续等还是放弃）。
    private func confirmOnce(_ oid: String) async -> Bool {
        do {
            let st = try await APIClient.paylinkState(orderID: oid)
            guard st.paid else {
                NSLog("[PayReturn] \(oid) 仍未到账")
                return false
            }
            pollingOrderID = nil
            checking = false
            failed = nil
            showWaiting = false        // 先收等待弹窗，再弹成功卡（否则两层 sheet 打架）
            leftAppForPay = false
            success = PayReturnInfo(orderID: oid, state: st)
            successTick &+= 1
            clearPending(oid)
            return true
        } catch {
            NSLog("[PayReturn] 查单失败 \(error.localizedDescription)")
            return false
        }
    }

    /// 主动查一次（免鉴权，订单号即凭证）。保留旧入口，其它调用点不用改。
    func confirm(_ oid: String) async {
        _ = await confirmOnce(oid)
    }
}

// MARK: - QQ 授权回跳落地（aevis://login）

/// 服务端 `/v1/auth/qq/callback` 授权成功后 302 到
/// `aevis://login?src=qq&token=<token>&uid=<uid>`，失败时 302 到
/// `aevis://login?src=qq&qq_error=&msg=…`。
///
/// 之前只有 `PayReturnCenter` 接管 `aevis://pay`，login 深链完全没人接 ——
/// 用户从系统 Safari 授权完跳回 App 就停在原地，没有登录态。
/// 这里统一接管：`ASWebAuthenticationSession.completion` 与本类谁先拿到 token
/// 谁负责登录，另一个被 `handledTokens` 挡掉（不能 applyLogin 两次）。
@MainActor
final class LoginReturnCenter: ObservableObject {
    static let shared = LoginReturnCenter()

    /// 成功登录后 +1：WKWebView 授权页据此自动关闭自己。
    @Published private(set) var loginTick = 0

    /// 已处理过的凭证：completion / onOpenURL / WKWebView 拦截三入口去重。
    /// key 带类型前缀，token 与 code 即使字符串相同也不会互相挡掉。
    private var handledCredentials: Set<String> = []

    @discardableResult
    private func claim(_ kind: String, _ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        return handledCredentials.insert("\(kind):\(value)").inserted
    }

    /// 登记 Aevis token。返回 true 表示**本次调用方**负责执行 applyLogin。
    @discardableResult
    func claim(token: String) -> Bool { claim("token", token) }

    /// 第三方账号还没有邮箱时的中间态：token 先扣住，push 绑定页，
    /// 绑定成功后再 `finishEmailBind` 放行主界面。
    struct EmailBindIntent: Identifiable {
        let token: String
        let email: String
        let label: String
        /// 回跳 URL 里的 uid（聚合登录 always 带）；绑完邮箱后继续登录时透传，
        /// 免得再为「拿 uid」多打一次 `/v1/me`。空串 = 老入口（走 /v1/me 校验）。
        var uid: String = ""
        var id: String { token }
    }
    @Published var pendingEmailBind: EmailBindIntent?

    /// `showError` 由入口提供：QQ 走登录页 tip / 根视图 toast，绑定完成后的失败走全局 toast。
    /// `uid` 非空 → `Session.applyLogin` 跳过 `/v1/me`（2026-12-10 修「登录抽风 / 莫名登出」）。
    private func apply(token: String, email: String, label: String, uid: String = "",
                       showError: @escaping @MainActor (String) -> Void) {
        guard !token.isEmpty else { return }
        NSLog("[QQLogin] 准备 applyLogin tokenLen=\(token.count) email=\(email.isEmpty ? "<空>" : email) uid=\(uid.isEmpty ? "<空>" : uid)")
        loginTick &+= 1
        Task {
            let ok = await Session.shared.applyLogin(token: token, email: email, uid: uid)
            NSLog("[QQLogin] Session.applyLogin 返回 ok=\(ok)")
            if !ok {
                showError("\(label)登录失败：账号无效或已失效，请重试")
            }
        }
    }

    /// 绑定邮箱页提交成功：用刚绑定的真实邮箱继续登录。绑定前 token 不落盘、不进主界面。
    func finishEmailBind(email: String) {
        guard let intent = pendingEmailBind else { return }
        pendingEmailBind = nil
        apply(token: intent.token, email: email, label: intent.label, uid: intent.uid) { msg in
            AppGate.shared.toast = msg
        }
    }

    /// need_email=1 的 token 先验证再展示绑定页；无效 token 直接失败，不写登录态。
    /// `uid` 只做透传（存进 intent，绑完邮箱后交给 applyLogin 走快路径）。
    func stageEmailBind(token: String, email: String, label: String, uid: String = "",
                        showError: @escaping @MainActor (String) -> Void) async {
        guard await Session.shared.validateToken(token) else {
            showError("\(label)登录失败：账号无效或已失效，请重试")
            return
        }
        pendingEmailBind = EmailBindIntent(token: token, email: email, label: label, uid: uid)
    }

    /// 云服务扫码登录（src=gate）：gate + payload 换 Aevis token 后与 QQ / 微信同一条链路。
    ///
    /// - 换到 token 且 `need_email=false` → `apply`（uid 透传，跳过 `/v1/me`）；
    /// - `need_email=true` → `stageEmailBind`，绑完邮箱 `finishEmailBind` 放行主界面；
    /// - 换 token 失败如实报错，不写任何登录态。
    private func handleGateReturn(gate: String, payload: String, email: String,
                                  showError: @escaping @MainActor (String) -> Void) {
        guard claim("gate", gate + "|" + payload) else {
            NSLog("[GateLogin] gate 回调已处理过（completion 先到），跳过重复换 token")
            return
        }
        NSLog("[GateLogin] src=gate 回跳 gateLen=\(gate.count) payloadLen=\(payload.count)")
        Task {
            do {
                let r = try await APIClient.gateExchange(gate: gate, payload: payload)
                let label = APIClient.GateExchange.providerLabel(r.provider)
                NSLog("[GateLogin] exchange 成功 tokenLen=\(r.token.count) provider=\(r.provider) needEmail=\(r.needEmail) uid=\(r.uid.isEmpty ? "<空>" : r.uid)")
                if r.needEmail {
                    await stageEmailBind(token: r.token, email: email, label: label,
                                         uid: r.uid, showError: showError)
                } else {
                    apply(token: r.token, email: email, label: label,
                          uid: r.uid, showError: showError)
                }
            } catch {
                NSLog("[GateLogin] exchange 失败：\(error.localizedDescription)")
                showError("扫码登录失败：\(error.localizedDescription)")
            }
        }
    }

    /// 解析 login 回跳；成功走统一登录入口，失败回调给根视图的 toastBar。
    /// `email` 由登录页传入（保住硬缓存 scope）；根视图拿不到时留空，Session 从 /me 补。
    func handle(_ url: URL, email: String = "",
                onNeedBind: @escaping @MainActor (APIClient.QQNeedBind) -> Void = { _ in },
                showError: @escaping @MainActor (String) -> Void) {
        // 第三方账号**绑定**回跳（2026-12-10）：`aevis://bind?src=wx&ok=1`。
        // 它和 `aevis://login` 长得像，但**没有 token**，是「给已登录账号加挂一个平台」，
        // 绝不能进下面的 applyLogin 分支（否则会把当前账号踢成未登录/登错号）。
        // 命中就直接返回，解析/提示/刷新都由 IdentityBindCenter 负责。
        if IdentityBindCenter.shared.handle(url) {
            NSLog("[IdentityBind] 绑定回跳已交给 IdentityBindCenter，跳过登录解析")
            return
        }

        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = comps?.queryItems ?? []
        func value(_ name: String) -> String {
            items.first(where: { $0.name == name })?.value ?? ""
        }

        // 服务端 302 出去的是 `aevis://login?…`，但 werkzeug 的 redirect() 会规范成
        // **`aevis://login/?…`（login 后多一个斜杠）**。两种形态都得认：
        //   host == login          ← `aevis://login?…` 和 `aevis://login/?…` 都成立
        //   path == / 或 /login…   ← 万一把 login 当成 path 解析（`aevis:///login?…`）
        //   absoluteString 含 login? ← 兜底
        let scheme = (url.scheme ?? "").lowercased()
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()
        let lowered = url.absoluteString.lowercased()
        let isAppDeepLink = scheme == "aevis"
            && (host == "login"
                || path == "/login" || path.hasPrefix("/login")
                || lowered.contains("login?"))
        // WKWebView 在服务端回调落地前拦下 https 的 callback?code=…，
        // 交给这里的 code 分支换成 Aevis token（WebView 自己不能加载 aevis:// 302）。
        let isServerCallback = url.absoluteString.hasPrefix(APIClient.qqCallbackPrefix)

        NSLog("[QQLogin] handle 入口 url=\(url.absoluteString)")
        let queryKeys = items.map { $0.name }.joined(separator: ",")
        NSLog("[QQLogin] 解析 scheme=\(scheme) host=\(host) path=\(url.path) queryKeys=\(queryKeys) isAppDeepLink=\(isAppDeepLink) isServerCallback=\(isServerCallback)")

        guard isAppDeepLink || isServerCallback else {
            NSLog("[QQLogin] 非登录回跳，忽略")
            return
        }

        let token = value("token")
        // 来源：QQ 的 need_bind 走原来的邮箱+密码绑定页；其它平台（微博/抖音…）的
        // need_email=1 才走新的「绑定邮箱」二级页。
        let src = value("src").lowercased()
        let platformLabel: String = {
            switch src {
            case "sina", "weibo": return "微博"
            case "douyin", "tiktok": return "抖音"
            case "wx", "wechat": return "微信"
            case "qq": return "QQ"
            default: return "第三方"
            }
        }()
        let needsEmailBind = src != "qq" && value("need_email") == "1"
        /// 账号 id（聚合/QQ 回跳都带）：有它就不必再拿 token 打一次 `/v1/me` 才知道 uid。
        let uid = value("uid")
        // relay 模式服务端把 token 改名为 qq_token（aevis_auth.py 的 next 分支）
        let relayToken = value("qq_token")
        let code = value("code")
        let accessToken = value("access_token")
        let openid = value("openid")
        let state = value("state")
        let qqError = value("qq_error")
        /// 聚合登录（`aevis_social_login.py`）的失败字段：`aevis://login?src=wx&social_error=<code>&msg=<中文>`
        let socialError = value("social_error")
        let message = value("msg")

        NSLog("[QQLogin] 参数 tokenLen=\(token.count) relayLen=\(relayToken.count) codeLen=\(code.count) accessLen=\(accessToken.count) stateLen=\(state.count) uid=\(uid.isEmpty ? "<空>" : uid) qqError=\(qqError) socialError=\(socialError) msg=\(message.isEmpty ? "<空>" : message)")

        // 云服务扫码登录回跳（2027-01-01）：`aevis://login?src=gate&provider=<wechat|email|phone>&gate=<64hex>&payload=v1.…`
        // 回调里**没有 token** —— 凭证要拿去 `POST /v1/auth/gate/exchange` 换 Aevis token，
        // 换到之后走与 QQ / 微信完全同一条 applyLogin / 绑定邮箱链路。
        // completion（登录页 ASWebAuthenticationSession）与根视图 onOpenURL 谁先到谁登记，
        // 由 `claim("gate", …)` 去重，不会换两次 token。
        if src == "gate" {
            let gateCode = value("gate")
            let gatePayload = value("payload")
            if gateCode.isEmpty || gatePayload.isEmpty {
                // 服务端失败 302 可能只带 msg：把真实原因说给用户，不编「回调缺凭证」盖掉它
                if !message.isEmpty {
                    let key = "gate-msg|\(message)"
                    if claim("error", key) {
                        showError("扫码登录失败：\(message)")
                    }
                } else if claim("error", "gate-empty") {
                    showError("扫码登录回调缺少凭证，请重试")
                }
                return
            }
            handleGateReturn(gate: gateCode, payload: gatePayload, email: email,
                             showError: showError)
            return
        }

        if !qqError.isEmpty || !socialError.isEmpty || !message.isEmpty {
            // 同一条失败只提示一次，避免 completion / onOpenURL 弹两条。
            let key = "\(qqError)|\(socialError)|\(message)"
            if claim("error", key) {
                // detail 取第一个非空：msg（后端中文原话）优先，其次社交聚合错误码，最后 QQ 错误
                let detail = !message.isEmpty ? message : (!socialError.isEmpty ? socialError : qqError)
                showError("\(platformLabel)登录失败：\(detail.isEmpty ? "未知错误，请重试" : detail)")
            }
        }

        if !token.isEmpty {
            guard claim("token", token) else {
                NSLog("[QQLogin] token 已处理过（completion 先到），跳过重复登录")
                return
            }
            if needsEmailBind {
                Task { await stageEmailBind(token: token, email: email,
                                            label: platformLabel, uid: uid, showError: showError) }
            } else {
                apply(token: token, email: email, label: platformLabel, uid: uid, showError: showError)
            }
            return
        }
        if !relayToken.isEmpty {
            guard claim("token", relayToken) else {
                NSLog("[QQLogin] qq_token 已处理过，跳过")
                return
            }
            if needsEmailBind {
                Task { await stageEmailBind(token: relayToken, email: email,
                                            label: platformLabel, uid: uid, showError: showError) }
            } else {
                apply(token: relayToken, email: email, label: platformLabel, uid: uid, showError: showError)
            }
            return
        }
        if !code.isEmpty {
            // 用户说的「拿到东西不转换」：code 必须让服务端换成 Aevis token。
            guard claim("code", code) else { return }
            NSLog("[QQLogin] 收到 QQ code，走 /v1/auth/qq/exchange codeLen=\(code.count)")
            Task {
                do {
                    switch try await APIClient.qqLogin(code: code, state: state) {
                    case let .loggedIn(t):
                        NSLog("[QQLogin] exchange 成功 tokenLen=\(t.count)")
                        if needsEmailBind {
                            await stageEmailBind(token: t, email: email,
                                                 label: platformLabel, showError: showError)
                        } else {
                            apply(token: t, email: email, label: platformLabel, showError: showError)
                        }
                    case let .needBind(info):
                        NSLog("[QQLogin] exchange 返回 need_bind openidLen=\(info.openid.count)")
                        onNeedBind(info)
                    }
                } catch {
                    NSLog("[QQLogin] exchange 失败：\(error.localizedDescription)")
                    showError("QQ 登录失败：\(error.localizedDescription)")
                }
            }
            return
        }
        if !accessToken.isEmpty && !openid.isEmpty {
            // SDK / 手Q 免登场景：QQ access_token + openid → Aevis token。
            guard claim("access", accessToken) else { return }
            NSLog("[QQLogin] 收到 access_token+openid，走 /v1/auth/qqlogin")
            Task {
                do {
                    let t = try await APIClient.qqSDKLogin(accessToken: accessToken, openid: openid)
                    NSLog("[QQLogin] sdk 登录成功 tokenLen=\(t.count)")
                    apply(token: t, email: email, label: "QQ", showError: showError)
                } catch {
                    NSLog("[QQLogin] sdk 登录失败：\(error.localizedDescription)")
                    showError("QQ 登录失败：\(error.localizedDescription)")
                }
            }
            return
        }
        if qqError.isEmpty && message.isEmpty {
            NSLog("[QQLogin] 回跳里既无 token/code 也无错误文案 → 提示重试")
            showError("QQ 登录回调缺少 token / code，请重试")
        }
    }
}

/// 回跳成功页要展示的三段信息：数字 / 单位 / 副标题。
struct PayReturnInfo: Identifiable {
    let id = UUID()
    let orderID: String
    let state: APIClient.PaylinkState

    /// 额度包按 token 讲（和商城额度卡同一套换算），绝不冒充墨点。
    private var tokensWan: Int {
        Int((Double(state.points * 4500) / 10000.0).rounded())
    }

    var amount: Int {
        switch state.kind {
        case "uses":  return state.uses
        case "points": return state.points
        case "quota": return tokensWan
        default:      return state.days
        }
    }

    var unit: String {
        switch state.kind {
        case "uses":  return "次"
        case "points": return HotConfig.pointsName()
        case "quota": return "万 token 额度"
        default:      return "天会员"
        }
    }

    var subtitle: String {
        switch state.kind {
        case "uses":  return "DeepSeek 按次次数已到账"
        case "points": return "\(HotConfig.pointsName())余额已更新"
        case "quota": return "聊天额度已加满 · 不占每周额度"
        default:      return "会员已开通，每日赠送已生效"
        }
    }
}

// MARK: - 全局外观
/// 2026-12-12 起固定 `.light`（暗色模式整个掐掉）；历史上的三档口径见下面 2026-11-22 的记录。
///
/// 2026-11-22：原来 `preferredColorScheme` 只写在 `SettingsView` 自己身上，
/// 设置里切浅色/深色只有设置页变、别处不变，等于假开关。提到根视图（这里）才对全 App 生效：
/// 用 ViewModifier 而不是在 `App` 上挂 @AppStorage，保证切档位时这一层会重新求值。
///
/// 2026-12-12 用户拍板：**暗色模式整个掐掉**，全 App 只跑浅色
/// （原话「我们直接把暗色模式给它掐掉」）。
/// `themeMode` 这个 AppStorage 键保留不动（`Models/LocalStoreExt.swift` 的键清单和
/// 备份格式里有它，删了会破坏老备份兼容），但不再参与任何判定。
/// `Info.plist` 里另有 `UIUserInterfaceStyle = Light` 兜底，两层都设才算真掐干净。
private struct ThemeModeModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.preferredColorScheme(.light)
    }
}

// MARK: - 维护公告（2026-12-04）

/// `GET /v1/app/maintenance` → 全屏「服务器正在维修」遮罩。
///
/// 三条硬约束（都来自实际风险）：
/// 1. **请求失败 = 不显示**。网络抖一下就把所有人挡在维修页外面，比不修还糟；
/// 2. 字段缺失按空处理，**不编文案**（`title` 为空就用默认标题，`body/eta/contact` 空则不显示那一行）；
/// 3. 可以关掉，但留一个悬浮按钮能再打开 —— 用户不该被永久困住，也不能装作没这回事。
@MainActor
final class MaintenanceCenter: ObservableObject {
    static let shared = MaintenanceCenter()

    struct Info: Equatable {
        var title: String
        var body: String
        var eta: String
        var contact: String
    }

    @Published private(set) var info: Info?
    /// 用户手动关掉后为 true（只影响这一次启动，不持久化）
    @Published var dismissed = false

    private var loaded = false

    func loadIfNeeded() async {
        guard !loaded else { return }
        loaded = true
        // token: nil —— 这个接口是公开的，未登录也要能看到维修公告
        guard let json = try? await APIClient.request("/v1/app/maintenance", token: nil) else {
            info = nil                     // 失败绝不显示
            return
        }
        let d = (json["data"] as? [String: Any]) ?? json
        guard (d["enabled"] as? Bool) == true else {
            info = nil
            return
        }
        let title = ((d["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        info = Info(
            title: title.isEmpty ? "服务器正在维修" : title,
            body: (d["body"] as? String) ?? "",
            eta: (d["eta"] as? String) ?? "",
            contact: (d["contact"] as? String) ?? ""
        )
        dismissed = false
    }
}

/// 维护遮罩本体（全屏卡片）。视觉沿用 App 的毛玻璃体系，不引入新风格。
struct MaintenanceOverlay: View {
    let info: MaintenanceCenter.Info
    let onDismiss: () -> Void

    var body: some View {
        // 2026-12-04 用户：「像弹窗」——改成**纯全屏页面**：
        // 不透明底、铺满含安全区、底下任何内容都点不到；不再是居中悬浮卡片。
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 16) {
                AevisMascotMark(pose: .sleep, size: 56)
                    .iconPlate(side: 72, radius: 16, inset: 8)

                Text(info.title)
                    .font(.ae(size: 19, weight: .bold, design: .rounded))
                    .foregroundStyle(AE.textPrimary)
                    .multilineTextAlignment(.center)

                if !info.body.isEmpty {
                    ScrollView(showsIndicators: false) {
                        Text(info.body)
                            .font(.ae(size: 13.5))
                            .lineSpacing(6)
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                }
                if !info.eta.isEmpty {
                    Text("预计恢复：\(info.eta)")
                        .font(.ae(size: 12.5))
                        .foregroundStyle(AE.textPrimary)
                }
                if !info.contact.isEmpty {
                    Text(info.contact)
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
                }

                Button { onDismiss() } label: {
                    Text("我知道了")
                        .font(.ae(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(AE.accentDeep,
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground).ignoresSafeArea())
        }
        // 吃掉所有点击：底层界面在维修期间完全不可交互
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0), including: .all)
    }
}
