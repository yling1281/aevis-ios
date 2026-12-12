import SwiftUI
import UniformTypeIdentifiers

// MARK: - 我的音乐库（spec §11）
//
// 整页覆盖（从 `MusicView` 的「我的音乐库」入口进来）。
// 左侧「×」关，右侧「+」从文件导入音频（m4a / mp3 / aac / wav / flac）。
// 列表里当前播放那首 → 歌名红色 + 声波；右侧胶囊：有歌词「歌词」（浅绿）/ 无歌词「绑定歌词」（浅蓝）。

struct MusicLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = MusicPlayer.shared
    @ObservedObject private var store = MusicStore.shared

    @State private var query = ""
    @State private var importing = false
    @State private var bindSong: NeteaseSong?
    @State private var showBind = false
    @State private var importError = ""

    /// 列表行：本地音频和队列里的网易云歌混在一起展示
    private struct Row: Identifiable {
        let song: NeteaseSong
        let local: LocalAudioTrack?
        var id: Int64 { song.id }
    }

    private var localIDs: Set<Int64> { Set(store.localTracks.map { $0.id }) }

    private var allRows: [Row] {
        var rows: [Row] = store.localTracks.map { track in
            Row(song: NeteaseSong(id: track.id, name: track.name, artist: track.artist,
                                  album: "本地音频", durationMs: track.durationMs, cover: nil, fee: 0),
                local: track)
        }
        for song in player.queue where !localIDs.contains(song.id) {
            if rows.contains(where: { $0.id == song.id }) { continue }
            rows.append(Row(song: song, local: nil))
        }
        return rows
    }

    private var filtered: [Row] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return allRows }
        return allRows.filter {
            $0.song.name.lowercased().contains(q) || $0.song.artist.lowercased().contains(q)
        }
    }

    private var lyricCount: Int {
        allRows.filter { store.hasLyrics($0.id) }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("我的音乐库")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(AE.textPrimary)
                        Text("\(allRows.count) 首歌 · \(lyricCount) 首有歌词")
                            .font(.system(size: 12))
                            .foregroundStyle(AE.textSecondary)
                    }

                    searchField

                    if !importError.isEmpty {
                        Text(importError)
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.warm)
                    }

                    if filtered.isEmpty {
                        Text(query.isEmpty ? "还没有歌。右上角「+」从文件导入本地音频，或先去网易云挑几首。"
                                           : "没搜到，换个关键词试试")
                            .font(.system(size: 12.5))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 30)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(filtered.indices, id: \.self) { index in
                                rowView(filtered[index], index: index)
                                if index != filtered.count - 1 {
                                    Divider().opacity(0.35).padding(.leading, 66)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .glassCard(cornerRadius: 20)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 30)
            }
        }
        .background(AppBackground())
        .aeSwipeBack { dismiss() }
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { @MainActor in
                    if let track = await store.importAudio(from: url) {
                        importError = ""
                        player.playLocal(track)
                    } else {
                        importError = "这个文件导入失败（只支持 m4a / mp3 / aac / wav / flac）"
                    }
                }
            case .failure(let error):
                importError = error.localizedDescription
            }
        }
        .sheet(isPresented: $showBind) { MusicLyricBindSheet(song: bindSong) }
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .frame(width: 34, height: 34)
                    .glassSurface(in: Circle(), material: .ultraThinMaterial)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")

            Spacer(minLength: 0)

            Button { importing = true } label: {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .frame(width: 34, height: 34)
                    .glassSurface(in: Circle(), material: .ultraThinMaterial)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("导入本地音频")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AE.textSecondary)
            TextField("搜索歌名、歌手", text: $query)
                .font(.system(size: 13.5))
                .foregroundStyle(AE.textPrimary)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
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
        .padding(.vertical, 10)
        .background(AE.accentSoft.opacity(0.7), in: Capsule())
    }

    // MARK: 行

    private func rowView(_ row: Row, index: Int) -> some View {
        let current = player.song?.id == row.id
        return HStack(spacing: 11) {
            cover(for: row)

            VStack(alignment: .leading, spacing: 2) {
                Text(row.song.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(current ? Color.hex(0xE15C6B) : AE.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    if current {
                        WaveformIcon()
                    }
                    Text(subtitle(row.song))
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if store.hasLyrics(row.id) {
                Text("歌词")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.hex(0x2E7D52))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.hex(0x87D9A9).opacity(0.28), in: Capsule())
            } else {
                Button { bindSong = row.song; showBind = true } label: {
                    Text("绑定歌词")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.hex(0x2F5E9E))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.hex(0x8FC4F0).opacity(0.30), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture { play(row: row) }
        .contextMenu {
            Button("下一首播放") { player.enqueueNext(row.song) }
            if let local = row.local {
                Button("删除本地文件", role: .destructive) { store.removeLocal(local) }
            }
        }
    }

    private func subtitle(_ song: NeteaseSong) -> String {
        let dur = song.durationMs > 0 ? song.durationText : "--:--"
        return "\(song.artist) · \(dur)"
    }

    @ViewBuilder private func cover(for row: Row) -> some View {
        if let url = row.song.cover {
            CoverImage(url: url, size: 44, radius: 10)
        } else {
            // 无封面：按歌名 hash 生成柔和渐变块（截图里就是这种彩色模糊块）
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Self.gradient(for: row.song.name))
                .frame(width: 44, height: 44)
                .overlay {
                    Image(systemName: "music.note")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.9))
                }
        }
    }

    private static func gradient(for name: String) -> LinearGradient {
        var hash = 5381
        for byte in name.utf8 { hash = (hash &* 33) &+ Int(byte) }
        let a = Double(abs(hash) % 360) / 360
        let b = Double(abs(hash / 7) % 360) / 360
        return LinearGradient(
            colors: [
                Color(hue: a, saturation: 0.45, brightness: 0.95),
                Color(hue: b, saturation: 0.55, brightness: 0.78)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    // MARK: 动作

    @MainActor
    private func play(row: Row) {
        if let local = row.local {
            player.playLocal(local)
            return
        }
        let songs = filtered.filter { $0.local == nil }.map { $0.song }
        let index = songs.firstIndex { $0.id == row.id } ?? 0
        Task { await player.playInQueue(songs, startAt: index) }
    }
}
