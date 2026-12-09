import SwiftUI

/// 表情包广场（2.70：人设广场已彻底下线，这里只保留表情包）。
///
/// 用户 2.70 反馈「云端人设没有彻底切断」——原广场页同时挂了「人设广场」与「表情包」
/// 两个 tab，人设那半边依赖云端人设接口。现在把人设 tab 与创建入口整段删除，
/// 只保留 `GET /v1/emoji/list` 的表情包列表，页面改名为 `StickerGalleryView`。
///
/// 取不到一律显示空态文案，不编造内容；磁盘硬缓存优先，连不上服务器时仍能看上次的。
struct StickerGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    /// 从主页右滑进入全屏二级菜单时由外层注入关闭动作；独立 sheet 展示时走系统 dismiss。
    var onClose: (() -> Void)? = nil

    /// 兼容旧调用方（主页/主 Tab 仍会传 tab 号），表情包页不再区分 tab。
    init(initialTab: Int = 1, onClose: (() -> Void)? = nil) {
        _ = initialTab
        self.onClose = onClose
    }

    @State private var packs: [APIClient.EmojiPack] = []
    @State private var loading = true
    @State private var failed = false
    @State private var expandedPack: String? = nil
    @State private var tip = ""
    /// 硬缓存：连不上服务器时为 true，页面顶部提示，但列表照常显示本地缓存
    @State private var offline = false
    @State private var cacheHint = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { close() } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                        Text("返回").font(.system(size: 15))
                    }
                    .foregroundStyle(AE.accent)
                    .frame(minWidth: 64, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回")
                Spacer()
                Text("表情包广场").font(.system(size: 17, weight: .semibold)).foregroundStyle(AE.textPrimary)
                Spacer()
                Color.clear.frame(width: 24, height: 24)
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)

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

            ZStack {
                if loading {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在加载表情包…").font(.system(size: 12)).foregroundStyle(AE.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if failed {
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 30)).foregroundStyle(AE.textSecondary)
                        Text("表情包获取失败").font(.system(size: 15, weight: .medium)).foregroundStyle(AE.textPrimary)
                        Button { Task { await load() } } label: {
                            Text("重试").font(.system(size: 13, weight: .medium)).foregroundStyle(AE.accent)
                                .padding(.horizontal, 16).frame(height: 32)
                                .background(AE.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    emojiList
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            if !tip.isEmpty {
                Text(tip).font(.system(size: 12)).foregroundStyle(AE.textSecondary).padding(.bottom, 6)
            }
        }
        .background(AppBackground())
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
        .task { await load() }
    }

    // MARK: - 加载（磁盘硬缓存优先）

    private func load() async {
        let disk = PlazaCacheStore.load()
        let hardPacks = APIClient.cachedJSON(.emojiPacks)
            .map(APIClient.parseEmojiPacks) ?? []
        let cachedPacks = hardPacks.isEmpty ? disk.packs : hardPacks
        let hadCache = !cachedPacks.isEmpty
        await MainActor.run {
            packs = cachedPacks
            offline = false
            let at = max(disk.checkedAt, HardCache.savedAt(.emojiPacks))
            cacheHint = at > 0 ? "（更新于 \(Self.timeText(at))）" : ""
            loading = !hadCache
            failed = false
        }

        let fresh = try? await APIClient.emojiPacks(token: session.token)
        guard let fresh else {
            await MainActor.run {
                // 连不上：保留本地缓存，只有完全没有缓存时才显示失败页
                loading = false
                failed = !hadCache
                offline = hadCache
            }
            return
        }
        let sig = PlazaCacheStore.signature(packs: fresh)
        let changed = sig != disk.signature
        if changed {
            PlazaCacheStore.save(PlazaCacheStore.Payload(
                packs: fresh,
                signature: sig,
                checkedAt: Date().timeIntervalSince1970))
        }
        await MainActor.run {
            packs = fresh
            loading = false
            failed = false
            offline = false
            if !changed { cacheHint = "（内容未变）" }
        }
    }

    private static func timeText(_ epoch: Double) -> String {
        let d = Date(timeIntervalSince1970: epoch)
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: d)
    }

    // MARK: - 表情包列表

    private var emojiList: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 10) {
                if packs.isEmpty {
                    emptyText("广场还没有已上架的表情包")
                } else {
                    ForEach(Array(packs.enumerated()), id: \.element.id) { pair in
                        emojiPackRow(pair.element).staggerIn(min(pair.offset, 4))
                    }
                }
            }
            .padding(18)
        }
    }

    private func emojiPackRow(_ pack: APIClient.EmojiPack) -> some View {
        let open = expandedPack == pack.id
        return VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.easeInOut(duration: 0.18)) {
                expandedPack = open ? nil : pack.id
            } } label: {
                HStack(alignment: .center, spacing: 11) {
                    squareAvatar(pack.cover, scope: "pack:\(pack.id)")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pack.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                        if !pack.intro.isEmpty {
                            Text(pack.intro)
                                .font(.system(size: 12))
                                .foregroundStyle(AE.textSecondary)
                                .lineLimit(2)
                        }
                        Text("\(pack.count) 张 · 被使用 \(pack.useCount) 次")
                            .font(.system(size: 11))
                            .foregroundStyle(AE.textSecondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AE.textSecondary)
                }
            }
            .buttonStyle(.plain)

            if open && !pack.items.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                    ForEach(Array(pack.items.enumerated()), id: \.offset) { pair in
                        CachedRemoteImage(
                            url: resolveURL(pair.element),
                            scope: "pack:\(pack.id):\(pair.offset)"
                        ) {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(AE.accentSoft)
                        }
                        .frame(height: 62)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassCard(cornerRadius: AE.cardRadius, material: .regular, tintOpacity: 0.16)
    }

    // MARK: - 通用

    private func emptyText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
    }

    private func squareAvatar(_ path: String, scope: String) -> some View {
        CachedRemoteImage(url: resolveURL(path), scope: scope) {
            ZStack {
                AE.accentSoft
                Image(systemName: "sparkles").foregroundStyle(AE.textSecondary)
            }
        }
        .frame(width: 46, height: 46)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
}
