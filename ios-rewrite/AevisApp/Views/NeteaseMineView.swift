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
                        .font(.system(size: 10.5))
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
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(AE.textPrimary.opacity(0.06)))
                        .overlay(Circle().stroke(AE.textSecondary.opacity(0.14), lineWidth: 0.5))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回")

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)

            Text("我的设置")
                .font(.system(size: 27, weight: .bold))
                .foregroundStyle(AE.textPrimary)
                .padding(.horizontal, 16)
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
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        if let d = detail, d.level > 0 {
                            Text("Lv.\(d.level)")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(AE.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(AE.accent.opacity(0.14)))
                        }
                        if let d = detail, d.isVip {
                            Text("VIP")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(Color.hex(0xB8860B))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.hex(0xF2E2A8).opacity(0.55)))
                        }
                        Text("网易云音乐")
                            .font(.system(size: 10.5))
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
                    .font(.system(size: 11, weight: .semibold))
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
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(1)
            Text(title)
                .font(.system(size: 9.5))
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
                    .font(.system(size: 26, weight: .semibold))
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
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
                Text(note)
                    .font(.system(size: 10.5))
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
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 17, height: 17)
                                .background(Color.red.opacity(0.86), in: Circle())
                                .padding(5)
                        }
                    }

                VStack(alignment: .leading, spacing: 4) {
                    Text(list.name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text("\(list.trackCount) 首")
                        .font(.system(size: 11))
                        .foregroundStyle(AE.textSecondary)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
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
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 26)
    }

    private var emptyCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note.list")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(AE.textSecondary.opacity(0.7))
            Text(loadError.isEmpty ? "这个账号还没有歌单" : loadError)
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
            if !loadError.isEmpty {
                Button("重试") { Task { await load() } }
                    .font(.system(size: 12, weight: .semibold))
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
