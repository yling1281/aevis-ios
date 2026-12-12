import SwiftUI
import AVFoundation
import MediaPlayer
import UIKit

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

    /// 循环模式（spec §5「播放列表 · 顺序播放」右上的切换）
    enum RepeatMode: String, CaseIterable {
        case list, single, shuffle
    }

    /// 当前这首歌（nil = 还没播过任何歌）
    @Published private(set) var song: NeteaseSong?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    /// 0…1
    @Published private(set) var progress: Double = 0
    /// 已播秒数（进度条下面的 mm:ss 用）
    @Published private(set) var elapsed: Double = 0
    /// 总时长（秒）。本地音频也能拿到，所以不只信 `song.seconds`。
    @Published private(set) var duration: Double = 0
    /// 播放失败的原因（无版权 / 网络）。页面直接显示这个字符串。
    @Published private(set) var errorText = ""

    // MARK: - 队列（spec §5 / §9）

    /// 播放列表（顺序播放的队列）。列表里点任意一首 → 整个列表进队列。
    @Published private(set) var queue: [NeteaseSong] = []
    @Published private(set) var queueIndex = 0
    @Published var repeatMode: RepeatMode = .list
    /// 音乐模块自己的页面是否在前台 —— 全局字幕浮层据此隐藏（spec §10：音乐页里不显示）。
    @Published var musicScreenVisible = false

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    /// 连点两首不同歌时，只认最后一次（否则慢的那个回来会盖掉新的）
    private var loadToken = 0
    private var sessionReady = false
    private var remoteReady = false
    /// 来电 / 其它 App 抢音频时的打断通知（spec §10：打断结束要接着放）
    private var interruptionObserver: NSObjectProtocol?
    private var wasPlayingBeforeInterruption = false
    /// 锁屏 / 控制中心的封面缓存（按 songId）：下载一次复用，不跟 `AsyncImage` 重复拉
    private var artworkCache: [Int64: UIImage] = [:]

    // MARK: - 灵动岛（Live Activity）状态
    //
    // 只做「状态镜像」，不参与播放逻辑：任何一环失败都静默，歌照放。
    // 调用约束（iOS 有预算，超了会被降频甚至整条失效）：
    // - 切歌 / 播放暂停 / 拖动进度 → 一次 update（不跟 0.5s 的 tick 走）
    // - 歌词只在**行号变了**且距上次 ≥5 秒时 update
    /// 当前卡片对应的歌 id（字符串）；空 = 没有卡片
    private var activitySongId = ""
    /// 封面小图（48×48 JPEG）：切歌时算一次，之后所有 update 复用，绝不重下重压
    private var activityCoverData: Data?
    /// 解析好的歌词行（按时间升序）
    private var activityLyrics: [(time: Double, text: String)] = []
    /// 已经推给卡片的歌词行号（-1 = 还没推过）
    private var activityLyricIndex = -1
    /// 当前这一句（暂停恢复时沿用，不清空）
    private var activityLyricLine = ""
    /// 歌词节流时间戳
    private var lastLyricUpdateAt = Date.distantPast
    /// 卡片进度条的起点（暂停/拖动时按「当前时间 − 已播秒数」回推）
    private var activityStartedAt = Date()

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
                if let finished = self.song { MusicStore.shared.recordPlay(for: finished.id) }
                self.next(auto: true)
                // 队列空了（单曲播完且没有下一首）→ 收掉卡片，别留一条停在 00:00 的僵尸卡。
                // 还有下一首的话 `next` 里会走 load → 新卡片覆盖旧的，这里不用管。
                if self.queue.isEmpty { self.endLiveActivity(finalLyric: self.activityLyricLine) }
            }
        }
        // 打断：来电 / 闹钟 / 别的 App 抢 session。
        // `.began` 记下当时是否在放并暂停；`.ended` 且系统说可以恢复 → 接着放。
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let optionRaw = (info[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
            Task { @MainActor in
                guard let self = self else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    if self.isPlaying { self.pause() }
                case .ended:
                    let options = AVAudioSession.InterruptionOptions(rawValue: optionRaw)
                    if options.contains(.shouldResume), self.wasPlayingBeforeInterruption {
                        self.resume()
                    }
                    self.wasPlayingBeforeInterruption = false
                @unknown default:
                    break
                }
            }
        }

        // 冷启动清一次残留卡片：上个进程可能被杀时还挂着一条灵动岛，不播歌却一直在那儿。
        // 只清不建 —— 真正起卡片要等用户点播放（`startLiveActivity`）。
        Task {
            if #available(iOS 16.2, *) {
                await MusicLiveActivity.endAll()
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

    /// 从列表点播：把整个列表设为队列，从 `index` 开始。
    func playInQueue(_ songs: [NeteaseSong], startAt index: Int) async {
        guard songs.indices.contains(index) else { return }
        queue = songs
        queueIndex = index
        await load(songs[index])
    }

    /// 只摆好「下一首」，不自动出声（spec §9：「季梵时 在等你按下播放」）。
    func prepare(_ songs: [NeteaseSong]) {
        guard !songs.isEmpty, song == nil else { return }
        queue = songs
        queueIndex = 0
        song = songs[0]
        duration = songs[0].seconds
        elapsed = 0
        progress = 0
        errorText = ""
        loadArtwork(for: songs[0])
        updateNowPlaying()
    }

    /// 「下一首播放」：插到当前这首之后，总是先播。
    func enqueueNext(_ target: NeteaseSong) {
        if queue.isEmpty {
            queue = [target]
            queueIndex = 0
            return
        }
        let insertAt = min(queueIndex + 1, queue.count)
        queue.insert(target, at: insertAt)
    }

    func removeFromQueue(at offsets: IndexSet) {
        let before = queueIndex
        queue.remove(atOffsets: offsets)
        let removedBefore = offsets.filter { $0 < before }.count
        queueIndex = min(max(before - removedBefore, 0), max(queue.count - 1, 0))
    }

    func next(auto: Bool = false) {
        guard !queue.isEmpty else { return }
        if auto, repeatMode == .single {
            Task { await load(queue[min(queueIndex, queue.count - 1)]) }
            return
        }
        var index: Int
        switch repeatMode {
        case .shuffle:
            index = queue.count > 1
                ? Int.random(in: 0..<queue.count)
                : min(queueIndex, queue.count - 1)
        case .list, .single:
            index = queueIndex + 1
            if index >= queue.count { index = 0 }
        }
        queueIndex = min(max(index, 0), queue.count - 1)
        Task { await load(queue[queueIndex]) }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        // 播了 3 秒以上先回本曲开头（跟主流播放器一致）
        if elapsed > 3 {
            seek(to: 0)
            return
        }
        queueIndex = queueIndex > 0 ? queueIndex - 1 : queue.count - 1
        Task { await load(queue[queueIndex]) }
    }

    func cycleRepeat() {
        switch repeatMode {
        case .list: repeatMode = .single
        case .single: repeatMode = .shuffle
        case .shuffle: repeatMode = .list
        }
    }

    var repeatSymbol: String {
        switch repeatMode {
        case .list: return "repeat"
        case .single: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }

    func toggle() {
        guard let current = song else { return }
        // 上次取地址失败（比如没版权）→ 再点一下就是重试
        if player.currentItem == nil {
            Task { await load(current) }
            return
        }
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func resume() {
        guard player.currentItem != nil else {
            if let current = song { Task { await load(current) } }
            return
        }
        activateSession()
        // 打断（来电 / 闹钟）结束后系统会把 session 置回非活跃，这里再要一次，
        // 否则在锁屏上点播放会「看起来在播但没声」。
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        isPlaying = true
        updateNowPlaying()
        // 灵动岛：恢复播放（startedAt 按已播秒数回推，进度条不跳）
        syncLiveActivity(isPlaying: true)
    }

    func pause() {
        player.pause()
        isPlaying = false
        updateNowPlaying()
        // 灵动岛：暂停（系统会把倒计时冻住，图标变 play）
        syncLiveActivity(isPlaying: false)
    }

    /// 拖动进度条 / 点歌词跳转（spec §4.3 / §4.5）
    func seek(to seconds: Double) {
        guard let current = song else { return }
        let total = duration > 0 ? duration : current.seconds
        let target = min(max(seconds, 0), total > 0 ? total : seconds)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        elapsed = target
        progress = total > 0 ? min(max(target / total, 0), 1) : 0
        updateNowPlaying()
        // 灵动岛：拖动进度后进度条要跟着走，否则要等下一次 update 才对齐
        syncLiveActivity(isPlaying: isPlaying)
    }

    /// 本地导入的音频（spec §11 的「+」）
    func playLocal(_ track: LocalAudioTrack) {
        guard let url = MusicStore.shared.url(for: track) else {
            errorText = "本地音频文件找不到了"
            return
        }
        let target = NeteaseSong(id: track.id, name: track.name, artist: track.artist,
                                 album: "本地音频", durationMs: track.durationMs, cover: nil, fee: 0)
        loadToken += 1
        errorText = ""
        song = target
        queue = [target]
        queueIndex = 0
        duration = target.seconds
        progress = 0
        elapsed = 0
        isLoading = false
        activateSession()
        player.pause()
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        player.play()
        isPlaying = true
        updateNowPlaying()
        // 灵动岛：本地音频也上岛（没有封面就音符占位）
        startLiveActivity(for: target)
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
        duration = target.seconds
        player.pause()
        player.replaceCurrentItem(with: nil)
        // 先把封面拉进锁屏缓存：切歌瞬间锁屏就能显示新封面，不用等第一次 tick
        loadArtwork(for: target)

        do {
            let url = try await NeteaseAPI.songURL(id: target.id)
            guard token == loadToken else { return }   // 已经点了别的歌，这次结果作废
            activateSession()
            let item = AVPlayerItem(url: url)
            player.replaceCurrentItem(with: item)
            player.play()
            isPlaying = true
            isLoading = false
            // 队列里手动找一下当前位置，避免外面只调了 play() 时队列和当前曲对不上
            if let i = queue.firstIndex(where: { $0.id == target.id }) { queueIndex = i }
            updateNowPlaying()
            // 灵动岛：新歌起一条卡片（封面/歌词在后台异步补齐）
            startLiveActivity(for: target)
        } catch {
            guard token == loadToken else { return }
            isLoading = false
            isPlaying = false
            errorText = Self.message(error)
            // 取地址失败（无版权 / 断网）→ 卡片不该继续骗人「在播」，直接收掉
            endLiveActivity()
        }
    }

    private func tick(_ time: CMTime) {
        let seconds = CMTimeGetSeconds(time)
        guard seconds.isFinite, seconds >= 0 else { return }

        // 时长优先信播放器（本地音频 / 网易云实际码流都可能和列表里的 dt 差一点）
        if let item = player.currentItem?.duration, item.isNumeric {
            let d = CMTimeGetSeconds(item)
            if d.isFinite, d > 1 { duration = d }
        } else if duration <= 0 {
            duration = song?.seconds ?? 0
        }

        let delta = seconds - elapsed
        if isPlaying, delta > 0, delta < 2.5 { MusicStore.shared.addListenSeconds(delta) }

        elapsed = seconds
        let total = duration > 0 ? duration : (song?.seconds ?? 0)
        progress = total > 0 ? min(max(seconds / total, 0), 1) : 0

        // 灵动岛歌词：内部自己有「行号比较 + ≥5s 节流」，这里每 0.5s 调一次是安全的（绝大多数时候第一个 guard 就返回）
        syncLiveActivityLyric()
    }

    /// 首次播放时才激活（用户要求：启动不抢焦点）
    private func activateSession() {
        setupRemoteCommands()
        guard !sessionReady else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            // `.allowAirPlay`：锁屏 / 控制中心能投到 HomePod、AirPods、车机
            try session.setCategory(.playback, mode: .default, options: [.allowAirPlay])
            try session.setActive(true)
            sessionReady = true
        } catch {
            // 激活失败不致命：静音键 / 后台可能受影响，但当前前台仍能出声
            NSLog("[Music] 音频会话激活失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 锁屏 / 灵动岛（spec §10 后台播放）

    private func setupRemoteCommands() {
        guard !remoteReady else { return }
        remoteReady = true
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggle() }
            return .success
        }
        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: e.positionTime) }
            return .success
        }
    }

    // MARK: - 灵动岛（Live Activity）接线
    //
    // 只做「状态镜像」，不参与播放逻辑：任何一环失败都静默，歌照放。
    // 版本门槛：`MusicLiveActivity` 整个类型是 `@available(iOS 16.2, *)`，
    // 所以这里每一处调用都用 `if #available(iOS 16.2, *)` 包住，16.2 以下直接跳过（不影响播放）。

    /// 切歌：起一条新卡片。封面只在这里下一张 / 压一次，之后所有 update 复用 `activityCoverData`。
    private func startLiveActivity(for target: NeteaseSong) {
        guard #available(iOS 16.2, *) else { return }
        let songId = "\(target.id)"
        let startedAt = Date()
        let total = duration > 0 ? duration : target.seconds

        activitySongId = songId
        activityCoverData = nil            // 新歌先清空，等下面异步算好再回填
        activityLyrics = []
        activityLyricIndex = -1
        activityLyricLine = ""
        lastLyricUpdateAt = startedAt
        activityStartedAt = startedAt

        // 锁屏封面可能已经下好了，直接复用，省一次 CDN 请求
        let cachedArtwork = artworkCache[target.id]

        Task { [weak self] in
            // 第一步：先用「歌名 / 歌手 / 进度」把卡片立起来（不发网络请求，几十毫秒），
            // 别让用户等封面下载才看到灵动岛。
            await MusicLiveActivity.start(
                songId: songId,
                title: target.name,
                artist: target.artist,
                coverData: nil,
                lyricLine: "",
                duration: total,
                startedAt: startedAt
            )

            // 第二步：封面只在这里取一次 / 压一次；锁屏封面已经下好就直接复用，省一次 CDN
            var cover: Data?
            if let image = cachedArtwork {
                cover = MusicLiveActivity.prepareCoverData(image: image)
            } else {
                cover = await MusicLiveActivity.prepareCoverData(url: target.cover)
            }
            // 歌词：拿 LRC 原文自己解析（拿不到就给空串，卡片只显示歌名/歌手/进度）
            let lrc = (try? await NeteaseAPI.lyric(id: target.id)) ?? ""
            let lines = MusicPlayer.parseLRC(lrc)

            // Task 继承 @MainActor 隔离，这里可以直接改状态；慢的那次回来时若已切歌就丢弃
            guard let self = self, self.activitySongId == songId else { return }
            self.activityCoverData = cover
            self.activityLyrics = lines
            self.activityLyricLine = lines.first?.text ?? ""
            self.activityLyricIndex = lines.isEmpty ? -1 : 0

            // 第三步：把封面 + 首句歌词补进同一条卡片
            await MusicLiveActivity.update(
                title: target.name,
                artist: target.artist,
                coverData: cover,
                lyricLine: self.activityLyricLine,
                isPlaying: self.isPlaying,
                duration: total,
                startedAt: Date().addingTimeInterval(-self.elapsed)
            )
        }
    }

    /// 播放 / 暂停 / 拖动进度：推一次状态。`startedAt` 按「现在 − 已播秒数」回推，
    /// 这样系统自己的进度条不会因为暂停又恢复而跳。
    private func syncLiveActivity(isPlaying playing: Bool) {
        guard #available(iOS 16.2, *) else { return }
        guard let current = song, !activitySongId.isEmpty else { return }
        let startedAt = Date().addingTimeInterval(-elapsed)
        activityStartedAt = startedAt
        let cover = activityCoverData
        let line = activityLyricLine
        let total = duration > 0 ? duration : current.seconds
        Task {
            await MusicLiveActivity.update(
                title: current.name,
                artist: current.artist,
                coverData: cover,
                lyricLine: line,
                isPlaying: playing,
                duration: total,
                startedAt: startedAt
            )
        }
    }

    /// 歌词换行：只在**行号变了**且距上次 ≥5 秒时推。
    /// 0.5 秒的 tick 会一直调到这里，前面两个 guard 就是为了让它尽快返回。
    private func syncLiveActivityLyric() {
        guard #available(iOS 16.2, *) else { return }
        guard !activityLyrics.isEmpty, !activitySongId.isEmpty, song != nil else { return }
        let index = activityLyrics.lastIndex { $0.time <= elapsed + 0.15 } ?? 0
        guard index != activityLyricIndex else { return }          // 行号没变 → 不刷新
        let now = Date()
        guard now.timeIntervalSince(lastLyricUpdateAt) >= 5 else { return }  // 节流 ≥5s
        activityLyricIndex = index
        activityLyricLine = activityLyrics[index].text
        lastLyricUpdateAt = now
        syncLiveActivity(isPlaying: isPlaying)
    }

    /// 收卡片：**只有**手动停歌 / 取地址失败 / 队列播完这几种才调。
    /// 用户返回主页、退到桌面、切到别的 App —— 一律不调（用户要的就是退出后还在）。
    private func endLiveActivity(finalLyric: String = "") {
        guard #available(iOS 16.2, *) else { return }
        guard !activitySongId.isEmpty else { return }
        activitySongId = ""
        activityCoverData = nil
        activityLyrics = []
        activityLyricIndex = -1
        activityLyricLine = ""
        Task {
            await MusicLiveActivity.end(finalLyric: finalLyric)
        }
    }

    /// LRC → `[(time, text)]`，按时间升序。
    /// 只认行首的 `[mm:ss.xx]` 时间戳；`[ti:]` `[ar:]` `[offset:]` 这类元信息会被 `parseStamp` 挡掉；
    /// 同一时间戳的多行（原词 / 翻译）都保留，卡片上只会显示命中时间最近的那一条。
    static func parseLRC(_ text: String) -> [(time: Double, text: String)] {
        guard !text.isEmpty else { return [] }
        var rows: [(time: Double, text: String)] = []
        for raw in text.split(separator: "\n") {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("[") else { continue }
            var times: [Double] = []
            var rest = Substring(line)
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let inside = rest[rest.index(after: rest.startIndex)..<close]
                if let stamp = parseStamp(String(inside)) { times.append(stamp) }
                rest = rest[rest.index(after: close)...]
            }
            let lyric = rest.trimmingCharacters(in: .whitespaces)
            guard !lyric.isEmpty, !times.isEmpty else { continue }
            for stamp in times { rows.append((time: stamp, text: lyric)) }
        }
        guard !rows.isEmpty else { return [] }
        return rows.sorted { $0.0 < $1.0 }
    }

    /// `00:12.34` / `1:02.5` / `00:12` → 秒。解析失败（元信息行）返回 nil。
    private static func parseStamp(_ raw: String) -> Double? {
        let parts = raw.split(separator: ":")
        guard parts.count == 2,
              let minutes = Double(parts[0]),
              let seconds = Double(parts[1]),
              minutes >= 0, seconds >= 0, seconds < 60 else { return nil }
        return minutes * 60 + seconds
    }

    /// 把当前曲目推给锁屏 / 控制中心。只在换歌、播放/暂停、seek 时调，不跟 tick 每 0.5 秒刷。
    ///
    /// 这一份就是「退出 App 之后锁屏 / 控制中心 / 灵动岛显示什么」的唯一数据源：
    /// 歌名、歌手、总时长、当前进度、播放速率、封面。缺哪个，锁屏上就少一块。
    func updateNowPlaying() {
        guard let song = song else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        let total = duration > 0 ? duration : song.seconds
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.name,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPMediaItemPropertyPlaybackDuration: total,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let image = artworkCache[song.id] {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// 锁屏封面：**下载一次就进缓存**，之后切回同一首直接复用，不再打网易云的 CDN。
    /// 拉不到（没封面 / 网络断了）就不塞 artwork —— 锁屏会退回系统默认音符，不会卡住。
    private func loadArtwork(for song: NeteaseSong) {
        if artworkCache[song.id] != nil {
            updateNowPlaying()
            return
        }
        guard let url = song.cover else {
            updateNowPlaying()
            return
        }
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data) else { return }
            await MainActor.run {
                guard let self = self else { return }
                // 只留最近 24 张：锁屏封面是大图，别让缓存无限涨
                if self.artworkCache.count >= 24 { self.artworkCache.removeAll() }
                self.artworkCache[song.id] = image
                if self.song?.id == song.id { self.updateNowPlaying() }
            }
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

// MARK: - 时间格式

enum MusicTime {
    /// `03:47`
    static func full(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded())
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// `3:47`（首页播放卡用短格式，跟截图一致）
    static func short(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// `-2:24`（剩余时间**带负号**，spec §9.6）
    static func remaining(total: Double, elapsed: Double) -> String {
        guard total.isFinite, total > 0 else { return "-0:00" }
        return "-" + short(max(total - max(elapsed, 0), 0))
    }
}

// MARK: - 页面（spec §9 一起听主页）

/// 音乐小软件的首页（主页「服务」宫格 → `showMusic` 整页推入）。
///
/// 这一页是导航根：往上 push / 覆盖网易云首页与我的音乐库，往下开播放页和各种 sheet。
/// **不是 tab**，底栏永远是 主页 / 聊天 / 设置 三个。
///
/// 数据全部直连网易云（`NeteaseAPI`），不经过自家后端。
/// ⚠️ push 出来的页面拿不到根背景 —— 必须自己 `.background(AppBackground())`。
struct MusicView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = MusicPlayer.shared
    @ObservedObject private var store = MusicStore.shared

    @State private var personas: [Persona] = []
    @State private var personaID = ""
    @State private var showPlayer = false
    @State private var showQueue = false
    @State private var showLibrary = false
    @State private var showSubtitle = false
    @State private var showBrowser = false
    @State private var showLyricBind = false
    @State private var showPersonaPicker = false
    @State private var preparing = false

    private var persona: Persona? {
        personas.first { $0.id == personaID } ?? personas.first
    }
    private var personaName: String { persona?.name ?? "TA" }
    private var lines: [MusicLyricLine] { store.lines(for: player.song?.id) }
    private var totalSeconds: Double {
        player.duration > 0 ? player.duration : (player.song?.seconds ?? 0)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                topBar

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        duoAvatarBlock
                        togetherBlock
                        lyricBlock
                        entriesRow
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 148)
                }
            }

            playerCard
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
        }
        .background(AppBackground())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .aeSwipeBack { dismiss() }
        .onAppear {
            player.musicScreenVisible = true
            personas = PersonaStore.all()
            if personaID.isEmpty { personaID = personas.first?.id ?? "" }
        }
        .onDisappear { player.musicScreenVisible = false }
        .task {
            await prepareIfNeeded()
            await loadLyrics()
        }
        .onChange(of: player.song?.id) { _ in
            Task { await loadLyrics() }
        }
        .fullScreenCover(isPresented: $showPlayer) { MusicPlayerView() }
        .fullScreenCover(isPresented: $showBrowser) { MusicCloudBrowser() }
        .fullScreenCover(isPresented: $showLibrary) { MusicLibraryView() }
        .sheet(isPresented: $showQueue) { MusicQueueSheet() }
        .sheet(isPresented: $showSubtitle) { MusicSubtitleSheet() }
        .sheet(isPresented: $showLyricBind) { MusicLyricBindSheet(song: player.song) }
        .confirmationDialog("切换角色", isPresented: $showPersonaPicker, titleVisibility: .visible) {
            ForEach(personas) { p in
                Button(p.name) { personaID = p.id }
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .frame(width: 34, height: 34)
                    .glassSurface(in: Circle(), material: .ultraThinMaterial)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回主页")

            Button { showPersonaPicker = true } label: {
                HStack(spacing: 7) {
                    if let p = persona {
                        PersonaAvatar(persona: p, size: 28)
                    }
                    Text(personaName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(AE.textSecondary)
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            Button { showSubtitle = true } label: { circleIcon("gearshape") }
                .buttonStyle(.plain)
                .accessibilityLabel("字幕设置")
            Button { showLibrary = true } label: { circleIcon("slider.horizontal.3") }
                .buttonStyle(.plain)
                .accessibilityLabel("我的音乐库")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private func circleIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(AE.textPrimary)
            .frame(width: 36, height: 36)
            .glassSurface(in: Circle(), material: .ultraThinMaterial)
    }

    // MARK: 一起听双头像（spec §9.2 —— 照网易云官方「一起听」房间页的识别符号）
    //
    // 结构就是「两个等大圆头像并排 + 中间一段横向声波」：不是交叉曲线，也不是光秃秃一条直线。
    // 头像上**不戴任何装饰环 / 圆形描边 / 徽章 / 标签** —— 纯圆形图片（没图就首字母底）。
    private var duoAvatarBlock: some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                DuoAvatar(raw: persona?.avatar ?? "",
                          personaID: persona?.id,
                          initial: persona?.name ?? "",
                          size: 56)
                SoundWaveLine(width: 76, height: 26, isPlaying: player.isPlaying)
                DuoAvatar(raw: Session.shared.avatar,
                          personaID: nil,
                          initial: Session.shared.email,
                          size: 56)
            }

            Text("正在一起听")
                .font(.system(size: 11))
                .foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    // MARK: 共听文案（spec §9.3）

    private var togetherBlock: some View {
        VStack(spacing: 5) {
            Text(togetherLine)
                .font(.system(size: 13))
                .foregroundStyle(AE.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(personaName) 和你共用一份播放列表，切歌、拉进度都会同步到聊天里。")
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
    }

    private var togetherLine: String {
        let total = store.totalListenSeconds
        if player.isPlaying {
            return total >= 60
                ? "和 \(personaName) 一起听着，累计 \(store.listenSummary)"
                : "和 \(personaName) 一起听着，才刚刚开始"
        }
        if total >= 60 {
            return "\(personaName) 在等你按下播放，你们一共听了 \(store.listenSummary)"
        }
        return "\(personaName) 在等你按下播放，今天还没一起听过歌"
    }

    // MARK: 歌词三行区（spec §9.4）

    private var lyricBlock: some View {
        VStack(spacing: 9) {
            if player.song == nil {
                Text("还没有选歌")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text("点下面的网易云，挑一首开始和 \(personaName) 一起听。")
                    .font(.system(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else if lines.isEmpty {
                Text("这首歌还没有歌词")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text("绑定 LRC 歌词后，播放时会逐行滚动，唱到哪一句亮到哪一句。")
                    .font(.system(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button { showLyricBind = true } label: {
                    Text("绑定歌词")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.hex(0x1C2231).opacity(0.9), in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                let index = MusicLRC.index(in: lines, at: player.elapsed)
                lyricRow(text: neighbor(index, -1), active: false)
                lyricRow(text: neighbor(index, 0), active: true)
                lyricRow(text: neighbor(index, 1), active: false)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture {
            if !lines.isEmpty { showPlayer = true }
        }
    }

    private func neighbor(_ index: Int?, _ offset: Int) -> String {
        guard let i = index else {
            return offset == 0 ? (player.song?.name ?? "") : ""
        }
        let j = i + offset
        return lines.indices.contains(j) ? lines[j].text : ""
    }

    private func lyricRow(text: String, active: Bool) -> some View {
        Text(text.isEmpty ? " " : text)
            .font(.system(size: active ? 15 : 12.5, weight: active ? .semibold : .regular))
            .foregroundStyle(active ? AE.textPrimary : AE.textSecondary)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    // MARK: 两个入口（网易云首页 / 我的音乐库）

    private var entriesRow: some View {
        HStack(spacing: 10) {
            entryPill(title: "网易云", note: "排行榜 · 搜索", icon: "cloud") { showBrowser = true }
            entryPill(title: "我的音乐库", note: "\(store.localTracks.count) 首本地", icon: "music.note.list") {
                showLibrary = true
            }
        }
    }

    private func entryPill(title: String, note: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AE.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    Text(note)
                        .font(.system(size: 10))
                        .foregroundStyle(AE.textSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.7))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .glassCard(cornerRadius: 14)
        }
        .buttonStyle(AevisPressStyle(scale: 0.97))
    }

    // MARK: 底部播放器卡（spec §9.6）

    private var playerCard: some View {
        VStack(spacing: 9) {
            if !player.errorText.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 10))
                    Text(player.errorText)
                        .font(.system(size: 11))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(AE.warm)
            }

            HStack(spacing: 11) {
                CoverImage(url: player.song?.cover, size: 52, radius: 10)

                VStack(alignment: .leading, spacing: 2) {
                    Text(player.song?.name ?? "还没有选歌")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text(player.song?.artist ?? "点这里去网易云挑一首")
                        .font(.system(size: 11))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if player.isLoading {
                    ProgressView().controlSize(.small)
                }
            }

            progressRow
            controls
        }
        .padding(14)
        .glassCard(cornerRadius: 20)
        .contentShape(Rectangle())
        .onTapGesture {
            if player.song != nil { showPlayer = true }
        }
    }

    private var progressRow: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(AE.textSecondary.opacity(0.22))
                        .frame(height: 3)
                    Capsule()
                        .fill(AE.accent)
                        .frame(width: max(geo.size.width * player.progress,
                                          player.progress > 0 ? 3 : 0),
                               height: 3)
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 3)

            HStack(spacing: 0) {
                Text(MusicTime.short(player.elapsed))
                Spacer(minLength: 0)
                Text(MusicTime.remaining(total: totalSeconds, elapsed: player.elapsed))
            }
            .font(.system(size: 10))
            .foregroundStyle(AE.textSecondary)
            .monospacedDigit()
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            controlButton(player.repeatSymbol) { player.cycleRepeat() }
            Spacer(minLength: 0)
            controlButton("backward.end") { player.previous() }
            Spacer(minLength: 0)
            Button {
                if player.song == nil { showBrowser = true } else { player.toggle() }
            } label: {
                Image(systemName: player.isPlaying ? "pause" : "play")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(AE.textPrimary)
                    .frame(width: 44, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
            Spacer(minLength: 0)
            controlButton("forward.end") { player.next() }
            Spacer(minLength: 0)
            controlButton("list.bullet") { showQueue = true }
        }
    }

    private func controlButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(AE.textPrimary)
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 数据

    /// 首次进页面：只摆好队列（不出声），让「在等你按下播放」这句话成立。
    @MainActor
    private func prepareIfNeeded() async {
        guard player.song == nil, !preparing else { return }
        preparing = true
        defer { preparing = false }
        do {
            let lists = try await NeteaseAPI.recommendPlaylists(limit: 3)
            guard let first = lists.first else { return }
            let songs = try await NeteaseAPI.playlistSongs(id: first.id)
            player.prepare(songs)
        } catch {
            // 没网 / 接口变了：首页照样能进，播放卡显示空状态
        }
    }

    @MainActor
    private func loadLyrics() async {
        guard let song = player.song else { return }
        await store.fetchRemoteLyricsIfNeeded(for: song)
    }
}

// MARK: - 网易云首页（spec §2，push / 整页覆盖的浏览器）

/// 网易云自己的内容页：搜索 + 推荐歌单 + 歌单曲目。
///
/// **这块是上一版 `MusicView` 的搜索 / 歌单 / 播放入口，逻辑一个字没改**，
/// 只是从「音乐首页」降级成「从首页点进网易云」的二级页，接的仍是同一套 `NeteaseAPI`。
struct MusicCloudBrowser: View {
    @Environment(\.dismiss) private var dismiss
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
        .aeSwipeBack { dismiss() }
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
                    Text("网易云")
                        .font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(AE.textPrimary)
                .frame(minWidth: 64, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Spacer(minLength: 0)

            // 数据来源标一下，避免用户以为这是我们自己的曲库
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
        .padding(.top, 6)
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
            ForEach(songs.indices, id: \.self) { index in
                Button {
                    // 整列表进队列，点哪首从哪首开始（spec §5 的「播放列表 · 顺序播放」）
                    Task { await player.playInQueue(songs, startAt: index) }
                } label: {
                    songRow(songs[index])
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
        if player.isPlaying { return "\(MusicTime.full(player.elapsed)) / \(MusicTime.full(totalSeconds)) · 正在播放" }
        if player.errorText.isEmpty, player.progress > 0 { return "已暂停 · \(MusicTime.full(player.elapsed))" }
        return player.song?.artist ?? ""
    }

    private var totalSeconds: Double {
        player.duration > 0 ? player.duration : (player.song?.seconds ?? 0)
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
struct CoverImage: View {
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

// MARK: - 一起听的声波连线（spec §9.2）

/// 网易云一起听房间页那条「横向声波」：76×26，1pt 中线打底 + 4 段正弦。
///
/// 播放时整条轻轻呼吸（纵向 0.92 ↔ 1.06），暂停冻结。
/// 用 `TimelineView(.animation(paused:))` 驱动 —— 暂停时 SwiftUI 直接把时间线停掉，
/// 不自己开 Timer，也不在暂停时白烧 CPU。
struct SoundWaveLine: View {
    var width: CGFloat = 76
    var height: CGFloat = 26
    var isPlaying: Bool = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.15, paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            // 0.99 ± 0.07 → 0.92…1.06，一个来回约 4 秒，够轻
            let breath: CGFloat = isPlaying ? 0.99 + 0.07 * CGFloat(sin(t * 1.6)) : 1
            ZStack {
                // 打底中线：1pt、很淡，波形围着它上下摆
                Capsule()
                    .fill(AE.textSecondary.opacity(0.25))
                    .frame(height: 1)
                SoundWaveShape()
                    .stroke(AE.textSecondary.opacity(0.55),
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .frame(height: height)
                    .scaleEffect(y: breath)
            }
            .frame(width: width, height: height)
        }
        .frame(width: width, height: height)
        .allowsHitTesting(false)
    }
}

/// 4 段振幅 12 / 5 / 14 / 7 的波形（中间两段最大、两端收小）。
///
/// 每段用一条三次曲线画一个「拱」，相邻段上下交错 —— 观感就是一段音频波形，
/// 不是正弦连续曲线（那样两端收不干净，不像网易云那张图）。
struct SoundWaveShape: Shape {
    var amplitudes: [CGFloat] = [12, 5, 14, 7]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let mid = rect.midY
        let count = max(amplitudes.count, 1)
        let segment = rect.width / CGFloat(count)
        path.move(to: CGPoint(x: rect.minX, y: mid))
        for (i, raw) in amplitudes.enumerated() {
            let x0 = rect.minX + segment * CGFloat(i)
            let x1 = x0 + segment
            let sign: CGFloat = i % 2 == 0 ? -1 : 1
            // 别画到框外：留 1pt 给描边本身
            let amp = min(raw, max(rect.height / 2 - 1, 1))
            path.addCurve(
                to: CGPoint(x: x1, y: mid),
                control1: CGPoint(x: x0 + segment * 0.28, y: mid + sign * amp),
                control2: CGPoint(x: x1 - segment * 0.28, y: mid + sign * amp)
            )
        }
        return path
    }
}

// MARK: - 一起听里的纯圆形头像

/// 纯圆形头像：本地文件 → 远程缓存 → 首字母单色底。
/// **不画任何外圈 / 描边 / 徽章**（用户明确否掉了头像上那圈装饰）。
private struct DuoAvatar: View {
    let raw: String
    let personaID: String?
    let initial: String
    var size: CGFloat = 56

    var body: some View {
        Group {
            if let image = localImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let url = LocalAvatarStore.resolve(raw) {
                CachedRemoteImage(url: url, scope: "music-duo:\(personaID ?? raw)") {
                    placeholder
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var localImage: UIImage? {
        if let id = personaID, let image = LocalAvatarStore.image(personaID: id) { return image }
        return LocalAvatarStore.localImage(raw)
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color.hex(0xE6E2EC), Color.hex(0xD5D8E6)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Text(letter)
                .font(.system(size: size * 0.38, weight: .medium))
                .foregroundStyle(AE.textSecondary)
        }
    }

    private var letter: String {
        let trimmed = initial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }
}
