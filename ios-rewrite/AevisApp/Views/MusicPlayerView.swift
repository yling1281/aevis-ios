import SwiftUI
import UIKit

// MARK: - 播放页（spec §4）
//
// 整页覆盖、从下往上（`fullScreenCover`）。三种形态同一页面里切换：
// - 封面态：大封面 + `作曲：X`
// - 歌词态：逐行滚动，当前行白色加粗，越远越模糊；点歌词 seek，长按收进喜欢的句子
// - 单句态：大封面 + 封面下只显示当前一句
//
// 背景 = 封面高斯模糊 + 黑 0.45 遮罩。控制条三态共用。

struct MusicPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = MusicPlayer.shared
    @ObservedObject private var store = MusicStore.shared

    private enum Mode { case cover, lyrics, single }

    @State private var mode: Mode = .cover
    @State private var dragging = false
    @State private var dragFraction: Double = 0
    @State private var toast = ""
    @State private var showQueue = false
    @State private var showAnnotations = false
    /// 网易云解析出来的歌词文档（逐行 + 作词作曲）。**不用歌手名兜底**。
    @State private var doc: MusicLyricDocument?
    /// 背景大图（本地缓存优先，不在每次打开时重新拉）
    @State private var backdropImage: UIImage?

    /// 歌词行：优先用播放页自己拉到的那份（解析更全），退回本机存的（手动绑定的 LRC）
    private var lines: [MusicLyricLine] {
        if let doc, !doc.lines.isEmpty { return doc.lines }
        return store.lines(for: player.song?.id)
    }
    private var currentIndex: Int? { MusicLRC.index(in: lines, at: player.elapsed) }
    private var total: Double {
        player.duration > 0 ? player.duration : (player.song?.seconds ?? 0)
    }
    private var fraction: Double { dragging ? dragFraction : player.progress }
    private var showSeconds: Double { dragging ? dragFraction * total : player.elapsed }

    var body: some View {
        ZStack {
            backdrop

            VStack(spacing: 0) {
                topBar
                content
                Spacer(minLength: 0)
                bottomBar
            }
        }
        .background(Color.black)
        .aeEdgeSwipeBack { dismiss() }
        .sheet(isPresented: $showQueue) { MusicQueueSheet() }
        .sheet(isPresented: $showAnnotations) {
            MusicAnnotationSheet(songID: player.song?.id, songName: player.song?.name ?? "")
        }
        .overlay(alignment: .bottom) { toastView }
        .task(id: player.song?.id) { await loadLyricsAndArtwork() }
    }

    // MARK: 背景

    private var backdrop: some View {
        ZStack {
            Color.hex(0x14141A)
            if let image = backdropImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .blur(radius: 60)
                    .opacity(0.9)
            }
            Color.black.opacity(0.45)
        }
        .ignoresSafeArea()
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 12) {
            // 标准导航返回（不是「收起」箭头）：圆形浅底 + chevron.left + 44×44。
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.white.opacity(0.14)))
                    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            VStack(spacing: 1) {
                Text(player.song?.name ?? "还没有选歌")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(player.song?.artist ?? "未知歌手")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)

            Button { showAnnotations = true } label: {
                Image(systemName: "text.bubble")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("批注本")
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
    }

    // MARK: 三种形态

    private var content: some View {
        Group {
            switch mode {
            case .cover: coverState
            case .lyrics: lyricState
            case .single: singleState
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        // 形态切换：只在**竖向**滑动时切，且歌词态交给 ScrollView 自己滚（不然歌词滚不动）
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    guard mode != .lyrics else { return }
                    let dy = value.translation.height
                    let dx = value.translation.width
                    guard abs(dy) > abs(dx) * 1.5 else { return }
                    if dy < -44 {
                        withAnimation(.easeInOut(duration: 0.22)) { mode = .lyrics }
                    } else if dy > 44 {
                        withAnimation(.easeInOut(duration: 0.22)) { mode = .cover }
                    }
                }
        )
    }

    private var coverState: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 12)
            CoverImage(url: player.song?.cover, size: 300, radius: 16,
                       cacheKey: player.song.map { MusicArtworkCache.songKey($0.id) })
                .shadow(color: Color.black.opacity(0.35), radius: 24, y: 12)
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.22)) { mode = .lyrics }
                }
            Text(creditLine)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.55))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Text("点封面看歌词，往下滑收起")
                .font(.system(size: 10.5))
                .foregroundStyle(Color.white.opacity(0.32))
        }
        .padding(.bottom, 8)
    }

    /// `作词：X　作曲：X`：**只显示网易云 LRC 里真实解析到的**。
    /// 解析不到就不显示这一行（绝不拿歌手名糊），退回专辑名。
    private var creditLine: String {
        if let doc, !doc.writerLine.isEmpty { return doc.writerLine }
        if let doc, !doc.creditSummary.isEmpty { return doc.creditSummary }
        guard let song = player.song else { return "" }
        return song.album.isEmpty ? "" : "专辑：\(song.album)"
    }

    private var lyricState: some View {
        ZStack {
            if lines.isEmpty {
                VStack(spacing: 8) {
                    Text("暂无歌词")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("网易云这首没有给歌词（纯音乐 / 未收录）。点右上角「批注本」旁的绑定入口可以自己贴 LRC。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
            } else {
                VStack(spacing: 0) {
                    // 词曲信息放在歌词顶部（有才显示；没有就不占高度）
                    if let doc, !doc.creditSummary.isEmpty {
                        Text(doc.creditSummary)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.white.opacity(0.35))
                            .lineLimit(1)
                            .padding(.bottom, 6)
                    }

                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            VStack(spacing: 20) {
                                ForEach(lines.indices, id: \.self) { index in
                                    lyricRow(index: index, line: lines[index])
                                        .id(index)
                                }
                            }
                            .padding(.vertical, 200)
                            .padding(.horizontal, 24)
                        }
                        .onAppear { scroll(proxy, animated: false) }
                        .onChange(of: currentIndex) { _ in scroll(proxy, animated: true) }
                    }
                }
            }
        }
        .frame(height: 460)
    }

    private func lyricRow(index: Int, line: MusicLyricLine) -> some View {
        let distance = currentIndex.map { abs($0 - index) } ?? 99
        let active = distance == 0
        return Text(line.text)
            .font(.system(size: active ? 17 : 15, weight: active ? .bold : .regular))
            .foregroundStyle(active ? Color.white : Color.white.opacity(0.45))
            .blur(radius: min(CGFloat(distance) * 1.1, 3))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { player.seek(to: line.time) }
            .onLongPressGesture { collect(line.text) }
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let index = currentIndex else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(index, anchor: .center) }
        } else {
            proxy.scrollTo(index, anchor: .center)
        }
    }

    private var singleState: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 12)
            CoverImage(url: player.song?.cover, size: 260, radius: 18,
                       cacheKey: player.song.map { MusicArtworkCache.songKey($0.id) })
                .shadow(color: Color.black.opacity(0.35), radius: 24, y: 12)
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.22)) { mode = .lyrics }
                }
            Text(singleLine)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 36)
        }
        .padding(.bottom, 8)
    }

    private var singleLine: String {
        guard let i = currentIndex, lines.indices.contains(i) else {
            return lines.isEmpty ? (player.song?.name ?? "") : ""
        }
        return lines[i].text
    }

    // MARK: 底部控制条（三态共用）

    private var bottomBar: some View {
        VStack(spacing: 16) {
            if !player.errorText.isEmpty {
                Text(player.errorText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.hex(0xF0B36B))
            }

            progressBar
            mainControls
            secondaryRow

            // 形态切换：封面 / 歌词 / 单句（截图里没有显式按钮，但没它用户切不回去）
            HStack(spacing: 22) {
                modeButton("封面", .cover)
                modeButton("歌词", .lyrics)
                modeButton("单句", .single)
            }
            .padding(.bottom, 4)
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private func modeButton(_ title: String, _ target: Mode) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.22)) { mode = target }
        } label: {
            Text(title)
                .font(.system(size: 11, weight: mode == target ? .semibold : .regular))
                .foregroundStyle(Color.white.opacity(mode == target ? 0.9 : 0.4))
                .frame(minWidth: 44, minHeight: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var progressBar: some View {
        VStack(spacing: 5) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.25))
                        .frame(height: 3)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(geo.size.width * fraction, fraction > 0 ? 3 : 0), height: 3)
                    Circle()
                        .fill(Color.white)
                        .frame(width: dragging ? 10 : 0, height: dragging ? 10 : 0)
                        .offset(x: max(geo.size.width * fraction - 5, 0))
                }
                .frame(maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            dragging = true
                            dragFraction = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                        }
                        .onEnded { _ in
                            player.seek(to: dragFraction * total)
                            dragging = false
                        }
                )
            }
            .frame(height: 14)

            HStack(spacing: 0) {
                Text(MusicTime.full(showSeconds))
                Spacer(minLength: 0)
                Text("-" + MusicTime.full(max(total - showSeconds, 0)))
            }
            .font(.system(size: 11))
            .foregroundStyle(Color.white.opacity(0.62))
            .monospacedDigit()
        }
    }

    private var mainControls: some View {
        HStack(spacing: 0) {
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatSymbol)
                    .font(.system(size: 18))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            Button { player.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            Button { player.toggle() } label: {
                ZStack {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 64, height: 64)
                    if player.isLoading {
                        ProgressView().tint(Color.black)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(Color.black)
                            // play.fill 视觉重心偏左，补 2pt
                            .offset(x: player.isPlaying ? 0 : 2)
                    }
                }
                .frame(width: 72, height: 72)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

            Spacer(minLength: 0)

            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            Button { showQueue = true } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 19))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放队列")
        }
    }

    private var secondaryRow: some View {
        HStack(spacing: 0) {
            Button { toggleLike() } label: {
                Image(systemName: store.isLiked(player.song?.id) ? "heart.fill" : "heart")
                    .font(.system(size: 20))
                    .foregroundStyle(store.isLiked(player.song?.id) ? Color.hex(0xE15C6B) : Color.white.opacity(0.85))
                    .frame(width: 44, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("喜欢")

            Spacer(minLength: 0)

            Button { showAnnotations = true } label: {
                Image(systemName: "bubble.left")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 44, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("评论与批注")

            Spacer(minLength: 0)

            Button { showToast("一起听已经开着：TA 就在 ∞ 的另一头") } label: {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 44, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("一起听")

            Spacer(minLength: 0)

            // MV：v1 不做（spec §14），按要求的置灰
            Image(systemName: "play.rectangle")
                .font(.system(size: 20))
                .foregroundStyle(Color.white.opacity(0.25))
                .frame(width: 44, height: 38)

            Spacer(minLength: 0)

            ShareLink(item: shareText) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 44, height: 38)
                    .contentShape(Rectangle())
            }
        }
    }

    private var shareText: String {
        let name = player.song?.name ?? "一首歌"
        let artist = player.song?.artist ?? ""
        return artist.isEmpty ? "我在 Aevis 里听《\(name)》" : "我在 Aevis 里听《\(name)》- \(artist)"
    }

    private var toastView: some View {
        Group {
            if toast.isEmpty {
                EmptyView()
            } else {
                Text(toast)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .padding(.bottom, 190)
                    .transition(.opacity)
            }
        }
    }

    // MARK: - 动作

    /// 拉一次歌词文档 + 背景大图。两者都走本地缓存，第二次进来是**同步命中**，不再发请求。
    @MainActor
    private func loadLyricsAndArtwork() async {
        doc = nil
        backdropImage = nil
        guard let song = player.song else { return }

        // 封面：内存 → 磁盘 → 网络（失败保留纯色底）
        if song.id != 0 {
            let key = MusicArtworkCache.songKey(song.id)
            if let memory = MusicArtworkCache.shared.memoryImage(for: key) {
                backdropImage = memory
            } else {
                backdropImage = await MusicArtworkCache.shared.image(for: key, url: song.cover)
            }
        }

        // 本地导入的音频没有网易云歌词：只用本机绑定的那份
        guard song.id > 0 else { return }

        // 先让 MusicStore 也拉一份（首页三行区 / 全局字幕浮层都读 store）
        await store.fetchRemoteLyricsIfNeeded(for: song)
        if let fetched = try? await NeteaseAPI.lyricDocument(id: song.id) {
            doc = fetched
            // 播放页解析到的逐行歌词回填给本机：退出到首页 / 字幕浮层也能立刻用，
            // 而且 MusicStore 那边不会再重复请求一次。
            if !fetched.lines.isEmpty {
                store.adoptParsedLyrics(fetched.lines, for: song.id)
            }
        }
    }

    @MainActor
    private func collect(_ text: String) {
        guard let id = player.song?.id else { return }
        let added = store.addLikedLine(text, for: id)
        showToast(added ? "已收进喜欢的句子" : "这句已经在批注本里了")
    }

    @MainActor
    private func toggleLike() {
        guard let id = player.song?.id else { return }
        store.toggleLike(id)
    }

    private func showToast(_ text: String) {
        withAnimation(.easeInOut(duration: 0.18)) { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) { toast = "" }
            }
        }
    }
}
