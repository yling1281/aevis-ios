import SwiftUI

/// 广场（2026-12-11 重做）：人设 + 表情包**合并成一个入口**，进去顶部胶囊切 tab。
///
/// 参考用户给的设计稿：
/// - 顶栏 `‹ 广场` + 右上角动作（人设=创建，表情包=上传入口说明）
/// - 胶囊分段：人设 / 表情包（音色暂时没有后端接口，先不做）
/// - 搜索框：placeholder 随 tab 变（人设搜名称/关键词，表情包搜上传人/分组/标签）
/// - 二级胶囊：人设 热门 / 最新 / 我的上传；表情包 最新 / 热门 / 我的分享
/// - 人设 = 双列大图卡（图 + 底部渐变 + 名字/@作者 + 下载数爪印角标 + 图下描述）
/// - 表情包 = 三列小卡（方形封面 + 标题 + 「N 张 · @作者」+ 动图角标）
/// 点卡片进详情（`PlazaDetailViews.swift`）：人设详情 / 表情包详情。
///
/// 数据仍走原来两条公开接口（`/v1/psquare/list`、`/v1/emoji/list`），**游客也能逛**；
/// 「我的上传 / 我的分享」才需要登录（X-Account），切到该 tab 时才请求，不拖慢首屏。
struct PlazaView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    /// 2.8：从主页右滑进入全屏二级菜单时由外层注入关闭动作；
    /// 独立 sheet 展示时走系统 dismiss。两种入口都不写死返回方式。
    var onClose: (() -> Void)? = nil

    private let tabs = ["人设", "表情包"]
    @State private var tab: Int
    /// 切 tab 的方向（true = 往后翻，从右进），转场方向跟手势一致。
    @State private var forward = true

    @State private var personas: [APIClient.SquarePersona] = []
    @State private var packs: [APIClient.EmojiPack] = []
    @State private var loading = true
    @State private var failed = false
    @State private var imported: Set<String> = []
    @State private var downloadedPacks: Set<String> = PlazaView.loadDownloadedPacks()
    @State private var showCreate = false
    /// 硬缓存：连不上服务器时为 true，页面顶部提示，但列表照常显示本地缓存
    @State private var offline = false
    @State private var cacheHint = ""

    /// 搜索
    @State private var query = ""
    /// 二级胶囊：人设 0 热门 / 1 最新 / 2 我的上传；表情包 0 最新 / 1 热门 / 2 我的分享
    @State private var personaSort = 0
    @State private var packSort = 0

    /// 「我的」数据（懒加载，nil = 还没拉过）
    @State private var myPersonas: [APIClient.SquarePersona]? = nil
    @State private var myPacks: [APIClient.EmojiPack]? = nil
    @State private var mineLoading = false
    @State private var mineError = ""

    /// 详情页
    @State private var detailPersona: APIClient.SquarePersona? = nil
    @State private var detailPack: APIClient.EmojiPack? = nil

    @State private var tip = ""

    init(initialTab: Int = 0, onClose: (() -> Void)? = nil) {
        _tab = State(initialValue: initialTab)
        self.onClose = onClose
    }

    private var plazaOn: Bool { AevisHosts.featureEnabled("plaza") }
    private var stickersOn: Bool { AevisHosts.featureEnabled("stickers") }
    /// 两个功能都开着才显示分段控件；只开一个时直接进那一个，不能让人切到被关掉的 tab。
    private var bothEnabled: Bool { plazaOn && stickersOn }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            if offline {
                HStack(spacing: 6) {
                    Image(systemName: "wifi.exclamationmark").font(.system(size: 11))
                    Text("连不上服务器，当前显示本地缓存\(cacheHint)")
                        .font(.system(size: 11))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(AE.textSecondary)
                .padding(.horizontal, 18)
                .padding(.top, 6)
            }

            if bothEnabled {
                // 2026-12-11 用户：「上面那个横条调长一点、调大一点」→ 38→46 高、13→15 字号、左右边距 18→12。
                SegmentedTabs(tabs: tabs, selected: Binding(
                    get: { tab },
                    set: { new in
                        guard new != tab else { return }
                        forward = new > tab
                        withAnimation(AEMotion.pageAnimation) { tab = new }
                    }
                ), height: 46, fontSize: 15)
                .frame(height: 46)
                .padding(.horizontal, 12)
                .padding(.top, 12)
            }

            searchField
                .padding(.horizontal, 18)
                .padding(.top, 12)

            sortChips
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 10)

            ZStack {
                if loading {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在加载广场…").font(.system(size: 12)).foregroundStyle(AE.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if failed {
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 30)).foregroundStyle(AE.textSecondary)
                        Text("广场数据获取失败").font(.system(size: 15, weight: .medium)).foregroundStyle(AE.textPrimary)
                        Button { Task { await load() } } label: {
                            Text("重试").font(.system(size: 13, weight: .medium)).foregroundStyle(AE.accent)
                                .padding(.horizontal, 16).frame(height: 32)
                                .background(AE.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if tab == 0 {
                    personaGrid
                        .id("persona")
                        .transition(forward ? AEMotion.pageTransition
                                            : AEMotion.pageTransitionBackward)
                } else {
                    packGrid
                        .id("emoji")
                        .transition(forward ? AEMotion.pageTransition
                                            : AEMotion.pageTransitionBackward)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            if !tip.isEmpty {
                Text(tip).font(.system(size: 12)).foregroundStyle(AE.textSecondary).padding(.bottom, 6)
            }
        }
        .background(AppBackground())
        // 右滑关闭兜底：跟 iOS 原生返回手势一个方向。
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { v in
                    if v.translation.width > 90,
                       abs(v.translation.height) < abs(v.translation.width) {
                        close()
                    }
                }
        )
        .task {
            normalizeTab()
            await load()
        }
        .onChange(of: personaSort) { v in
            if v == 2 { Task { await loadMine(persona: true) } }
        }
        .onChange(of: packSort) { v in
            if v == 2 { Task { await loadMine(persona: false) } }
        }
        .sheet(isPresented: $showCreate) {
            PersonaCreateView { _ in
                Task { await load() }
            }
            .environmentObject(session)
        }
        .fullScreenCover(item: $detailPersona) { p in
            PlazaPersonaDetailView(
                persona: p,
                initiallyAdded: imported.contains(p.id),
                authorLine: Self.authorLine(official: p.isOfficial, author: p.author)
            ) {
                imported.insert(p.id)
                Task { await load() }
            }
            .environmentObject(session)
        }
        .fullScreenCover(item: $detailPack) { pack in
            PlazaPackDetailView(
                pack: pack,
                authorLine: Self.authorLine(official: false, author: pack.author),
                downloaded: downloadedPacks.contains(pack.id)
            ) {
                downloadedPacks.insert(pack.id)
                Self.saveDownloadedPacks(downloadedPacks)
            }
            .environmentObject(session)
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack {
            // 44pt 热区 + 文字：之前只有 17pt chevron，手指稍偏点不到（用户报「返不回」）。
            Button { close() } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                    Text("广场").font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(AE.textPrimary)
                .frame(minWidth: 64, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Spacer()

            if tab == 0 {
                Button { showCreate = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .frame(width: 44, height: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("创建人设")
            } else {
                Button { showTip("上传表情包请到创作者端（网页 /creator）") } label: {
                    Image(systemName: "arrow.up.circle")
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(AE.textPrimary)
                        .frame(width: 44, height: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("上传表情包")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    // MARK: - 搜索

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(AE.textSecondary)
            TextField(tab == 0 ? "搜索人设名称或关键词" : "搜索上传人、分组名称或表情标签",
                      text: $query)
                .font(.system(size: 13.5))
                .foregroundStyle(AE.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(AE.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 二级胶囊
    //
    // 2026-12-11 用户：「热门/最新/我的上传 也应该可以划过去」。
    // 原来三个独立 Button 各画 Capsule 背景，点了是硬切；改用通用 `SegmentedTabs`，
    // 跟顶部主 tab 同一套滑动胶囊动画（内部已有 spring，外面不再套 withAnimation，避免双重动画）。
    // 两边顺序不同（人设 热门/最新/我的上传，表情包 最新/热门/我的分享），
    // 各绑自己的 @State，切 tab 时互不重置。

    private var sortChips: some View {
        let labels = tab == 0 ? ["热门", "最新", "我的上传"] : ["最新", "热门", "我的分享"]
        // 高度 40 < 顶部 46，保持主次层级。
        return SegmentedTabs(tabs: labels,
                             selected: tab == 0 ? $personaSort : $packSort,
                             height: 40, fontSize: 13)
    }

    // MARK: - 人设：双列大图卡

    private var personaGrid: some View {
        let items = personaDisplay
        return ScrollView(showsIndicators: false) {
            if items.isEmpty {
                emptyBlock(personaEmptyText)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                    GridItem(.flexible(), spacing: 12)], spacing: 14) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { pair in
                        personaCard(pair.element).staggerIn(min(pair.offset, 4))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 24)
            }
        }
    }

    private var personaEmptyText: String {
        if personaSort == 2 {
            // 2026-12-11 用户报「我的上传被当成未登录」：原来连 `session.email` 一起判，
            // 但 email 只有邮箱登录才写，微信/QQ 登录（及配对码登录）拿不到 email → 客户端自己误判未登录、
            // 压根不发请求。安卓取的是 token，所以它正常。这里统一只看 token。
            guard session.token?.isEmpty == false else {
                return "登录后可以查看自己上传的人设"
            }
            if mineLoading { return "正在读取我的上传…" }
            if !mineError.isEmpty { return mineError }
            return "还没有上传过人设"
        }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "没有搜到「\(query)」相关的人设"
        }
        return "广场还没有已上架的人设"
    }

    private func personaCard(_ p: APIClient.SquarePersona) -> some View {
        Button { detailPersona = p } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    coverImage(path: p.cover.isEmpty ? p.avatar : p.cover,
                               scope: "plaza:p:\(p.id)",
                               seed: p.name)
                    LinearGradient(colors: [Color.black.opacity(0.0),
                                            Color.black.opacity(0.72)],
                                   startPoint: .center, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.name)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(Self.authorLine(official: p.isOfficial, author: p.author))
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 9)
                }
                .frame(height: 178)
                .clipped()

                Text(p.tagline.isEmpty ? " " : p.tagline)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
            }
            .background(AE.card)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(alignment: .topTrailing) {
                downloadBadge(p.adoptCount).padding(8)
            }
            .shadow(color: AE.shadowColor, radius: 8, y: 3)
        }
        .buttonStyle(.plain)
    }

    private func downloadBadge(_ n: Int) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "pawprint.fill").font(.system(size: 9, weight: .semibold))
            Text(Self.compactCount(n)).font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.38), in: Capsule())
    }

    // MARK: - 表情包：三列小卡

    private var packGrid: some View {
        let items = packDisplay
        return ScrollView(showsIndicators: false) {
            if items.isEmpty {
                emptyBlock(packEmptyText)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                          spacing: 14) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { pair in
                        packCard(pair.element).staggerIn(min(pair.offset, 6))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 24)
            }
        }
    }

    private var packEmptyText: String {
        if packSort == 2 {
            // 同 personaEmptyText：只看 token，不看 email（微信/QQ 登录没有 email）。
            guard session.token?.isEmpty == false else {
                return "登录后可以查看自己分享的表情包"
            }
            if mineLoading { return "正在读取我的分享…" }
            if !mineError.isEmpty { return mineError }
            return "还没有分享过表情包"
        }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "没有搜到「\(query)」相关的表情包"
        }
        return "广场还没有已上架的表情包"
    }

    private func packCard(_ pack: APIClient.EmojiPack) -> some View {
        Button { detailPack = pack } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        coverImage(path: pack.cover.isEmpty ? (pack.items.first ?? "") : pack.cover,
                                   scope: "plaza:e:\(pack.id)",
                                   seed: pack.name)
                    }
                    .overlay(alignment: .topTrailing) {
                        if pack.animated {
                            Text("动图")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Color.red.opacity(0.9), in: Capsule())
                                .padding(5)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                Text(pack.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)

                Text("\(pack.count) 张 · \(Self.authorLine(official: false, author: pack.author))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 排序 / 过滤

    private var personaDisplay: [APIClient.SquarePersona] {
        var arr: [APIClient.SquarePersona]
        switch personaSort {
        case 2: arr = myPersonas ?? []
        case 1: arr = personas.sorted { $0.createdAt > $1.createdAt }
        default: arr = personas.sorted { $0.adoptCount > $1.adoptCount }
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            arr = arr.filter {
                $0.name.lowercased().contains(q)
                || $0.tagline.lowercased().contains(q)
                || $0.author.lowercased().contains(q)
            }
        }
        return arr
    }

    private var packDisplay: [APIClient.EmojiPack] {
        var arr: [APIClient.EmojiPack]
        switch packSort {
        case 2: arr = myPacks ?? []
        case 1: arr = packs.sorted { $0.useCount > $1.useCount }
        default: arr = packs.sorted { $0.createdAt > $1.createdAt }
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            arr = arr.filter {
                $0.name.lowercased().contains(q)
                || $0.intro.lowercased().contains(q)
                || $0.author.lowercased().contains(q)
            }
        }
        return arr
    }

    // MARK: - 加载（磁盘硬缓存优先）

    private func normalizeTab() {
        // 只开一个功能时，强制落到那个 tab，不能停在被关掉的那页。
        if !plazaOn && stickersOn { tab = 1 }
        if plazaOn && !stickersOn { tab = 0 }
    }

    private func load() async {
        // 1) 同步读磁盘：优先统一硬缓存，再退回旧的 PlazaCacheStore。
        let disk = PlazaCacheStore.load()
        let hardPersonas = APIClient.cachedJSON(.squarePersonas)
            .map(APIClient.parseSquarePersonas) ?? []
        let hardPacks = APIClient.cachedJSON(.emojiPacks)
            .map(APIClient.parseEmojiPacks) ?? []
        let cachedPersonas = hardPersonas.isEmpty ? disk.personas : hardPersonas
        let cachedPacks = hardPacks.isEmpty ? disk.packs : hardPacks
        let hadCache = !cachedPersonas.isEmpty || !cachedPacks.isEmpty
        await MainActor.run {
            personas = cachedPersonas
            packs = cachedPacks
            offline = false
            let at = max(disk.checkedAt, HardCache.savedAt(.squarePersonas))
            cacheHint = at > 0 ? "（更新于 \(Self.timeText(at))）" : ""
            loading = !hadCache
            failed = false
        }

        // 2) 云端拉取；任一成功就按内容签名决定是否覆盖缓存
        async let p = APIClient.squarePersonas()
        async let e = APIClient.emojiPacks(token: session.token)
        let ps = try? await p
        let es = try? await e
        guard ps != nil || es != nil else {
            await MainActor.run {
                loading = false
                failed = !hadCache
                offline = hadCache
            }
            return
        }
        let newPersonas = ps ?? cachedPersonas
        let newPacks = es ?? cachedPacks
        let sig = PlazaCacheStore.signature(personas: newPersonas, packs: newPacks)
        let changed = sig != disk.signature
        if changed {
            PlazaCacheStore.save(PlazaCacheStore.Payload(
                personas: newPersonas, packs: newPacks,
                signature: sig, checkedAt: Date().timeIntervalSince1970))
        }
        await MainActor.run {
            personas = newPersonas
            packs = newPacks
            loading = false
            failed = false
            offline = ps == nil || es == nil
            if !changed { cacheHint = "（内容未变）" }
            // 我的上传/分享已经拉过的话，顺手刷新一次（用户可能刚上传完）
            if myPersonas != nil || myPacks != nil { Task { await refreshMineIfNeeded() } }
        }
    }

    private func refreshMineIfNeeded() async {
        if personaSort == 2 { await loadMine(persona: true) }
        if packSort == 2 { await loadMine(persona: false) }
    }

    /// 「我的上传 / 我的分享」。未登录直接给空，不发请求。
    private func loadMine(persona: Bool) async {
        // ★ 只判 token：第三方登录（微信/QQ/配对码）拿不到邮箱，
        // 原来「token 非空 且 邮箱非空」两个条件一起判，会把已登录用户挡成未登录。
        guard let token = session.token, !token.isEmpty else {
            await MainActor.run {
                if persona { myPersonas = [] } else { myPacks = [] }
                mineError = ""
            }
            return
        }
        // account 只是老接口的兼容参数，没有邮箱就传 nil，别传空串（后端会当成无效账号）。
        // `APIClient.performRequest` 里 account 为 nil 时会退回 `storedAccountEmail` 并过滤打码值。
        let account: String? = session.email.count > 0 ? session.email : nil
        await MainActor.run { mineLoading = true; mineError = "" }
        do {
            if persona {
                let rows = try await APIClient.squareMine(account: account, token: token)
                await MainActor.run { myPersonas = rows; mineLoading = false }
            } else {
                let rows = try await APIClient.emojiMine(account: account, token: token)
                await MainActor.run { myPacks = rows; mineLoading = false }
            }
        } catch {
            await MainActor.run {
                mineLoading = false
                mineError = "读取失败，稍后再试"
                if persona { myPersonas = [] } else { myPacks = [] }
            }
        }
    }

    private static func timeText(_ epoch: Double) -> String {
        let d = Date(timeIntervalSince1970: epoch)
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: d)
    }

    // MARK: - 通用

    private func emptyBlock(_ text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "tray")
                .font(.system(size: 26))
                .foregroundStyle(AE.textSecondary.opacity(0.7))
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    /// 封面图：硬缓存 + 线路 session（AsyncImage 走 URLSession.shared 连不上自签线路）。
    private func coverImage(path: String, scope: String, seed: String) -> some View {
        CachedRemoteImage(url: resolveURL(path), scope: scope) {
            LinearGradient(colors: [Color.hex(0xC9CEDC), Color.hex(0x8E97AC)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(
                    Text(String(seed.prefix(1)))
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.white.opacity(0.68))
                )
        }
    }

    /// 后端 media 字段可能是绝对 URL，也可能是 `/v1/media/...` 相对路径。
    private func resolveURL(_ raw: String) -> URL? {
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return URL(string: raw) }
        return URL(string: APIClient.base + raw)
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    private func showTip(_ text: String) {
        withAnimation { tip = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run { withAnimation { tip = "" } }
        }
    }

    // MARK: - 文案 / 计数 / 本地下载集合

    /// `@作者`：后端给了 author 用 author，没给就按官方/匿名兜底，不编造名字。
    static func authorLine(official: Bool, author: String) -> String {
        let a = author.trimmingCharacters(in: .whitespacesAndNewlines)
        if !a.isEmpty { return "@" + a }
        return official ? "@官方" : "@匿名"
    }

    /// 5.4 万 / 1.3 万 / 860 —— 和设计稿一致。
    static func compactCount(_ n: Int) -> String {
        if n >= 10000 {
            let v = Double(n) / 10000.0
            return String(format: "%.1f 万", v)
        }
        return "\(n)"
    }

    private static let downloadedKey = "aevis.plaza.downloadedPacks"

    static func loadDownloadedPacks() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: downloadedKey) ?? [])
    }

    static func saveDownloadedPacks(_ set: Set<String>) {
        UserDefaults.standard.set(Array(set), forKey: downloadedKey)
    }
}
