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
///   · 正在播放 + 播放队列 —— `MusicPlayer.shared`（只留网易云歌曲：本地导入的没有可分享的 id）；
///   · 我喜欢的音乐 / 我创建与收藏的歌单 —— 登录网易云后 `NeteaseAPI.userPlaylists` + `playlistSongs`；
///   · 搜歌 —— `NeteaseAPI.search`（未登录也能用）。
struct ChatMusicPickerView: View {
    /// 当前会话角色名（空态文案用）
    let personaName: String
    /// 点某一首歌 → 上层弹二级菜单（「分享给他 / 试听一下 / 取消」）
    var onPick: (NeteaseSong) -> Void

    @ObservedObject private var player = MusicPlayer.shared
    @ObservedObject private var nc = NeteaseSession.shared

    @State private var playlists: [NeteasePlaylist] = []
    @State private var activePlaylistID: Int64 = 0
    @State private var songs: [NeteaseSong] = []
    @State private var loading = false
    @State private var tip = ""

    @State private var query = ""
    @State private var results: [NeteaseSong] = []
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var showLogin = false

    /// 搜索词（去空白后的当前输入框内容；结果只认它）
    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 正在播放 + 播放队列（去重、只留网易云歌曲、最多 20 首）
    private var recent: [NeteaseSong] {
        var seen = Set<Int64>()
        var out: [NeteaseSong] = []
        var all: [NeteaseSong] = []
        if let cur = player.song { all.append(cur) }
        all.append(contentsOf: player.queue)
        for s in all where s.id > 0 {
            if seen.insert(s.id).inserted { out.append(s) }
        }
        return Array(out.prefix(20))
    }

    private var activePlaylistName: String {
        playlists.first { $0.id == activePlaylistID }?.name ?? "我的歌单"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            searchBar

            if !trimmed.isEmpty {
                songSection(title: searching ? "正在搜索…" : "搜索结果",
                            songs: results,
                            emptyText: searching ? "" : (tip.isEmpty ? "没搜到这首歌" : tip))
            } else {
                if !recent.isEmpty {
                    songSection(title: "正在播放 / 最近", songs: recent, emptyText: "")
                }
                if nc.loggedIn {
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
        .task { await loadMine() }
        .onChange(of: nc.loggedIn) { value in
            if value {
                Task { await loadMine() }
            } else {
                playlists = []
                songs = []
                activePlaylistID = 0
                tip = ""
            }
        }
        .onChange(of: query) { value in scheduleSearch(value) }
        .onDisappear { searchTask?.cancel() }
        .sheet(isPresented: $showLogin) { NeteaseLoginSheet() }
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

    // MARK: 我的歌单（登录网易云后）

    private var playlistChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(playlists) { pl in
                    let on = pl.id == activePlaylistID
                    Button {
                        guard pl.id != activePlaylistID else { return }
                        activePlaylistID = pl.id
                        Task { await loadSongs(pl.id) }
                    } label: {
                        Text(pl.name)
                            .font(.ae(size: 12.5, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? Color.white : AE.textSecondary)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(
                                Capsule().fill(on ? AE.accentDeep : AE.accent.opacity(0.10))
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
        }
    }

    // MARK: 歌曲列表

    @ViewBuilder
    private func songSection(title: String, songs list: [NeteaseSong], emptyText: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
                .padding(.horizontal, 14)
            if list.isEmpty {
                if !emptyText.isEmpty {
                    Text(emptyText)
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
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
                            songRow(song)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func songRow(_ song: NeteaseSong) -> some View {
        HStack(spacing: 10) {
            MusicCardCover(urlText: song.cover?.absoluteString ?? "", songID: song.id)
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
            Image(systemName: "chevron.right")
                .font(.ae(size: 11, weight: .semibold))
                .foregroundStyle(AE.textSecondary.opacity(0.6))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(song.name)，\(song.artist)")
        .accessibilityAddTraits(.isButton)
    }

    private var loginCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("登录网易云，就能把「我喜欢的音乐」和自己的歌单直接分享给\(personaName)")
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button { showLogin = true } label: {
                Text("登录网易云")
                    .font(.ae(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(AE.accentDeep, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
    }

    // MARK: 加载

    @MainActor
    private func loadMine() async {
        guard nc.loggedIn else {
            playlists = []
            songs = []
            return
        }
        if !playlists.isEmpty { return }
        loading = true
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
        do {
            let list = try await NeteaseAPI.userPlaylists(uid: uid, limit: 30)
            playlists = list
            tip = ""
            if let first = list.first {
                activePlaylistID = first.id
                await loadSongs(first.id)
            } else {
                loading = false
                tip = "这个账号还没有歌单"
            }
        } catch {
            loading = false
            tip = "这次没拉到你的歌单，稍后再试"
        }
    }

    @MainActor
    private func loadSongs(_ id: Int64) async {
        loading = true
        tip = ""
        // 切歌单时先清空：别让新歌单标题下面还挂着上一个歌单的歌
        songs = []
        do {
            songs = try await NeteaseAPI.playlistSongs(id: id, limit: 120)
            if songs.isEmpty { tip = "这个歌单里暂时没拉到歌" }
        } catch {
            songs = []
            tip = "这个歌单暂时拉不到歌曲"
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
            return
        }
        searching = true
        tip = ""
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            await runSearch(q)
        }
    }

    @MainActor
    private func runSearch(_ q: String) async {
        do {
            let rows = try await NeteaseAPI.search(keyword: q, limit: 20)
            // 结果回来时用户可能已经改了词 —— 只认当前输入框里那个
            guard q == trimmed else { return }
            results = rows
            searching = false
            tip = rows.isEmpty ? "没搜到这首歌" : ""
        } catch {
            if Task.isCancelled { return }
            guard q == trimmed else { return }
            results = []
            searching = false
            tip = "搜索失败，检查网络后再试"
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
