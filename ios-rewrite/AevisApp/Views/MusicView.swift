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
    /// 回前台对账（灵动岛 / 锁屏 / 系统暂停都可能在我们不在前台时改状态）
    private var foregroundObserver: NSObjectProtocol?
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

        // 回前台对账：用户原话「从灵动岛点进去会暂停音乐，但是你显示的还是在播放，然后系统那些也没有」。
        // 灵动岛 / 锁屏 / 系统回收都能在 App 不在前台时改播放状态，回前台必须按**播放器真实状态**
        // 把 UI + 锁屏（NowPlaying）+ 灵动岛一起刷一遍，界面不许再骗人。
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.syncPlaybackState() }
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
                startedAt: Date().addingTimeInterval(-self.elapsed),
                elapsed: self.elapsed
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
        let now = elapsed
        Task {
            await MusicLiveActivity.update(
                title: current.name,
                artist: current.artist,
                coverData: cover,
                lyricLine: line,
                isPlaying: playing,
                duration: total,
                startedAt: startedAt,
                elapsed: now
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

    /// 把「界面 / 锁屏 / 灵动岛」全部对齐到 `AVPlayer` 的**真实状态**。
    ///
    /// 播放 / 暂停 / 切歌 / 拖进度这四条路径各自已经同步过了；这里兜的是
    /// 「App 不在前台时被别人改了状态」：从灵动岛点进来、锁屏暂停、来电打断、系统回收。
    /// 不对账就会出现用户说的「显示还在播放，其实已经暂停」。
    func syncPlaybackState() {
        if player.currentItem != nil {
            switch player.timeControlStatus {
            case .playing:
                if !isPlaying { isPlaying = true }
            case .paused:
                if isPlaying { isPlaying = false }
            case .waitingToPlayAtSpecifiedRate:
                break
            @unknown default:
                break
            }
            let seconds = CMTimeGetSeconds(player.currentTime())
            if seconds.isFinite, seconds >= 0 {
                elapsed = seconds
                let total = duration > 0 ? duration : (song?.seconds ?? 0)
                progress = total > 0 ? min(max(seconds / total, 0), 1) : 0
            }
        } else if isPlaying {
            isPlaying = false
        }
        updateNowPlaying()
        syncLiveActivity(isPlaying: isPlaying)
    }

    /// 锁屏封面：**先读本地缓存**（`Caches/aevis-music/song-<id>.jpg`），没有再下一次并落盘。
    /// 拉不到（没封面 / 断网且本地也没有）就不塞 artwork —— 锁屏会退回系统默认音符，不会卡住。
    private func loadArtwork(for song: NeteaseSong) {
        if artworkCache[song.id] != nil {
            updateNowPlaying()
            return
        }
        guard song.id > 0 else {
            updateNowPlaying()
            return
        }
        let key = MusicArtworkCache.songKey(song.id)
        if let disk = MusicArtworkCache.shared.memoryImage(for: key) {
            artworkCache[song.id] = disk
            updateNowPlaying()
            return
        }
        Task { [weak self] in
            // 磁盘命中 → 直接出图，不再碰网络
            if let disk = await MusicArtworkCache.shared.storedImage(for: key) {
                await MainActor.run {
                    guard let self = self else { return }
                    self.storeArtwork(disk, for: song.id)
                }
                return
            }
            guard let image = await MusicArtworkCache.shared.remoteImage(for: key, url: song.cover) else { return }
            await MainActor.run {
                guard let self = self else { return }
                self.storeArtwork(image, for: song.id)
            }
        }
    }

    /// 内存里只留最近 24 张：锁屏封面是大图，别让缓存无限涨（磁盘那份不删，下次还能秒出）
    private func storeArtwork(_ image: UIImage, for songID: Int64) {
        if artworkCache.count >= 24 { artworkCache.removeAll() }
        artworkCache[songID] = image
        if song?.id == songID { updateNowPlaying() }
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

// MARK: - 屏幕左边缘右滑返回（音乐模块专用）

/// 只在**屏幕左边缘 24pt 内**起手、且水平位移明显压过纵向时才返回的音乐模块返回手势。
///
/// 为什么不直接用 `aeSwipeBack`（整屏跟手）：用户原话是
/// 「你直接进去的话，在这里它可以往右滑，容易往下滑，你这白做了」——
/// 音乐页整页都是纵向滚动（歌单 / 搜索结果 / 逐行歌词），整屏跟手会把「上下滚」
/// 判成「右滑返回」，手指一斜就退出去。这里三条硬规则：
///
/// 1. **起手区**：`startLocation.x <= 24` 才接管，页面中间怎么滑都不返回；
/// 2. **轴锁**：水平位移必须大于纵向的 2 倍（`abs(tx) > abs(ty) * 2`），否则本次手势彻底放弃，
///    完全交给内部 `ScrollView`（纵向手势一律不返回）；
/// 3. **阈值**：水平位移 > 60pt（或预测终点甩得够快）才关，避免轻碰就退。
struct AEEdgeSwipeBack: ViewModifier {
    var enabled: Bool = true
    /// 起手区宽度（屏幕最左侧）
    var edge: CGFloat = 24
    /// 关闭阈值（水平位移，pt）
    var threshold: CGFloat = 60
    let onClose: () -> Void

    @State private var dx: CGFloat = 0
    /// 本次手势已做过方向判定
    @State private var decided = false
    /// 本次手势已锁定为横向
    @State private var locked = false

    private var width: CGFloat { UIScreen.main.bounds.width }

    /// 跟手阶段必须无动画，否则每帧插值 → 手指后面拖残影
    private func follow(_ x: CGFloat) {
        var t = Transaction()
        t.animation = nil
        withTransaction(t) { dx = x }
    }

    func body(content: Content) -> some View {
        content
            .offset(x: dx)
            .simultaneousGesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .global)
                    .onChanged { v in
                        guard enabled else { return }
                        // ① 不是边缘起手 → 完全不接管（内部滚动 / 点击都不受影响）
                        guard v.startLocation.x <= edge else { return }

                        if !decided {
                            guard abs(v.translation.width) + abs(v.translation.height) >= 10 else { return }
                            decided = true
                            // ② 轴锁：水平要压过纵向 2 倍；否则本次手势判给 ScrollView
                            locked = abs(v.translation.width) > abs(v.translation.height) * 2
                            if !locked { return }
                        }
                        guard locked else { return }

                        let tx = v.translation.width
                        // 右滑 1:1 跟手，左滑只给 0.12 的橡皮筋
                        follow(tx >= 0 ? tx : tx * 0.12)
                    }
                    .onEnded { v in
                        guard enabled else { return }
                        let wasLocked = decided && locked
                        decided = false
                        locked = false
                        guard wasLocked else { return }

                        let tx = v.translation.width
                        let predicted = v.predictedEndTranslation.width
                        if tx > threshold || predicted > threshold * 1.6 {
                            withAnimation(.easeOut(duration: 0.18)) { dx = width }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { onClose() }
                        } else {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) { dx = 0 }
                        }
                    }
            )
    }
}

extension View {
    /// 音乐模块的边缘右滑返回：`.aeEdgeSwipeBack { dismiss() }`
    func aeEdgeSwipeBack(enabled: Bool = true, onClose: @escaping () -> Void) -> some View {
        modifier(AEEdgeSwipeBack(enabled: enabled, onClose: onClose))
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
        .aeEdgeSwipeBack { dismiss() }
        .onAppear {
            player.musicScreenVisible = true
            // 进音乐页先对一次账：从灵动岛 / 锁屏回来时状态可能已经变了
            player.syncPlaybackState()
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
            // 标准导航返回：圆形浅底 + `chevron.left` + 44×44 命中区。
            // 旧版是 34×34、和头像挤在一起，用户原话「那个左上角返回键是没有的，就只有一个这种的」。
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .frame(width: 44, height: 44)
                    .background(
                        Circle().fill(AE.textPrimary.opacity(0.06))
                    )
                    .overlay(
                        Circle().stroke(AE.textSecondary.opacity(0.14), lineWidth: 0.5)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .frame(width: 44, height: 44)
            .accessibilityLabel("返回主页")

            Button { showPersonaPicker = true } label: {
                HStack(spacing: 7) {
                    if let p = persona {
                        PersonaAvatar(persona: p, size: 26)
                    }
                    Text(personaName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(AE.textSecondary)
                }
                .padding(.leading, 2)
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
        .padding(.top, 4)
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
                // 两个头像错相位呼吸（差 0.6s）——用户说「到一起听的时候，它那个动效是没有的」
                BreathingAvatar(isPlaying: player.isPlaying, delay: 0) {
                    DuoAvatar(raw: persona?.avatar ?? "",
                              personaID: persona?.id,
                              initial: persona?.name ?? "",
                              size: 56)
                }
                SoundWaveLine(width: 76, height: 26, isPlaying: player.isPlaying)
                BreathingAvatar(isPlaying: player.isPlaying, delay: 0.6) {
                    DuoAvatar(raw: Session.shared.avatar,
                              personaID: nil,
                              initial: Session.shared.email,
                              size: 56)
                }
            }

            Text(player.isPlaying ? "正在一起听" : "一起听 · 已暂停")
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
                Text("暂无歌词")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text("网易云这首没有给歌词。点进播放页可以手动贴一份 LRC。")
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
            // 还没唱到第一句：中间那行给第一句，**不给歌名**（拿歌名当歌词就是造假）
            return offset == 0 ? (lines.first?.text ?? "") : ""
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
            // 两个入口**严格分开**（用户原话：「那个本地音乐库是本地上传的，不是网易云，谢谢」）：
            // 左边=网易云的在线内容，右边=本机导入的音频文件，互不混。
            entryPill(title: "网易云", note: "排行榜 · 搜索 · 歌单", icon: "cloud") { showBrowser = true }
            entryPill(title: "我的音乐库",
                      note: store.localTracks.isEmpty ? "还没有导入本地音乐" : "本机导入 · \(store.localTracks.count) 首",
                      icon: "music.note.list") {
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

    /// 底部悬浮播放卡。
    ///
    /// 2026-12-13 用户原话：「下面那个卡片，那个播放那个卡片你重新做一下吧，那个有点太小了，
    /// 那个大一点，然后中规中矩一些，多一点那种。」——旧版 52pt 封面 + 3pt 线 + 两端时间 +
    /// 一整排 5 个按钮，视线到处跑还挤。
    ///
    /// 现在：整体 **100pt**（旧版约 78pt）、封面 56×56、两行文案（歌名 15 / 歌手·专辑 11.5）、
    /// 右侧只留「下一首 34 + 播放 40」两个大命中区、底部一条 2pt 进度线（贴边内缩 12、距底 10）。
    /// 材质仍是 `glassCard`（不自己造玻璃）。
    private var playerCard: some View {
        VStack(spacing: 0) {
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
                .padding(.horizontal, 14)
                .padding(.top, 11)
            }

            HStack(spacing: 12) {
                CoverImage(url: player.song?.cover, size: 56, radius: 12,
                           cacheKey: player.song.map { MusicArtworkCache.songKey($0.id) })

                VStack(alignment: .leading, spacing: 3) {
                    Text(player.song?.name ?? "还没有选歌")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    // 第二行恒定两段信息：歌手 · 专辑（空状态换成引导语，不塌成一条）
                    Text(playerCardSubtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if player.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 80, height: 40)
                } else {
                    HStack(spacing: 6) {
                        Button {
                            player.next()
                        } label: {
                            Image(systemName: "forward.end")
                                .font(.system(size: 15, weight: .regular))
                                .foregroundStyle(AE.textPrimary.opacity(0.9))
                                .frame(width: 34, height: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("下一首")

                        Button {
                            if player.song == nil { showBrowser = true } else { player.toggle() }
                        } label: {
                            Image(systemName: player.isPlaying ? "pause" : "play")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(AE.textPrimary)
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(AE.textPrimary.opacity(0.08)))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
                    }
                }
            }
            .frame(minHeight: 56)
            .padding(.horizontal, 14)
            .padding(.top, 13)

            Spacer(minLength: 8)

            // 底部 2pt 进度线：左右各内缩 12（比内容区的 14 更贴边），距底 10
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(AE.textSecondary.opacity(0.12))
                        .frame(height: 2)
                    Capsule()
                        .fill(AE.accent)
                        .frame(width: max(geo.size.width * player.progress,
                                          player.progress > 0 ? 2 : 0),
                               height: 2)
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 2)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        // 高度**写死**（不用 minHeight）：这张卡是 `ZStack(alignment: .bottom)` 里的浮层，
        // 里面又有 `Spacer`，只写 minHeight 会让它被撑到整屏高。出错时多给一行的高度。
        .frame(height: player.errorText.isEmpty ? 100 : 124)
        .glassCard(cornerRadius: 22)
        .contentShape(Rectangle())
        .onTapGesture {
            if player.song != nil { showPlayer = true }
        }
    }

    /// 播放卡第二行：`歌手 · 专辑`（专辑为空就只留歌手；空状态给引导语）
    private var playerCardSubtitle: String {
        guard let song = player.song else { return "点这里去网易云挑一首" }
        return song.album.isEmpty ? song.artist : "\(song.artist) · \(song.album)"
    }

    // 下面三段（`progressRow` / `controls` / `controlButton`）是**旧播放卡**的部件。
    // 2026-12-13 播放卡重做后 `playerCard` 不再引用它们（进度线内联成卡片底部那条 2pt 线，
    // 播放 / 下一首内联成右侧两个大命中区）。留着是因为 `MusicView` 的 body 还挂着
    // `showQueue` 的面板，队列入口挪走之前别删。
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
    /// 网易云登录态（本机 cookie，只在这里读昵称/是否登录）
    @ObservedObject private var ncSession = NeteaseSession.shared

    @State private var showLogin = false
    @State private var confirmSignOut = false

    @State private var query = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var searching = false
    @State private var results: [NeteaseSong] = []
    @State private var searchError = ""

    @State private var playlists: [NeteasePlaylist] = []
    @State private var listLoading = true
    @State private var listError = ""

    /// 推荐新歌（三块各自独立 state，一段失败不影响其它两段）
    @State private var newsongs: [NeteaseSong] = []
    @State private var newsongsLoading = true
    @State private var newsongsError = ""

    /// 排行榜
    @State private var tops: [NeteasePlaylist] = []
    @State private var topsLoading = true
    @State private var topsError = ""

    /// 我的音乐（登录后才有：第 1 个是「我喜欢的音乐」，后面是收藏 / 自建歌单）
    ///
    /// 用户原话：「玩云的话，他不止就是说他能看到我的喜欢，我收藏我对你的歌单那些啥的都要可以的」。
    /// **未登录 / 拉不到就是空数组**，界面整块不出现（不给「请登录」占位）。
    @State private var mine: [NeteasePlaylist] = []
    @State private var mineLoading = false
    /// 顶部登录胶囊里的小头像（走 `MusicArtworkCache`：内存 → 磁盘 → 网络，不当场重拉）
    @State private var ncAvatarImage: UIImage?

    /// 非 nil = 正看这个歌单的曲目
    @State private var opened: NeteasePlaylist?
    @State private var tracks: [NeteaseSong] = []
    @State private var tracksLoading = false
    @State private var tracksError = ""

    /// 搜索词非空时整页切到结果模式
    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searchMode: Bool { !trimmed.isEmpty }

    var body: some View {
        // ⚠️ 布局 bug 修复（用户截图 1：整页内容被挤在右侧约 40% 宽的一条，左边一大片空白）。
        // 之前的写法只有 `VStack + ScrollView + padding`，没有一处显式声明「撑满整宽」；
        // 里面最宽的子视图是 132pt 的歌单卡片，某些系统版本会据此把整页算成窄条。
        // 现在：背景与内容分层，内容每一层都写死 `maxWidth: .infinity`，任何子视图都挤不窄它。
        ZStack {
            AppBackground().ignoresSafeArea()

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
                            // 网易云官方的站位：先「推荐新歌」（能直接点播），再「排行榜」，最后「推荐歌单」。
                            // 三块各自 loading / 空 / 失败，任何一块挂了另外两块照常显示。
                            // 登录后最上面再加一块「我的音乐」（我喜欢的 + 我收藏的歌单）——
                            // 没登录 / 没歌单时它整块不出现，下面三块的位置与原来完全一致。
                            if ncSession.loggedIn, !mine.isEmpty { mineBlock }
                            newsongBlock
                            topBlock
                            recommendBlock
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 24)
                }
                .frame(maxWidth: .infinity)

                if player.song != nil { miniBar }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .aeEdgeSwipeBack { dismiss() }
        .onChange(of: query) { value in scheduleSearch(value) }
        // 在本页登录成功 → 立刻补一次「我的音乐」，不用退出去再进来
        .onChange(of: ncSession.loggedIn) { value in
            if value {
                Task { await loadMine(force: true) }
            } else {
                mine = []
            }
        }
        .onDisappear { searchTask?.cancel() }
        .sheet(isPresented: $showLogin) { NeteaseLoginSheet() }
        .confirmationDialog("退出网易云登录？", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                ncSession.signOut()
                // 顺手把「我的音乐」清掉：否则换个号登录会先闪一下上一个号的歌单
                mine = []
                ncAvatarImage = nil
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后回到游客态：搜索和免费曲照常能听，会员曲会变灰。")
        }
        .task {
            // 四路并发（原来只拉歌单，所以整页除了歌单卡片什么都没有）。
            // 用 async let 而不是串行 await：新歌 / 排行榜 / 我的音乐任何一路挂了，其余照常出来。
            async let playlistsJob: Void = loadPlaylists()
            async let newsongsJob: Void = loadNewsongs()
            async let topsJob: Void = loadTops()
            async let mineJob: Void = loadMine()
            _ = await (playlistsJob, newsongsJob, topsJob, mineJob)
        }
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 10) {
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

            Text("网易云")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(AE.textPrimary)

            Spacer(minLength: 0)

            // 登录态：未登录可点（打开登录面板），已登录显示「头像 + 昵称」，点进去是「退出登录？」。
            // 网易云的搜索 / 播放仍然**匿名可用**，登录只是让会员曲、「我喜欢的」这些能用上。
            //
            // 用户原话：「网易云登录后应该拿到，就是拿到我的名字，拿到这些」——
            // 所以登录后这里必须是「真头像 + 真昵称」，不是一行灰字。
            Button {
                if ncSession.loggedIn { confirmSignOut = true } else { showLogin = true }
            } label: {
                HStack(spacing: 5) {
                    if ncSession.loggedIn { ncAvatar }
                    Text(ncSession.loggedIn
                         ? (ncSession.nickname.isEmpty ? "已登录" : ncSession.nickname)
                         : "未登录 · 点这里登录")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(ncSession.loggedIn ? AE.accent : AE.textSecondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(AE.textSecondary.opacity(0.7))
                }
                .padding(.leading, ncSession.loggedIn ? 4 : 9)
                .padding(.trailing, 9)
                .padding(.vertical, ncSession.loggedIn ? 3 : 5)
                .background(Capsule().fill(AE.textSecondary.opacity(0.10)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ncSession.loggedIn ? "网易云已登录，点此退出" : "登录网易云")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    // MARK: 头像（顶部登录胶囊）

    /// `avatarUrl` 存的是字符串，这里补一次 `http://` → `https://`
    /// （ATS 不放行明文，网易云给的头像地址是 http）。
    private var ncAvatarURL: URL? {
        var s = ncSession.avatar.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("http://") { s = "https://" + s.dropFirst("http://".count) }
        return URL(string: s)
    }

    /// 已登录时的 22pt 圆形头像。加载中 / 加载失败都回落成「昵称首字」圆形占位，绝不留白。
    @ViewBuilder
    private var ncAvatar: some View {
        Group {
            if let image = ncAvatarImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 22, height: 22)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(AE.textSecondary.opacity(0.16), lineWidth: 0.5))
            } else {
                ncAvatarFallback
            }
        }
        .task(id: ncSession.avatar) { await loadAvatar() }
    }

    private var ncAvatarFallback: some View {
        Text(String(ncSession.nickname.first ?? "网"))
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(AE.accent)
            .frame(width: 22, height: 22)
            .background(Circle().fill(AE.accent.opacity(0.16)))
            .overlay(Circle().stroke(AE.textSecondary.opacity(0.14), lineWidth: 0.5))
    }

    /// 头像走 `MusicArtworkCache`（内存 → 磁盘 → 网络），和封面同一套，切页回来不再重拉。
    @MainActor
    private func loadAvatar() async {
        guard let url = ncAvatarURL else {
            ncAvatarImage = nil
            return
        }
        let key = "ncavatar-" + MusicArtworkCache.urlKey(url)
        let image = await MusicArtworkCache.shared.image(for: key, url: url, maxPixel: 66)
        ncAvatarImage = image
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

    // MARK: 我的音乐（我喜欢的 + 我收藏的歌单）

    /// 登录后置顶的一块。用户原话：「玩云的话，他不止就是说能看到我的喜欢，
    /// 我收藏我对你的歌单那些啥的都要可以的」——所以这里就是**他自己的歌单列表**：
    /// 第 1 个「我喜欢的音乐」（左上角红心角标区分），后面全是收藏 / 自建的。
    ///
    /// 卡片**直接复用 `playlistCard`**（和排行榜 / 推荐歌单同一套样式），
    /// 点开走和排行榜完全一样的路径（`opened = list` + `loadTracks`）。
    private var mineBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("我的音乐", note: mineLoading ? "正在同步…" : "我喜欢的 · 我收藏的")

            ScrollView(.horizontal, showsIndicators: false) {
                // 必须 LazyHStack：最多 100 个收藏歌单，一次性建出来会同时触发上百次封面解码
                LazyHStack(spacing: 12) {
                    ForEach(mine) { list in
                        Button {
                            opened = list
                            Task { await loadTracks(list) }
                        } label: {
                            playlistCard(list, heart: Self.isLikedList(list))
                        }
                        .buttonStyle(AevisPressStyle(scale: 0.95))
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    /// 「我喜欢的音乐」是网易云自己造的那个歌单，名字里带「喜欢的音乐」。
    /// 用它判断而不是「取第一个」——用户可能把别的歌单置顶过。
    private static func isLikedList(_ list: NeteasePlaylist) -> Bool {
        list.name.contains("喜欢的音乐") || list.name.contains("我喜欢的")
    }

    // MARK: 推荐新歌

    /// 网易云官方首页第一屏就是「推荐新歌」——直接能点播，不是只能看歌单。
    private var newsongBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("推荐新歌", note: "点一首直接播")

            if newsongsLoading {
                loadingRow
            } else if !newsongsError.isEmpty || newsongs.isEmpty {
                // 失败和空都只给一行灰字：用户要的是「能听」，不是一堆错误弹窗
                Text("推荐新歌这次没拿到，点上面搜索试试")
                    .font(.system(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    // ⚠️ 必须 LazyHStack：首屏 12 张封面若同时建出来会一起解码，
                    // 把主线程占满（另一个 worker 刚把歌单那块从 HStack 改成 Lazy 修卡死）。
                    LazyHStack(spacing: 12) {
                        ForEach(newsongs.indices, id: \.self) { index in
                            Button {
                                Task { await player.playInQueue(newsongs, startAt: index) }
                            } label: {
                                newsongCard(newsongs[index])
                            }
                            .buttonStyle(AevisPressStyle(scale: 0.95))
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func newsongCard(_ song: NeteaseSong) -> some View {
        let current = player.song?.id == song.id
        return VStack(alignment: .leading, spacing: 6) {
            CoverImage(url: song.cover, size: 108, radius: 16,
                       cacheKey: MusicArtworkCache.songKey(song.id))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: current && player.isPlaying ? "waveform" : "play.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Color.black.opacity(0.42), in: Circle())
                        .padding(6)
                }

            Text(song.name)
                .font(.system(size: 12.5, weight: current ? .semibold : .medium))
                .foregroundStyle(current ? AE.accent : AE.textPrimary)
                .lineLimit(1)
                .frame(width: 108, alignment: .leading)

            Text(song.artist)
                .font(.system(size: 10.5))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
                .frame(width: 108, alignment: .leading)
        }
        .frame(width: 108)
    }

    // MARK: 排行榜

    /// 榜单卡片**直接复用 `playlistCard`**（和推荐歌单同一套样式），点开就是整单曲目。
    private var topBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("排行榜", note: "点开看整单")

            if topsLoading {
                loadingRow
            } else if !topsError.isEmpty || tops.isEmpty {
                Text("排行榜没拿到")
                    .font(.system(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(tops) { list in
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
                    // LazyHStack：首屏只建可见的 2~3 张卡片（旧版 HStack 会一次性把 12 张
                    // 卡片连同 12 个 CoverImage 全建出来，同时触发 12 次封面下载 + 解码）。
                    LazyHStack(spacing: 12) {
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

    private func playlistCard(_ list: NeteasePlaylist, heart: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            CoverImage(url: list.cover, size: 132, radius: 18,
                       cacheKey: MusicArtworkCache.playlistKey(list.id))
                .overlay(alignment: .topLeading) {
                    // 「我喜欢的音乐」用一颗小红心区分（其余歌单不画，版面才干净）
                    if heart {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 19, height: 19)
                            .background(Color.red.opacity(0.86), in: Circle())
                            .padding(7)
                    }
                }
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
                CoverImage(url: list.cover, size: 76, radius: 14,
                           cacheKey: MusicArtworkCache.playlistKey(list.id))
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
            CoverImage(url: song.cover, size: 46, radius: 10,
                       cacheKey: MusicArtworkCache.songKey(song.id))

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
                CoverImage(url: player.song?.cover, size: 42, radius: 10,
                           cacheKey: player.song.map { MusicArtworkCache.songKey($0.id) })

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
    private func loadNewsongs(force: Bool = false) async {
        if !force, !newsongs.isEmpty { return }
        newsongsLoading = true
        newsongsError = ""
        do {
            newsongs = try await NeteaseAPI.recommendSongs(limit: 12)
        } catch {
            newsongsError = message(error)
        }
        newsongsLoading = false
    }

    @MainActor
    private func loadTops(force: Bool = false) async {
        if !force, !tops.isEmpty { return }
        topsLoading = true
        topsError = ""
        do {
            tops = try await NeteaseAPI.toplists()
        } catch {
            topsError = message(error)
        }
        topsLoading = false
    }

    /// 「我的音乐」：登录后按 uid 拉自己的歌单（第 1 个是「我喜欢的音乐」）。
    ///
    /// 失败**静默**（`mine` 保持空 → 整块不出现），不弹错也不占位：
    /// 推荐新歌 / 排行榜 / 推荐歌单都还能看，不能因为一块挂了让整页变红。
    @MainActor
    private func loadMine(force: Bool = false) async {
        guard ncSession.loggedIn else {
            mine = []
            return
        }
        if !force, !mine.isEmpty { return }

        var uid = NeteaseAPI.profileUID
        if uid.isEmpty {
            // 只有 cookie 没有 uid（早版本登录过 / 资料还没回）→ 先补一次资料
            await NeteaseAPI.refreshProfile()
            ncSession.refresh()
            uid = NeteaseAPI.profileUID
        }
        guard !uid.isEmpty else { return }

        mineLoading = true
        defer { mineLoading = false }
        do {
            mine = try await NeteaseAPI.userPlaylists(uid: uid, limit: 100)
        } catch {
            mine = []
        }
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

/// 封面图：**本地缓存优先**（`Caches/aevis-music/<key>.jpg`），只有第一次才发请求。
///
/// 用户原话：「这个图片你应该是本地有缓存的，实时向那边拉取是有点麻烦的」。
/// 旧版每行一个 `AsyncImage`：列表一滚就重新拉、断网就空块、切回同一首歌又拉一次。
/// 现在内存 → 磁盘 → 网络三层，视图销毁重建也只是读一次内存。
struct CoverImage: View {
    let url: URL?
    let size: CGFloat
    var radius: CGFloat = 12
    /// 缓存 key：歌曲传 `MusicArtworkCache.songKey(id)`，歌单传 `playlistKey(id)`；
    /// 都不传就按 URL 摘要缓存（同一张图不会重复拉）。
    var cacheKey: String? = nil

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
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
        .task(id: key) { await load() }
    }

    private var key: String {
        if let cacheKey, !cacheKey.isEmpty { return cacheKey }
        if let url { return MusicArtworkCache.urlKey(url) }
        return ""
    }

    private func load() async {
        let key = self.key
        guard !key.isEmpty, url != nil else {
            image = nil
            return
        }
        if let memory = MusicArtworkCache.shared.memoryImage(for: key) {
            image = memory
            return
        }
        // 卡片最大 132pt，@3x 约 400px —— 只要这么多像素，别为一张 132pt 的小图
        // 解码 1400px 的原图（旧版就是这样把主线程占满的）。
        let maxPixel = max(200, size * 3)
        if let disk = await MusicArtworkCache.shared.storedImage(for: key, maxPixel: maxPixel) {
            image = disk
            return
        }
        image = await MusicArtworkCache.shared.image(for: key, url: url, maxPixel: maxPixel)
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

// MARK: - 一起听的声波（spec §9.2）

/// 网易云一起听房间页那条「横向声波」，重做成**真·跳动的柱状波**。
///
/// 用户原话「到一起听的时候，它那个动效是没有的」——旧版只用 `scaleEffect(y:)` 整条
/// 0.92↔1.06 呼吸 6.6fps，幅度只有 ±7%，在真机上几乎看不出来，而且
/// `TimelineView(.animation(paused:))` 一旦以 `paused: true` 建过一次就容易被上层
/// 重建吃掉。这一版：
/// - **每根柱子独立振幅**（相位错开 0.9rad），从 18% 到 100% 高度上下跳，肉眼一眼能看出在动；
/// - 播放时才挂 `TimelineView`，**暂停直接走静态分支**（没有任何 timer / 时间线在跑，完全冻结）；
/// - 15fps 足够顺滑，也不烧电。
struct SoundWaveLine: View {
    var width: CGFloat = 76
    var height: CGFloat = 26
    var isPlaying: Bool = true

    private let barCount = 7
    /// 暂停时的静态形状（高低错落，不是一条直线）
    private let frozen: [CGFloat] = [0.34, 0.62, 0.92, 0.55, 0.80, 0.48, 0.28]

    var body: some View {
        Group {
            if isPlaying {
                TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { context in
                    bars(t: context.date.timeIntervalSinceReferenceDate)
                }
            } else {
                bars(t: nil)
            }
        }
        .frame(width: width, height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func bars(t: Double?) -> some View {
        let spacing: CGFloat = 3
        let barWidth = max((width - spacing * CGFloat(barCount - 1)) / CGFloat(barCount), 1.5)
        HStack(alignment: .center, spacing: spacing) {
            ForEach(0..<barCount, id: \.self) { i in
                let amp = amplitude(i, t)
                Capsule()
                    .fill(AE.textSecondary.opacity(0.55))
                    .frame(width: barWidth, height: max(3, height * amp))
            }
        }
        .frame(width: width, height: height)
    }

    /// 振幅：0.18…1.0。`t == nil`（暂停）时用固定形状。
    private func amplitude(_ index: Int, _ t: Double?) -> CGFloat {
        guard let t else { return frozen[index % frozen.count] }
        let phase = Double(index) * 0.9
        // 两个不同频率叠一下，避免 7 根柱子整齐地一起上下（那样像整体缩放，不像波形）
        let slow = sin(t * 2.2 + phase)
        let fast = sin(t * 4.7 + phase * 1.7) * 0.35
        let v = (slow + fast) * 0.5 + 0.5          // 0…1
        return CGFloat(0.18 + 0.82 * min(max(v, 0), 1))
    }
}

/// 头像呼吸缩放：两个头像**错相位**（调用方传 `delay`，第二个传 0.6s）。
///
/// 同样只在播放时挂时间线；暂停时是恒等缩放，视图完全静止（不跑 timer）。
struct BreathingAvatar<Content: View>: View {
    var isPlaying: Bool
    var delay: Double = 0
    /// 呼吸幅度（±3%，再大就晃眼了）
    var amplitude: CGFloat = 0.03
    @ViewBuilder var content: () -> Content

    var body: some View {
        Group {
            if isPlaying {
                TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate - delay
                    content().scaleEffect(1 + amplitude * CGFloat(sin(t * 1.9)))
                }
            } else {
                content()
            }
        }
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
