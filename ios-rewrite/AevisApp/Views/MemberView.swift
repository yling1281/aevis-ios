import SwiftUI
import UIKit

/// 会员独立页（2026-11-23 从 `ShopView` 迁出）：只承载「套餐」。
///
/// - 现价来自 `ShopProduct.priceCents`，一律 `specifier:"%.1f"`，
///   否则 14.9 会被 `%.0f` 吞成 "¥15"。**不显示划线原价**（用户明确不要）。
/// - **档位数量由服务端决定，不写死**。2026-11-25 起线上只保留一档（`p_x` ¥14.9 / 30 天），
///   `p_xl` / `p_xxl` / `p_xllll` 已 `active=0` 下架（行还在，随时可恢复）。所以：
///   2026-12-05 重做：**两列 `LazyVGrid`**（2×2），卡里只留档位/价格/天数/三条权益；
///   所有用到 `products.first` 的地方（`displayedBenefits`）都走可选绑定，空数组不会越界。
/// - **折扣已彻底移除**：后端 `member-discount` 已关（enabled=false），客户端不再有任何
///   「九折 / 原价 / 限时」字样，也不再弹窗；价格一律用接口返回的最终价。
///   强制更新逻辑（AppUpdate/UpdateSheet）完全不碰。
/// - `memberDays <= 0` 时顶部「当前方案」整块不渲染（不是显示「未开通」）。
/// - 支付流程自成一套（复用 `PayQRView` / `PaySuccessView`），与商城墨点支付互不干扰。
/// - 夜间配色收敛到 `AE` 会员语义色（`Color.adaptive`），浅色保持原值。
/// - **本页只收 `kind == "member"` 的商品**：`/v1/shop/products` 把会员档与按次包混在一个
///   数组里下发，不过滤会把「DeepSeek 按次 100/200 次」当成会员档摆出来（线上 bug）。
struct MemberView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    /// 同 `PlazaView` / `ShopView`：整页「从右往左」覆盖呈现时由外层注入关闭动作；
    /// 仍走 `fullScreenCover`（商城/设置里的入口）时退回系统 `dismiss()`。
    var onClose: (() -> Void)? = nil

    /// 是否**自绘顶栏**（‹ 返回 + 居中「AEVIS 会员」）。
    ///
    /// - `true`（默认）：整页覆盖 / `fullScreenCover` 呈现 —— 外面没有导航栏，必须自己画；
    /// - `false`：被 `NavigationStack` push 进来（设置 →「我的墨点」）——
    ///   顶栏交给系统导航栏，这样才有**系统原生**的右进左退转场 + 跟手的 interactive pop，
    ///   和工程里其它二级页完全一致；否则页内那颗 chevron 会和系统返回键叠成两个。
    ///
    /// 2026-12 修「我的墨点」转场的配套改动：push 时同时关掉本页的 `aeSwipeBack`
    /// （自绘的整屏右滑返回），否则两套手势会打架。
    var showsOwnHeader: Bool = true

    @State private var products: [APIClient.ShopProduct] = []
    @State private var memberDays: Int? = nil
    @State private var selectedProduct: APIClient.ShopProduct? = nil
    @State private var tip = ""
    /// 周额度状态：主页「用量提升」跳到这里时，页首要说明**为什么**跳过来（2026-12-03）。
    @State private var quota: APIClient.QuotaState? = nil

    /// 会员权益二级页（2026-11-25）
    @State private var showBenefits = false

    // 支付流程状态（与商城页各自持有一套）
    private enum PayChannel: String { case alipay, wxpay }
    private struct ActivePay {
        let order: APIClient.PayOrder
        let title: String
        /// 用户下单时选的渠道；聚合码下两边二维码一样，仅用于回落文案。
        let channel: String
        /// 实付金额（形如 "19.90"）：成功页跟网页一样显示 ¥。
        var priceYuan: String = ""

        /// 二维码弹层用哪个通道：服务端 `channel` 优先（真实通道），老服务端回落用户点的那个。
        var resolvedChannel: String {
            order.payChannel.isEmpty ? channel : order.payChannel
        }
    }
    @State private var showChannelPicker = false
    @State private var activePay: ActivePay? = nil
    @State private var showWeChatQR = false
    @State private var showSuccess = false
    @State private var successResult: APIClient.PayVerifyResult? = nil
    /// 2026-12-02：从浏览器回跳确认到的成功单（跳浏览器那条路径没有 `activePay`）
    @State private var returnInfo: PayReturnInfo? = nil
    /// 支付回跳中心：等待态 + 成功卡路由（owner == "member" 时由本页弹）
    @ObservedObject private var payReturn = PayReturnCenter.shared

    /// 会员权益（本地兜底文案）。后端 `/v1/shop/products` 已下发 `benefits[]`（4 条），
    /// 只有老服务端缺字段时才用这里，保证权益区不空白。
    ///
    /// 2026-11-25：**删掉「免费时长」**。后端 `benefits[]` 现在不含语音分钟这一项，
    /// 本地兜底若还留着，服务端字段缺失时会把已下线的权益又摆出来。
    /// 2026-11-27 会员权益口径（用户原话）：「会员是签到加每日赠送，每日签到加充值卡」
    /// → 权益只讲签到 / 每日赠送 / 充值卡 / 有效期，**不把聊天额度包塞进会员页**。
    private let benefitItems = [
        "每日签到，会员双倍奖励",
        "每日赠送墨点，每周一到账",
        "充值卡 · 墨点充值会员专享",
        "开通立得 300 墨点",
        "固定 30 天，到期不自动续费",
    ]

    /// 后端 `/v1/shop/products` 已下发 `benefits[]`（字符串数组），优先用服务端文案；
    /// 老服务端缺字段时回落本地占位，不让权益区空白。
    /// 注意 `products` 只含会员档（`load()` 里已按 kind 过滤），这里的 `products.first`
    /// 兜底不会拿到按次商品。
    private var displayedBenefits: [String] {
        let list = selectedProduct?.benefits.isEmpty == false
            ? selectedProduct?.benefits
            : products.first?.benefits
        return (list?.isEmpty == false) ? list! : benefitItems
    }

    /// 页首「用量」说明条：从主页「用量提升」跳进来时，用户得知道**为什么**到了会员页
    /// （2026-12-03：以前点了不知道跳哪，现在跳到会员页并且把周额度剩余讲清楚）。
    @ViewBuilder
    private var usageBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill")
                    .font(.ae(size: 11, weight: .semibold))
                    .foregroundStyle(AE.memberBadge)
                Text(quotaText)
                    .font(.ae(size: 12.5, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
            }
            Text("开通会员可提升每周额度；额度包可额外加满，不占周额度。")
                .font(.ae(size: 11))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AE.memberBadge.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }

    /// 没有数据时显示「—」，不写死 0%（与主页同一口径）。
    private var quotaText: String {
        guard let q = quota else { return "本周用量：—" }
        if q.leftPct <= 0 || !q.hasQuota { return "本周用量已用尽" }
        return "本周剩余额度 \(q.leftPct)%"
    }

    /// 本地日期（yyyy-MM-dd）；POSIX locale 只为固定格式，时区仍用本地。
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private var todayString: String { Self.dayFormatter.string(from: Date()) }

    /// 返回：外层注入了 `onClose`（整页覆盖呈现）就交给它，否则走系统模态 dismiss。
    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    /// 自绘顶栏（‹ 返回 + 居中标题 + 右侧 44pt 占位）。
    /// 只在整页覆盖 / `fullScreenCover` 时使用；push 场景由系统导航栏接管。
    private var header: some View {
        HStack {
            // 2026-12-12：返回按钮 44pt 命中区（原来只有 17pt 图标可点，容易点不中）。
            Button { close() } label: {
                Image(systemName: "chevron.left")
                    .font(.ae(size: 17, weight: .semibold))
                    .foregroundStyle(AE.accent)
                    .frame(width: 44, height: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer()
            Text("AEVIS 会员").font(.ae(size: 17, weight: .semibold)).foregroundStyle(AE.textPrimary)
            Spacer()
            // 右侧占位同宽 44：左右等宽标题才真的居中。
            Color.clear.frame(width: 44, height: 44)
            // 2026-12-04：折扣已在后端彻底关闭（member-discount → enabled:false, rate:1.0），
            // 这里不再有任何「九折 / 限时」入口，价格一律用接口返回的最终价。
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }

    var body: some View {
        VStack(spacing: 0) {
            // 自绘顶栏只在「整页覆盖」时出现；push 进来走系统导航栏（见 `showsOwnHeader`）
            if showsOwnHeader { header }

            usageBanner

            ZStack {
                memberTab
                    .clipped()   // 防档位卡 spring 越界留残影
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !tip.isEmpty {
                Text(tip)
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .padding(.bottom, 6)
                    .transition(.opacity)
            }
        }
        .background(AppBackground())
        // 贴底支付栏（2026-11-25）：开通按钮不跟着滚。
        .safeAreaInset(edge: .bottom, spacing: 0) { stickyPayBar }
        // 2026-12-12：整屏跟手右滑返回（位移在 safeAreaInset 之后 → 底部开通栏也一起走）。
        // 2026-12 修「我的墨点」：**push 进来时关掉** —— 系统 NavigationStack 自带跟手的
        // interactive pop，两套一起抢手势会互相打断（表现就是「滑一半弹回去」）。
        .aeSwipeBack(enabled: showsOwnHeader) { close() }
        .navigationTitle("AEVIS 会员")
        .navigationBarTitleDisplayMode(.inline)
        // 2026-12-12：与设置页同口径的磨砂顶栏；push 进来时（showsOwnHeader == false）
        // 系统导航栏才真的存在，这条才有意义，覆盖呈现时是空转。
        .toolbarBackground(.thinMaterial, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .task { await load() }
        .sheet(isPresented: $showBenefits) { benefitsSheet }
        .sheet(isPresented: $showChannelPicker) { channelPicker }
        .sheet(isPresented: $showWeChatQR) { weChatQRSheet }
        .sheet(isPresented: $showSuccess) { successSheet }
        // 回跳确认到账 → 复用本页已有的成功卡
        .onChange(of: payReturn.successTick) { _ in
            guard let info = payReturn.success, payReturn.owner == "member" else { return }
            returnInfo = info
            successResult = APIClient.PayVerifyResult(
                paid: true, amount: info.amount, unit: info.unit)
            payReturn.success = nil
            withAnimation { showSuccess = true }
            Task { await load() }
        }
        // 等待弹窗（会员页是 fullScreenCover，会盖住根视图那一层）
        .background(PayWaitingSheetHost(who: "member"))
        .onDisappear { payReturn.demoteOwner("member") }
    }

    /// 底部固定「立即开通」栏。现价用 `%.1f` 保住 .9 尾数，切档位时数字联动滚动。
    private var stickyPayBar: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.18)
            // 2026-11-27 用户：聚合支付，不再让用户选微信/支付宝，点了直接出二维码。
            payButton(enabled: selectedProduct != nil, action: { Task { await startPay(.wxpay) } }) {
                HStack(spacing: 0) {
                    if let p = selectedProduct {
                        Text("开通 AEVIS 会员 · \(p.days) 天 ¥")
                        AnimatedNumber(
                            value: Double(p.priceCents) / 100, specifier: "%.1f",
                            font: .system(size: 15, weight: .semibold), color: .white
                        )
                    } else {
                        Text("开通套餐")
                    }
                }
            }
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

    // MARK: - 会员权益二级页

    /// 权益列表（二级菜单）。文案来源：优先服务端 `benefits[]`，缺字段回落本地占位，
    /// 与 `displayedBenefits` 完全同一份数据 —— 入口上显示「N 项」也就不会和列表对不上。
    private var benefitsSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(displayedBenefits.enumerated()), id: \.offset) { idx, item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.ae(size: 14))
                                .foregroundStyle(AE.brandPurple)
                                .padding(.top, 1)
                            Text(item)
                                .font(.ae(size: 14))
                                .foregroundStyle(AE.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)

                        if idx < displayedBenefits.count - 1 {
                            Divider()
                                .opacity(0.35)
                                .padding(.leading, 40)
                        }
                    }
                }
                .glassCard(cornerRadius: AE.cardRadius, material: .regular, tintOpacity: 0.16)
                .padding(.horizontal, 18)
                .padding(.top, 8)

                Text("权益随套餐档位变化，具体以服务端实际到账为准。")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
            }
            .background(Color.clear)
            .navigationTitle("会员权益")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { showBenefits = false }
                        .font(.ae(size: 15, weight: .medium))
                        .foregroundStyle(AE.accent)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .glassSheetBackground()
    }

    // MARK: - 加载

    private func load() async {
        // 2.8：首帧同步读硬缓存，价格和档位来自服务端下发，客户端不写死 14.9/19.9。
        if let raw = APIClient.cachedJSON(.shopProducts) {
            let cached = APIClient.parseShopProducts(raw).filter { $0.kind == "member" }
            if !cached.isEmpty {
                await MainActor.run {
                    products = cached
                    if selectedProduct == nil { selectedProduct = cached.first }
                }
            }
        }
        if let raw = APIClient.cachedJSON(.memberState, scope: APIClient.cacheScope) {
            let d = (raw["data"] as? [String: Any]) ?? raw
            if let m = d["membership"] as? [String: Any],
               let n = (m["days_left"] as? NSNumber)?.intValue {
                await MainActor.run { memberDays = n }
            }
        }
        async let s = APIClient.shopProducts()
        async let days = APIClient.membershipDays(token: session.token ?? "")
        async let q: APIClient.QuotaState? = try? APIClient.quotaState(token: session.token)
        let prods = (try? await s) ?? []
        // ⚠️ `/v1/shop/products` 是**混合数组**：会员四档（kind="member"）+ 按次两档
        // （kind="uses"，ds_use_100 / ds_use_200）共用同一个接口，靠 `kind` 区分。
        // 会员页只认 member，否则「DeepSeek 按次 100 次 / 200 次」会作为档位卡摆进套餐列表，
        // 用户点了「开通」以为在买会员（线上已踩过：「你的按次给我干会员了」）。
        // `ShopView` 那侧对称地只取 kind=="uses"，两边各拿各的，互不污染。
        // 容错：`kind` 解析时缺键默认 "member"（见 APIClient.shopProducts），所以老服务端不受影响。
        let memberProds = prods.filter { $0.kind == "member" }
        let mDays = (try? await days)
        let qState = try? await q
        await MainActor.run {
            products = memberProds
            memberDays = mDays
            quota = qState
            // 选中项必须来自**过滤后**的数组。原来写的是 `prods.first`，
            // 一旦数组首元素是按次商品，就会选中一个根本不在列表里的档位，
            // 底部按钮会显示「开通 按次 用量 · 0 天 ¥2.0」并发出会员下单请求。
            // 这里同时覆盖两种情况：从未选过（nil）与选中的已不在列表里（脏值）。
            if !memberProds.contains(where: { $0.id == selectedProduct?.id }) {
                selectedProduct = memberProds.first
            }
        }
    }

    // MARK: - 套餐列表

    private var memberTab: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                // 会员定位说明。用量/额度详情在独立的「用量」页，这里不混着讲（2026-11-26 用户要求）
                Text("一个会员，解锁全部能力。30 天有效，到期不自动续费。")
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .padding(.horizontal, 2)
                    .padding(.bottom, 2)

                // R2.7：未开通（nil 或 <=0）时整块「当前方案」不渲染
                if let d = memberDays, d > 0 {
                    HStack(spacing: 12) {
                        AevisMascot(size: 52)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("当前方案").font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                            AnimatedNumber(value: d, font: .system(size: 19, weight: .bold, design: .rounded), suffix: " 天")
                                .foregroundStyle(AE.textPrimary)
                            Text("固定 30 天 · 每周一刷新额度")
                                .font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 15)
                    .padding(.vertical, 13)
                    .glassCard(cornerRadius: AE.cardRadius, material: .regular, tintOpacity: 0.18)
                    .shadow(color: AE.shadowColor, radius: 8, y: 3)
                }

                // 会员权益（2026-11-25 改二级菜单）：不再把 5~6 条平铺在套餐页里
                // —— 平铺占掉半屏，把档位列表挤到折叠线以下。现在只留一行入口，
                // 点进去是独立列表，逐条列出。
                Button { showBenefits = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.ae(size: 15))
                            .foregroundStyle(AE.brandPurple)
                        Text("会员权益")
                            .font(.ae(size: 13.5, weight: .medium))
                            .foregroundStyle(AE.textPrimary)
                        Text("\(displayedBenefits.count) 项")
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.ae(size: 12, weight: .semibold))
                            .foregroundStyle(AE.textSecondary.opacity(0.45))
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(cornerRadius: AE.cardRadius, material: .regular, tintOpacity: 0.14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Text("固定 30 天 · 权益立即生效 · 每周一刷新")
                    .font(.ae(size: 12, weight: .medium))
                    .foregroundStyle(AE.brandPurple)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 1)

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                    spacing: 12
                ) {
                    ForEach(Array(products.enumerated()), id: \.element.id) { pair in
                        memberCard(pair.element).staggerIn(min(pair.offset, 3))
                    }
                }
                if products.isEmpty {
                    Text("套餐加载中或暂不可用")
                        .font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity).padding(.top, 20)
                }

                // 选中项摘要：只说明「哪一档会员 / 多久 / 多少钱」，不展示用量倍数
                if let p = selectedProduct {
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.ae(size: 13))
                            .foregroundStyle(AE.memberAccent)
                        Text("AEVIS 会员 · \(p.days) 天")
                            .font(.ae(size: 13, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                        Spacer(minLength: 6)
                        AnimatedNumber(
                            value: Double(p.priceCents) / 100, specifier: "¥%.1f",
                            font: .system(size: 13.5, weight: .bold, design: .rounded),
                            color: AE.memberAccent
                        )
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .glassCard(cornerRadius: 14, material: .thin, tintOpacity: 0.12)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 2)
            .padding(.bottom, 20)
        }
    }

    /// 档位卡（2026-12-05 重做）：2×2 网格，卡里只留「档位 / 价格 / 天数 / 三条权益」。
    /// 不再显示划线原价（用户明确不要"原价"），价格一律用接口返回的最终价。
    private func memberCard(_ prod: APIClient.ShopProduct) -> some View {
        let on = selectedProduct?.id == prod.id
        let tier = prod.label.isEmpty ? (prod.title.isEmpty ? "\(prod.days)天" : prod.title) : prod.label
        let recommended = prod.id == "p_xl"

        return Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { selectedProduct = prod }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                // 档位 + 倍数
                HStack(alignment: .top, spacing: 6) {
                    Text(tier)
                        .font(.ae(size: 26, weight: .heavy, design: .rounded))
                        .foregroundStyle(on ? AE.memberAccent : AE.textPrimary)
                        .scaleEffect(on ? 1.04 : 1.0)
                        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: on)
                    Spacer(minLength: 0)
                    if recommended && !on {
                        Text("推荐")
                            .font(.ae(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(AE.memberBadge, in: Capsule())
                    } else if on {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.ae(size: 17))
                            .foregroundStyle(AE.memberAccent)
                    } else if prod.percent > 0 {
                        Text("\(prod.percent)%")
                            .font(.ae(size: 11, weight: .medium))
                            .foregroundStyle(AE.textSecondary)
                    }
                }

                // 价格 + 天数
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    AnimatedNumber(
                        value: Double(prod.priceCents) / 100, specifier: "¥%.1f",
                        font: .system(size: 24, weight: .heavy, design: .rounded),
                        color: on ? AE.memberAccent : AE.textPrimary
                    )
                    Text("\(prod.days) 天")
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                }
                .padding(.top, 6)

                // 三条权益
                VStack(alignment: .leading, spacing: 5) {
                    if prod.grantPoints > 0 {
                        benefitRow("bolt.fill", "立得 \(prod.grantPoints) 墨点")
                    }
                    if prod.weekTotal > 0 {
                        benefitRow("calendar", "本周额度 \(prod.weekTotal)")
                    }
                    if prod.freeMinutes > 0 {
                        let bonus = prod.signinBonus > 1 ? " · 签到 ×\(prod.signinBonus)" : ""
                        benefitRow("clock", "免费 \(prod.freeMinutes) 分钟\(bonus)")
                    }
                }
                .padding(.top, 10)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, minHeight: 168, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(on ? AE.memberCardTint.opacity(0.55) : AE.card.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(on ? AE.memberAccent : AE.cardStroke.opacity(0.5),
                            lineWidth: on ? 2 : 1)
            )
            .scaleEffect(on ? 1.02 : 1.0)
        }
        .buttonStyle(AevisPressStyle(scale: 0.97))
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: on)
    }

    private func benefitRow(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.ae(size: 10))
                .foregroundStyle(AE.memberAccent.opacity(0.85))
                .frame(width: 12)
            Text(text)
                .font(.ae(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
    }

    // MARK: - 通用按钮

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

    // MARK: - 支付（会员套餐）

    @MainActor
    private func startPay(_ channel: PayChannel) async {
        showChannelPicker = false
        guard let token = session.token, !token.isEmpty else { showTip("请先登录"); return }
        do {
            guard let prod = selectedProduct else { return }
            let order = try await APIClient.memberOrder(
                productID: prod.id, payType: channel.rawValue, token: token)
            guard !order.directOpenURL.isEmpty else { showTip("支付链接为空，请稍后重试"); return }
            // 2026-12-10 支付宝直跳：channel == "alipay" → 系统打开 H5 网关，支付宝 App 接管。
            // 不出二维码、不进 WebView（支付宝会拒绝渲染并提示「请在浏览器打开」）。
            if order.isAlipayDirect {
                APIClient.openDirectPayLink(order.directOpenURL,
                                            onOpened: {
                    payReturn.armForBrowser(order.orderID, owner: "member")
                },
                                            onFail: { msg in
                    showTip(msg)
                })
                return
            }
            // 2026-12-02 用户要求：点「立即支付」直接跳系统浏览器，在网页收银台里付款。
            // 2026-12-10 再收一遍：**任何渠道都不在 App 内出码**（聚合短链也一样）。
            let link = order.directOpenURL
            if link.lowercased().hasPrefix("http") {
                // 先记账 + 打「为付款离开」标记，再跳走；等待弹窗等真的切回来才弹。
                // owner="member" → 弹窗/成功卡都由本页负责（根视图被 cover 挡住）。
                APIClient.openDirectPayLink(link,
                                            onOpened: {
                    payReturn.armForBrowser(order.orderID, owner: "member")
                },
                                            onFail: { msg in
                    showTip(msg)
                })
                return
            }
            // 兜底：浏览器打不开才走收银台面板（不出码，只给「打开/复制链接」）
            payReturn.rememberPending(order.orderID, owner: "member")
            activePay = ActivePay(
                order: order,
                title: "开通 AEVIS 会员 · \(prod.days) 天",
                channel: channel.rawValue,
                priceYuan: String(format: "%.2f", Double(prod.priceCents) / 100)
            )
            showWeChatQR = true
        } catch {
            showTip("下单失败：\(error.localizedDescription)")
        }
    }

    private func verifyActivePay() async throws -> APIClient.PayVerifyResult {
        guard let active = activePay, let token = session.token else {
            throw APIError.decode("订单信息丢失，请重新下单")
        }
        switch active.order.kind {
        case .points:
            let r = try await APIClient.pointsOrderStatus(orderNo: active.order.orderID, token: token)
            return APIClient.PayVerifyResult(paid: r.paid, amount: r.points, unit: "墨点")
        case .member:
            let r = try await APIClient.memberOrderStatus(orderID: active.order.orderID, token: token)
            return APIClient.PayVerifyResult(paid: r.paid, amount: r.days, unit: "天会员")
        }
    }

    @MainActor
    private func onPaid(_ result: APIClient.PayVerifyResult) {
        showWeChatQR = false
        successResult = result
        showSuccess = true
    }

    // MARK: - 支付弹层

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
                            .background(AE.accentSoft, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.bottom, 2)

                // 官方品牌标识（绿底双气泡 / 蓝底「支」），与商城页共用同一个组件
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

    // 渠道行已收敛到 `Views/BrandMarks.swift` 的 `PayChannelRow`，这里不再本地实现。
    private var weChatQRSheet: some View {
        PayQRView(
            payment: activePay?.order.directOpenURL ?? "",
            title: "扫码支付 · " + (activePay?.title ?? ""),
            channel: activePay?.resolvedChannel ?? "wxpay",
            aggregated: activePay?.order.hasAggregateLink ?? false
        ) {
            try await verifyActivePay()
        } onPaid: { result in
            onPaid(result)
        }
        .environmentObject(session)
        .presentationDetents([.fraction(0.78)])
        .glassSheetBackground()
        // 支付半屏不许下滑关闭（PayQRView 内部也有一次，双保险）
        .interactiveDismissDisabled()
    }

    private var successSheet: some View {
        Group {
            if let r = successResult {
                PaySuccessView(
                    amount: r.amount,
                    unit: r.unit,
                    subtitle: "会员有效期已续期",
                    // 跳浏览器那条路径没有 `activePay`，单号/实付从回跳查单结果里取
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
