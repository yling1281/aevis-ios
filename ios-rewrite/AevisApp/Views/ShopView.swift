import SwiftUI
import UIKit

/// 商城页（2026-11-23 拆分后）：3 tab —— 墨点 / 重置卡 / 按次。
///
/// 会员套餐已整体迁到独立 `MemberView.swift`，由主页「会员」入口全屏拉起；
/// 本页只讲墨点（及重置卡/按次占位）。两页各自持有一套支付状态，复用 `PayQRView`/`PaySuccessView`，
/// 返回层级不串。用户可见文案统一用「套餐」（本页已无会员 tab）。
///
/// 布局要点：**全屏**，标题 + 余额 + SegmentedTabs 固定，内容区吃满剩余高度；
/// 滚动放在每个 tab 分支内部（安卓踩过「外层滚动 + 内容动画被撑出屏幕」的坑，
/// 这里绝不外层套 ScrollView）。内容切 tab 时按方向淡入横移（forward = target > prev）。
///
/// ⚠️ R2.9：墨点（points）与额度（quota）彻底分离 ——
/// 顶部「墨点余额」来自 `/v1/points`，重置卡 tab 的「本周剩余」来自 `/v1/quota/state`
/// 的 `leftPct`（只显示百分比）。两者互不顶替，取数失败都显示「—」，不回落写死数字。
struct ShopView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session
    /// 回前台立刻补查一次：用户付完切回来，最多等一个轮询间隔太钝。
    @Environment(\.scenePhase) private var scenePhase

    /// 同 `PlazaView`：主页/设置用「从右往左」整页覆盖呈现时由外层注入关闭动作；
    /// 仍走 `fullScreenCover`（商城里的二级入口）时退回系统 `dismiss()`，两种入口都不写死返回方式。
    var onClose: (() -> Void)? = nil

    /// 只为了「货币名 / 换算说明热更新 → 重绘」（`hotcfg.texts`）。
    @ObservedObject private var bootstrap = AppBootstrap.shared
    /// 货币名（默认「墨点」）：本页所有露出的单位名都用它。
    private var unit: String { HotConfig.pointsName() }

    /// 入口可指定初始 tab：主页「按次计费」直接落到第 3 个 tab（index 2）。
    private let initialTab: Int
    @State private var tab: Int
    @State private var prevTab: Int

    init(initialTab: Int = 0, onClose: (() -> Void)? = nil) {
        self.onClose = onClose
        // 2026-12-04 修：原来上限写成 2，`额度`(index 3) 会被夹成「按次」，
        // 于是「用量提升 → 额度」永远落在按次页，看起来像 tab 切换没生效。
        self.initialTab = min(max(initialTab, 0), 3)
        _tab = State(initialValue: self.initialTab)
        _prevTab = State(initialValue: self.initialTab)
    }
    @State private var balance: Int? = nil          // nil = 取不到，显示「—」不显示 0
    @State private var quota: APIClient.QuotaState? = nil // 本周剩余额度%，与墨点余额分开
    @State private var packages: [APIClient.PointPackage] = []
    @State private var selectedPackage: APIClient.PointPackage? = nil
    /// 后端 /v1/shop/products 的按次商品（kind=="uses"）
    @State private var useProducts: [APIClient.ShopProduct] = []
    @State private var selectedUse: APIClient.ShopProduct? = nil
    /// 聊天额度包（kind=="quota"）：一次性到账墨点，不续会员、不占周额度
    @State private var quotaProducts: [APIClient.ShopProduct] = []
    @State private var selectedQuota: APIClient.ShopProduct? = nil
    @State private var usesLeft: Int? = nil
    @State private var tip = ""

    // 支付流程状态（本页只处理墨点充值；会员支付在 MemberView 内自成一套）
    private enum PayChannel: String { case alipay, wxpay }
    private struct ActivePay {
        let order: APIClient.PayOrder
        let title: String
        /// 用户下单时选的渠道；聚合码下两边二维码一样，仅用于回落文案。
        let channel: String
        /// 额度包订单：到账是墨点（grant_points），不是会员天数
        var isQuota: Bool = false
        /// 实付金额（形如 "19.90"）：成功页要跟网页一样显示 ¥，不能拿「到账次数」冒充金额。
        var priceYuan: String = ""

        /// 二维码弹层要用哪个通道：服务端下发的 `channel` 优先（它才是真实通道），
        /// 老服务端没有才回落用户点的那个。决定「出码」还是「直跳支付宝」。
        var resolvedChannel: String {
            order.payChannel.isEmpty ? channel : order.payChannel
        }
    }
    @State private var showChannelPicker = false
    @State private var activePay: ActivePay? = nil
    /// 2026-12-14 20:03 用户新口径：支付页 = **全屏内置 H5 收银台**（玻璃，`PayCashierView`）。
    /// 原来那个半屏 SwiftUI 面板 `showWeChatQR` 已由它取代（`PayQRView.swift` 文件保留，但本页不再引用）。
    @State private var showPayCashier = false

    // 静默查单（2026-12-14 用户：「那现在查单的话就不用弹那个弹窗了」）
    //
    // 下单成功后不再弹半屏收银台面板（现在统一进全屏内置 H5 收银台 `showPayCashier`，
    // 查单由页面自己每 3 秒轮询 `/state` + 回前台补查）；没有离开 App 的路径时，
    // 本页仍保留顶部浮条（`PayWatchPill`）这套兜底：
    //   · 页面顶部一条轻量浮条，说明「正在确认到账…」；
    //   · 前台每 4 秒查一次、最多 75 次（≈5 分钟），`scenePhase == .active` 立刻补查；
    //   · 查到 → 走的还是原来 `payReturn.confirm` 那条成功卡路由（`successTick`）。
    // `payWatchSeq` 是 `.task(id:)` 的触发器：换一个值就取消旧轮询、起新的一轮。
    @State private var payWatchSeq = 0
    @State private var payWatching = false
    /// 浮条第二态文案（5 分钟没查到）；空串 = 等待态。
    @State private var payWatchNote = ""
    /// 四类入口里的「会员」：打开 MemberView（它自己一套商品与下单）
    @State private var showMember = false
    @State private var showSuccess = false
    @State private var successResult: APIClient.PayVerifyResult? = nil
    /// 2026-12-02：从浏览器回跳确认到的成功单。非 nil 时成功卡用它的单号/实付，
    /// 因为跳浏览器那条路径根本没有 `activePay`（下完单就 return 了）。
    @State private var returnInfo: PayReturnInfo? = nil
    /// 支付回跳中心：等待态 + 成功卡路由（owner == "shop" 时由本页弹）
    @ObservedObject private var payReturn = PayReturnCenter.shared

    /// 按次 tab 热更新开关：以后上线只改这个开关即可显示真内容，无需更新 App。
    @AppStorage("aevisPayPerUseEnabled") private var perUseEnabled = false

    private var forward: Bool { tab >= prevTab }

    /// tab 文案的本地兜底（「重置卡」按用户要求缩短成「重置」）。
    private static var fallbackTabLabels: [String] { [HotConfig.pointsName(), "重置", "按次", "额度"] }

    /// tab 文案：热更新优先（`hotcfg.shopUi.tabs[].label`），读不到 / 数量对不上回落本地四项。
    ///
    /// 序号本身是写死的业务路由（0 墨点 / 1 重置 / 2 按次 / 3 额度），后台只换文案不换顺序；
    /// 数量不一致就**整体**回落 —— 宁可文案没生效，也不能让「额度」点出「按次」的内容。
    private var tabLabels: [String] {
        let hot = HotConfig.shopUiTabs()
        return hot.count == Self.fallbackTabLabels.count ? hot : Self.fallbackTabLabels
    }

    /// 返回：外层注入了 `onClose`（整页覆盖呈现）就交给它，否则走系统模态 dismiss。
    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    var body: some View {
        // 2026-12-12：包一层 ZStack 只为了「会员」能同层覆盖（见下方 `if showMember`）。
        // 内层 VStack 保持原缩进，避免整块缩进产生无意义 diff。
        ZStack {
        VStack(spacing: 0) {
            // 顶部返回（2026-12-14：统一磨砂胶囊，标题「商城」进胶囊，居中标题一并去掉）
            HStack(spacing: 0) {
                AEBackPill(title: "商城") { close() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)

            // 静默查单浮条（2026-12-14）：就一行轻量胶囊 + 小转圈，落在安全区内、
            // 返回胶囊**下面**（不压返回键），也不占 presenter —— 只有用户点
            // 「看不到了？」才把全屏收银台重新拉起来（兜底）。
            if payWatching {
                PayWatchPill(note: payWatchNote) { showPayCashier = true }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            // 余额（数字滚动）—— 只出现在货币相关处，不冒充额度
            HStack(spacing: 6) {
                InkIcon(size: 14)
                Text("\(unit)余额")
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                if let b = balance {
                    AnimatedNumber(value: b, font: .system(size: 16, weight: .bold, design: .rounded), color: AE.accent)
                } else {
                    Text("—").font(.ae(size: 16, weight: .bold, design: .rounded)).foregroundStyle(AE.accent)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)

            // 2026-12-03 用户：「我要的还是以前那个」—— 2.30 的 2×2 四卡片入口**已回退**，
            // 恢复成原来的分段 tab。价格与下单逻辑一行没动。
            // 2026-12-11 用户：tab 名称也要能热更新 + 字变粗 + 文案变短（「重置卡」→「重置」）。
            SegmentedTabs(tabs: tabLabels, selected: Binding(
                get: { tab },
                set: { new in if new != tab { prevTab = tab; tab = new } }
            ), fontWeight: .semibold)
                .frame(height: 38)
                .padding(.horizontal, 18)
                .padding(.top, 12)

            ZStack {
                contentForTab(tab)
                    .id(tab)
                    .transition(.asymmetric(
                        insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)
                    ))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()   // 防档位卡 spring 越界留残影
            .animation(.easeInOut(duration: 0.18), value: tab)

            if !tip.isEmpty {
                Text(tip)
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .padding(.bottom, 6)
                    .transition(.opacity)
            }
        }
        // iPad 自适应：宽屏下商城内容封顶 900pt 居中，背景仍铺满整屏；
        // iPhone 宽度远小于 900，观感一字不变。
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(AppBackground())
        // 底部固定支付栏（2026-11-25）：按钮**不跟着滚**，永远贴底。
        // 用 safeAreaInset 而不是把按钮塞进 ScrollView —— 塞进去滚两屏就找不到了。
        .safeAreaInset(edge: .bottom, spacing: 0) { stickyPayBar.frame(maxWidth: 900) }
        // 2026-12-12 用户：「商城点击返回页做不了」+ 没手势。整屏跟手右滑返回，
        // 位移加在 `safeAreaInset` 之后 → 底部支付栏也一起跟着走，不是只有内容区动。
        // 2026-12-14：**保留** —— 商城是「同层 ZStack 整页覆盖」，不在 NavigationStack 里，
        // 系统 interactive pop 无从触发；push 页那套改由 `AEPopGestureRevive` 复活系统手势。
        .aeSwipeBack { close() }
        .task { await load() }
        .sheet(isPresented: $showChannelPicker) { channelPicker }
        // 2026-12-14 20:03：全屏内置 H5 收银台（玻璃），取代原来的半屏 SwiftUI 面板
        .fullScreenCover(isPresented: $showPayCashier) { payCashierCover }
        .sheet(isPresented: $showSuccess) { successSheet }
        // 回跳确认到账 → 复用本页已有的成功卡（不新开第二个 sheet，
        // 同一个视图上挂两个 `.sheet` 会互相顶掉，只弹得出来一个）。
        .onChange(of: payReturn.successTick) { _ in
            guard let info = payReturn.success, payReturn.owner == "shop" else { return }
            returnInfo = info
            successResult = APIClient.PayVerifyResult(
                paid: true, amount: info.amount, unit: info.unit)
            payReturn.success = nil      // 消费掉，避免根视图那一层也来抢
            withAnimation {
                // 已到账：静默查单浮条一起收起来（支付宝回前台那条路由 PayReturnCenter 认的）
                payWatching = false
                payWatchNote = ""
            }
            if showPayCashier {
                // 全屏收银台还开着（回前台时 PayReturnCenter 先认到了）：先收全屏，再弹成功卡，
                // 否则「收全屏 + 弹 sheet」同一帧打架，成功卡会被吞掉。
                showCashierThenSuccess()
            } else {
                withAnimation { showSuccess = true }
            }
            Task { await load() }
        }
        // 等待弹窗：商城是整页覆盖（会盖住根视图那一层），必须自己挂一份。
        // 用 `Color.clear` 承载，不和本页已有的 4 个 `.sheet` 抢 presenter。
        // 同一个 ShopView 实例再次被拉起时，`init` 里的 State 不会重跑 ——
        // 必须显式跟随 `initialTab`，否则第二次点「按次计费」还停在上一个 tab。
        .onChange(of: initialTab) { new in
            guard new != tab else { return }
            prevTab = tab
            tab = new
        }
        .background(PayWaitingSheetHost(who: "shop"))
        // 用户关掉商城时把 owner 交回根视图 —— 否则他在首页等，卡片永远不出现
        .onDisappear { payReturn.demoteOwner("shop") }
        // 静默查单循环：`payWatchSeq` 一变就取消旧的、起新的（幂等，重复点支付不会叠两套）。
        .task(id: payWatchSeq) {
            guard payWatchSeq > 0 else { return }
            await silentWatchLoop()
        }
        // 回前台立刻补查一次（浮条还在等的时候才有意义）
        .onChange(of: scenePhase) { phase in
            guard phase == .active, payWatching else { return }
            Task { _ = await silentCheckOnce() }
        }

        // 会员（2026-12-12 改）：以前是 `.fullScreenCover`（从下往上全屏弹出），
        // 用户说的「商城那些之前从下往上的那个」就是它。按项目口径
        // **进页面 = 从右往左、开面板 = 从下往上**（见 `MainTabView` 的转场说明），
        // 会员是更深一层的**页面**，所以改成同层 ZStack 覆盖 + 弹栈转场。
        // 注意：同层覆盖**不继承** present 出来的 environment，`session` 必须显式传。
        // 4 个 `.sheet` 与 `Color.clear` 等待弹窗**仍挂在上面的 VStack 链上**，没动挂载点
        // （同一个视图挂两个 sheet 会互相顶掉，别把它们搬到这里合并）。
        if showMember && AevisHosts.featureEnabled("member") {
            MemberView(onClose: { withAnimation(AEMotion.pageAnimation) { showMember = false } })
                .environmentObject(session)
                .transition(AEMotion.pagePopTransition)
                .zIndex(2)
        }
        }
        .animation(AEMotion.pageAnimation, value: showMember)
        .animation(.easeInOut(duration: 0.2), value: payWatching)
    }

    /// 贴底支付栏：按当前 tab 决定按钮文案与可用性；重置卡 tab 无支付，整条不出现。
    @ViewBuilder
    private var stickyPayBar: some View {
        if tab == 0 {
            payBarShell {
                // 2026-11-27 用户：聚合支付，不再让用户选微信/支付宝，点了直接出二维码。
                payButton(enabled: selectedPackage != nil, action: { Task { await startPay(.wxpay) } }) {
                    HStack(spacing: 0) {
                        Text("立即充值")
                        if let sel = selectedPackage {
                            Text(" ")
                            AnimatedNumber(
                                value: Double(sel.amountCents) / 100,
                                specifier: sel.amountCents % 100 == 0 ? "¥%.0f" : "¥%.2f",
                                font: .system(size: 15, weight: .semibold), color: .white
                            )
                        }
                    }
                }
            }
        } else if tab == 2 {
            payBarShell {
                payButton(enabled: selectedUse != nil, action: { Task { await startPay(.wxpay) } }) {
                    HStack(spacing: 0) {
                        Text("购买 \(selectedUse?.uses ?? 0) 次 · ¥")
                        AnimatedNumber(
                            value: Double(selectedUse?.priceCents ?? 0) / 100,
                            specifier: "%.2f",
                            font: .system(size: 15, weight: .semibold), color: .white
                        )
                    }
                }
            }
        } else if tab == 3 {
            payBarShell {
                payButton(enabled: selectedQuota != nil, action: { Task { await startPay(.wxpay) } }) {
                    HStack(spacing: 0) {
                        // 额度包不是墨点，按钮上别说「N 墨点」（2026-11-27 用户口径）
                        Text("购买额度 · ¥")
                        AnimatedNumber(
                            value: Double(selectedQuota?.priceCents ?? 0) / 100,
                            specifier: "%.2f",
                            font: .system(size: 15, weight: .semibold), color: .white
                        )
                    }
                }
            }
        }
    }

    /// 支付栏外壳：上方一条极淡分隔 + 底部渐隐，让滚动内容在按钮下"淡出"而不是硬切。
    private func payBarShell<L: View>(@ViewBuilder _ label: () -> L) -> some View {
        VStack(spacing: 0) {
            Divider().opacity(0.18)
            label()
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 8)
        }
        .background(
            LinearGradient(
                colors: [Color.clear, Color.paper.opacity(0.62)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    @ViewBuilder
    private func contentForTab(_ index: Int) -> some View {
        switch index {
        case 0: pointsTab
        case 1: resetCardTab
        case 2: perUseTab
        default: quotaTab
        }
    }

    // MARK: - 加载 / 刷新

    private func load() async {
        // 2.8：硬缓存先上屏（登录预热已落盘），网络回来再覆盖；失败也不会空页。
        await MainActor.run {
            if let raw = APIClient.cachedJSON(.pointPackages) {
                let cached = APIClient.parsePointPackages(raw)
                if !cached.isEmpty {
                    packages = cached
                    if selectedPackage == nil { selectedPackage = cached.first }
                }
            }
            if let raw = APIClient.cachedJSON(.pointsHome, scope: APIClient.cacheScope) {
                balance = APIClient.parsePointsHome(raw).points
            }
            if let raw = APIClient.cachedJSON(.quotaState, scope: APIClient.cacheScope) {
                quota = APIClient.parseQuotaState(raw)
            }
            if let raw = APIClient.cachedJSON(.shopProducts) {
                let cached = APIClient.parseShopProducts(raw).filter { $0.kind == "uses" }
                if !cached.isEmpty {
                    useProducts = cached
                    if selectedUse == nil { selectedUse = cached.first }
                }
                let cachedQuota = APIClient.parseShopProducts(raw).filter { $0.kind == "quota" }
                if !cachedQuota.isEmpty {
                    quotaProducts = cachedQuota
                    if selectedQuota == nil { selectedQuota = cachedQuota.first }
                }
            }
        }
        async let p = APIClient.pointPackages()
        async let b = APIClient.pointsBalance(token: session.token)
        async let q = APIClient.quotaState(token: session.token)
        async let sp = APIClient.shopProducts()
        let pkgs = (try? await p) ?? []
        let bal = (try? await b)         // 失败保持 nil → 显示「—」
        let qt = (try? await q)          // 失败保持 nil → 显示「—」
        let allProducts = (try? await sp) ?? []
        // 按次剩余次数：`dsUses` 依赖 token，拿不到 token 就不发请求（保持 nil → 显示「—」）。
        // 注意：不能写成 `async let ub = session.token.map { ... }` —— async let 的右值必须是
        // 返回 async 结果的表达式，Optional.map 的闭包是同步的，编译器会报错；
        // 且 Optional 解包 + async let 混用会在 `try? await ub` 处二次报错。故单独顺序取。
        var uses: Int? = nil
        if let t = session.token { uses = (try? await APIClient.dsUses(token: t))?.left }
        let useList = allProducts.filter { $0.kind == "uses" }
        let quotaList = allProducts.filter { $0.kind == "quota" }
        await MainActor.run {
            packages = pkgs
            balance = bal
            quota = qt
            useProducts = useList
            quotaProducts = quotaList
            usesLeft = uses
            if selectedPackage == nil { selectedPackage = pkgs.first }
            if selectedUse == nil { selectedUse = useList.first }
            if selectedQuota == nil { selectedQuota = quotaList.first }
        }
    }

    // MARK: - tab 0 墨点充值

    private var pointsTab: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        InkIcon(size: 15)
                        Text("当前\(unit)")
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                    }
                    if let b = balance {
                        AnimatedNumber(value: b, font: .system(size: 26, weight: .bold, design: .rounded))
                    } else {
                        Text("—").font(.ae(size: 26, weight: .bold, design: .rounded))
                    }
                    // 换算口径统一（2026-12-12）：`hotcfg.texts.pointsRateText` 优先，
                    // 没有才按 rate + 货币名现拼，不再各页各写一个比例。
                    Text(HotConfig.pointsRateText())
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                    // R2.5：到账数字随档位切换滚动（不是硬切 Text）
                    if let sel = selectedPackage {
                        HStack(spacing: 0) {
                            Text("充值后到账 ")
                            AnimatedNumber(
                                value: sel.points,
                                font: .system(size: 12, weight: .medium),
                                color: AE.brandPurple
                            )
                            Text(" \(unit)")
                        }
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.brandPurple)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .glassCard(cornerRadius: AE.cardRadius)

                Text("选择档位").font(.ae(size: 13, weight: .medium)).foregroundStyle(AE.textSecondary)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
                    ForEach(Array(packages.enumerated()), id: \.element.id) { pair in
                        packageCell(pair.element).staggerIn(min(pair.offset, 3))
                    }
                }

                if packages.isEmpty {
                    Text("档位加载中或暂不可用")
                        .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity).padding(.top, 20)
                }
            }
            .padding(18)
        }
    }

    private func packageCell(_ pkg: APIClient.PointPackage) -> some View {
        let on = selectedPackage?.code == pkg.code
        return Button { withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { selectedPackage = pkg } } label: {
            VStack(spacing: 5) {
                if !pkg.pointsText.isEmpty {
                    Text(pkg.pointsText)
                        .font(.ae(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(AE.textPrimary)
                }
                Text(pkg.name)
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary).lineLimit(1)
                Text("面价 \(pkg.listPriceYuan.isEmpty ? String(format: "¥%.2f", Double(pkg.listPriceCents) / 100) : pkg.listPriceYuan) · \(pkg.discountPercent)%")
                    .font(.ae(size: 10)).foregroundStyle(AE.textSecondary)
                AnimatedNumber(
                    value: Double(pkg.amountCents) / 100, specifier: "¥%.2f",
                    font: .system(size: 14, weight: .semibold), color: AE.accent
                )
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .glassCard(cornerRadius: 14,
                       tintOpacity: on ? 0.22 : 0.08,
                       strokeColor: on ? AE.brandPurple : AE.cardStroke,
                       strokeOpacity: on ? 0.9 : 0.18)
            .shadow(color: AE.shadowColor, radius: 10, y: 4)
        }
        .buttonStyle(AevisPressStyle(scale: 0.97))
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: on)
    }

    // MARK: - tab 1 重置卡

    private var resetCardTab: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(AE.brandPurple.opacity(0.16)).frame(width: 44, height: 44)
                        Image(systemName: "arrow.counterclockwise.circle.fill")
                            .font(.ae(size: 22)).foregroundStyle(AE.brandPurple)
                    }
                    Text("重置卡 · 单次重置")
                        .font(.ae(size: 17, weight: .bold)).foregroundStyle(AE.textPrimary)
                    Text("立即恢复本周全部用量。免费版每张限用一次。")
                        .font(.ae(size: 13)).foregroundStyle(AE.textSecondary)
                    Divider().opacity(0.4)
                    HStack {
                        Text("本周剩余").font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                        Spacer()
                        // R2.9：这里是额度百分比，来自 /v1/quota/state.leftPct；
                        // 绝不是墨点余额 balance。取不到显示「—」，不回落写死数字。
                        Text(quota.map { "\($0.leftPct)%" } ?? "—")
                            .font(.ae(size: 14, weight: .semibold)).foregroundStyle(AE.accent)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .glassCard(cornerRadius: AE.cardRadius)

                // 暂未开放：纯文字说明，不做成按钮（用户要求：没实现的不要能点的样子）
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .padding(.top, 1)
                    Text("重置卡暂未开放购买，开放后会直接出现在这里。")
                        .font(.ae(size: 12.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
            }
            .padding(18)
        }
    }

    // MARK: - tab 2 按次（后端下发商品 + 明面价 + 动态 token 上限）

    private var perUseTab: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                Text("DeepSeek 按次").font(.ae(size: 16, weight: .semibold)).foregroundStyle(AE.textPrimary)
                if let left = usesLeft {
                    Text("剩余 \(left) 次").font(.ae(size: 12)).foregroundStyle(AE.brandPurple)
                }
                Text("1 元 = 50 次 · 默认 100 次起卖 · 所有价格明面展示")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)

                ForEach(Array(useProducts.enumerated()), id: \.element.id) { pair in
                    let pack = pair.element
                    let on = selectedUse?.id == pack.id
                    Button { withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { selectedUse = pack } } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("¥\(String(format: "%.2f", Double(pack.priceCents) / 100))")
                                    .font(.ae(size: 19, weight: .bold, design: .rounded))
                                    .foregroundStyle(AE.accent)
                                Text("\(pack.uses) 次")
                                    .font(.ae(size: 14, weight: .semibold))
                                    .foregroundStyle(AE.textPrimary)
                                Spacer()
                                Text("面价 ¥\(String(format: "%.2f", Double(pack.listPriceCents > 0 ? pack.listPriceCents : pack.priceCents) / 100)) · \(pack.discountPercent)%")
                                    .font(.ae(size: 10.5)).foregroundStyle(AE.textSecondary)
                            }
                            ForEach(pack.benefits, id: \.self) { line in
                                Text(line).font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .glassCard(cornerRadius: 14,
                                   tintOpacity: on ? 0.20 : 0.08,
                                   strokeColor: on ? AE.brandPurple : AE.cardStroke,
                                   strokeOpacity: on ? 0.8 : 0.18)
                            .shadow(color: AE.shadowColor, radius: 10, y: 4)
                    }
                    .buttonStyle(AevisPressStyle(scale: 0.97))
                    .staggerIn(min(pair.offset, 3))
                }
                if useProducts.isEmpty {
                    Text("按次商品加载中或暂不可用").font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary).frame(maxWidth: .infinity).padding(.top, 20)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("token 限量说明").font(.ae(size: 12.5, weight: .medium)).foregroundStyle(AE.textPrimary)
                    let caps = selectedUse?.tokenCaps ?? [:]
                    let flash = (caps["deepseek-flash"]?["max_tokens"] as? NSNumber)?.intValue ?? 0
                    let chat = (caps["deepseek-chat"]?["max_tokens"] as? NSNumber)?.intValue ?? 0
                    Text(flash > 0 && chat > 0
                         ? "Flash 每轮最多 \(flash) token、Chat \(chat) token，超出不计费；全局硬顶 4096 token。"
                         : "按次仅 DeepSeek Flash / Chat 可用；具体 token 上限以服务端为准。")
                        .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.12)
            }
            .padding(18)
        }
    }

    // MARK: - tab 3 聊天额度（与会员彻底分开：买的是量，不是身份）

    private var quotaTab: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                Text("聊天额度").font(.ae(size: 16, weight: .semibold)).foregroundStyle(AE.textPrimary)
                // 2026-12-02 用户：「默认的用量额度是免费的，会员是会员，额度是额度」。
                // 额度包卖的是**聊天量**，不是墨点、不是会员身份，文案必须先把这层讲清楚。
                Text("每周的基础用量额度是免费的，用完了才需要在这里加量。")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("一次性到账 · 不随周一清零 · 不改变会员身份（会员是身份，额度是量）")
                    .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(Array(quotaProducts.enumerated()), id: \.element.id) { pair in
                    let pack = pair.element
                    let on = selectedQuota?.id == pack.id
                    Button {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.8)) { selectedQuota = pack }
                    } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(pack.label.isEmpty ? pack.title : pack.label)
                                    .font(.ae(size: 12, weight: .bold, design: .rounded))
                                    .foregroundStyle(AE.memberAccent)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(AE.memberAccent.opacity(0.12), in: Capsule())
                                Spacer()
                                AnimatedNumber(
                                    value: Double(pack.priceCents) / 100, specifier: "¥%.2f",
                                    font: .system(size: 20, weight: .bold, design: .rounded),
                                    color: AE.accent
                                )
                            }
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                // 2026-11-27 用户：「额度是百分比，按 token 来，和模型」。
                                // 不再展示「N 点」和「约 N 条」——条数随模型浮动太大，会误导。
                                // 单位统一成「万 token」，扣费仍按真实 token×模型单价。
                                AnimatedNumber(
                                    value: Double(pack.tokensTotal > 0
                                                  ? pack.tokensTotal
                                                  : pack.points * 4500) / 10000.0,
                                    specifier: "%.0f",
                                    font: .system(size: 26, weight: .bold, design: .rounded),
                                    color: AE.textPrimary
                                )
                                Text("万 token 额度").font(.ae(size: 13, weight: .medium))
                                    .foregroundStyle(AE.textSecondary)
                                Spacer()
                                Text("按模型折算")
                                    .font(.ae(size: 11, weight: .medium))
                                    .foregroundStyle(AE.memberAccent)
                            }
                            ForEach(pack.benefits, id: \.self) { line in
                                Text(line).font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(15)
                        .glassCard(cornerRadius: 16,
                                   tintOpacity: on ? 0.22 : 0.08,
                                   strokeColor: on ? AE.memberAccent : AE.cardStroke,
                                   strokeOpacity: on ? 0.75 : 0.18)
                        .shadow(color: AE.shadowColor, radius: on ? 12 : 8, y: 4)
                    }
                    .buttonStyle(AevisPressStyle(scale: 0.97))
                    .staggerIn(min(pair.offset, 3))
                }
                if quotaProducts.isEmpty {
                    Text("额度包加载中或暂不可用").font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary).frame(maxWidth: .infinity).padding(.top, 20)
                }

                Text("会员给的是身份与每日赠送，额度买的是聊天量。两者可叠加，互不替代；额度本身不用买也能用——每周免费那份就是白给的。")
                    .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.10)
            }
            .padding(18)
        }
    }

    // MARK: - 通用按钮

    /// 主操作按钮：内容由调用方给，数字可塞 `AnimatedNumber`。
    private func payButton<L: View>(
        enabled: Bool,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> L
    ) -> some View {
        Button(action: action) {
            label()
                .font(.ae(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 50)
                .background(enabled ? AE.accentDeep : AE.accentDeep.opacity(0.4), in: Capsule())
                .shadow(color: enabled ? AE.accentDeep.opacity(0.24) : .clear, radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func showTip(_ text: String) {
        withAnimation { tip = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run { withAnimation { tip = "" } }
        }
    }

    // MARK: - 四类入口（2026-12-03）

    /// 商城四类：会员 / 按次 / 墨点 / 额度。
    /// 分类依据仍是商品 `kind`：`member` / `uses` / `points`(充值档) / `quota`；
    /// 未知 kind 的商品仍走原来的「墨点」内容（后端给对照表后只需改这里的分派）。
    private enum ShopCategory: String, CaseIterable, Identifiable {
        case member, uses, points, quota
        var id: String { rawValue }

        var title: String {
            switch self {
            case .member: return "会员"
            case .uses:   return "按次"
            case .points: return HotConfig.pointsName()
            case .quota:  return "额度"
            }
        }
        var subtitle: String {
            switch self {
            case .member: return "月卡 / 档位"
            case .uses:   return "次数包"
            case .points: return "充值\(HotConfig.pointsName())"
            case .quota:  return "周额度 / 加油包"
            }
        }
        var symbol: String {
            switch self {
            case .member: return "crown.fill"
            case .uses:   return "repeat.circle.fill"
            case .points: return "circle.hexagongrid.fill"
            case .quota:  return "bolt.circle.fill"
            }
        }
    }

    private var categoryGrid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
            spacing: 10
        ) {
            ForEach(ShopCategory.allCases) { c in
                Button { openCategory(c) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: c.symbol)
                            .font(.ae(size: 16))
                            .foregroundStyle(AE.accent)
                            .frame(width: 34, height: 34)
                            .background(AE.accent.opacity(0.12), in: Circle())
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.title)
                                .font(.ae(size: 14, weight: .semibold))
                                .foregroundStyle(AE.textPrimary)
                            Text(c.subtitle)
                                .font(.ae(size: 10.5))
                                .foregroundStyle(AE.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 2026-12-12：原来是 `.background(AE.card, …)` —— `AE.card` 是**实色**
                    //（浅色纯白 / 深色 #1E2028），背景图在这四块上完全透不出来，
                    // 就是用户说的「商城是灰白砖、只有音乐是玻璃」。改成和音乐页同一套玻璃底座。
                    .glassSurface(cornerRadius: AE.cardRadius)
                    .overlay(
                        RoundedRectangle(cornerRadius: AE.cardRadius, style: .continuous)
                            .stroke(isActiveCategory(c) ? AE.accent.opacity(0.55) : .clear,
                                    lineWidth: 1.2)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func isActiveCategory(_ c: ShopCategory) -> Bool {
        switch c {
        case .member: return false
        case .uses:   return tab == 2
        case .points: return tab == 0
        case .quota:  return tab == 3
        }
    }

    private func openCategory(_ c: ShopCategory) {
        switch c {
        case .member:
            // 会员是**另一套商品与下单**（MemberView 自成一体），这里只负责打开它
            showMember = true
        case .uses:
            if tab != 2 { prevTab = tab; tab = 2 }
        case .points:
            if tab != 0 { prevTab = tab; tab = 0 }
        case .quota:
            if tab != 3 { prevTab = tab; tab = 3 }
        }
    }

    // MARK: - 支付：下单（仅墨点充值）

    @MainActor
    private func startPay(_ channel: PayChannel) async {
        showChannelPicker = false
        guard let token = session.token, !token.isEmpty else { showTip("请先登录"); return }
        do {
            let order: APIClient.PayOrder
            let title: String
            var isQuota = false
            var priceYuan = ""
            if tab == 2, let use = selectedUse {
                order = try await APIClient.memberOrder(productID: use.id, payType: channel.rawValue, token: token)
                title = "购买 \(use.uses) 次"
                priceYuan = String(format: "%.2f", Double(use.priceCents) / 100)
            } else if tab == 3, let q = selectedQuota {
                // 额度包走同一个下单接口（/v1/shop/order），kind=quota 由服务端识别
                order = try await APIClient.memberOrder(productID: q.id, payType: channel.rawValue, token: token)
                // 2026-12-02 用户纠正：额度包到账的是**聊天额度**，不是墨点。
                // 以前这里写「购买 N 墨点」，用户以为在充墨点，必须按 token 当量讲。
                let tokensTotal = q.tokensTotal > 0 ? q.tokensTotal : q.points * 4500
                let wan = Int((Double(tokensTotal) / 10000.0).rounded())
                title = "购买聊天额度 · \(wan) 万 token"
                isQuota = true
                priceYuan = String(format: "%.2f", Double(q.priceCents) / 100)
            } else if let pkg = selectedPackage {
                order = try await APIClient.pointsRecharge(
                    package: pkg.code, payType: channel.rawValue, token: token)
                title = "充值 \(pkg.points) \(unit)"
                priceYuan = pkg.amountYuan.isEmpty
                    ? String(format: "%.2f", Double(pkg.amountCents) / 100)
                    : pkg.amountYuan
            } else { return }
            guard !order.directOpenURL.isEmpty else { showTip("支付链接为空，请稍后重试"); return }
            // 2026-12-14 19:51 用户新口径（覆盖 12-10「所有渠道不在 App 内画码」）：
            // 「支付在 App 里面完成，就不跳转到浏览器了。微信的话就是截图扫码。」
            // 2026-12-14 20:03 用户再次改口径（覆盖 19:51 的纯 SwiftUI 面板）：
            // 「界面全屏、玻璃也要带上，二维码中间 / 从下往上；内置 H5 模板，拿接口对接服务器」。
            // 现在两个渠道走**同一个入口**：全屏内置 H5 收银台 `PayCashierView`。
            //   · 微信：H5 里选微信 → 拉 `/pay?type=wxpay` → 页内画码（从下往上滑出的玻璃抽屉），
            //     截图后到微信「扫一扫 → 相册」识别；不会跳浏览器。
            //   · 支付宝：H5 里选支付宝 → `/v1/shop/alipay/create` → 原生桥 `alipays://` 直接
            //     唤起支付宝 App；唤不起来才退回 App 内二维码。两种情况都不开 Safari。
            //   · 查单：H5 每 3 秒轮询 `/state`（回前台立刻补查），到账 postMessage 通知原生。
            // 通道以服务端 `order.payChannel` 为准（只用于给 H5 选默认渠道 / 文案）。
            activePay = ActivePay(order: order, title: title, channel: channel.rawValue,
                                  isQuota: isQuota, priceYuan: priceYuan)
            // 不弹「正在确认到账」等待弹窗：先撤掉可能残留的等待态，只记一笔未完成订单
            payReturn.cancelWaiting()
            payReturn.rememberPending(order.orderID, owner: "shop")
            showPayCashier = true
        } catch {
            showTip("下单失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 全屏 H5 收银台的回调

    /// H5 收到 `/state` 已付 → 关全屏 → 稍等转场收完 → 弹成功卡。
    /// 成功卡的金额/单位由 `PayCashierView` 用服务端 `/state` 换算好传进来。
    @MainActor
    private func cashierPaid(_ result: APIClient.PayVerifyResult) {
        successResult = result
        showCashierThenSuccess()
        Task { await load() }
        // 清掉未完成订单：等成功卡弹出来之后再让 PayReturnCenter 对一次账（它成功会清 pending，
        // 否则下次冷启动 `checkPendingIfNeeded` 会对着这笔已付的单再弹一张成功卡）。
        let oid = activePay?.order.orderID ?? ""
        if !oid.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                Task { @MainActor in await payReturn.confirm(oid) }
            }
        }
    }

    /// 先收全屏收银台，转场结束后再弹成功卡（同一个视图上 fullScreenCover + sheet 同帧会打架）。
    private func showCashierThenSuccess() {
        payWatching = false
        payWatchNote = ""
        if showPayCashier { showPayCashier = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            withAnimation { showSuccess = true }
        }
    }

    // MARK: - 静默查单（不开面板）

    /// 开始一轮静默查单：亮浮条 + 换 `payWatchSeq` 触发 `.task(id:)`。
    /// 必须在主线程调用（`openAlipayApp` 回调 / 按钮动作本来就在主线程）。
    @MainActor
    private func beginSilentWatch() {
        payWatchNote = ""
        withAnimation { payWatching = true }
        payWatchSeq &+= 1
    }

    /// 前台每 4 秒查一次、最多 75 次（≈5 分钟）；到账就收浮条并弹成功卡。
    /// 5 分钟还没查到：浮条改成「还没查到到账…」，3 秒后自己消失，**不弹任何 alert / sheet**。
    private func silentWatchLoop() async {
        for _ in 0..<75 {
            if Task.isCancelled { return }
            if await silentCheckOnce() { return }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if Task.isCancelled { return }
        }
        guard !Task.isCancelled else { return }
        await MainActor.run {
            withAnimation { payWatchNote = "还没查到到账，稍后在订单里看" }
        }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        guard !Task.isCancelled else { return }
        await MainActor.run {
            withAnimation {
                payWatching = false
                payWatchNote = ""
            }
        }
    }

    /// 查一次；已付就交给 `PayReturnCenter` 走既有成功卡路由。返回是否已到账。
    ///
    /// 为什么绕 `payReturn.confirm` 而不是直接 `onPaid`：`confirmOnce` 会**清掉未完成订单**，
    /// 否则下次冷启动 `checkPendingIfNeeded` 会对着这笔已付的单再弹一张成功卡。
    /// 极少数情况（免鉴权查单比 token 查单慢半步）它没认下来，才回落到本地结果。
    @discardableResult
    private func silentCheckOnce() async -> Bool {
        guard let oid = activePay?.order.orderID else { return false }
        do {
            let r = try await verifyActivePay()
            guard r.paid else { return false }
            let tickBefore = payReturn.successTick
            await payReturn.confirm(oid)
            // 给 SwiftUI 一次跑 `onChange(of: successTick)` 的机会，再判断要不要本地兜底
            try? await Task.sleep(nanoseconds: 120_000_000)
            await MainActor.run {
                if payReturn.successTick == tickBefore { onPaid(r) }
                withAnimation {
                    payWatching = false
                    payWatchNote = ""
                }
            }
            return true
        } catch {
            return false             // 网络抖动：本轮跳过，下一轮再试
        }
    }

    /// 查单：本页只有墨点订单。member 分支仅为 `PayOrder.Kind` 枚举穷尽保留，正常不可达。
    private func verifyActivePay() async throws -> APIClient.PayVerifyResult {
        guard let active = activePay, let token = session.token else {
            throw APIError.decode("订单信息丢失，请重新下单")
        }
        // 额度包：到账的是**额度**（不是墨点），单独一条查询路径。
        if active.isQuota {
            let r = try await APIClient.quotaOrderStatus(orderID: active.order.orderID, token: token)
            // 单位讲「万 token」：额度是按 token 算的，不能套墨点（2026-12-02 用户纠正）
            let pack = selectedQuota
            let tokensTotal = (pack?.tokensTotal ?? 0) > 0
                ? (pack?.tokensTotal ?? 0)
                : (pack?.points ?? 0) * 4500
            let wan = Int((Double(tokensTotal) / 10000.0).rounded())
            return APIClient.PayVerifyResult(paid: r.paid, amount: wan, unit: "万 token 额度")
        }
        switch active.order.kind {
        case .points:
            let r = try await APIClient.pointsOrderStatus(orderNo: active.order.orderID, token: token)
            return APIClient.PayVerifyResult(paid: r.paid, amount: r.points, unit: HotConfig.pointsName())
        case .member:
            if active.order.uses > 0 {
                let r = try await APIClient.usesOrderStatus(orderID: active.order.orderID, token: token)
                return APIClient.PayVerifyResult(paid: r.paid, amount: r.uses, unit: "次")
            }
            let r = try await APIClient.memberOrderStatus(orderID: active.order.orderID, token: token)
            return APIClient.PayVerifyResult(paid: r.paid, amount: r.days, unit: "天会员")
        }
    }

    @MainActor
    private func onPaid(_ result: APIClient.PayVerifyResult) {
        // 兼容旧入口（静默查单兜底 / 回跳成功）：全屏收银台若还开着，先收它再弹成功卡。
        if showPayCashier {
            successResult = result
            showCashierThenSuccess()
            return
        }
        successResult = result
        showSuccess = true
    }

    // MARK: - 支付：弹层

    private var channelPicker: some View {
        ZStack {
            GlassBackdrop()
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("选择支付方式")
                            .font(.ae(size: 19, weight: .bold, design: .rounded))
                            .foregroundStyle(AE.accent)
                        Text(activePay?.title ?? "到账后立即生效")
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Button { showChannelPicker = false } label: {
                        Image(systemName: "xmark")
                            .font(.ae(size: 12, weight: .bold))
                            .foregroundStyle(AE.textSecondary)
                            .frame(width: 28, height: 28)
                            // 2026-12-13：`AE.accentSoft` 实心小圆 → 玻璃圆钮（品牌色只做 tint）。
                            .glassSurface(in: Circle(), tint: AE.accent, fillOpacity: 0.16,
                                          glassTint: AE.accent, interactive: true)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.bottom, 2)

                // 官方品牌标识（绿底双气泡 / 蓝底「支」），不再用字母占位框
                PayChannelRow(brand: .alipay) { Task { await startPay(.alipay) } }

                PayChannelRow(brand: .wechat) { Task { await startPay(.wxpay) } }

                Text("付款完成后回到本页确认到账")
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 6)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 12)
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .glassSheetBackground()
        .onAppear { activePay = nil }
    }

    // 渠道行已收敛到 `Views/BrandMarks.swift` 的 `PayChannelRow`（商城与会员页共用同一套
    // 官方品牌标识），这里不再保留本地实现，避免两页样式越改越不一样。

    /// 全屏内置 H5 收银台（2026-12-14 20:03 用户口径：全屏 + 玻璃 + 内置 H5 模板）。
    /// 参数全部来自上一步的下单返回（`activePay`）与登录态；金额/查单以服务端 /state 为准。
    private var payCashierCover: some View {
        PayCashierView(
            orderID: activePay?.order.orderID ?? "",
            token: session.token ?? "",
            // 默认渠道：服务端真实通道是 alipay 就落支付宝，其余（wxpay / epay）落微信
            payType: activePay?.resolvedChannel == "alipay" ? "alipay" : "wxpay",
            channel: activePay?.resolvedChannel ?? "wxpay",
            amountYuan: activePay?.priceYuan ?? "",
            itemTitle: activePay?.title ?? "",
            userName: Self.cashierUserName(session.email),
            userEmail: session.email,
            // 出码失败 / 复制链接的兜底：下单返回的聚合短链（没有就是收银台地址）
            fallbackLink: activePay?.order.qrContent ?? "",
            onPaid: { result in cashierPaid(result) },
            onClose: { showPayCashier = false }
        )
    }

    /// 收银台「用户名」一行：登录态里只有邮箱，就取 @ 前面那段；空就交给 H5 显示「—」。
    static func cashierUserName(_ email: String) -> String {
        let e = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = e.firstIndex(of: "@"), at != e.startIndex else { return "" }
        return String(e[..<at])
    }

    private var successSheet: some View {
        Group {
            if let r = successResult {
                let isQuota = (r.unit == "万 token 额度")
                PaySuccessView(
                    amount: r.amount,
                    unit: r.unit,
                    subtitle: isQuota ? "聊天额度已加满 · 不占每周额度"
                        : (r.unit == "次" ? "DeepSeek 按次次数已到账" : "\(HotConfig.pointsName())余额已更新"),
                    // 跳浏览器那条路径没有 `activePay`（下完单就 return 了），
                    // 单号 / 实付都要从回跳查单的结果里取，否则成功卡上是空的。
                    orderNo: returnInfo?.orderID ?? activePay?.order.orderID ?? "",
                    priceYuan: returnInfo?.state.amountYuan ?? activePay?.priceYuan ?? "",
                    onDone: {
                        returnInfo = nil
                        showSuccess = false
                        Task { await load() }
                    }
                )
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.hidden)
        .glassSheetBackground()
    }
}
