import Foundation

/// 「把这首歌分享给 AI」时的那一份**完整快照**。
///
/// ## 为什么要有这个结构体（用户 2026-12 点名）
/// 用户原话：「分享的时候只发卡片，发不出文字消息」「要让模型真的知道这首歌在唱什么」。
///
/// 一次分享其实有**三处**要读同一份内容：
/// 1. 聊天里那张**卡片**（封面 / 歌名 / 歌手 / 时长）；
/// 2. 紧跟其后的**一条文本消息**（「《歌名》- 歌手」）—— 和卡片是**同一个动作**产生的；
/// 3. 喂给**模型**的上下文（歌名、歌手、专辑、时长、当前进度、**整首歌词**）。
///
/// 以前这三样各写各的：卡片里有的模型不知道、模型知道的卡片不显示，
/// 而且增加一项信息就要改三处。现在只有 `SongShare.make(...)` 一处组装，
/// 谁要什么都从它取 —— **别再在别的文件里另拼一份**。
struct SongShare: Codable, Equatable, Identifiable {

    /// 歌词全文最多带这么多字喂给模型。
    ///
    /// 网易部分歌曲的歌词带翻译、带多行时间轴，正文能到一两万字 ——
    /// 全塞进提示词既贵又挤掉对话本身。这个上限够唱完整首歌（一般 60~80 行）。
    static let lyricLimit = 7000

    var id = UUID()
    /// 网易云的歌曲 id（之后要「就着这首歌」继续聊时还认得出是哪首）。
    var songID: String
    var title: String
    var artist: String
    var album: String
    /// 这首歌有多长（秒）。接口偶尔给 0，那是"不知道"，不是"零秒"。
    var duration: Double
    /// 分享这一刻放到哪儿了（秒）。
    var progress: Double
    /// 封面地址。存字符串而不是 `URL` —— 存档 / 上云都按字符串走，最省事。
    var coverURLString: String?
    /// 分享那一刻正唱到的那一句（没有歌词时是空串）。
    var currentLine: String
    /// 歌词全文（`[mm:ss.xx]` 时间轴那套，原样保留）。可能为空。
    var lyrics: String
    var at = Date()

    // MARK: - 给人看的

    /// 那条文本消息的内容：「《晴天》- 周杰伦」。
    var caption: String {
        let name = artist.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "《\(title)》" : "《\(title)》- \(name)"
    }

    var coverURL: URL? {
        guard let coverURLString, !coverURLString.isEmpty else { return nil }
        return URL(string: coverURLString)
    }

    /// 卡片上那一行小字：「网易云音乐 · 4:29」。
    var subtitle: String {
        var parts: [String] = []
        if !album.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(album) }
        if duration > 0 { parts.append(Self.clock(duration)) }
        return parts.isEmpty ? "网易云音乐" : parts.joined(separator: " · ")
    }

    // MARK: - 给模型看的

    /// 喂给模型的**完整**上下文（歌名 / 歌手 / 专辑 / 时长 / 进度 / 整首歌词）。
    ///
    /// ⚠️ 只在这一处拼。多拼一份就会出现「两处说法不一样」——
    ///    以前 ta 收到的只有「你正在听《X》」一句，等于不知道歌里在唱什么。
    var modelContext: String {
        var lines: [String] = []
        lines.append("我把我正在听的这首歌分享给你了，你可以就着它跟我聊：")
        lines.append("· 歌名：\(title)")
        lines.append("· 歌手：\(artist.isEmpty ? "（没写）" : artist)")
        if !album.isEmpty { lines.append("· 专辑：\(album)") }
        if duration > 0 {
            lines.append("· 时长：\(Self.clock(duration))（分享时放到 \(Self.clock(progress))）")
        }
        if !currentLine.isEmpty {
            lines.append("· 分享时正唱到：「\(currentLine)」")
        }

        let trimmed = lyrics.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            lines.append("（这首歌没取到歌词，别假装你看过歌词。）")
        } else {
            let capped = trimmed.count > Self.lyricLimit
                ? String(trimmed.prefix(Self.lyricLimit)) + "\n…（后面还有，先截到这里）"
                : trimmed
            lines.append("· 歌词全文（`[分:秒.毫秒]` 是时间轴）：")
            lines.append(capped)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 组装

    /// 从播放器当下的状态做一份快照。**唯一**的组装入口。
    static func make(
        track: MusicTrack,
        progress: Double,
        duration: Double,
        lyric: String,
        currentLine: String?
    ) -> SongShare {
        SongShare(
            songID: track.id,
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: duration > 0 ? duration : track.duration,
            progress: progress.isFinite && progress > 0 ? progress : 0,
            coverURLString: track.coverURL?.absoluteString,
            currentLine: currentLine ?? "",
            lyrics: lyric
        )
    }

    /// `4:29` 这种写法。非有限值 / 负数一律当 0。
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - 落进聊天记录

/// 把一份 `SongShare` 落成聊天里的**两条**消息：卡片 + 文本。
///
/// ## 为什么是两条、而且必须同一个动作
/// 用户 2026-12 的原话：「先插入卡片气泡，紧接着自动发一条文本消息」。
/// 卡片负责好看（封面 + 歌名），文本负责**可读、可复制、可被搜索**，
/// 也顺手给了模型一句人话。两条分开画，但**由一次点击产生** —— 别拆成两次发送。
///
/// ⚠️ 顺序不能反：先卡片、后文本。反过来的话聊天气泡上会出现
///    「一句话 + 一张卡片」这种倒过来的观感。
@MainActor
enum SongShareStore {

    /// 落进**当前会话**。返回卡片那条消息的 id。
    @discardableResult
    static func append(_ share: SongShare) -> UUID {
        let cardID = ChatStore.shared.appendSongShare(share)
        // 第二条：一句人话。走普通文本消息 —— 它会出现在会话列表预览里，
        // 也能被长按复制、被搜索。
        ChatStore.shared.append(ChatMessage(role: .user, text: share.caption))
        return cardID
    }
}
