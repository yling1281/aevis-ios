import SwiftUI
import Foundation
import UIKit

// MARK: - 聊天页「音乐」：+ 面板选歌分享 + AI 音乐工具（2026-12-14）
//
// 用户原话（零砚）：「加号处再加一个音乐，可以在里面直接点内容分享给他……点内容的话，
// 得再做一个二级菜单，就是分享给他……他也能试听，一起听啊，这些工具都没给他」。
//
// 本文件三块内容：
//   1. `ChatMusicAction` / `ChatMusicMarkup` / `ChatMusicRunner` —— AI 的音乐工具协议。
//      为什么是标签而不是 OpenAI function calling：这个工程的 `/v1/llm/chat` 链路只回文本
//      （客户端没有工具调用循环），而 `ListenInviteCard` 的 `<listen_invite>{…}</listen_invite>`
//      已经用同一套「模型吐标记 → 客户端剥掉并执行」跑通了。这里沿用同一套思路：
//      模型在回复里单独放一行 `<music_action>{…}</music_action>`，客户端剥掉后本地执行
//      （试听 / 暂停 / 继续 / 下一首 / 上一首 / 切到和对方一起听），标记永不漏进气泡。
//      一起听邀请仍走已有的 `<listen_invite>{…}</listen_invite>`（见 `ListenInviteCard.swift`）。
//   2. `ChatMusicPickerView` —— 「+」面板 →「音乐」页：正在播放 / 队列、我喜欢的音乐 / 我的歌单
//      （登录网易云后）、搜歌。数据全部走现成的 `MusicPlayer` / `NeteaseAPI` / `NeteaseSession`。
//   3. `ChatMusicActionCard` —— 点某一首歌后的**二级菜单**：主按钮「分享给他」（不会一点就直发），
//      另有「试听一下」「取消」和一句可选附言。

// MARK: - AI 音乐动作协议

struct ChatMusicAction: Equatable {
    /// preview / pause / resume / next / prev / together
    var action: String
    /// preview 用：搜什么（「歌名 歌手」）
    var keyword: String
    /// preview 用：已知网易云歌曲 id（> 0 时不再搜索）
    var songId: Int64
    var name: String
    var artist: String
    var cover: String
}

/// `<music_action>{…}</music_action>` 的解析。
///
/// 与 `ListenInviteMarkup` 同款约定：坏 JSON / 缺闭合花括号一律只删标记本身、绝不吞正文；
/// 解析成功的动作从正文里整段移除，返回（干净正文, 动作列表）。
enum ChatMusicMarkup {
    static let openTag = "<music_action>"
    static let closeTag = "</music_action>"

    static func split(_ raw: String) -> (text: String, actions: [ChatMusicAction]) {
        guard !raw.isEmpty else { return (raw, []) }
        var text = raw
        var actions: [ChatMusicAction] = []
        var loops = 0
        while loops < 8, let open = text.range(of: openTag) {
            loops += 1
            guard let brace = text[open.upperBound...].firstIndex(of: "{"),
                  let end = objectEnd(in: text, from: brace) else {
                // 没有可解析的 JSON（模型漏写 / 写残）：删到闭标签或行尾，别让标记漏进气泡；
                // 只删这一行以内，绝不把后面的正文吃掉。
                var cut = text[open.lowerBound...].firstIndex(of: "\n") ?? text.endIndex
                if let close = text.range(of: closeTag, range: open.lowerBound..<cut) {
                    cut = close.upperBound
                }
                if cut <= open.lowerBound { cut = open.upperBound }
                text.removeSubrange(open.lowerBound..<cut)
                continue
            }
            let json = String(text[brace...end])
            var cutEnd = text.index(after: end)
            if text[cutEnd...].hasPrefix(closeTag) {
                cutEnd = text.index(cutEnd, offsetBy: closeTag.count)
            }
            if let one = action(from: json) { actions.append(one) }
            text.removeSubrange(open.lowerBound..<cutEnd)
        }
        if text.contains(closeTag) {
            text = text.replacingOccurrences(of: closeTag, with: "")
        }
        return (text, actions)
    }

    /// 宽松解析一条动作：`action` / `act` / `cmd` 都认；数字、字符串数字都认。
    /// 没有 action 字段 → nil（不认识的标记不执行）。
    static func action(from json: String) -> ChatMusicAction? {
        guard let data = json.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        func textOf(_ keys: String...) -> String {
            for k in keys {
                if let s = obj[k] as? String {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { return t }
                }
            }
            return ""
        }
        func number(_ keys: String...) -> Int64 {
            for k in keys {
                if let n = obj[k] as? NSNumber { return n.int64Value }
                if let s = obj[k] as? String, let v = Int64(s) { return v }
            }
            return 0
        }
        let act = textOf("action", "act", "cmd").lowercased()
        guard !act.isEmpty else { return nil }
        return ChatMusicAction(action: act,
                               keyword: textOf("keyword", "query", "q"),
                               songId: number("song_id", "songId", "id"),
                               name: textOf("name", "song", "title"),
                               artist: textOf("artist", "artists"),
                               cover: textOf("cover", "cover_url", "pic"))
    }

    /// 从 `{` 开始找配对的 `}`（跳过字符串里的括号，歌名带 `{` 也不会切错）。
    private static func objectEnd(in raw: String, from start: String.Index) -> String.Index? {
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

/// 执行模型发起的音乐动作（全部落在本机唯一的 `MusicPlayer.shared` 上，不问服务端）。
@MainActor
enum ChatMusicRunner {
    /// 返回给用户看的一行提示（没有就空串）。单条失败不影响后面的动作；最多执行 3 条。
    static func run(_ actions: [ChatMusicAction], personaID: String) async -> String {
        let player = MusicPlayer.shared
        var notes: [String] = []
        for a in actions.prefix(3) {
            switch a.action {
            case "pause":
                guard player.song != nil else {
                    notes.append("现在没有在放歌")
                    continue
                }
                if player.isPlaying { player.pause() }
                notes.append("已暂停")
            case "resume":
                guard let cur = player.song else {
                    notes.append("现在没有在放歌")
                    continue
                }
                if !player.isPlaying { player.resume() }
                notes.append("继续播放《\(cur.name)》")
            case "next":
                guard !player.queue.isEmpty else {
                    notes.append("播放列表是空的")
                    continue
                }
                player.next()
                notes.append("已切到下一首")
            case "prev":
                guard !player.queue.isEmpty else {
                    notes.append("播放列表是空的")
                    continue
                }
                player.previous()
                notes.append("已切回上一首")
            case "together":
                guard let cur = player.song else {
                    notes.append("先放一首歌才能一起听")
                    continue
                }
                // 与 `acceptListenInvite` 写同一对本机键：播放页读它们进入「一起听」双头像态，
                // `ChatView.listeningContextLine()` 也靠它们判断要不要把正在听什么告诉模型。
                UserDefaults.standard.set(true, forKey: "aevisMusicTogether")
                if !personaID.isEmpty {
                    UserDefaults.standard.set(personaID, forKey: "aevisMusicPersonaID")
                }
                notes.append("已切到和 TA 一起听《\(cur.name)》")
            case "preview", "play":
                if let note = await preview(a) { notes.append(note) }
            default:
                break
            }
        }
        return notes.joined(separator: " · ")
    }

    /// 「试听」：有真实 song_id 就直接放那首；否则按 keyword / name 搜网易云第一首来放。
    private static func preview(_ a: ChatMusicAction) async -> String? {
        var song: NeteaseSong?
        if a.songId > 0 {
            var cover = a.cover
            if cover.hasPrefix("http://") {
                cover = "https://" + String(cover.dropFirst("http://".count))
            }
            song = NeteaseSong(id: a.songId,
                               name: a.name.isEmpty ? "这首歌" : a.name,
                               artist: a.artist,
                               album: "",
                               durationMs: 0,
                               cover: URL(string: cover),
                               fee: 0)
        }
        if song == nil {
            let raw = a.keyword.isEmpty ? a.name : a.keyword
            let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return "没说要听哪首" }
            song = (try? await NeteaseAPI.search(keyword: q, limit: 1))?.first
        }
        guard let target = song else { return "没搜到这首歌" }
        await MusicPlayer.shared.playInQueue([target], startAt: 0)
        return "正在试听《\(target.name)》"
    }
}

// MARK: - 「+」面板 →「音乐」页

/// 聊天页「+ → 音乐」：列出现成的歌曲来源，点一首歌交给上层弹二级菜单（`ChatMusicActionCard`）。
///
/// 数据源（全部复用，不新建 store）：
///   · 顶部四个平台胶囊（网易云 / QQ音乐 / 酷狗 / 汽水音乐）——选哪个平台就列哪个平台的歌单、搜哪个平台的歌；
///   · 正在播放 + 播放队列 —— `MusicPlayer.shared`（四平台都在，本地导入没有可分享的 id 才排除）；
///   · 我喜欢的音乐 / 我的歌单 —— 网易云走 `NeteaseAPI.userPlaylists + playlistSongs`；
///     QQ音乐 / 酷狗 / 汽水走 `MusicSourceRouter.minePlaylists + minePlaylistTracks`（各打各的上游）；
///   · 搜歌 —— `MusicSourceRouter.search(keyword:source:)`（四家各自直连，未登录也能用）。
///
/// 2026-12-17 四平台分享：QQ/酷狗/汽水的歌曲 `id` 是稳定负摘要、源内 id 在 `sourceID`，
/// 这里不再用 `id > 0` 过滤（旧实现会把这三家全挡掉），统一用 `shareable(_:)` 判断。
struct ChatMusicPickerView: View {
    /// 当前会话角色名（空态文案用）
    let personaName: String
    /// 点某一首歌 → 上层弹二级菜单（「分享给他 / 试听一下 / 取消」）
    var onPick: (NeteaseSong) -> Void

    @ObservedObject private var player = MusicPlayer.shared
    @ObservedObject private var nc = NeteaseSession.shared
    @ObservedObject private var center = MusicSourceCenter.shared
    @ObservedObject private var accounts = MusicAccountStore.shared

    /// 当前挑歌的音源（首帧对齐全局「当前音源」，之后以用户在这里点的平台胶囊为准）
    @State private var source: MusicSource = .netease
    @State private var didInitSource = false

    /// 歌单（统一结构：网易云的 `NeteasePlaylist` 与另外三家的 `MinePlaylist` 都映射成它）
    private struct PickerList: Identifiable, Equatable {
        let id: String
        let name: String
        let isLiked: Bool
    }

    @State private var playlists: [PickerList] = []
    @State private var activePlaylistID: String = ""
    @State private var songs: [NeteaseSong] = []
    @State private var loading = false
    @State private var tip = ""

    @State private var query = ""
    @State private var results: [NeteaseSong] = []
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    /// 登录 sheet：网易云走现有 `NeteaseLoginSheet`，另外三家走四平台统一的 `MusicSourceLoginSheet`
    @State private var loginTarget: MusicSource?

    /// 搜索词（去空白后的当前输入框内容；结果只认它）
    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 当前音源是否已登录（网易云继续看 `NeteaseSession`；其余看多账号的当前账号）
    private var loggedIn: Bool {
        if source == .netease { return nc.loggedIn }
        return center.loginState(for: source).loggedIn || accounts.activeAccount(for: source) != nil
    }

    /// 一首歌能不能拿来分享 / 试听：网易云看正数 id；QQ/酷狗/汽水看源内字符串 id（sourceID）。
    /// 本地导入（source == .netease、id 为负）没有可分享的 id，排除。
    private func shareable(_ s: NeteaseSong) -> Bool {
        if s.source == .netease { return s.id > 0 }
        return !s.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 跨平台去重键：音源 + 源内 id（各家的 id 空间互相独立，不能只看数字 id）
    private func songKey(_ s: NeteaseSong) -> String {
        s.source.rawValue + "|" + (s.sourceID.isEmpty ? String(s.id) : s.sourceID)
    }

    /// 正在播放 + 播放队列（四平台都收，按「音源 + 源内 id」去重，最多 20 首）
    private var recent: [NeteaseSong] {
        var seen = Set<String>()
        var out: [NeteaseSong] = []
        var all: [NeteaseSong] = []
        if let cur = player.song { all.append(cur) }
        all.append(contentsOf: player.queue)
        for s in all where shareable(s) {
            if seen.insert(songKey(s)).inserted { out.append(s) }
        }
        return Array(out.prefix(20))
    }

    private var activePlaylistName: String {
        playlists.first { $0.id == activePlaylistID }?.name ?? "我的歌单"
    }

    /// 错误 → 一句人话（上游真实 msg 优先；拿不到再用调用方给的兜底文案）
    private func errorText(_ error: Error, fallback: String) -> String {
        if let e = error as? NeteaseError, let t = e.errorDescription, !t.isEmpty { return t }
        if let e = error as? MusicSourceError, let t = e.errorDescription, !t.isEmpty { return t }
        if let t = (error as? LocalizedError)?.errorDescription, !t.isEmpty { return t }
        return fallback
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            sourceBar
            searchBar

            if !trimmed.isEmpty {
                songSection(title: searching ? "正在搜索…" : "\(source.title) · 搜索结果",
                            songs: results,
                            emptyText: searching ? "" : (tip.isEmpty ? "没搜到这首歌" : tip))
            } else {
                if !recent.isEmpty {
                    songSection(title: "正在播放 / 最近", songs: recent, emptyText: "",
                                showSourceTag: true)
                }
                if loggedIn {
                    playlistChips
                    songSection(title: activePlaylistName,
                                songs: songs,
                                emptyText: loading ? "正在读取歌曲…" : tip)
                } else {
                    loginCard
                }
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 26)
        // 首帧对齐全局「当前音源」；之后切平台胶囊 → `source` 变 → task(id:) 自动重载
        .task(id: source) {
            if !didInitSource {
                didInitSource = true
                if center.current != source {
                    source = center.current
                    return
                }
            }
            await reloadForSource()
        }
        // 登录 / 切号成功（多账号 store 发布变化）→ 立刻刷新当前平台的歌单
        .onChange(of: accounts.activeIDs) { _ in
            Task { await reloadMine(force: true) }
        }
        .onChange(of: nc.loggedIn) { value in
            guard source == .netease else { return }
            if value {
                Task { await reloadMine(force: true) }
            } else {
                playlists = []
                songs = []
                activePlaylistID = ""
                tip = ""
            }
        }
        .onChange(of: query) { value in scheduleSearch(value) }
        .onDisappear { searchTask?.cancel() }
        .sheet(item: $loginTarget) { target in
            if target == .netease {
                NeteaseLoginSheet()
            } else {
                // 四平台统一的登录面板（QQ音乐 / 酷狗 / 汽水音乐扫码 / 官方网页登录都在这）
                MusicSourceLoginSheet()
            }
        }
    }

    // MARK: 四个平台切换

    /// 平台胶囊：网易云 / QQ音乐 / 酷狗 / 汽水音乐。选中态用平台主题色（QQ黄底配深色字，其余白字），
    /// 已登录的平台在名字后带一个小对勾，登录回来一眼能看到。
    private var sourceBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MusicSource.allCases) { src in
                    let on = src == source
                    let signed = center.loginState(for: src).loggedIn
                    Button {
                        guard !on else { return }
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                        to: nil, from: nil, for: nil)
                        source = src
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(on ? src.themeIconColor : src.themeColor)
                                .frame(width: 7, height: 7)
                            Text(src.title)
                                .font(.ae(size: 12, weight: on ? .semibold : .medium))
                                .foregroundStyle(on ? src.themeIconColor : AE.textPrimary)
                                .lineLimit(1)
                            if signed {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.ae(size: 10, weight: .semibold))
                                    .foregroundStyle(on ? src.themeIconColor.opacity(0.9)
                                                        : src.themeColor.opacity(0.9))
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(
                            Capsule().fill(on ? src.themeColor : src.themeColor.opacity(0.10))
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(src.title)\(signed ? "，已登录" : "，未登录")")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 14)
        }
    }

    // MARK: 搜索栏

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.ae(size: 13, weight: .medium))
                .foregroundStyle(AE.textSecondary)
            TextField("搜歌名 / 歌手，挑一首分享或试听", text: $query)
                .font(.ae(size: 13.5))
                .foregroundStyle(AE.textPrimary)
                .submitLabel(.search)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.ae(size: 15))
                        .foregroundStyle(AE.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .glassSurface(cornerRadius: 12, tint: AE.accent, fillOpacity: 0.08, darkFillOpacity: 0.14)
        .padding(.horizontal, 14)
    }

    // MARK: 我的歌单（登录当前音源后：网易云 / QQ音乐 / 酷狗 / 汽水各列各的）

    private var playlistChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(playlists) { pl in
                    let on = pl.id == activePlaylistID
                    Button {
                        guard pl.id != activePlaylistID else { return }
                        activePlaylistID = pl.id
                        songs = []
                        tip = ""
                        let current = source
                        Task { await loadSongs(pl.id, source: current) }
                    } label: {
                        HStack(spacing: 4) {
                            if pl.isLiked {
                                Image(systemName: "heart.fill")
                                    .font(.ae(size: 9.5, weight: .semibold))
                                    .foregroundStyle(on ? source.themeIconColor : source.themeColor)
                            }
                            Text(pl.name)
                                .font(.ae(size: 12.5, weight: on ? .semibold : .regular))
                                .foregroundStyle(on ? source.themeIconColor : AE.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(
                            Capsule().fill(on ? source.themeColor : source.themeColor.opacity(0.12))
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(pl.name)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 14)
        }
    }

    // MARK: 歌曲列表

    @ViewBuilder
    private func songSection(title: String, songs list: [NeteaseSong], emptyText: String,
                             showSourceTag: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 14)
            if list.isEmpty {
                if !emptyText.isEmpty {
                    Text(emptyText)
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
            } else {
                LazyVStack(spacing: 2) {
                    ForEach(list) { song in
                        Button {
                            // 正在搜歌时键盘是弹起的：先收起键盘，二级菜单才不会被键盘盖住
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                            to: nil, from: nil, for: nil)
                            onPick(song)
                        } label: {
                            songRow(song, showSourceTag: showSourceTag)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func songRow(_ song: NeteaseSong, showSourceTag: Bool) -> some View {
        HStack(spacing: 10) {
            MusicCardCover(urlText: song.cover?.absoluteString ?? "",
                           songID: song.id, tint: song.source.themeColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.name.isEmpty ? "这首歌" : song.name)
                    .font(.ae(size: 14, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                Text(song.artist.isEmpty ? "未知歌手" : song.artist)
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if showSourceTag {
                // 跨平台混排（正在播放 / 最近）标出来自哪个平台，免得分享错源
                Text(song.source.title)
                    .font(.ae(size: 9.5, weight: .semibold))
                    .foregroundStyle(song.source.themeColor)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(Capsule().fill(song.source.themeColor.opacity(0.12)))
            }
            Image(systemName: "chevron.right")
                .font(.ae(size: 11, weight: .semibold))
                .foregroundStyle(AE.textSecondary.opacity(0.6))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(song.name)，\(song.artist)\(showSourceTag ? "，\(song.source.title)" : "")")
        .accessibilityAddTraits(.isButton)
    }

    private var loginCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("登录\(source.loginTitle)，就能把「我喜欢的音乐」和自己的歌单直接分享给\(personaName)")
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                to: nil, from: nil, for: nil)
                loginTarget = source
            } label: {
                Text("登录\(source.loginTitle)")
                    .font(.ae(size: 12.5, weight: .semibold))
                    .foregroundStyle(source.themeIconColor)
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(source.themeColor, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("登录\(source.loginTitle)")
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
    }

    // MARK: 加载

    /// 切平台：先清掉上一个平台的歌单 / 歌曲 / 搜索结果（别串源），再按新平台重载。
    @MainActor
    private func reloadForSource() async {
        playlists = []
        songs = []
        activePlaylistID = ""
        results = []
        tip = ""
        loading = false
        searching = false
        searchTask?.cancel()
        let q = trimmed
        if !q.isEmpty {
            // 搜索框里还有词 → 按新平台重搜
            searching = true
            await runSearch(q)
        } else {
            await reloadMine(force: true)
        }
    }

    /// 拉「我的歌单」：网易云走 `NeteaseAPI`，QQ音乐 / 酷狗 / 汽水走 `MusicSourceRouter.minePlaylists`。
    @MainActor
    private func reloadMine(force: Bool) async {
        guard trimmed.isEmpty else { return }
        let current = source
        guard loggedIn else {
            playlists = []
            songs = []
            activePlaylistID = ""
            loading = false
            return
        }
        if !force, !playlists.isEmpty { return }
        loading = true
        tip = ""
        playlists = []
        songs = []
        activePlaylistID = ""
        do {
            let lists: [PickerList]
            if current == .netease {
                var uid = nc.uid
                if uid.isEmpty {
                    // 只有 cookie 没有 uid（早版本登录过 / 资料还没回）→ 先补一次资料
                    _ = await NeteaseAPI.refreshProfile()
                    nc.refresh()
                    uid = nc.uid
                }
                guard !uid.isEmpty else {
                    loading = false
                    tip = "网易云账号还没同步好，稍后再试"
                    return
                }
                lists = try await NeteaseAPI.userPlaylists(uid: uid, limit: 30).map {
                    PickerList(id: String($0.id), name: $0.name, isLiked: false)
                }
            } else {
                lists = try await MusicSourceRouter.minePlaylists(source: current).map {
                    PickerList(id: $0.id, name: $0.name, isLiked: $0.isLiked)
                }
            }
            // 等回来时用户可能已经切了平台 —— 只认当前平台的结果
            guard current == source, trimmed.isEmpty else { return }
            playlists = lists
            tip = ""
            if let first = lists.first {
                activePlaylistID = first.id
                await loadSongs(first.id, source: current)
            } else {
                loading = false
                tip = current == .netease ? "这个账号还没有歌单" : "\(current.title)没有可分享的歌单"
            }
        } catch {
            guard current == source, trimmed.isEmpty else { return }
            loading = false
            tip = errorText(error, fallback: "这次没拉到你的歌单，稍后再试")
        }
    }

    /// 打开某个歌单的曲目：网易云用 Int64 歌单 id；其它三家用 `MinePlaylist.id`（不透明字符串）。
    @MainActor
    private func loadSongs(_ id: String, source current: MusicSource) async {
        loading = true
        tip = ""
        // 切歌单时先清空：别让新歌单标题下面还挂着上一个歌单的歌
        songs = []
        do {
            let rows: [NeteaseSong]
            if current == .netease {
                rows = try await NeteaseAPI.playlistSongs(id: Int64(id) ?? 0, limit: 120)
            } else {
                rows = try await MusicSourceRouter.minePlaylistTracks(source: current, id: id)
            }
            guard current == source, activePlaylistID == id else { return }
            songs = rows
            if rows.isEmpty { tip = "这个歌单里暂时没拉到歌" }
        } catch {
            guard current == source, activePlaylistID == id else { return }
            songs = []
            tip = errorText(error, fallback: "这个歌单暂时拉不到歌曲")
        }
        loading = false
    }

    private func scheduleSearch(_ value: String) {
        searchTask?.cancel()
        let q = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            searching = false
            results = []
            tip = ""
            // 清空搜索框 → 回到歌单（只补拉一次，歌单还在就直接复用）
            if loggedIn { Task { await reloadMine(force: false) } }
            return
        }
        searching = true
        results = []
        tip = ""
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            await runSearch(q)
        }
    }

    /// 搜当前音源（四家各自直连；网易云 provider 内部自带备用路线）。
    @MainActor
    private func runSearch(_ q: String) async {
        let current = source
        do {
            let rows = try await MusicSourceRouter.search(keyword: q, source: current, limit: 20)
            // 结果回来时用户可能已经改了词 / 切了平台 —— 只认当前那个
            guard current == source, q == trimmed else { return }
            results = rows
            searching = false
            tip = rows.isEmpty ? "没搜到这首歌" : ""
        } catch {
            if Task.isCancelled { return }
            guard current == source, q == trimmed else { return }
            results = []
            searching = false
            tip = errorText(error, fallback: "搜索失败，检查网络后再试")
        }
    }
}

// MARK: - 点歌后的二级菜单（主按钮：分享给他）

/// 二级操作区：确认歌 + 可选附言 + 主按钮「分享给他」，另有「试听一下」「取消」。
/// 由 `ChatView` 的 `plusPanel` 以整张 sheet 级别的浮层呈现（不跟着 ScrollView 滚走）。
struct ChatMusicActionCard: View {
    let song: NeteaseSong
    let personaName: String
    @Binding var note: String
    var onShare: () -> Void
    var onPreview: () -> Void
    var onCancel: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.34)
                .ignoresSafeArea()
                .onTapGesture { onCancel() }

            VStack(spacing: 12) {
                Capsule()
                    .fill(AE.textSecondary.opacity(0.35))
                    .frame(width: 36, height: 4)

                HStack(spacing: 10) {
                    MusicCardCover(urlText: song.cover?.absoluteString ?? "", songID: song.id)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.name.isEmpty ? "这首歌" : song.name)
                            .font(.ae(size: 15, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                        Text(song.artist.isEmpty ? "未知歌手" : song.artist)
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                TextField("想对 \(personaName) 说点什么（可选）", text: $note)
                    .font(.ae(size: 14))
                    .foregroundStyle(AE.textPrimary)
                    .autocorrectionDisabled(true)
                    .padding(.horizontal, 12)
                    .frame(height: 42)
                    .glassSurface(cornerRadius: 12, tint: AE.accent, fillOpacity: 0.08, darkFillOpacity: 0.16)

                Button(action: onShare) {
                    Text("分享给他")
                        .font(.ae(size: 15, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(AE.accentDeep)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("分享给他")

                HStack(spacing: 10) {
                    Button(action: onPreview) {
                        Text("试听一下")
                            .font(.ae(size: 13.5, weight: .medium))
                            .foregroundStyle(AE.textPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .glassSurface(cornerRadius: 12, tint: AE.accent,
                                          fillOpacity: 0.08, darkFillOpacity: 0.16)
                    }
                    .buttonStyle(.plain)

                    Button(action: onCancel) {
                        Text("取消")
                            .font(.ae(size: 13.5, weight: .medium))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .glassSurface(cornerRadius: 12, tint: AE.accent,
                                          fillOpacity: 0.08, darkFillOpacity: 0.16)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(Color.adaptive(dark: Color.hex(0x1C2030), light: Color.white).opacity(0.96))
                    .shadow(color: Color.black.opacity(0.16), radius: 18, y: 6)
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
