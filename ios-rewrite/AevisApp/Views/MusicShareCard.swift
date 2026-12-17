import SwiftUI
import UIKit

// MARK: - 分享卡片载荷（2026-12-13）
//
// 用户原话：「分享音乐的气泡你是不是没做啊？……应该是分享是直接就是分享这个气泡加那个，
// 就是还要发一条消息啥的」。以前点角色只是把网易云链接塞进剪贴板，让用户自己去聊天里粘贴；
// 现在点角色 = 直接往那个角色的会话里插一条**卡片消息**（`Msg.music` 存这份 JSON），
// 并由 `ChatView` 立刻触发一轮回复。
//
// 2026-12-17 四平台分享：卡片载荷补上 `sourceID`（QQ songmid / 酷狗 FileHash / 汽水 track_id），
// 这样卡片点按播放、长按「复制链接」都能按各自音源还原出真实歌曲，不再只有网易云能通。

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

    /// 源内字符串 id（2026-12-17 四平台分享）：QQ `songmid` / 酷狗 `FileHash` / 汽水 `track_id`。
    /// 这三家的 `id` 只是 `MusicDirectParse.stableID` 的稳定负摘要（仅作缓存键 / 比较），
    /// 真正能取播放地址、拼分享链接的是这个字符串。网易云留空 → 用 `id`。
    /// Optional：老存档卡片没有这个键 → nil。
    var sourceID: String? = nil

    /// 卡片上显示的来源（老卡片兜底网易云）
    var sourceOrNetease: MusicSource { source ?? .netease }

    /// 源内字符串 id（去空白后的值）：非网易云就是 `sourceID`；网易云回落成 `"\(id)"`。
    var resolvedSourceID: String {
        let raw = (sourceID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty { return raw }
        if sourceOrNetease == .netease, id > 0 { return String(id) }
        return ""
    }

    /// 这张卡片有没有可播放 / 可分享的源内 id。
    /// 网易云（含老卡片）看正数 `id`；QQ音乐 / 酷狗 / 汽水必须带 `sourceID`。
    var hasPlayableTarget: Bool {
        if sourceOrNetease == .netease { return id > 0 }
        return !(sourceID ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 四平台公开网页分享链接（只按 `MusicTrack` / 卡片已有字段拼，不请求后端）：
    /// - 网易云：`https://music.163.com/song?id=<id>`
    /// - QQ音乐：`https://y.qq.com/n/ryqq/songDetail/<songmid>`
    /// - 酷狗：`https://www.kugou.com/song/#hash=<FileHash>`
    /// - 汽水：`https://music.douyin.com/qishui/share/track?track_id=<track_id>`
    /// 取不到源内 id → nil（不硬编一条打不开的链接）。
    var shareLink: String? {
        let sid = resolvedSourceID
        guard !sid.isEmpty else { return nil }
        let safe = Self.encodeSegment(sid)
        switch sourceOrNetease {
        case .netease: return "https://music.163.com/song?id=\(safe)"
        case .qq: return "https://y.qq.com/n/ryqq/songDetail/\(safe)"
        case .kugou: return "https://www.kugou.com/song/#hash=\(safe)"
        case .soda: return "https://music.douyin.com/qishui/share/track?track_id=\(safe)"
        }
    }

    /// id 只留 URL 安全字符（songmid / hash / track_id 都是字母数字；防脏数据把链接拼坏）
    private static func encodeSegment(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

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

extension MusicCardInfo {
    /// 从播放链路 / 选歌列表的 `NeteaseSong` 构造卡片载荷（四个音源共用这一条口径）。
    /// 源内字符串 id（QQ songmid / 酷狗 hash / 汽水 track_id）跟着卡片一起存下来。
    init(song: NeteaseSong, duration: Double? = nil, lyric: String? = nil) {
        let sid = song.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(id: song.id,
                  name: song.name.isEmpty ? "这首歌" : song.name,
                  artist: song.artist,
                  cover: song.cover?.absoluteString ?? "",
                  duration: duration,
                  lyric: lyric,
                  source: song.source,
                  sourceID: sid.isEmpty ? nil : sid)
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
///
/// 2026-12-17 四平台统一观感：
/// - 卡片描边 / 左上角淡染 / 第三行平台点 全部取同一份平台主题色 —— 四家只差一个主题色，版式完全一致；
/// - 平台名用 semibold 主题色 + 小圆点，一眼能看出是哪个平台的歌；
/// - 标题 / 歌手都单行截断（`.truncationMode(.tail)`），长歌名不撑破 236 宽；
/// - 封面支持负 id（QQ/酷狗/汽水的稳定负摘要）与按 URL 摘要的键，四家封面都能出图，拿不到才走主题色占位。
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
            MusicCardCover(urlText: info.cover, songID: info.id, tint: source.themeColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(artist)
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                // 截图里最后那行小字：平台主题色圆点 + 音源名 + 「分享」
                HStack(spacing: 4) {
                    Circle()
                        .fill(source.themeColor)
                        .frame(width: 5, height: 5)
                    Text(source.title)
                        .font(.ae(size: 9.5, weight: .semibold))
                        .foregroundStyle(source.themeColor)
                    Text("· 分享")
                        .font(.ae(size: 9.5))
                        .foregroundStyle(AE.textSecondary.opacity(0.85))
                }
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
            .shadow(color: source.themeColor.opacity(0.32), radius: 4, y: 1.5)
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .frame(width: cardWidth, height: cardHeight)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.adaptive(dark: Color.hex(0x1E2028).opacity(0.94),
                                         light: Color.white.opacity(0.88)))
                // 四平台统一的「音源色」淡染：左上角一点平台主题色，不抢文字
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [source.themeColor.opacity(0.14),
                                                  source.themeColor.opacity(0.0)],
                                         startPoint: .topLeading,
                                         endPoint: .bottomTrailing))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(source.themeColor.opacity(0.22), lineWidth: 0.6)
        )
        // 截图上整块都能点：点哪儿都开始播
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture { onPlay() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(source.title) 歌曲 \(title)，\(artist)")
        .accessibilityHint("点按播放")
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
/// 拿不到图就画主题色 / `AE.accentSoft` 底 + 音符占位，**不转圈**（转圈在聊天里像没加载完）。
///
/// ⚠️ 2026-12-14 从 `private` 放开到模块内：AI 邀请卡（`Views/ListenInviteCard.swift`）
/// 复用的就是这张封面 —— 两张卡必须同一份缓存、同一个圆角，别另写一份「差不多的」。
///
/// 2026-12-17 四平台：QQ音乐 / 酷狗 / 汽水的歌曲 id 是**负数**（稳定摘要），
/// 旧实现 `songID > 0` 才给缓存键 → 这三家的封面永远被挡成占位。现在任何非 0 的 id 都给键，
/// id 为 0 时退回按 URL 摘要；占位底色可传 `tint`（平台主题色），不传保持原来的 `AE.accentSoft`。
struct MusicCardCover: View {
    let urlText: String
    let songID: Int64
    var tint: Color? = nil

    @State private var image: UIImage?

    private var url: URL? {
        let t = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t.hasPrefix("//") { return URL(string: "https:" + t) }
        if t.hasPrefix("http://") { return URL(string: "https://" + t.dropFirst("http://".count)) }
        return URL(string: t)
    }

    /// 缓存键：非 0 的 id 一律可用（含负数稳定摘要）；没有 id 时按封面 URL 摘要。
    private var cacheKey: String {
        if songID != 0 { return MusicArtworkCache.songKey(songID) }
        if let url { return MusicArtworkCache.urlKey(url) }
        return ""
    }

    /// 封面地址变了也要重拉（同一首歌换了更清晰的封面）
    private var taskKey: String { "\(songID)|\(urlText)" }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    if let tint {
                        tint.opacity(0.14)
                    } else {
                        AE.accentSoft
                    }
                    Image(systemName: "music.note")
                        .font(.ae(size: 17, weight: .medium))
                        .foregroundStyle((tint ?? AE.textSecondary).opacity(0.75))
                }
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(AE.textSecondary.opacity(0.10), lineWidth: 0.5)
        )
        .task(id: taskKey) { await load() }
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
