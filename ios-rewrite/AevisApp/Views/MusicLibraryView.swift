import SwiftUI
import UniformTypeIdentifiers

// MARK: - 我的音乐库（spec §11）
//
// ⚠️ 这一页**只有本机导入的音频**，和网易云的收藏 / 歌单 / 排行榜是两个世界。
// 用户原话：「那个本地音乐库是本地上传的，不是网易云，谢谢」——
// 旧版把 `player.queue`（网易云的歌）也混进这个列表，所以里面出现了「0 首本地」
// 却还列着网易云歌曲的怪状态。现在只读 `MusicStore.localTracks`。
//
// 入口：音乐首页右下「我的音乐库」；列表行右侧「+」从文件导入（m4a / mp3 / aac / wav / flac）。

struct MusicLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = MusicPlayer.shared
    @ObservedObject private var store = MusicStore.shared

    @State private var query = ""
    @State private var importing = false
    @State private var bindTrack: LocalAudioTrack?
    @State private var showBind = false
    @State private var importError = ""

    /// 只有本机导入的这几种格式，**并且文件真的还在**
    ///
    /// `MusicStore.load()` 已经会自愈剔除失效条目；这里再兜一层：万一文件是
    /// 本次启动之后才被清掉的（系统清沙盒 / iCloud 回收 / 用户在「文件」里删了），
    /// 界面也不该冒出点了没反应的幽灵行。
    private var alive: [LocalAudioTrack] {
        store.localTracks.filter { store.url(for: $0) != nil }
    }

    private var tracks: [LocalAudioTrack] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return alive }
        return alive.filter {
            $0.name.lowercased().contains(q) || $0.artist.lowercased().contains(q)
        }
    }

    private var lyricCount: Int { alive.filter { store.hasLyrics($0.id) }.count }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    // 启动时自愈剔掉过幽灵条目 → 明说一句，别让用户以为列表「自己少了东西」
                    if store.prunedCount > 0 {
                        Text("已自动隐藏 \(store.prunedCount) 条失效记录（文件不在这台设备上）")
                            .font(.system(size: 10.5))
                            .foregroundStyle(AE.textSecondary.opacity(0.85))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !importError.isEmpty {
                        Text(importError)
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.warm)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if alive.isEmpty {
                        emptyState
                    } else {
                        searchField
                        if tracks.isEmpty {
                            Text("没搜到，换个关键词试试")
                                .font(.system(size: 12.5))
                                .foregroundStyle(AE.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 30)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(tracks.indices, id: \.self) { index in
                                    rowView(tracks[index])
                                    if index != tracks.count - 1 {
                                        Divider().opacity(0.35).padding(.leading, 66)
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .glassCard(cornerRadius: 20)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 30)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppBackground())
        .aeEdgeSwipeBack { dismiss() }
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
        .sheet(isPresented: $showBind) {
            MusicLyricBindSheet(song: bindTrack.map(Self.song(from:)))
        }
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 10) {
            // 真正的返回箭头（不是「×」）：圆形浅底 + chevron.left + 44×44 命中区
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

            Text("我的音乐库")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(AE.textPrimary)

            Spacer(minLength: 0)

            Button { importing = true } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(AE.textPrimary.opacity(0.06)))
                    .overlay(Circle().stroke(AE.textSecondary.opacity(0.14), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("导入本地音频")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("本机导入")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(AE.textPrimary)
            Text("\(alive.count) 首 · \(lyricCount) 首绑了歌词 · 只存在这台设备上")
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note.list")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(AE.textSecondary.opacity(0.55))
            Text("还没有导入本地音乐")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Text("从「文件」里挑一个音频（m4a / mp3 / aac / wav / flac），拷进 App 后就能离线听。网易云的歌请去「网易云」那个入口。")
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
            Button { importing = true } label: {
                Text("从文件导入")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(AE.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .padding(.horizontal, 12)
        .glassCard(cornerRadius: 20)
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

    private func rowView(_ track: LocalAudioTrack) -> some View {
        let current = player.song?.id == track.id
        return HStack(spacing: 11) {
            cover(for: track)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(current ? Color.hex(0xE15C6B) : AE.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    if current {
                        WaveformIcon()
                    }
                    Text(subtitle(track))
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if store.hasLyrics(track.id) {
                Text("歌词")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.hex(0x2E7D52))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.hex(0x87D9A9).opacity(0.28), in: Capsule())
            } else {
                Button { bindTrack = track; showBind = true } label: {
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
        .onTapGesture { player.playLocal(track) }
        .contextMenu {
            Button("下一首播放") { player.enqueueNext(Self.song(from: track)) }
            Button("删除本地文件", role: .destructive) { store.removeLocal(track) }
        }
    }

    private func subtitle(_ track: LocalAudioTrack) -> String {
        let dur = track.durationMs > 0
            ? String(format: "%02d:%02d", Int(track.durationMs / 1000) / 60, Int(track.durationMs / 1000) % 60)
            : "--:--"
        return "本地音频 · \(dur)"
    }

    @ViewBuilder private func cover(for track: LocalAudioTrack) -> some View {
        // 本地音频没有封面：按文件名 hash 生成柔和渐变块（歌曲行看起来不空）
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Self.gradient(for: track.name))
            .frame(width: 44, height: 44)
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.9))
            }
    }

    private static func song(from track: LocalAudioTrack) -> NeteaseSong {
        NeteaseSong(id: track.id, name: track.name, artist: track.artist,
                    album: "本地音频", durationMs: track.durationMs, cover: nil, fee: 0)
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
}
