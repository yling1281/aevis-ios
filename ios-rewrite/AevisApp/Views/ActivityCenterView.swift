import SwiftUI
import UIKit

/// 活动中心（独立页，2026-12-13；2026-12-13 晚按用户截图重排成「大卡片」）。
///
/// 用户原话：「人家是专门做了一个东西叫活动……每个页面里面都可以单独开关，然后邀请好友是这个，
/// 然后活动规则，然后是这个」；参考截图的结构是「两张大卡片竖排」：
/// 上半渐变色块 + 线稿插画，下半毛玻璃区放标题 / 胶囊标签 / 副标 / chevron。
/// 我们照结构、**不照抄**配色与插画：插画换成工程自绘的狗头线稿（`Views/DogIcons.swift`），
/// 渐变只用 `enum AE` 里已有的墨靛与暖橙，卡片一律 `.glassSurface`。
///
/// 三条硬要求（别在别处另开一套）：
/// 1. **独立页** —— 不是塞进设置里的小卡片，主页宫格有且只有一个「活动」入口；
/// 2. **每个子页独立开关** —— 开关判定统一在 `ActivityFlags.enabled`（Core/DeepLinkRouter.swift），
///    这里只管「开就渲染、关就整块不渲染」（不留灰按钮、不留空位、不留分隔线）；
/// 3. **邀请码来自服务器**（一人一码、永不改变）—— 客户端绝不本地生成。
///
/// 数据全部来自 `GET /v1/growth/config` / `GET /v1/growth/promo` / `GET /v1/growth/activities`：
/// `activityBannerUrl` / `activityRules` 空串是完全正常的，一律「没有就换成本地兜底」，
/// 不报错、不白屏。
struct ActivityCenterView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    /// 由外层（`MainTabView` 的深链整页覆盖）注入关闭动作；主页 push 进来时为 nil → 走系统 dismiss。
    /// 与 `ShopView` / `MemberView` / `PlazaView` 同一个口径，两种入口共用一个页面。
    var onClose: (() -> Void)? = nil

    @State private var config: GrowthAPI.GrowthConfig? = nil
    @State private var activities: [GrowthAPI.GrowthActivity] = []
    @State private var loading: Bool = false
    /// 邀请奖励（「XX 墨点/人」胶囊）：来自 `/v1/growth/promo`，取不到就不写数字。
    @State private var rewardPerInvite: Int = 0

    /// 横幅/子页标题压在暗渐变上，两套模式底都是暗的，所以字固定用浅色（不是页面正文色）。
    private let bannerInk = Color.adaptive(dark: Color.hex(0xF5F2EC), light: Color.hex(0xFFFFFF))

    // MARK: - 开关

    /// 唯一读法：`ActivityFlags`（云端 growth/config → routes → features → 默认开）。
    private func on(_ item: ActivityFlags.Item) -> Bool {
        ActivityFlags.enabled(item, config: config)
    }

    /// 大卡片：邀请好友 / 宣传活动。
    private var anyHero: Bool { on(.invite) || on(.promo) }

    /// 小列表：我的邀请码 / 活动规则 / 更多活动。
    private var anyRow: Bool { on(.code) || on(.rules) || on(.more) }

    // MARK: - body

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    banner
                    if anyHero {
                        ForEach(heroes) { card in
                            heroCard(card)
                        }
                    }
                    if anyRow { entriesCard }
                    activitiesCard
                    footer
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
        }
        .background(Color.clear)
        // 2026-12-12：push 进来的二级页拿到的是不透明宿主底，根层那张照片透不上来，
        // 必须自己垫一份同一张全局背景（理由同 InviteView.swift 的同名注释）。
        .appBackground()
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .task { await load() }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 2) {
            Button { close() } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left")
                        .font(.ae(size: 17, weight: .semibold))
                    Text("活动")
                        .font(.ae(size: 16, weight: .semibold))
                }
                .foregroundStyle(AE.textPrimary)
                .frame(minWidth: 64, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Spacer(minLength: 0)

            Button { Task { await load() } } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.ae(size: 14, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
                    .frame(width: 44, height: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(loading)
            .accessibilityLabel("刷新")
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    /// 返回：外层（深链整页覆盖）注入了关闭动作就用它，否则走系统 dismiss（主页 push 的情况）。
    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    // MARK: - 大卡片（邀请好友 / 宣传活动）

    private struct HeroCard: Identifiable {
        let key: String
        let title: String
        let tag: String
        let subtitle: String
        let icon: DogIcon
        let colors: [Color]
        var id: String { key }
    }

    /// 顺序固定：邀请好友 → 宣传活动。关掉的那张**整块不渲染**（连间距都不占）。
    private var heroes: [HeroCard] {
        var rows: [HeroCard] = []
        if on(.invite) {
            rows.append(HeroCard(
                key: "activityInvite",
                title: "邀请好友",
                tag: inviteTag,
                subtitle: "好友注册时填你的推广码，双方都得墨点",
                icon: .invite,
                colors: [AE.accentLift, AE.accentDeep]))
        }
        if on(.promo) {
            rows.append(HeroCard(
                key: "activityPromo",
                title: "宣传活动",
                tag: promoTag,
                subtitle: "发布带 #话题 的使用图文或视频，粘贴链接提交，审核通过即得墨点",
                icon: .promo,
                colors: [AE.warm, Color.hex(0xE5803F)]))
        }
        return rows
    }

    /// 「XX 墨点/人」：数字只来自 `/v1/growth/promo`，取不到就写不带数字的口径。
    private var inviteTag: String {
        rewardPerInvite > 0 ? "\(rewardPerInvite) 墨点/人" : "邀请得墨点"
    }

    /// 「20-100 墨点」：优先用 `growth/config` 的奖励字段，拿不到就用区间兜底。
    private var promoTag: String {
        if let max = config?.maxRewardPoints, max > 0 { return "最高 \(max) 墨点" }
        return "20-100 墨点"
    }

    /// 一张大卡片：上半渐变 + 狗头线稿插画，下半毛玻璃信息区（标题 / 胶囊 / 副标 / chevron）。
    ///
    /// 为什么渐变块要单独 `.frame(height:)` 包一层：卡片底部信息区必须是**透出玻璃**的，
    /// 渐变只能盖住上半；整块再统一 `clipShape` 24 圆角 + `glassSurface`，视觉上才是「一块玻璃」。
    private func heroCard(_ card: HeroCard) -> some View {
        NavigationLink { destination(for: card.key) } label: {
            VStack(spacing: 0) {
                heroArt(card)
                    .frame(height: 124)
                heroInfo(card)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .glassSurface(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(card.title)
    }

    private func heroArt(_ card: HeroCard) -> some View {
        ZStack {
            LinearGradient(colors: card.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            HStack(alignment: .bottom) {
                // 狗头线稿 + 加号：插画用的是工程自绘矢量（`DogIconView`），不引外部图片。
                ZStack(alignment: .bottomTrailing) {
                    DogIconView(icon: card.icon, size: 62)
                        .padding(13)
                        .background(Color.white.opacity(0.94),
                                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    Image(systemName: "plus")
                        .font(.ae(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(AE.accentDeep, in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 2))
                        .offset(x: 7, y: 7)
                }
                Spacer(minLength: 0)
                // 右侧一只淡狗头，纯装饰（不吃点击、不抢标题）
                DogIconView(icon: .plaza, size: 58)
                    .opacity(0.22)
                    .padding(.trailing, 2)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 14)
        }
    }

    private func heroInfo(_ card: HeroCard) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Text(card.title)
                        .font(.ae(size: 16, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    Text(card.tag)
                        .font(.ae(size: 10.5, weight: .medium))
                        .foregroundStyle(AE.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(AE.accentSoft, in: Capsule())
                }
                Text(card.subtitle)
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.ae(size: 12, weight: .semibold))
                .foregroundStyle(AE.textSecondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 顶部横幅

    private var banner: some View {
        Color.clear
            .aspectRatio(16.0 / 7.0, contentMode: .fit)
            .overlay {
                ZStack(alignment: .bottomLeading) {
                    bannerBackdrop
                    bannerScrim
                    bannerCopy
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private var bannerBackdrop: some View {
        if let url = bannerImageURL {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    // `.empty`（首次加载中）也走渐变：异步图先给一块灰/白只会「闪一下」，
                    // 用户看到的应该是「本来就是这个底色」。
                    bannerFallback
                }
            }
        } else {
            bannerFallback
        }
    }

    /// 没有配图 / 图挂了 的兜底：品牌深墨渐变 + 标题。深浅两套都用同一个深底，字色才稳定。
    private var bannerFallback: some View {
        LinearGradient(
            colors: [AE.accentLift, AE.accentDeep],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// 右下角暗渐变：保证横幅上的白字在任意配图上都能读。
    private var bannerScrim: some View {
        LinearGradient(
            colors: [Color.black.opacity(0.0), Color.black.opacity(0.38)],
            startPoint: .center,
            endPoint: .bottom
        )
    }

    private var bannerCopy: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("活动中心")
                .font(.ae(size: 21, weight: .bold))
                .foregroundStyle(bannerInk)
            Text("邀请好友、赚墨点、看活动规则")
                .font(.ae(size: 11.5))
                .foregroundStyle(bannerInk.opacity(0.82))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    private var bannerImageURL: URL? {
        let raw = (config?.activityBannerUrl ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return URL(string: raw) }
        // 后台可能只配相对路径（/static/...），按当前线路拼（与 GrowthView.qrImageURL 同口径）。
        let base = APIClient.activeLine.base
        return base.isEmpty ? nil : URL(string: base + raw)
    }

    // MARK: - 子页入口

    private struct ActivityEntry: Identifiable {
        let key: String
        let title: String
        let subtitle: String
        let icon: String
        var id: String { key }
    }

    /// 顺序固定：我的邀请码 → 活动规则 → 更多活动（邀请好友/宣传活动已升为大卡片）。
    /// 关掉的那一项**整个不出现**：不渲染、不留分隔线。
    private var entries: [ActivityEntry] {
        var rows: [ActivityEntry] = []
        if on(.code) {
            rows.append(ActivityEntry(key: "activityCode", title: "我的邀请码",
                                      subtitle: "一个账号一个码，永不改变",
                                      icon: "qrcode"))
        }
        if on(.rules) {
            rows.append(ActivityEntry(key: "activityRules", title: "活动规则",
                                      subtitle: "奖励怎么算、什么时候到账",
                                      icon: "list.bullet.rectangle"))
        }
        if on(.more) {
            rows.append(ActivityEntry(key: "activityMore", title: "更多活动",
                                      subtitle: "查看全部进行中的活动",
                                      icon: "sparkles"))
        }
        return rows
    }

    private var entriesCard: some View {
        let rows = entries
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { pair in
                if pair.offset > 0 {
                    Rectangle()
                        .fill(AE.textSecondary.opacity(0.12))
                        .frame(height: 1)
                }
                entryLink(pair.element)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .glassSurface(cornerRadius: 18)
    }

    private func entryLink(_ entry: ActivityEntry) -> some View {
        NavigationLink {
            destination(for: entry.key)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: entry.icon)
                    .font(.ae(size: 14))
                    .foregroundStyle(AE.accent)
                    .frame(width: 26, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.ae(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                    Text(entry.subtitle)
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 12, weight: .semibold))
                    .foregroundStyle(AE.textSecondary)
            }
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func destination(for key: String) -> some View {
        switch key {
        case "activityInvite":
            InviteView()
        case "activityPromo":
            // 宣传投稿页（后端 `POST /v1/growth/submission` + `GET /v1/growth/submission/mine` 已上线）
            PromotionView()
        case "activityCode":
            InviteCodeView()
        case "activityRules":
            ActivityRulesView()
        default:
            ActivityMoreView()
        }
    }

    // MARK: - 进行中的活动

    private var activitiesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("进行中")
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
                // 「全部」只在 `more` 开着时出现（关掉就真的没有入口）。
                if on(.more) {
                    NavigationLink {
                        ActivityMoreView()
                    } label: {
                        HStack(spacing: 2) {
                            Text("全部")
                                .font(.ae(size: 12))
                            Image(systemName: "chevron.right")
                                .font(.ae(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(AE.textSecondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if loading && activities.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            } else if activities.isEmpty {
                Text("暂无进行中的活动")
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
            } else {
                ForEach(Array(activities.prefix(3))) { a in
                    activityRow(a)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassSurface(cornerRadius: 18)
    }

    private func activityRow(_ a: GrowthAPI.GrowthActivity) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(a.title.isEmpty ? "活动" : a.title)
                    .font(.ae(size: 13.5, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 4)
                if a.rewardPoints > 0 {
                    Text("+\(a.rewardPoints) 墨点")
                        .font(.ae(size: 10.5, weight: .semibold))
                        .foregroundStyle(AE.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AE.accentSoft, in: Capsule())
                }
            }
            if !a.summary.isEmpty {
                Text(a.summary)
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(2)
            }
            if let url = activityURL(a) {
                Button { open(url) } label: {
                    Text("查看详情")
                        .font(.ae(size: 11.5, weight: .medium))
                        .foregroundStyle(AE.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassSurface(cornerRadius: 12, tint: AE.accent,
                      fillOpacity: 0.10, darkFillOpacity: 0.14, glassTint: AE.accent)
    }

    private var footer: some View {
        Text("活动奖励以服务端记录为准")
            .font(.ae(size: 10.5))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 2)
    }

    // MARK: - 数据 / 打开链接

    @MainActor
    private func load() async {
        loading = true
        let cfg = await GrowthAPI.config(force: true)
        let list = await GrowthAPI.activities()
        config = cfg
        activities = presentable(list)
        loading = false
        // 「XX 墨点/人」胶囊的数字来自 `/v1/growth/promo`（未登录时不请求，标签就写「邀请得墨点」）。
        if let token = session.token, !token.isEmpty,
           let promo = await GrowthAPI.promo(token: token) {
            rewardPerInvite = promo.rewardPerInvite
        }
        // 路由表可能是这次冷启动后才下发的（活动页开关要用它），顺手补一次。
        await DeepLinkRouter.shared.refresh()
    }

    /// 后端只返回有效期内的活动；万一 endAt 明显过期了也别硬塞进「进行中」。
    private func presentable(_ list: [GrowthAPI.GrowthActivity]) -> [GrowthAPI.GrowthActivity] {
        list.filter { a in
            guard !a.endAt.isEmpty else { return true }
            // endAt 是 "YYYY-MM-DD" / ISO 串，只比日期部分，避免时区把当天判成过期。
            let day = String(a.endAt.prefix(10))
            guard day.count == 10 else { return true }
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyy-MM-dd"
            guard let end = fmt.date(from: day) else { return true }
            return end >= Calendar.current.startOfDay(for: Date())
        }
    }

    private func activityURL(_ a: GrowthAPI.GrowthActivity) -> URL? {
        let raw = a.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return URL(string: raw) }
        let base = APIClient.activeLine.base
        return base.isEmpty ? nil : URL(string: base + raw)
    }

    private func open(_ url: URL) {
        guard UIApplication.shared.canOpenURL(url) else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }
}

/// 全部活动（活动中心 → 「更多活动」）。
///
/// 只做一件事：把 `GET /v1/growth/activities` 的**全部**条目列出来，有 `url` 的点一下跳浏览器，
/// 没有的就只是文字（不给假按钮）。
struct ActivityMoreView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var activities: [GrowthAPI.GrowthActivity] = []
    @State private var loading: Bool = false
    @State private var loaded: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    if loading && !loaded {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.top, 60)
                    } else if activities.isEmpty {
                        Text("暂无进行中的活动")
                            .font(.ae(size: 13))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 80)
                    } else {
                        ForEach(activities) { a in
                            row(a)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
        }
        .background(Color.clear)
        .appBackground()
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .task { await load() }
    }

    private var topBar: some View {
        HStack(spacing: 2) {
            Button { dismiss() } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left")
                        .font(.ae(size: 17, weight: .semibold))
                    Text("全部活动")
                        .font(.ae(size: 16, weight: .semibold))
                }
                .foregroundStyle(AE.textPrimary)
                .frame(minWidth: 64, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Spacer(minLength: 0)

            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    @ViewBuilder
    private func row(_ a: GrowthAPI.GrowthActivity) -> some View {
        if let url = activityURL(a) {
            Button { open(url) } label: {
                card(a, tappable: true)
            }
            .buttonStyle(.plain)
        } else {
            card(a, tappable: false)
        }
    }

    private func card(_ a: GrowthAPI.GrowthActivity, tappable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(a.title.isEmpty ? "活动" : a.title)
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 4)
                if a.rewardPoints > 0 {
                    Text("+\(a.rewardPoints) 墨点")
                        .font(.ae(size: 10.5, weight: .semibold))
                        .foregroundStyle(AE.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AE.accentSoft, in: Capsule())
                }
                if tappable {
                    Image(systemName: "chevron.right")
                        .font(.ae(size: 11, weight: .semibold))
                        .foregroundStyle(AE.textSecondary)
                }
            }
            if !a.summary.isEmpty {
                Text(a.summary)
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !a.endAt.isEmpty {
                Text("截止 \(String(a.endAt.prefix(10)))")
                    .font(.ae(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassSurface(cornerRadius: 16)
        .contentShape(Rectangle())
    }

    private func activityURL(_ a: GrowthAPI.GrowthActivity) -> URL? {
        let raw = a.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return URL(string: raw) }
        let base = APIClient.activeLine.base
        return base.isEmpty ? nil : URL(string: base + raw)
    }

    private func open(_ url: URL) {
        guard UIApplication.shared.canOpenURL(url) else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    @MainActor
    private func load() async {
        loading = true
        activities = await GrowthAPI.activities()
        loading = false
        loaded = true
    }
}
