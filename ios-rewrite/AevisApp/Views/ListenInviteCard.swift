import Foundation
import SwiftUI
import UIKit

// MARK: - AI「想和你一起听」邀请卡（2026-12-14）
//
// 口径（用户已拍板，别再来回改）：
// 用户原话「AI 主动邀请的心跳加歌曲订阅，为什么是服务层层面的参与？又只是 AI 让用户
// 主动给你发一个，然后给他对那个。」
// ⇒ **不做心跳、不做房间订阅、不做实时状态同步**：单机单用户，播放器状态本来就在本机，
//   多端才需要订阅。AI 只在聊天里递一张卡片，用户点「一起听」就在本机进播放器 —— 零服务层。
//
// 整条链路只有三件事：
//   1. AI 的回复里带一段 `<listen_invite>{…}</listen_invite>` → `ListenInviteMarkup.split`
//      把它剥出来，正文照常当气泡，载荷落进 `Msg.invite`；
//   2. `ChatView` 里 `Msg.invite` 非空 → 渲染本文件的卡片（不是纯文本）；
//   3. 点「一起听」= 本地 `MusicPlayer.playInQueue` + 淡入播放页。
//
// ⚠️ 后端字段：`listen_invite` 目前**后端还没有**（全仓 grep 无此字段）。
//    客户端按上面的标签协议先跑通；后端补的时候只要把这段标签塞进 `text` 字段即可，
//    客户端一个字都不用改。后端没上线前走本地触发入口（歌卡长按 →「让 TA 邀请我一起听」）。

/// 邀请卡载荷。存进 `Msg.invite` 的就是 `encoded()` 出来的 JSON。
///
/// 字段名跟后端对齐用 snake_case（`song_id` / `name` / `artist` / `cover` / `reason`），
/// 与聊天接口里其它 JSON 字段（`persona_id` / `avatar_url`）同一套习惯。
///
/// 解析**不用 Codable**：`/v1` 的 JSON 手写得多（`LocalStore` / `APIClient` 都是
/// `JSONSerialization` + 字典），邀请卡又要尽量别因为「少一个 reason」整张卡失效 ——
/// 所以按字典宽松取值，`song_id` 认 `song_id`/`id`、字符串数字也认，缺字段给默认值。
struct ListenInviteInfo: Equatable {
    var songId: Int64
    var songName: String
    var artist: String
    var coverUrl: String
    /// TA 递卡片时说的那句理由（可空）。界面上最多两行，模型不参与渲染。
    var reason: String
    /// 2026-12-29：多音源邀请卡。老数据没有这两项 → 解码默认网易云 / 空 sourceID。
    var source: MusicSource = .netease
    var sourceID: String = ""

    init(songId: Int64, songName: String, artist: String = "",
         coverUrl: String = "", reason: String = "",
         source: MusicSource = .netease, sourceID: String = "") {
        self.songId = songId
        self.songName = songName
        self.artist = artist
        self.coverUrl = coverUrl
        self.reason = reason
        self.source = source
        self.sourceID = sourceID
    }

    /// 宽松解析：`song_id` / `id` 都认；数字、字符串数字都认；缺文本字段给空串。
    /// `id` 和 `name` 同时都没有 → nil（这不是一张能播的卡，别渲染空壳）。
    init?(json: [String: Any]) {
        func text(_ keys: String...) -> String {
            for k in keys {
                if let s = json[k] as? String {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { return t }
                }
            }
            return ""
        }
        func number(_ keys: String...) -> Int64 {
            for k in keys {
                if let n = json[k] as? NSNumber { return n.int64Value }
                if let s = json[k] as? String, let v = Int64(s) { return v }
            }
            return 0
        }
        let id = number("song_id", "songId", "id")
        let name = text("name", "song_name", "songName")
        guard id != 0 || !name.isEmpty else { return nil }
        songId = id
        songName = name
        artist = text("artist", "artists")
        coverUrl = text("cover", "cover_url", "coverUrl", "pic")
        reason = text("reason", "message", "note")
        let srcRaw = text("source")
        source = MusicSource(rawValue: srcRaw) ?? .netease
        sourceID = text("sourceID", "source_id")
    }

    /// 卡片副标题：「歌名 - 歌手」（会话列表预览也复用它）。
    var caption: String {
        let title = songName.isEmpty ? "这首歌" : songName
        return artist.isEmpty ? title : "\(title) - \(artist)"
    }

    /// 落盘 / 传参用：字段顺序固定（`sortedKeys`），同一条消息反复编码结果稳定。
    func encoded() -> String {
        var dict: [String: Any] = [
            "song_id": songId,
            "name": songName,
            "artist": artist,
            "cover": coverUrl,
            "reason": reason,
        ]
        if source != .netease {
            dict["source"] = source.rawValue
            dict["sourceID"] = sourceID
        }
        guard JSONSerialization.isValidJSONObject(dict),
              let data = try? JSONSerialization.data(withJSONObject: dict,
                                                     options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// 空串 / 坏 JSON 一律 nil —— 老消息（没有 `iv`）继续走普通气泡。
    static func decode(_ raw: String) -> ListenInviteInfo? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let data = text.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        return ListenInviteInfo(json: obj)
    }
}

// MARK: - AI 回复里的指令标记

/// `<listen_invite>{…}</listen_invite>` 的解析。
///
/// 为什么要剥出来：模型把 JSON 直接吐在气泡里是灾难（用户看到一坨花括号）。
/// 这里做两件事：**取出载荷** + **把整段标记从正文里删掉**（连带它占的那几行空行）。
/// 兼容三种写法（后端先上哪种都能吃）：
///   - `<listen_invite>{"song_id":1,…}</listen_invite>`（**默认协议**，客户端上下文里教模型的就是它）
///   - `[[listen_invite]]{"song_id":1,…}[[/listen_invite]]`
///   - 裸的 `listen_invite {"song_id":1,…}`（末尾没闭标签也能收）
enum ListenInviteMarkup {
    /// 开标签按「越具体越先排」的顺序写：`firstOpenTag` 取**最靠前**命中的那个，
    /// 所以 `<listen_invite>` 永远比裸的 `listen_invite` 先被选中（后者只是兜底）。
    static let openTags = ["<listen_invite>", "[[listen_invite]]", "[listen_invite]", "listen_invite"]
    static let closeTags = ["</listen_invite>", "[[/listen_invite]]", "[/listen_invite]"]

    /// 从一段 AI 回复里剥出邀请载荷。返回（去掉标记后的正文, 载荷）。
    /// 找不到 / JSON 坏了 → 原样返回正文 + nil（**绝不吞掉用户能看到的话**）。
    static func split(_ raw: String) -> (text: String, invite: ListenInviteInfo?) {
        guard let hit = firstOpenTag(in: raw) else { return (raw, nil) }
        let openRange = hit.0
        let afterOpen = openRange.upperBound
        guard let jsonStart = raw[afterOpen...].firstIndex(of: "{"),
              let jsonEnd = jsonObjectEnd(in: raw, from: jsonStart) else { return (raw, nil) }
        let json = String(raw[jsonStart...jsonEnd])
        guard let info = ListenInviteInfo.decode(json) else { return (raw, nil) }

        // 闭标签（可选）：紧跟在 JSON 后面才吃，别把后面正文一起删了
        var end = raw.index(after: jsonEnd)
        let tail = raw[end...]
        for tag in closeTags where tail.hasPrefix(tag) {
            end = raw.index(end, offsetBy: tag.count)
            break
        }
        // 标记本身也可能占了几行（模型习惯空一行），一起收掉
        var head = String(raw[raw.startIndex..<openRange.lowerBound])
        var rest = String(raw[end...])
        while rest.hasPrefix("\n") || rest.hasPrefix("\r") || rest.hasPrefix(" ") { rest.removeFirst() }
        while head.hasSuffix("\n") || head.hasSuffix("\r") || head.hasSuffix(" ") { head.removeLast() }
        let text = head.isEmpty ? rest : (rest.isEmpty ? head : head + "\n" + rest)
        return (text, info)
    }

    /// 找第一个开标签（三种写法里谁先出现用谁）。
    private static func firstOpenTag(in raw: String) -> (Range<String.Index>, String)? {
        var best: (Range<String.Index>, String)?
        for tag in openTags {
            guard let r = raw.range(of: tag) else { continue }
            if best == nil || r.lowerBound < best!.0.lowerBound { best = (r, tag) }
        }
        return best
    }

    /// 从 `{` 开始找配对的 `}`：跳过字符串里的括号（歌名里带 `{` 也不会切错）。
    private static func jsonObjectEnd(in raw: String, from start: String.Index) -> String.Index? {
        var depth = 0
        var inString = false
        var escaped = false
        var i = start
        while i < raw.endIndex {
            let ch = raw[i]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
            } else {
                if ch == "\"" { inString = true }
                else if ch == "{" { depth += 1 }
                else if ch == "}" {
                    depth -= 1
                    if depth == 0 { return i }
                }
            }
            i = raw.index(after: i)
        }
        return nil
    }
}

// MARK: - 「已接受」标记（重启 App / 重进聊天页仍然记得）

/// 为什么不用 `@State`：聊天页退出再进来 `@State` 就没了，卡片按钮会变回「一起听」，
/// 用户会以为再点一次能切歌。按「角色 + 歌」存一个本机标记，最省事也最准。
enum ListenInviteAcceptance {
    static func key(persona: String, song: Int64) -> String {
        "aevisListenInviteAccepted_\(persona)_\(song)"
    }

    static func isAccepted(persona: String, song: Int64) -> Bool {
        guard song > 0 else { return false }
        return UserDefaults.standard.bool(forKey: key(persona: persona, song: song))
    }

    static func markAccepted(persona: String, song: Int64) {
        guard song > 0 else { return }
        UserDefaults.standard.set(true, forKey: key(persona: persona, song: song))
    }
}

// MARK: - 卡片气泡

/// 「TA 想和你一起听」卡片：外观跟歌卡（`MusicCardBubble`）同一套底/描边/封面，
/// 但信息结构不同 —— 上面一行邀请标题 + 自绘双人图标，中间歌名/歌手/那句理由，
/// 底部一个主按钮（点了就进播放器，点过变「一起听着」并禁用）。
struct ListenInviteCard: View {
    let info: ListenInviteInfo
    /// 已经点过（本页 @State 命中）或本机标记过 → 按钮禁用
    let accepted: Bool
    var onAccept: () -> Void

    private let cardWidth: CGFloat = 258

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                // 自绘 stroke 图标：和播放页「一起听」是同一个 .personDouble（工程统一，不用 SF Symbol）
                AEIcon(name: .personDouble, size: 14, lineWidth: 1.5)
                    .foregroundStyle(AE.accent)
                Text("TA 想和你一起听")
                    .font(.ae(size: 12.5, weight: .semibold))
                    .foregroundStyle(AE.accent)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                // 复用歌卡的封面（同一份 MusicArtworkCache，不重复下载）
                MusicCardCover(urlText: info.coverUrl, songID: info.songId)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text(artist)
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                    if !reason.isEmpty {
                        Text(reason)
                            .font(.ae(size: 10.5))
                            .foregroundStyle(AE.textSecondary.opacity(0.9))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button(action: onAccept) {
                HStack(spacing: 5) {
                    AEIcon(name: .personDouble, size: 13, lineWidth: 1.5)
                    Text(accepted ? "一起听着" : "一起听")
                        .font(.ae(size: 13, weight: .semibold))
                }
                .foregroundStyle(accepted ? AE.textSecondary : Color.white)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(accepted ? AE.accentSoft : AE.accentDeep)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(accepted)
            .accessibilityLabel(accepted ? "正在和 TA 一起听 \(title)" : "和 TA 一起听 \(title)")
            .accessibilityAddTraits(.isButton)
        }
        .padding(12)
        .frame(width: cardWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.adaptive(dark: Color.hex(0x1E2028).opacity(0.94),
                                     light: Color.white.opacity(0.88)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AE.textSecondary.opacity(0.16), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        let t = info.songName.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "这首歌" : t
    }

    private var artist: String {
        let a = info.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? "未知歌手" : a
    }

    private var reason: String {
        info.reason.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
