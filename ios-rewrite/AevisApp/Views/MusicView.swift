import SwiftUI
import AVFoundation

// MARK: - 播放器
//
// 为什么是单例：`MusicView` 是 push 出来的二级页，用户返回主页时**不该断歌**。
// 播放器和页面生命周期解耦，页面只负责展示 `MusicPlayer.shared` 的状态。
//
// 音频会话策略（用户明确要求「不要在 App 启动时抢音频焦点」）：
// - `AVAudioSession` 只在**用户真的点了播放**时才 `setActive(true)`，App 启动时一次都不碰；
// - 工程里还有一个全局静音保活播放器（`BackgroundKeepAlive`，也是 `.playback`），
//   两者共用同一个 session，所以**暂停 / 播放结束都不 `setActive(false)`**——
//   一停就会把保活那条静音也掐掉，后台就收不到主动消息了。
// - 我们只在用户点播时把类别设成 `.playback`，不做 `.mixWithOthers`：用户点歌就是要听歌，
//   此时盖掉别的 App 的声音是符合预期的（保活那条是静音，不受影响）。

@MainActor
final class MusicPlayer: ObservableObject {
    static let shared = MusicPlayer()

    /// 当前这首歌（nil = 还没播过任何歌）
    @Published private(set) var song: NeteaseSong?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    /// 0…1
    @Published private(set) var progress: Double = 0
    /// 已播秒数（进度条下面的 mm:ss 用）
    @Published private(set) var elapsed: Double = 0
    /// 播放失败的原因（无版权 / 网络）。页面直接显示这个字符串。
    @Published private(set) var errorText = ""

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    /// 连点两首不同歌时，只认最后一次（否则慢的那个回来会盖掉新的）
    private var loadToken = 0
    private var sessionReady = false

    private init() {
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            guard let self = self else { return }
            // 回调在 main queue 上，但闭包本身不是 @MainActor 隔离的，跳一次再改状态
            Task { @MainActor in self.tick(time) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.isPlaying = false
                self.progress = 1
                self.player.seek(to: .zero)
                self.elapsed = 0
            }
        }
    }

    // 故意不写 deinit：这是全 App 唯一的单例，跟进程同生共死。
    // 在 `@MainActor` 类的 deinit 里碰 `player` / `timeObserver` 会踩隔离规则，
    // 而它根本不会释放，移除观察者属于多余动作。

    /// 列表里点一首歌：同一首 → 就当播放/暂停；不同的 → 重新取地址并播放。
    func play(_ target: NeteaseSong) async {
        if song?.id == target.id, player.currentItem != nil {
            toggle()
            return
        }
        await load(target)
    }

    func toggle() {
        guard let current = song else { return }
        // 上次取地址失败（比如没版权）→ 再点一下就是重试
        if player.currentItem == nil {
            Task { await load(current) }
            return
        }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            activateSession()
            player.play()
            isPlaying = true
        }
    }

    /// 拿地址 → 换 item → 播。失败时把原因留在 `errorText`，页面显示，不弹系统弹窗。
    private func load(_ target: NeteaseSong) async {
        loadToken += 1
        let token = loadToken
        errorText = ""
        song = target
        isLoading = true
        isPlaying = false
        progress = 0
        elapsed = 0
        player.pause()
        player.replaceCurrentItem(with: nil)

        do {
            let url = try await NeteaseAPI.songURL(id: target.id)
            guard token == loadToken else { return }   // 已经点了别的歌，这次结果作废
            activateSession()
            let item = AVPlayerItem(url: url)
            player.replaceCurrentItem(with: item)
            player.play()
            isPlaying = true
            isLoading = false
        } catch {
            guard token == loadToken else { return }
            isLoading = false
            isPlaying = false
            errorText = Self.message(error)
        }
    }

    private func tick(_ time: CMTime) {
        let seconds = CMTimeGetSeconds(time)
        guard seconds.isFinite, seconds >= 0 else { return }
        elapsed = seconds
        let total = song?.seconds ?? 0
        progress = total > 0 ? min(max(seconds / total, 0), 1) : 0
    }

    /// 首次播放时才激活（用户要求：启动不抢焦点）
    private func activateSession() {
        guard !sessionReady else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            sessionReady = true
        } catch {
            // 激活失败不致命：静音键 / 后台可能受影响，但当前前台仍能出声
            NSLog("[Music] 音频会话激活失败：\(error.localizedDescription)")
        }
    }

    /// 统一取错误文案：第三方接口走 `NeteaseError`，不套自家后端的错误码表。
    private static func message(_ error: Error) -> String {
        if let e = error as? NeteaseError, let text = e.errorDescription { return text }
        if let localized = (error as? LocalizedError)?.errorDescription, !localized.isEmpty {
            return localized
        }
        return "播放失败，稍后再试"
    }
}

// MARK: - 页面

/// 音乐（主页「服务」宫格 → push 进来的二级页）。
///
/// 一页闭环：
/// - 顶部搜索（输入即搜，防抖 0.4s）
/// - 默认是推荐歌单横滑卡片，点卡片看曲目
/// - 曲目列表点一下播放
/// - 底部常驻迷你播放条（封面 / 歌名 / 播放暂停 / 进度）
///
/// 数据全部直连网易云（`NeteaseAPI`），不经过自家后端。
/// ⚠️ 这是 push 出来的二级页，`NavigationStack` 的宿主背景是不透明的，
/// 根层那张 `AppBackgroundHost` 透不上来 —— 必须自己 `.background(AppBackground())`，
/// 否则就是白底（历史上踩过好几次）。
struct MusicView: View {
    @Environment(\.dismiss) private var dismiss
    /// 单例：离开页面不断歌，所以用 ObservedObject 观察它，而不是自己 new 一个
    @ObservedObject private var player = MusicPlayer.shared

    @State private var query = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var searching = false
    @State private var results: [NeteaseSong] = []
    @State private var searchError = ""

    @State private var playlists: [NeteasePlaylist] = []
    @State private var listLoading = true
    @State private var listError = ""

    /// 非 nil = 正看这个歌单的曲目
    @State private var opened: NeteasePlaylist?
    @State private var tracks: [NeteaseSong] = []
    @State private var tracksLoading = false
    @State private var tracksError = ""

    /// 搜索词非空时整页切到结果模式
    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searchMode: Bool { !trimmed.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            searchField
                .padding(.horizontal, 16)
                .padding(.top, 10)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    if searchMode {
                        searchBlock
                    } else if let opened = opened {
                        playlistBlock(opened)
                    } else {
                        recommendBlock
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 24)
            }

            if player.song != nil { miniBar }
        }
        .background(AppBackground())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .onChange(of: query) { value in scheduleSearch(value) }
        .onDisappear { searchTask?.cancel() }
        .task {
            if playlists.isEmpty { await loadPlaylists() }
        }
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 2) {
            Button { dismiss() } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                    Text("音乐")
                        .font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(AE.textPrimary)
                .frame(minWidth: 64, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Spacer(minLength: 0)

            // 数据来源标一下，避免用户以为是我们自己的曲库
            HStack(spacing: 4) {
                Image(systemName: "music.note")
                    .font(.system(size: 10, weight: .bold))
                Text("网易云")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(AE.textSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .glassSurface(in: Capsule(), material: .ultraThinMaterial)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    // MARK: 搜索框

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(AE.textSecondary)

            TextField("搜歌 / 歌手 / 专辑", text: $query)
                .font(.system(size: 14))
                .foregroundStyle(AE.textPrimary)
                .submitLabel(.search)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(AE.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .glassSurface(in: Capsule(), material: .ultraThinMaterial)
    }

    // MARK: 推荐歌单

    private var recommendBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("推荐歌单", note: "点开看曲目")

            if listLoading {
                loadingRow
            } else if !listError.isEmpty {
                errorLine(listError) { Task { await loadPlaylists(force: true) } }
            } else if playlists.isEmpty {
                emptyLine("网易云这次没给推荐，换个词搜一下")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(playlists) { list in
                            Button {
                                opened = list
                                Task { await loadTracks(list) }
                            } label: {
                                playlistCard(list)
                            }
                            .buttonStyle(AevisPressStyle(scale: 0.95))
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func playlistCard(_ list: NeteasePlaylist) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            CoverImage(url: list.cover, size: 132, radius: 18)
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill").font(.system(size: 8, weight: .bold))
                        Text("\(list.trackCount)")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.42), in: Capsule())
                    .padding(7)
                }

            Text(list.name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(width: 132, alignment: .leading)

            Text("\(list.playCountText) 次播放")
                .font(.system(size: 10.5))
                .foregroundStyle(AE.textSecondary)
        }
        .frame(width: 132)
    }

    // MARK: 歌单曲目

    private func playlistBlock(_ list: NeteasePlaylist) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                opened = nil
                tracks = []
                tracksError = ""
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                    Text("推荐歌单")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(AE.accent)
                .frame(minHeight: 28, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(alignment: .center, spacing: 12) {
                CoverImage(url: list.cover, size: 76, radius: 14)
                VStack(alignment: .leading, spacing: 4) {
                    Text(list.name)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(2)
                    Text("\(list.trackCount) 首 · \(list.playCountText) 次播放")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                }
                Spacer(minLength: 0)
            }

            if tracksLoading {
                loadingRow
            } else if !tracksError.isEmpty {
                errorLine(tracksError) { Task { await loadTracks(list, force: true) } }
            } else if tracks.isEmpty {
                emptyLine("这个歌单暂时没有能播的曲目")
            } else {
                songList(tracks)
            }
        }
    }

    // MARK: 搜索结果

    private var searchBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("搜索「\(trimmed)」")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if searching { ProgressView().controlSize(.mini) }
                else if !results.isEmpty {
                    Text("\(results.count) 首")
                        .font(.system(size: 11))
                        .foregroundStyle(AE.textSecondary)
                }
            }

            if !searchError.isEmpty {
                errorLine(searchError) { Task { await runSearch(trimmed) } }
            } else if results.isEmpty, !searching {
                emptyLine("没搜到，换个关键词试试")
            } else {
                songList(results)
            }
        }
    }

    // MARK: 曲目列表

    private func songList(_ songs: [NeteaseSong]) -> some View {
        VStack(spacing: 8) {
            ForEach(songs) { song in
                Button {
                    Task { await player.play(song) }
                } label: {
                    songRow(song)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func songRow(_ song: NeteaseSong) -> some View {
        let current = player.song?.id == song.id
        return HStack(spacing: 11) {
            CoverImage(url: song.cover, size: 46, radius: 10)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(song.name)
                        .font(.system(size: 13.5, weight: current ? .semibold : .regular))
                        .foregroundStyle(current ? AE.accent : AE.textPrimary)
                        .lineLimit(1)
                    if song.isPaid {
                        Text("VIP")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(AE.warm)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(AE.warm.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                }
                HStack(spacing: 5) {
                    Text(song.artist)
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                    if !song.album.isEmpty {
                        Text("·")
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                        Text(song.album)
                            .font(.system(size: 11))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            Text(song.durationText)
                .font(.system(size: 11))
                .foregroundStyle(AE.textSecondary)
                .monospacedDigit()

            // 正在播这首 → 换成一个「正在播」的图标
            // ⚠️ 别加 `.symbolEffect`：那是 iOS 17+ API，部署目标是 16.0，裸调用编译就挂。
            Image(systemName: current && player.isPlaying ? "waveform" : "play.circle")
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(current ? AE.accent : AE.textSecondary.opacity(0.75))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, material: .ultraThinMaterial)
    }

    // MARK: 迷你播放条

    private var miniBar: some View {
        VStack(spacing: 9) {
            if !player.errorText.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11))
                    Text(player.errorText)
                        .font(.system(size: 11.5))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(AE.warm)
            }

            HStack(spacing: 11) {
                CoverImage(url: player.song?.cover, size: 42, radius: 10)

                VStack(alignment: .leading, spacing: 2) {
                    Text(player.song?.name ?? "")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text(playSubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if player.isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Button { player.toggle() } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 31))
                            .foregroundStyle(AE.accent)
                            .symbolRenderingMode(.hierarchical)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
                }
            }

            progressBar
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .glassCard(cornerRadius: 22, material: .thin)
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private var playSubtitle: String {
        if player.isLoading { return "正在取播放地址…" }
        if player.isPlaying { return "\(timeText(player.elapsed)) / \(timeText(player.song?.seconds ?? 0)) · 正在播放" }
        if player.errorText.isEmpty, player.progress > 0 { return "已暂停 · \(timeText(player.elapsed))" }
        return player.song?.artist ?? ""
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(AE.textSecondary.opacity(0.20))
                    .frame(height: 3)
                Capsule()
                    .fill(AE.accent)
                    .frame(width: max(geo.size.width * player.progress, player.progress > 0 ? 3 : 0), height: 3)
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 3)
        .animation(.linear(duration: 0.25), value: player.progress)
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded())
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    // MARK: 公共小件

    private func sectionTitle(_ title: String, note: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Text(note)
                .font(.system(size: 10.5))
                .foregroundStyle(AE.textSecondary)
            Spacer(minLength: 0)
        }
    }

    private var loadingRow: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("正在加载…")
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func emptyLine(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 26)
    }

    /// 错误行：一句人话 + 重试。文案已经是具体的（超时 / 没版权 / 接口变了），不再二次包装。
    private func errorLine(_ text: String, retry: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(AE.warm)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: retry) {
                Text("重试")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(AE.accent)
                    .frame(minHeight: 24)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AE.warm.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 动作

    /// 防抖 0.4s：输入框每敲一个字都会触发，等用户手停再打网易云
    private func scheduleSearch(_ value: String) {
        searchTask?.cancel()
        let q = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            searching = false
            searchError = ""
            results = []
            return
        }
        searching = true
        searchError = ""
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            await runSearch(q)
        }
    }

    @MainActor
    private func runSearch(_ q: String) async {
        do {
            let rows = try await NeteaseAPI.search(keyword: q, limit: 30)
            // 结果回来时用户可能已经改了词 —— 只认当前输入框里那个
            guard q == trimmed else { return }
            results = rows
            searchError = ""
            searching = false
        } catch {
            if Task.isCancelled { return }
            guard q == trimmed else { return }
            results = []
            searching = false
            searchError = message(error)
        }
    }

    @MainActor
    private func loadPlaylists(force: Bool = false) async {
        if !force, !playlists.isEmpty { return }
        listLoading = true
        listError = ""
        do {
            playlists = try await NeteaseAPI.recommendPlaylists(limit: 12)
        } catch {
            listError = message(error)
        }
        listLoading = false
    }

    @MainActor
    private func loadTracks(_ list: NeteasePlaylist, force: Bool = false) async {
        if !force, !tracks.isEmpty { return }
        tracksLoading = true
        tracksError = ""
        tracks = []
        do {
            let rows = try await NeteaseAPI.playlistSongs(id: list.id)
            // 用户可能已经退回去看别的歌单了
            guard opened?.id == list.id else { return }
            tracks = rows
        } catch {
            guard opened?.id == list.id else { return }
            tracksError = message(error)
        }
        tracksLoading = false
    }

    private func message(_ error: Error) -> String {
        if let e = error as? NeteaseError, let text = e.errorDescription { return text }
        if let text = (error as? LocalizedError)?.errorDescription, !text.isEmpty { return text }
        return "网易云接口变了，等更新后再试"
    }
}

// MARK: - 封面

/// 封面图：`AsyncImage` 够用（网易云 CDN 不需要我们那套自签线路，走系统默认 session 就行）。
/// 加载中 / 失败都回落成一个音符占位，不留一块空白。
private struct CoverImage: View {
    let url: URL?
    let size: CGFloat
    var radius: CGFloat = 12

    var body: some View {
        Group {
            if let url = url {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.18))) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .failure:
                        placeholder
                    case .empty:
                        placeholder
                    @unknown default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(AE.textSecondary.opacity(0.12), lineWidth: 0.5)
        }
    }

    private var placeholder: some View {
        ZStack {
            AE.accentSoft
            Image(systemName: "music.note")
                .font(.system(size: size * 0.32, weight: .medium))
                .foregroundStyle(AE.textSecondary.opacity(0.7))
        }
    }
}
