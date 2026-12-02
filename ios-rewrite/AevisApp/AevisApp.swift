import SwiftUI

@main
struct AevisApp: App {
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
        if !gate.allowed {
            GateBlockerView()
                .transition(.opacity)
        } else if session.validating {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.token == nil {
            LoginView()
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
                .font(.system(size: 12.5, weight: .medium))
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

    #if DEBUG
    /// 截图模式：`-demo chat|list|login`
    private var demoMode: String {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-demo") else { return "chat" }
        let next = i + 1 < args.count ? args[i + 1] : ""
        return ["chat", "list", "login"].contains(next) ? next : "chat"
    }

    @ViewBuilder
    private func demoRoot(mode: String) -> some View {
        switch mode {
        case "list":
            ChatListView(demo: true)
        case "login":
            LoginView()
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
                Group {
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
            }
            // 回跳落地：`aevis://pay?order=<单号>`（网页「回到 Aevis App」按钮发的）。
            // 挂在最外层而不是商城页里 —— 用户可能已经关掉支付弹窗、甚至停在别的 tab，
            // 回跳后仍然要能弹成功动效，所以由根视图统一接。
            .onOpenURL { url in
                PayReturnCenter.shared.handle(url)
            }
            .sheet(item: $payReturn.success) { info in
                PaySuccessView(
                    amount: info.amount,
                    unit: info.unit,
                    subtitle: info.subtitle,
                    orderNo: info.orderID,
                    priceYuan: info.state.amountYuan,
                    onDone: { PayReturnCenter.shared.success = nil }
                )
                .presentationDetents([.medium])
                .presentationDragIndicator(.hidden)
                .glassSheetBackground()
            }
            .environmentObject(session)
            // 跟随设置页的「外观」三档（themeMode）——挂在根视图上，全 App 一起变
            .modifier(ThemeModeModifier())
            // 全局轻提示（离线点了写操作之类）。挂在最外层，任何页面都能看到。
            .overlay(alignment: .top) { toastBar }
            .animation(.easeInOut(duration: 0.2), value: gate.toast)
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
                // **先过门禁**（2026-12-01）。没拿到 `allow == true` 就停在占位页，
                // 下面所有请求都不会发生 —— 因为主界面根本没渲染出来。
                // 门禁本身只依赖 bootstrap 线路，不吃 `/v1/app/config`，所以不会成环。
                await gate.bootstrap()
                guard gate.allowed else { return }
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
            // 回到前台（含从后台切回）也查一次。
            // 门禁：受 60s 节流 + 5 分钟定时器双重覆盖（服务器随时可以收回权限）；
            // 更新检查：受 30 分钟节流约束，避免频繁请求；
            // 线路重评：受 180s 节流（锁屏/下拉通知中心都会触发 .active，不节流会变轮询）。
            .onChange(of: scenePhase) { phase in
                guard !isDemo else { return }
                if phase == .active {
                    Task { await gate.refreshIfNeeded() }
                    Task { await update.checkIfNeeded() }
                    Task { await APIClient.reevaluateLinesIfStale(reason: "回前台") }
                    // 上次下单没走完的：回前台自己对一次账。
                    // 微信里付完款多半是被拦回 App / 直接杀进程，深链根本走不通，
                    // 这条才是真能兜住的路（2026-12-02）。
                    PayReturnCenter.shared.checkPendingIfNeeded()
                }
            }
            .sheet(isPresented: updateBinding) {
                UpdateSheet(center: update)
                    // 半屏；强制更新不可拖拽关闭（UpdateSheet 内部还有 interactiveDismissDisabled）
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.hidden)
                    // 磨砂玻璃弹窗：让 sheet 背景透明，背后聊天界面才能透出模糊感。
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

    /// 非 nil 时根视图弹成功动效（sheet item 驱动）
    @Published var success: PayReturnInfo?

    /// 同一单号只处理一次：微信里连点两下按钮不该连弹两个成功页
    private var handled: Set<String> = []

    /// 记账用的 key：下单时记一笔未完成订单，回前台自动对账。
    /// 这条**不依赖 aevis:// 深链**——微信拦 scheme、用户直接杀进程回桌面都能兜住。
    private let pendingKey = "aevisPendingOrderID"

    /// 下单成功（拿到单号）时调用。
    func rememberPending(_ orderID: String) {
        guard !orderID.isEmpty else { return }
        UserDefaults.standard.set(orderID, forKey: pendingKey)
    }

    /// 回前台 / 启动时补查上次那笔未完成订单。
    func checkPendingIfNeeded() {
        guard success == nil else { return }
        guard let oid = UserDefaults.standard.string(forKey: pendingKey),
              !oid.isEmpty else { return }
        NSLog("[PayReturn] 回前台补查 \(oid)")
        Task { await confirm(oid) }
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
        Task { await confirm(oid) }
    }

    /// 主动查一次（免鉴权，订单号即凭证）。没到账就静默返回，不打扰用户。
    func confirm(_ oid: String) async {
        do {
            let st = try await APIClient.paylinkState(orderID: oid)
            guard st.paid else {
                NSLog("[PayReturn] \(oid) 仍未到账")
                return
            }
            success = PayReturnInfo(orderID: oid, state: st)
            clearPending(oid)
        } catch {
            NSLog("[PayReturn] 查单失败 \(error.localizedDescription)")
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
        case "points": return "墨点"
        case "quota": return "万 token 额度"
        default:      return "天会员"
        }
    }

    var subtitle: String {
        switch state.kind {
        case "uses":  return "DeepSeek 按次次数已到账"
        case "points": return "墨点余额已更新"
        case "quota": return "聊天额度已加满 · 不占每周额度"
        default:      return "会员已开通，每日赠送已生效"
        }
    }
}

// MARK: - 全局外观
/// 外观三档（`themeMode` 0 跟随系统 / 1 浅色 / 2 深色），与设置页共用同一个 AppStorage 键。
///
/// 2026-11-22：原来 `preferredColorScheme` 只写在 `SettingsView` 自己身上，
/// 设置里切浅色/深色只有设置页变、别处不变，等于假开关。提到根视图（这里）才对全 App 生效：
/// 用 ViewModifier 而不是在 `App` 上挂 @AppStorage，保证切档位时这一层会重新求值。
private struct ThemeModeModifier: ViewModifier {
    @AppStorage("themeMode") private var themeMode = 0

    func body(content: Content) -> some View {
        content.preferredColorScheme(
            themeMode == 1 ? .light : (themeMode == 2 ? .dark : nil)
        )
    }
}
