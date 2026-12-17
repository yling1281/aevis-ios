import SwiftUI
import UIKit

/// 网易云「我的设置」——点「网易云」页右上角头像进来的**整屏页**。
///
/// 用户原话（2026-12-13）：「点击右上角的头像，进入个人的"我的设置"，可以看到账号信息、
/// 我的歌单以及我的收藏。**再次点击头像**，可以看到账号的具体信息，并支持退出登录和切换账号等操作。」
///
/// 所以这一页的职责只剩「看」：
///   大头像 + 昵称 + 关注/粉丝 → 我喜欢的音乐 → 我创建的歌单 → 我收藏的歌单 → 底部说明。
/// **退出登录 / 切换账号已经从本页移走**，只在账号详情页（`NeteaseAccountView`）里，
/// 入口是点这张 `profileCard`（右侧有 chevron 暗示「还能再点一层」）。
///
/// ⚠️ 两条踩过的坑，别改回去：
/// 1. 背景一律写成 `.background { … }`，**绝不能**当 `ZStack` 的兄弟节点。
///    `AppBackground()` 自带 `.ignoresSafeArea()`，作为兄弟节点参与布局时会把 ZStack
///    撑成「安全区高 + 顶部 59 + 底部 34」，里面所有内容上下各溢出 ~45pt（2.97 那次事故）。
/// 2. 歌单只分「我创建的 / 我收藏的」两组，判定用接口原值 `subscribed`；
///    没有歌单就老实显示空态，不编占位卡片。
struct NeteaseMineView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var session = NeteaseSession.shared

    /// 点歌单 → 交回 `MusicCloudBrowser` 打开曲目。
    /// 本页不重复实现一套曲目列表 / 播放队列，免得两边行为不一致。
    /// ⚠️ 这是**唯一**参数，调用方按尾随闭包在用，别再加第二个。
    var onOpenPlaylist: (NeteasePlaylist) -> Void

    @State private var lists: [NeteasePlaylist] = []
    @State private var loading = true
    @State private var loadError = ""
    @State private var detail: NeteaseUserDetail?
    @State private var avatarImage: UIImage?
    /// 账号详情页（更详细的信息 + 退出登录 / 切换账号）
    @State private var showAccount = false

    // MARK: 分组

    private var liked: NeteasePlaylist? { lists.first(where: Self.isLikedList) }
    private var mineOwn: [NeteasePlaylist] { lists.filter { !Self.isLikedList($0) && !$0.subscribed } }
    private var collected: [NeteasePlaylist] { lists.filter { !Self.isLikedList($0) && $0.subscribed } }

    /// 「我喜欢的音乐」是网易云自己造的那个歌单，名字里带「喜欢的音乐」。
    /// 用名字判断而不是「取第一个」——用户可能把别的歌单置顶过。
    private static func isLikedList(_ list: NeteasePlaylist) -> Bool {
        list.name.contains("喜欢的音乐") || list.name.contains("我喜欢的")
    }

    private var displayName: String {
        let raw = detail?.nickname.isEmpty == false ? (detail?.nickname ?? "") : session.nickname
        return raw.isEmpty ? "网易云用户" : raw
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    profileCard

                    if loading {
                        loadingRow
                    } else if lists.isEmpty {
                        emptyCard
                    } else {
                        if let liked {
                            playlistGroup(title: "我喜欢的音乐", note: "\(liked.trackCount) 首") {
                                playlistRow(liked, heart: true)
                            }
                        }
                        if !mineOwn.isEmpty {
                            playlistGroup(title: "我创建的歌单", note: "\(mineOwn.count) 个") {
                                rows(mineOwn)
                            }
                        }
                        if !collected.isEmpty {
                            playlistGroup(title: "我收藏的歌单", note: "\(collected.count) 个") {
                                rows(collected)
                            }
                        }
                    }

                    Text("登录态（cookie）只存在这台手机上，退出后会彻底清掉；搜索和免费曲照常能听。")
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                        .padding(.top, 6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 36)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // ⚠️ 必须 `.background`：`AppBackground()` 自带 ignoresSafeArea，当 ZStack 兄弟节点会撑爆布局
        .background { AppBackground().ignoresSafeArea() }
        .aeEdgeSwipeBack { dismiss() }
        .task { await load() }
        .task(id: session.avatar) { await loadAvatar() }
        // 点头像卡片 → 账号详情（退出登录 / 切换账号都在那一页）
        .fullScreenCover(isPresented: $showAccount) {
            NeteaseAccountView {
                // 已退出登录：本页（我的设置）也没意义了，连它一起关掉
                showAccount = false
                dismiss()
            }
        }
    }

    // MARK: 顶栏

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                // 2026-12-14：返回统一成磨砂胶囊（原来「圆形浅底 + chevron.left」）。
                // 标题进胶囊 —— 下面那颗 27pt 的「我的设置」大字一并去掉，不留第二份同名标题。
                AEBackPill(title: "我的设置") { dismiss() }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
        }
        .padding(.bottom, 8)
    }

    // MARK: 用户信息（整卡可点 → 账号详情）

    private var profileCard: some View {
        Button {
            showAccount = true
        } label: {
            HStack(alignment: .center, spacing: 14) {
                avatarView

                VStack(alignment: .leading, spacing: 7) {
                    Text(displayName)
                        .font(.ae(size: 19, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        if let d = detail, d.level > 0 {
                            Text("Lv.\(d.level)")
                                .font(.ae(size: 9.5, weight: .bold))
                                .foregroundStyle(AE.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(AE.accent.opacity(0.14)))
                        }
                        if let d = detail, d.isVip {
                            Text("VIP")
                                .font(.ae(size: 9.5, weight: .bold))
                                .foregroundStyle(Color.hex(0xB8860B))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.hex(0xF2E2A8).opacity(0.55)))
                        }
                        Text("网易云音乐")
                            .font(.ae(size: 10.5))
                            .foregroundStyle(AE.textSecondary)
                    }

                    if let d = detail {
                        HStack(spacing: 18) {
                            statCell("关注", d.follows)
                            statCell("粉丝", d.fans)
                            statCell("累计听歌", d.listenSongs)
                        }
                        .padding(.top, 2)
                    }
                }

                Spacer(minLength: 0)

                // 「再点一层看账号详情」的暗示（本页只负责看，退出登录在下一层）
                Image(systemName: "chevron.right")
                    .font(.ae(size: 11, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.55))
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous),
                          material: .ultraThinMaterial)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(AevisPressStyle(scale: 0.99))
        .accessibilityLabel("\(displayName)，查看账号信息")
    }

    private func statCell(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Self.countText(value))
                .font(.ae(size: 14, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(1)
            Text(title)
                .font(.ae(size: 9.5))
                .foregroundStyle(AE.textSecondary)
        }
    }

    /// `1.2 万` 这种（累计听歌经常是五位数，原样打出来会挤爆一行）
    private static func countText(_ value: Int) -> String {
        if value >= 100_000_000 { return String(format: "%.1f 亿", Double(value) / 100_000_000) }
        if value >= 10_000 { return String(format: "%.1f 万", Double(value) / 10_000) }
        return "\(value)"
    }

    // MARK: 头像

    /// 头像地址：网易云给的是 `http://`，ATS 不放行明文，统一补成 `https://`
    private var avatarURL: URL? {
        var s = (detail?.avatar.isEmpty == false ? (detail?.avatar ?? "") : session.avatar)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("http://") { s = "https://" + s.dropFirst("http://".count) }
        return URL(string: s)
    }

    private var avatarView: some View {
        Group {
            if let avatarImage {
                Image(uiImage: avatarImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Text(String(displayName.first ?? "网"))
                    .font(.ae(size: 26, weight: .semibold))
                    .foregroundStyle(AE.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AE.accent.opacity(0.14))
            }
        }
        .frame(width: 72, height: 72)
        .clipShape(Circle())
        .overlay(Circle().stroke(AE.textSecondary.opacity(0.16), lineWidth: 0.8))
    }

    @MainActor
    private func loadAvatar() async {
        guard let url = avatarURL else {
            avatarImage = nil
            return
        }
        // 和封面同一套缓存（内存 → 磁盘 → 网络），切页回来不再重拉
        let key = "ncavatar-" + MusicArtworkCache.urlKey(url)
        let image = await MusicArtworkCache.shared.image(for: key, url: url, maxPixel: 216)
        avatarImage = image
    }

    // MARK: 歌单分组

    private func playlistGroup<Content: View>(title: String,
                                              note: String,
                                              @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
                Text(note)
                    .font(.ae(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
            }
            .padding(.horizontal, 2)

            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .glassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                          material: .ultraThinMaterial)
        }
    }

    @ViewBuilder
    private func rows(_ items: [NeteasePlaylist]) -> some View {
        // 用下标 + Divider：`ForEach(items)` 里拿不到「是不是最后一个」
        ForEach(Array(items.enumerated()), id: \.element.id) { index, list in
            playlistRow(list, heart: false)
            if index < items.count - 1 {
                Rectangle()
                    .fill(AE.textSecondary.opacity(0.10))
                    .frame(height: 0.5)
                    .padding(.leading, 68)
            }
        }
    }

    private func playlistRow(_ list: NeteasePlaylist, heart: Bool) -> some View {
        Button {
            onOpenPlaylist(list)
        } label: {
            HStack(spacing: 12) {
                CoverImage(url: list.cover, size: 56, radius: 14,
                           cacheKey: MusicArtworkCache.playlistKey(list.id))
                    .overlay(alignment: .topLeading) {
                        if heart {
                            Image(systemName: "heart.fill")
                                .font(.ae(size: 7.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 17, height: 17)
                                .background(Color.red.opacity(0.86), in: Circle())
                                .padding(5)
                        }
                    }

                VStack(alignment: .leading, spacing: 4) {
                    Text(list.name)
                        .font(.ae(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text("\(list.trackCount) 首")
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.ae(size: 11, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.55))
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(list.name)，\(list.trackCount) 首")
    }

    // MARK: 空 / 载入

    private var loadingRow: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini)
            Text("正在同步我的歌单…")
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 26)
    }

    private var emptyCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note.list")
                .font(.ae(size: 22, weight: .light))
                .foregroundStyle(AE.textSecondary.opacity(0.7))
            Text(loadError.isEmpty ? "这个账号还没有歌单" : loadError)
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
            if !loadError.isEmpty {
                Button("重试") { Task { await load() } }
                    .font(.ae(size: 12, weight: .semibold))
                    .foregroundStyle(AE.accent)
                    .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .glassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                      material: .ultraThinMaterial)
    }

    // MARK: 数据

    @MainActor
    private func load(force: Bool = false) async {
        guard session.loggedIn else {
            lists = []
            detail = nil
            loading = false
            loadError = ""
            return
        }
        if !force, !lists.isEmpty {
            loading = false
            return
        }

        let uid = session.uid.isEmpty ? (detail?.uid ?? "") : session.uid
        guard !uid.isEmpty else {
            loading = false
            loadError = "没拿到账号 id，退回重进一次试试"
            return
        }

        loading = true
        loadError = ""
        async let detailJob: NeteaseUserDetail? = try? NeteaseAPI.userDetail(uid: uid)
        async let listsJob: [NeteasePlaylist] = (try? NeteaseAPI.userPlaylists(uid: uid, limit: 200)) ?? []
        // 两路已经同时发出去了，这里分开 await 只是取值（写成 `await (a, b)` 在部分 Swift 版本上会报错）
        let d = await detailJob
        let l = await listsJob
        detail = d
        lists = l
        loading = false
        // 两路都空才算真失败；只要有一路成功就不打扰用户
        if d == nil, l.isEmpty {
            loadError = "这次没拉到我的歌单，点重试"
        }
    }
}

// MARK: - 通用音源「我的」页（酷狗 / QQ音乐 / 汽水音乐，2026-12-17）
//
// 用户原话：「这个不止网易云要做，我现在酷狗可以登也要有这个」。
// 网易云继续走上面的 `NeteaseMineView`；其余可登录音源共用这一页：
//   资料卡（头像 + 昵称 + 平台名 + 关注/粉丝/累计听歌）→ 我喜欢的音乐 → 我创建的歌单 → 账号切换 / 退出登录。
//
// 数据全部来自各音源自己的上游（`MusicSourceRouter.mineProfile / minePlaylists / minePlaylistTracks`）：
// - 资料卡拿不到的字段整项不显示；昵称 / 头像拿不到就回落本机账号（`MusicAccountStore`）或 uid，绝不写死假 0；
// - 我喜欢的音乐 / 我创建的歌单 / 我收藏的歌单只渲染上游真给了的条目，没有就空态；
// - 上游不支持的音源（如汽水的歌单）如实显示「暂不支持」，不拿别家数据冒充；
// - 歌单曲目在页内展开，点一首走 `MusicPlayer.playInQueue`（和推荐页 / 网易云同一条播放链路）。
//
// ⚠️ 背景一律 `.background { AppBackground().ignoresSafeArea() }`，别当 ZStack 兄弟节点（见 NeteaseMineView 注释）。
struct MusicMineView: View {
    let source: MusicSource

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = MusicPlayer.shared
    @ObservedObject private var accountStore = MusicAccountStore.shared
    @ObservedObject private var center = MusicSourceCenter.shared

    @State private var profile: MusicMineProfile?
    @State private var playlists: [MinePlaylist] = []
    @State private var loading = true
    @State private var loadedOnce = false
    @State private var loadError = ""
    @State private var loadUnsupported = false
    @State private var avatarImage: UIImage?

    /// 页内二级视图：正在看哪个歌单的曲目
    @State private var opened: MinePlaylist?
    @State private var tracks: [NeteaseSong] = []
    @State private var tracksLoading = false
    @State private var tracksError = ""

    @State private var confirmSignOut = false

    /// 危险动作的语义色（和账号详情页同一对值：浅色深红 / 深色提亮）
    private let dangerTint = Color.adaptive(dark: Color.hex(0xFF8B80), light: Color.hex(0xC93A2E))

    // MARK: 当前账号 / 展示名

    private var account: MusicAccount? { accountStore.activeAccount(for: source) }

    private var uidText: String {
        let fromProfile = (profile?.uid ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !fromProfile.isEmpty { return fromProfile }
        return (account?.uid ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayName: String {
        let candidates = [profile?.nickname ?? "", account?.nickname ?? ""]
        for item in candidates {
            let text = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        let uid = uidText
        return uid.isEmpty ? "已登录" : "ID \(uid)"
    }

    /// 头像地址：上游给的是 http:// 时补成 https://（ATS 不放行明文）
    private var avatarURL: URL? {
        let fromProfile = (profile?.avatar ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fromAccount = (account?.avatar ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var text = fromProfile.isEmpty ? fromAccount : fromProfile
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("http://") { text = "https://" + text.dropFirst("http://".count) }
        if text.hasPrefix("//") { text = "https:" + text }
        return URL(string: text)
    }

    private var avatarKey: String { avatarURL?.absoluteString ?? "" }

    /// 只放真的拿到了的统计项（值 > 0 才显示）
    private var stats: [(title: String, value: Int)] {
        guard let p = profile else { return [] }
        var out: [(title: String, value: Int)] = []
        if let v = p.following, v > 0 { out.append((title: "关注", value: v)) }
        if let v = p.followers, v > 0 { out.append((title: "粉丝", value: v)) }
        if let v = p.listenCount, v > 0 { out.append((title: "累计听歌", value: v)) }
        return out
    }

    // MARK: body

    var body: some View {
        VStack(spacing: 0) {
            if let opened {
                tracksHeader(opened)
            } else {
                header
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    if let opened {
                        tracksBlock(opened)
                    } else {
                        profileCard
                        playlistsContent
                        accountSection
                        footerNote
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 36)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // ⚠️ 必须 `.background`：`AppBackground()` 自带 ignoresSafeArea，当 ZStack 兄弟节点会撑爆布局
        .background { AppBackground().ignoresSafeArea() }
        .hidesCapsuleDock()
        .aeEdgeSwipeBack {
            if opened != nil { opened = nil } else { dismiss() }
        }
        .task { await load(force: false) }
        .task(id: avatarKey) { await loadAvatar() }
        .confirmationDialog("退出\(source.loginTitle)登录？", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { signOutCurrent() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后需要重新登录才能看到「我的」内容。")
        }
    }

    // MARK: 顶栏

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AEBackPill(title: "我的") { dismiss() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
        }
        .padding(.bottom, 8)
    }

    private func tracksHeader(_ list: MinePlaylist) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                // 标题进胶囊（长歌单名由 AEBackPill 自己截断到 60% 屏宽）
                AEBackPill(title: list.name) { opened = nil }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
        }
        .padding(.bottom, 8)
    }

    // MARK: 资料卡

    private var profileCard: some View {
        HStack(alignment: .center, spacing: 14) {
            avatarView

            VStack(alignment: .leading, spacing: 6) {
                Text(displayName)
                    .font(.ae(size: 19, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Circle()
                        .fill(source.themeColor)
                        .frame(width: 7, height: 7)
                    Text(source.loginTitle)
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                    if let vip = profile?.vip, vip {
                        Text("VIP")
                            .font(.ae(size: 9.5, weight: .bold))
                            .foregroundStyle(Color.hex(0xB8860B))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.hex(0xF2E2A8).opacity(0.55)))
                    }
                }

                let items = stats
                if !items.isEmpty {
                    HStack(spacing: 18) {
                        ForEach(items.indices, id: \.self) { index in
                            statCell(items[index].title, items[index].value)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous),
                      material: .ultraThinMaterial)
    }

    private func statCell(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Self.countText(value))
                .font(.ae(size: 14, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(1)
            Text(title)
                .font(.ae(size: 9.5))
                .foregroundStyle(AE.textSecondary)
        }
    }

    /// `1.2 万` 这种（累计听歌经常五位数，原样打出来会挤爆一行）
    private static func countText(_ value: Int) -> String {
        if value >= 100_000_000 { return String(format: "%.1f 亿", Double(value) / 100_000_000) }
        if value >= 10_000 { return String(format: "%.1f 万", Double(value) / 10_000) }
        return "\(value)"
    }

    private var avatarView: some View {
        Group {
            if let avatarImage {
                Image(uiImage: avatarImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Text(String(displayName.first ?? "音"))
                    .font(.ae(size: 26, weight: .semibold))
                    .foregroundStyle(source.themeColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(source.themeColor.opacity(0.14))
            }
        }
        .frame(width: 72, height: 72)
        .clipShape(Circle())
        .overlay(Circle().stroke(AE.textSecondary.opacity(0.16), lineWidth: 0.8))
    }

    @MainActor
    private func loadAvatar() async {
        guard let url = avatarURL else {
            avatarImage = nil
            return
        }
        // 和封面同一套缓存（内存 → 磁盘 → 网络），切页回来不再重拉
        let key = "musicmineavatar-" + MusicArtworkCache.urlKey(url)
        let image = await MusicArtworkCache.shared.image(for: key, url: url, maxPixel: 216)
        avatarImage = image
    }

    // MARK: 歌单区块（我喜欢的 / 我创建的 / 我收藏的）

    @ViewBuilder
    private var playlistsContent: some View {
        if loading && !loadedOnce {
            loadingRow
        } else if playlists.isEmpty {
            if loadUnsupported {
                messageCard(text: loadError.isEmpty ? "\(source.title)暂不支持展示我的歌单" : loadError,
                            retry: false, retryAction: nil)
            } else if !loadError.isEmpty {
                messageCard(text: loadError, retry: true, retryAction: { Task { await load(force: true) } })
            } else {
                messageCard(text: "这个账号还没有歌单", retry: false, retryAction: nil)
            }
        } else {
            let liked = playlists.first(where: { $0.isLiked })
            let created = playlists.filter { !$0.isLiked && $0.isCreated }
            let collected = playlists.filter { !$0.isLiked && !$0.isCreated }
            if let liked {
                playlistGroup(title: "我喜欢的音乐", note: liked.count > 0 ? "\(liked.count) 首" : "") {
                    playlistRow(liked, heart: true)
                }
            }
            if !created.isEmpty {
                playlistGroup(title: "我创建的歌单", note: "\(created.count) 个") {
                    rows(created)
                }
            }
            if !collected.isEmpty {
                playlistGroup(title: "我收藏的歌单", note: "\(collected.count) 个") {
                    rows(collected)
                }
            }
        }
    }

    private func playlistGroup<Content: View>(title: String,
                                              note: String,
                                              @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
                if !note.isEmpty {
                    Text(note)
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                }
            }
            .padding(.horizontal, 2)

            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .glassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                          material: .ultraThinMaterial)
        }
    }

    @ViewBuilder
    private func rows(_ items: [MinePlaylist]) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, list in
            playlistRow(list, heart: false)
            if index < items.count - 1 {
                Rectangle()
                    .fill(AE.textSecondary.opacity(0.10))
                    .frame(height: 0.5)
                    .padding(.leading, 68)
            }
        }
    }

    private func playlistRow(_ list: MinePlaylist, heart: Bool) -> some View {
        Button {
            openPlaylist(list)
        } label: {
            HStack(spacing: 12) {
                CoverImage(url: list.cover, size: 56, radius: 14,
                           cacheKey: "musicminepl-\(source.rawValue)-\(list.id)")
                    .overlay(alignment: .topLeading) {
                        if heart {
                            Image(systemName: "heart.fill")
                                .font(.ae(size: 7.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 17, height: 17)
                                .background(Color.red.opacity(0.86), in: Circle())
                                .padding(5)
                        }
                    }

                VStack(alignment: .leading, spacing: 4) {
                    Text(list.name)
                        .font(.ae(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text(list.count > 0 ? "\(list.count) 首" : "歌单")
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.ae(size: 11, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.55))
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(list.count > 0 ? "\(list.name)，\(list.count) 首" : list.name)
    }

    // MARK: 歌单曲目（页内二级视图）

    private func openPlaylist(_ list: MinePlaylist) {
        opened = list
        tracks = []
        tracksError = ""
        tracksLoading = true
        Task { await loadTracks(list, force: true) }
    }

    @MainActor
    private func loadTracks(_ list: MinePlaylist, force: Bool = false) async {
        if !force, !tracks.isEmpty { return }
        tracksLoading = true
        tracksError = ""
        tracks = []
        do {
            let rows = try await MusicSourceRouter.minePlaylistTracks(source: source, id: list.id)
            if opened?.id == list.id { tracks = rows }
        } catch {
            if opened?.id == list.id { tracksError = MusicSourceRouter.tip(for: error) }
        }
        if opened?.id == list.id { tracksLoading = false }
    }

    @ViewBuilder
    private func tracksBlock(_ list: MinePlaylist) -> some View {
        if tracksLoading {
            loadingTextRow("正在加载歌单曲目…")
        } else if !tracksError.isEmpty {
            messageCard(text: tracksError, retry: true, retryAction: { Task { await loadTracks(list, force: true) } })
        } else if tracks.isEmpty {
            messageCard(text: "这个歌单里还没有歌曲", retry: false, retryAction: nil)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(tracks.count) 首 · 点一首直接播")
                    .font(.ae(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
                    .padding(.horizontal, 2)

                VStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.offset) { index, song in
                        trackRow(song, index: index)
                        if index < tracks.count - 1 {
                            Rectangle()
                                .fill(AE.textSecondary.opacity(0.10))
                                .frame(height: 0.5)
                                .padding(.leading, 50)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .glassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                              material: .ultraThinMaterial)
            }
        }
    }

    private func trackRow(_ song: NeteaseSong, index: Int) -> some View {
        let current = player.song?.id == song.id && player.song?.source == song.source
        return Button {
            Task { await player.playInQueue(tracks, startAt: index) }
        } label: {
            HStack(spacing: 10) {
                CoverImage(url: song.cover, size: 40, radius: 10,
                           cacheKey: MusicArtworkCache.songKey(song.id))

                VStack(alignment: .leading, spacing: 3) {
                    Text(song.name)
                        .font(.ae(size: 13.5, weight: current ? .semibold : .medium))
                        .foregroundStyle(current ? AE.accent : AE.textPrimary)
                        .lineLimit(1)
                    Text(song.artist)
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if current && player.isPlaying {
                    Image(systemName: "waveform")
                        .font(.ae(size: 12, weight: .semibold))
                        .foregroundStyle(AE.accent)
                } else {
                    Text(song.durationText)
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                }
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(song.name)，\(song.artist)，点击播放")
    }

    // MARK: 账号（切换 / 退出登录）

    @ViewBuilder
    private var accountSection: some View {
        let list = accountStore.accounts(for: source)
        let activeID = accountStore.activeIDs[source]
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("账号")
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    Spacer(minLength: 0)
                    Text("\(source.loginTitle) · \(list.count) 个账号")
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                }
                .padding(.horizontal, 2)

                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                        accountRow(item, isActive: item.id == activeID)
                        if index < list.count - 1 {
                            Rectangle()
                                .fill(AE.textSecondary.opacity(0.10))
                                .frame(height: 0.5)
                                .padding(.leading, 14)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .glassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                              material: .ultraThinMaterial)

                signOutButton
            }
            .padding(.top, 2)
        }
    }

    private func accountRow(_ item: MusicAccount, isActive: Bool) -> some View {
        HStack(spacing: 10) {
            Text(String(item.displayName.first ?? "音"))
                .font(.ae(size: 13, weight: .semibold))
                .foregroundStyle(isActive ? source.themeColor : AE.textSecondary)
                .frame(width: 34, height: 34)
                .background(Circle().fill((isActive ? source.themeColor : AE.textSecondary).opacity(0.14)))

            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.ae(size: 13.5, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                Text(item.uid.isEmpty ? (item.loginNote.isEmpty ? source.loginTitle : item.loginNote) : "ID \(item.uid)")
                    .font(.ae(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            if isActive {
                Text("当前")
                    .font(.ae(size: 10.5, weight: .semibold))
                    .foregroundStyle(source.themeColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(source.themeColor.opacity(0.14)))
            } else {
                Button("切换") { switchAccount(item) }
                    .font(.ae(size: 12, weight: .semibold))
                    .foregroundStyle(AE.accent)
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换到账号 \(item.displayName)")
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private var signOutButton: some View {
        Button {
            confirmSignOut = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(.ae(size: 13, weight: .semibold))
                Text("退出登录")
                    .font(.ae(size: 14.5, weight: .semibold))
            }
            .foregroundStyle(dangerTint)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(dangerTint.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(dangerTint.opacity(0.28), lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(AevisPressStyle(scale: 0.98))
        .accessibilityLabel("退出\(source.loginTitle)登录")
    }

    private var footerNote: some View {
        Text("资料与歌单来自这台手机上登录的\(source.loginTitle)账号；cookie 只存在本机，退出后彻底清掉。")
            .font(.ae(size: 10.5))
            .foregroundStyle(AE.textSecondary.opacity(0.9))
            .frame(maxWidth: .infinity, alignment: .center)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 8)
            .padding(.top, 2)
    }

    // MARK: 空 / 载入 / 提示

    private var loadingRow: some View {
        loadingTextRow("正在同步我的歌单…")
    }

    private func loadingTextRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini)
            Text(text)
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 26)
    }

    private func messageCard(text: String, retry: Bool, retryAction: (() -> Void)?) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note.list")
                .font(.ae(size: 22, weight: .light))
                .foregroundStyle(AE.textSecondary.opacity(0.7))
            Text(text)
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
            if retry {
                Button("重试") { retryAction?() }
                    .font(.ae(size: 12, weight: .semibold))
                    .foregroundStyle(AE.accent)
                    .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .padding(.horizontal, 12)
        .glassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                      material: .ultraThinMaterial)
    }

    // MARK: 数据

    @MainActor
    private func load(force: Bool = false) async {
        if loadedOnce && !force { return }
        loading = true
        loadError = ""
        loadUnsupported = false

        // 资料卡：失败静默（回落本机账号昵称 / uid），不拦歌单
        if let fetched = try? await MusicSourceRouter.mineProfile(source: source) {
            profile = fetched
        }

        do {
            playlists = try await MusicSourceRouter.minePlaylists(source: source)
        } catch let error as MusicSourceError {
            playlists = []
            loadError = error.errorDescription ?? "\(source.title)暂不支持展示我的歌单"
            loadUnsupported = true
        } catch {
            playlists = []
            loadError = MusicSourceRouter.tip(for: error)
        }

        loadedOnce = true
        loading = false
    }

    private func resetAndReload() {
        profile = nil
        playlists = []
        opened = nil
        tracks = []
        tracksError = ""
        avatarImage = nil
        loadedOnce = false
        loading = true
        Task { await load(force: true) }
    }

    private func switchAccount(_ item: MusicAccount) {
        // 直连音源切号 = 把该账号设为当前（凭据在 Keychain 里按当前账号读）
        guard accountStore.activate(item.id, for: source) else { return }
        resetAndReload()
    }

    private func signOutCurrent() {
        guard let active = accountStore.activeAccount(for: source) else {
            dismiss()
            return
        }
        accountStore.signOut(active)
        // 清掉登录态缓存（否则顶部胶囊仍显示已登录）；没有剩余账号就把本页也关掉
        Task { await center.refreshRemoteLoginStates() }
        if accountStore.activeAccount(for: source) == nil {
            dismiss()
        } else {
            resetAndReload()
        }
    }
}
