import SwiftUI
import UIKit

// MARK: - 分享卡片载荷（2026-12-13）
//
// 用户原话：「分享音乐的气泡你是不是没做啊？……应该是分享是直接就是分享这个气泡加那个，
// 就是还要发一条消息啥的」。以前点角色只是把网易云链接塞进剪贴板，让用户自己去聊天里粘贴；
// 现在点角色 = 直接往那个角色的会话里插一条**卡片消息**（`Msg.music` 存这份 JSON），
// 并由 `ChatView` 立刻触发一轮回复。

/// 分享卡片的载荷。存进 `Msg.music` 的就是 `encoded()` 出来的 JSON。
struct MusicCardInfo: Codable, Equatable {
    var id: Int64
    var name: String
    var artist: String
    var cover: String

    /// 分享那一刻的快照，**只给模型看**（界面上不画）。
    ///
    /// 2026-12（合并旧工程 `SongShare.modelContext` 的做法）：用户要的是「TA 真的知道
    /// 我分享的这首歌唱的是什么」。只塞一句「分享了歌曲《X》- Y」的话，TA 只能顺着歌名瞎聊。
    /// ⇒ 分享时把时长和整首歌词一起存进卡片，`ChatView` 拼 payload 时再展开
    /// （见 `ChatView.modelContent(for:)`）。
    ///
    /// ⚠️ 两个字段都是 **Optional**：老存档的卡片 JSON 里没有这两个键，
    ///    合成出来的 `init(from:)` 用 `decodeIfPresent`，缺了就是 nil，**不会读崩**。
    var duration: Double? = nil
    var lyric: String? = nil

    /// 分享来源的音源（2026-12-16 多音源）。同样是 Optional：老存档卡片没有这个键
    /// → 解码得到 nil → 按网易云处理（老版本只有网易云一个音源）。
    var source: MusicSource? = nil

    /// 卡片上显示的来源（老卡片兜底网易云）
    var sourceOrNetease: MusicSource { source ?? .netease }

    /// 卡片那句「《歌名》- 歌手」（列表预览 / 卡片副标题共用）。
    var caption: String {
        let title = name.isEmpty ? "这首歌" : name
        return artist.isEmpty ? title : "\(title) - \(artist)"
    }

    func encoded() -> String {
        let enc = JSONEncoder()
        // 字段顺序固定（排序键），方便排查 + 同一条消息反复编码结果稳定
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(self),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    /// `raw` 空串 / 坏 JSON 一律返回 nil —— 老消息（没有 `mu`）继续走普通文本气泡。
    static func decode(_ raw: String) -> MusicCardInfo? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(MusicCardInfo.self, from: data)
    }
}

/// 分享给某个角色后的通知：`ChatView` 收到就把卡片接进会话，并让 TA 回一条。
enum MusicShareInbox {
    static let arrived = Notification.Name("aevisMusicShareArrived")
}

extension MusicSource {
    /// 平台主题色（分享卡片播放圆键 / 音源标识点共用）。色值定义在 Core 的 `themeHex`。
    var themeColor: Color { Color.hex(themeHex) }
    /// 主题色圆键上的图标色（QQ音乐黄底用深色图标，其余白图标）
    var themeIconColor: Color { Color.hex(themeIconHex) }
}

// MARK: - 聊天里的音乐卡片气泡

/// 卡片外观（照用户给的截图）：236×72 圆角 16，左封面 52、中间三行字、右侧播放圆键。
/// 整块可点 —— 点了就把这首歌塞进播放器队列开始放。
///
/// 2026-12-16 多音源：
/// - 第三行 `♪ 网易云 · 一起听` → `♪ <音源名> · 分享`（分享来源是哪个平台就显示哪个）；
/// - 右侧播放圆键不再写死红色 → 用对应平台的主题色（网易云红 / QQ音乐黄 / 酷狗蓝 / 汽水绿）。
struct MusicCardBubble: View {
    let info: MusicCardInfo
    let mine: Bool
    var onPlay: () -> Void

    private let cardWidth: CGFloat = 236
    private let cardHeight: CGFloat = 72

    /// 这张卡片的来源音源（老卡片没有 source → 网易云）
    private var source: MusicSource { info.sourceOrNetease }

    var body: some View {
        HStack(spacing: 10) {
            MusicCardCover(urlText: info.cover, songID: info.id)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                Text(artist)
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
                // 截图里最后那行小字：来源音源名 + 「分享」
                Text("♪ \(source.title) · 分享")
                    .font(.ae(size: 9.5))
                    .foregroundStyle(AE.textSecondary.opacity(0.85))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ZStack {
                Circle().fill(source.themeColor)
                Image(systemName: "play.fill")
                    .font(.ae(size: 11, weight: .semibold))
                    .foregroundStyle(source.themeIconColor)
            }
            .frame(width: 30, height: 30)
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .frame(width: cardWidth, height: cardHeight)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.adaptive(dark: Color.hex(0x1E2028).opacity(0.94),
                                     light: Color.white.opacity(0.88)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AE.textSecondary.opacity(0.16), lineWidth: 0.5)
        )
        // 截图上整块都能点：点哪儿都开始播
        .contentShape(Rectangle())
        .onTapGesture { onPlay() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("歌曲 \(title)，\(artist)")
        .accessibilityAddTraits(.isButton)
    }

    private var title: String {
        let t = info.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "这首歌" : t
    }

    private var artist: String {
        let a = info.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? "未知歌手" : a
    }
}

/// 卡片左侧封面：52×52、圆角 10，走 `MusicArtworkCache` 的硬缓存（内存 → 磁盘 → 网络）。
/// 拿不到图就画 `AE.accentSoft` 底 + 音符占位，**不转圈**（转圈在聊天里像没加载完）。
///
/// ⚠️ 2026-12-14 从 `private` 放开到模块内：AI 邀请卡（`Views/ListenInviteCard.swift`）
/// 复用的就是这张封面 —— 两张卡必须同一份缓存、同一个圆角，别另写一份「差不多的」。
struct MusicCardCover: View {
    let urlText: String
    let songID: Int64

    @State private var image: UIImage?

    private var url: URL? {
        let t = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t.hasPrefix("//") { return URL(string: "https:" + t) }
        if t.hasPrefix("http://") { return URL(string: "https://" + t.dropFirst("http://".count)) }
        return URL(string: t)
    }

    private var cacheKey: String {
        songID > 0 ? MusicArtworkCache.songKey(songID) : ""
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    AE.accentSoft
                    Image(systemName: "music.note")
                        .font(.ae(size: 17, weight: .medium))
                        .foregroundStyle(AE.textSecondary.opacity(0.7))
                }
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .task(id: cacheKey) { await load() }
    }

    private func load() async {
        guard let url, !cacheKey.isEmpty else { image = nil; return }
        if let hit = MusicArtworkCache.shared.memoryImage(for: cacheKey) {
            image = hit
            return
        }
        // 52pt @3x ≈ 156px，别为一张小图解码整张大封面
        image = await MusicArtworkCache.shared.image(for: cacheKey, url: url, maxPixel: 180)
    }
}
