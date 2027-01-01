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
// - 工程里还有一个全局静音保活播放器（`BackgroundKeepAlive`），两者共用同一个 session。
//
// ⚠️ 2026-12-13 三处真 bug（用户报「退出再进来歌就暂停」「控制中心没有正在播放」）：
// 1. 旧版 `activateSession()` 用 `guard !sessionReady else { return }` 这个**布尔锁**，
//    只有第一次播放会设 category。可 `BackgroundKeepAlive.start()`（进后台时由
//    `AevisApp` 的 `scenePhase` 调）会把类别改成 `.playback + .mixWithOthers`，
//    回前台时 `stop()` 又 `setActive(false, .notifyOthersOnDeactivation)` ——
//    这一下直接把整个 App 的音频会话停掉，AVPlayer 被系统暂停（歌停了）。之后
//    因为 `sessionReady == true`，我们再也不会把类别改回来 → 永远是「混音 + 非活跃」。
// 2. `.mixWithOthers` 让系统认为本 App **不是**主音频 App：`MPNowPlayingInfoCenter`
//    写进去的东西进不了控制中心 / 锁屏的「正在播放」。这是「为什么系统那里没有」的根。
// 3. 会话被停用后不重新要回来，锁屏点播放也「看起来在播但没声」。
//
// 现在的口径：**每次播放 / 恢复都核对一次真实会话状态**（不看布尔锁），音乐一旦接管
// 会话就把 `BackgroundKeepAlive.musicOwnsSession` 置 true，保活那边从此既不重设
// category、也不 deactivate —— 音乐自己在后台接着放。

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
    /// 进后台：把「正在播放」和会话所有权再确认一次（锁屏 / 控制中心才认我们）
    private var backgroundObserver: NSObjectProtocol?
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

        // 进后台：**只做两件事** —— 把「正在播放」按真实进度重写一次、确认会话还归我们。
        // 绝不 pause、绝不 setActive(false)：要的就是退到桌面以后歌还在放
        // （用户原话「退出了这个 APP 再进入这个 APP 这个歌就会暂停」）。
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                guard self.song != nil, self.player.currentItem != nil else { return }
                // `BackgroundKeepAlive` 的 `scenePhase` 回调可能比这条通知晚，也可能更早；
                // 这里无条件再要一次会话 + 重设类别（幂等），锁屏卡就不会因为我们
                // 被别人改成「可混音」而消失。
                self.activateSession()
                self.updateNowPlaying()
            }
        }
    }

    // 故意不写 deinit：这是全 App 唯一的单例，跟进程同生共死。
    // 在 `@MainActor` 类的 deinit 里碰 `player` / `timeObserver` 会踩隔离规则，
    // 而它根本不会释放，移除观察者属于多余动作。

    /// 列表里点一首歌：同一首 → 就当播放/暂停；不同的 → 重新取地址并播放。
    /// 2026-12-16：同一首按 `id + 来源音源` 认（多音源后各家 id 空间各自独立）。
    func play(_ target: NeteaseSong) async {
        if song?.id == target.id, song?.source == target.source, player.currentItem != nil {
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
        // 旧版这里还有一句 `try? setActive(true)`：那时 `activateSession()` 被布尔锁挡住、
        // 根本不会重设任何东西，只能靠这一句硬要回来。现在 `activateSession()` 每次都会
        // 核对真实会话（类别 + 活跃度），所以只留它一个入口，别两处各自改会话。
        activateSession()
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
            // 2026-12-16：播放地址按歌曲来源音源路由（网易云客户端直连；
            // 直连音源按 sourceID 取自己那条真实地址，上游失败直接显示真实 msg，不静默切源）。
            let url = try await MusicSourceRouter.songURL(for: target)
            guard token == loadToken else { return }   // 已经点了别的歌，这次结果作废
            activateSession()
            let item = AVPlayerItem(url: url)
            player.replaceCurrentItem(with: item)
            player.play()
            isPlaying = true
            isLoading = false
            // 队列里手动找一下当前位置，避免外面只调了 play() 时队列和当前曲对不上
            if let i = queue.firstIndex(where: { $0.id == target.id && $0.source == target.source }) { queueIndex = i }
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

    /// 首次播放时才激活（用户要求：启动不抢焦点），之后**每次播放 / 恢复都核对一遍**。
    ///
    /// 关键：这里**不再用 `sessionReady` 当门闩**。真实世界是会变的 ——
    /// `BackgroundKeepAlive` 进后台时把类别改成 `.playback + .mixWithOthers`，
    /// 回前台时又 `setActive(false)`。一个布尔值记不住这些变化，结果就是
    /// 「歌被暂停」「控制中心没有正在播放」两条用户投诉。现在每次都对着
    /// `AVAudioSession.sharedInstance()` 的实际状态判断，缺什么补什么（幂等）。
    private func activateSession() {
        setupRemoteCommands()
        let session = AVAudioSession.sharedInstance()
        // 类目必须是 `.playback` **且不含 `.mixWithOthers`**：
        // 混音的 App 不被系统当成主音频 App，锁屏 / 控制中心的「正在播放」就是空的。
        let categoryOK = session.category == .playback
            && !session.categoryOptions.contains(.mixWithOthers)
        do {
            if !categoryOK {
                // `.allowAirPlay`：锁屏 / 控制中心能投到 HomePod、AirPods、车机
                try session.setCategory(.playback, mode: .default, options: [.allowAirPlay])
                NSLog("[Music] 音频类别已纠正为 .playback（非混音）")
            }
            try session.setActive(true)
            sessionReady = true
            // 音乐接管了会话：通知保活那边**别再动 category、别再 deactivate**
            BackgroundKeepAlive.musicOwnsSession = true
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

        // 先把「我们不管的」关掉。lock screen 上一次只显示两三个键，如果
        // `skipForward/Backward` 是开的，系统会优先画那两个「15 秒」键，把我们
        // 真正想给的上一首 / 下一首挤掉 —— 看起来就像「控制中心没有我们的控件」。
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        center.seekForwardCommand.isEnabled = false
        center.seekBackwardCommand.isEnabled = false
        center.ratingCommand.isEnabled = false
        center.likeCommand.isEnabled = false
        center.dislikeCommand.isEnabled = false
        center.bookmarkCommand.isEnabled = false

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
            // 歌词：按歌曲来源音源取（网易云直连 / 直连音源走 sourceID），拿不到就给空串
            let lrc = (try? await MusicSourceRouter.lyric(for: target)) ?? ""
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
            // 只有「真的没有歌」才清空。用户返回主页 / 退到桌面**不**走这里 ——
            // 旧版之所以控制中心空着，一半是因为分类被改成混音、一半是因为有路径把它清成了 nil。
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }
        let total = duration > 0 ? duration : song.seconds
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.name,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPMediaItemPropertyPlaybackDuration: total,
            MPMediaItemPropertyAlbumTrackCount: queue.isEmpty ? 1 : queue.count,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            // 下面三项是「系统认不认这张卡」的配套：缺 MediaType 时某些系统版本
            // 会把它当未知类型，控制中心就不画播放器区块。
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyIsLiveStream: false,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        if queue.count > 1 {
            info[MPMediaItemPropertyAlbumTrackNumber] = queueIndex + 1
        }
        if let image = artworkCache[song.id] {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        // iOS 13+ 用播放状态决定锁屏卡停在「播放中」还是「已暂停」；
        // 只写 rate 不写 state 时，部分机型会把它渲染成「未在播放」。
        center.playbackState = isPlaying ? .playing : .paused
        NSLog("[Music] NowPlaying 已更新：%@ · %@ · %.1f/%.1fs · rate=%.0f",
              song.name, song.artist, elapsed, total, isPlaying ? 1.0 : 0.0)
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

    // iPad 自适应：退场位移取容器宽度（GeometryReader），不再按整块屏幕宽度算；
    // iPhone 全屏页下 geo.size.width 与原 UIScreen.main.bounds.width 一致。

    /// 跟手阶段必须无动画，否则每帧插值 → 手指后面拖残影
    private func follow(_ x: CGFloat) {
        var t = Transaction()
        t.animation = nil
        withTransaction(t) { dx = x }
    }

    func body(content: Content) -> some View {
        GeometryReader { geo in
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
                                withAnimation(.easeOut(duration: 0.18)) { dx = geo.size.width }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { onClose() }
                            } else {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) { dx = 0 }
                            }
                        }
                )
        }
    }
}

extension View {
    /// 音乐模块的边缘右滑返回：`.aeEdgeSwipeBack { dismiss() }`
    func aeEdgeSwipeBack(enabled: Bool = true, onClose: @escaping () -> Void) -> some View {
        modifier(AEEdgeSwipeBack(enabled: enabled, onClose: onClose))
    }
}

// MARK: - 页面（spec §9 一起听主页 = 播放页，全 App 只有一个）

/// 音乐小软件的**唯一**页面（主页「服务」宫格 → `showMusic`，**从底部整屏 present**）。
///
/// 2026-12-13 用户原话：「你的播放页一共是有一起听，还有点进去的一个页面知道吧，你这个两个是要合并到一起的」。
/// 以前这里是「一起听主页（∞ 双头像 / 状态文案 / 三行歌词 / 两个入口 / 底部悬浮播放卡）」，
/// 点悬浮卡（`playerCard`）或用 `fullScreenCover` 再盖一个 `MusicPlayerView` —— 结果是**两个播放页、两条进入路径**。
/// 现在：**整页就是那个播放页**（内容全在 `MusicPlayerView`，它同时承担一起听），
/// 本结构只负责容器细节（藏导航栏 / 藏 Dock），不再有任何"从 A 页点进 B 页"的跳转。
///
/// 2026-12-13 二改：入口从 `navigationDestination`（横向 push）改成 `fullScreenCover`（底部整屏），
/// 用户原话「这个播放页它是往右滑……要往右滑才能到这个的」。所以这里保留的 navigation 相关修饰符
/// 只是为了同一个视图在别的容器里也安全，实际呈现由 `HomeView` 的 `fullScreenCover` 决定。
struct MusicView: View {
    @ObservedObject private var player = MusicPlayer.shared

    var body: some View {
        MusicPlayerView()
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            .hidesCapsuleDock()
            .onAppear { player.musicScreenVisible = true }
            .onDisappear { player.musicScreenVisible = false }
    }
}

// MARK: - 网易云内容页（spec §2；2026-12-17 起是音乐页内的一个页面状态，不再是第二层 fullScreenCover）

/// 网易云自己的内容页：搜索 + 推荐新歌 + 排行榜 + 推荐歌单 + 我的音乐 + 歌单曲目 + 切音源 / 登录态。
///
/// **这块是上一版 `MusicView` 的搜索 / 歌单 / 播放入口，逻辑一个字没改**，接的仍是同一套 `NeteaseAPI`。
///
/// 2026-12-17（真机 build135）：用户原话「网易云你又出来了一个那个对吧？……你网易云怎么又出来了一个
/// 那个二级菜单」。以前它是 `MusicPlayerView` 上再盖的一层 `.fullScreenCover`（自带顶栏 +「返回音乐」
/// 胶囊的独立整屏页），播放页上面再套一个整屏页就是用户说的「二级菜单」。
/// 现在**不再由 `fullScreenCover` 呈现**：它由 `MusicPlayerView` 在同一个页面体系里内联切过来
/// （播放页整页移出、本页从右往左推进来），返回走宿主传进来的 `onBack`，回到播放页。
/// 本页内部的功能分层保持不变：切音源 / 登录态 / 网易云登录都是**从下往上的 sheet**，
/// 「我的设置」「排行榜全集」是真正的下钻页（fullScreenCover）。
struct MusicCloudBrowser: View {
    /// 返回播放页（2026-12-17 内嵌化）：由 `MusicPlayerView` 传入，点左上「返回音乐」或左缘右滑时调用。
    ///
    /// ⚠️ 这里**不能用 `@Environment(\.dismiss)`**：内嵌后本页属于音乐模块那一层 fullScreenCover，
    /// `dismiss()` 关掉的会是整个音乐模块，而不是回到播放页。
    var onBack: () -> Void = {}
    @ObservedObject private var player = MusicPlayer.shared
    /// 网易云登录态（本机 cookie，只在这里读昵称/是否登录）
    @ObservedObject private var ncSession = NeteaseSession.shared
    /// 当前音源 / 多音源搜索开关（全局一份，落本机 UserDefaults）
    @ObservedObject private var sourceCenter = MusicSourceCenter.shared

    @State private var showLogin = false
    /// 已登录时点右上角头像 → 整屏「我的设置」页（`NeteaseMineView`）。
    /// 账号详情（退出登录 / 切换账号）在那页里再点头像才进，见 `NeteaseAccountView`。
    @State private var showMine = false
    /// 「我的」页属于哪个音源（2026-12-17：网易云 → `NeteaseMineView`；酷狗 / QQ / 汽水 → 通用 `MusicMineView`）
    @State private var mineSource: MusicSource = .netease
    /// 排行榜全屏二级页（三列渐变网格）
    @State private var showToplist = false
    /// 「切换音源」面板（顶栏小圆按钮）
    @State private var showSourcePicker = false
    /// 「登录态」面板（顶栏右侧胶囊：当前音源登录态 + 四渠道选择登录）
    @State private var showLoginState = false

    @State private var query = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var searching = false
    @State private var results: [NeteaseSong] = []
    @State private var searchError = ""
    /// 多音源搜索：同一首歌多源命中合成一簇（显示哪些音源有、让用户挑一个播放）/ 失败的那几路
    @State private var resultClusters: [MusicSongCluster] = []
    @State private var resultFailures: [MusicSearchFailure] = []
    /// 当前这屏搜索结果是不是多音源聚合出来的
    @State private var resultMulti = false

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

    /// 直连音源（汽水 / 酷狗 / QQ）推荐页：三块各自独立 loading / 空 / 失败，一块挂了另外两块照常显示。
    /// `directHomeSource` = 当前这批数据属于哪个音源；切源后旧数据立刻不再展示（不会把上一家的歌挂在新音源名下）。
    @State private var directHomeSource: MusicSource?
    @State private var directSongs: [NeteaseSong] = []
    @State private var directSongsLoading = true
    @State private var directSongsError = ""
    /// 「换一批」游标（目前只有汽水 song-tab 支持；其它两家为 nil → 不显示换一批按钮）
    @State private var directSongsCursor: String?
    @State private var directCharts: [NeteasePlaylist] = []
    @State private var directChartsLoading = true
    @State private var directChartsError = ""
    @State private var directPlaylists: [NeteasePlaylist] = []
    @State private var directPlaylistsLoading = true
    @State private var directPlaylistsError = ""

    /// 搜索词非空时整页切到结果模式
    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searchMode: Bool { !trimmed.isEmpty }
    /// 当前音源（音乐页默认展示 / 播放 / 登录态都按它来）
    private var currentSource: MusicSource { sourceCenter.current }

    var body: some View {
        // ⚠️ 布局 bug 修复（用户截图 1：整页内容被挤在右侧约 40% 宽的一条，左边一大片空白）。
        // 之前的写法只有 `VStack + ScrollView + padding`，没有一处显式声明「撑满整宽」；
        // 里面最宽的子视图是 132pt 的歌单卡片，某些系统版本会据此把整页算成窄条。
        // 现在：内容每一层都写死 `maxWidth: .infinity`，任何子视图都挤不窄它。
        //
        // 2026-12-17 内嵌化：原来这里是 `ZStack { AppBackground().ignoresSafeArea(); VStack { … } }`。
        // `AppBackground` 自带 `ignoresSafeArea()`，当 ZStack 的兄弟节点会把所在 ZStack 撑高 ~90pt
        // （2.97 事故）。本页现在和播放页并列在 `MusicPlayerView.body` 的 ZStack 里，再这么写会把
        // 播放页的 GeometryReader 一起算歪；所以照 `NeteaseToplistView` / `NeteaseMineView` 的写法，
        // 背景一律走 `.background { AppBackground().ignoresSafeArea() }`（不参与布局、整屏铺满）。
        VStack(spacing: 0) {
            topBar

            searchField
                .padding(.horizontal, 16)
                .padding(.top, 10)

            // 2026-12-16：搜索音源条（四个音源单选 + 「多音源」开关）——
            // 用户原话「搜索的话也可以随时切换音源或者多音源同时搜索」。
            searchSourceBar
                .padding(.horizontal, 16)
                .padding(.top, 8)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    if searchMode {
                        searchBlock
                    } else if currentSource != .netease {
                        // 2026-12-17：汽水 / 酷狗 / QQ 也接上了各自上游的真推荐（推荐歌曲 / 排行榜 / 推荐歌单），
                        // 不再用占位页；数据全来自当前音源自己的接口，不拿网易云冒充。点开歌单 / 榜单复用 `playlistBlock`。
                        if let opened = opened, opened.source == currentSource {
                            playlistBlock(opened)
                        } else {
                            directSourceHome(currentSource)
                        }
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
        // iPad 自适应：宽屏下音乐内容封顶 960pt 居中，背景仍铺满整屏；iPhone 不受影响。
        .frame(maxWidth: 960)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { AppBackground().ignoresSafeArea() }
        // 2026-12-13 三改：**撤掉 `phoneCanvas()`**。
        // 它是在根上套一层 `GeometryReader` + `frame(height: geo.size.height)`，
        // 两层 GeometryReader 叠加后，子视图拿到的宽高提议和真实安全区不一致，
        // 顶栏被挤进状态栏、底行被压出屏幕。用户原话「其他的（评论那些从下弹上的）都能用」，
        // 说明呈现层是好的，问题只出在这层自己加的包装上。
        // 「只适配手机」已经由 TARGETED_DEVICE_FAMILY=1 + UIRequiresFullScreen + 竖屏锁保证，
        // 不需要再在视图层做画布缩放。
        // 左缘右滑返回 = 切回播放页（内嵌后没有可 dismiss 的呈现层，走宿主回调）。
        .aeEdgeSwipeBack { onBack() }
        .onChange(of: query) { value in scheduleSearch(value) }
        // 在本页登录成功 → 立刻补一次「我的音乐」，不用退出去再进来
        .onChange(of: ncSession.loggedIn) { value in
            if value {
                Task { await loadMine(force: true) }
            } else {
                mine = []
            }
        }
        // 切音源（顶栏按钮 / 搜索音源条都能切）：
        // 歌单曲目只属于它自己的音源，切走就收起来；切到哪家就重新拉哪家的推荐（网易云 / 汽水 / 酷狗 / QQ 各拉各的）；
        // 搜索模式下立刻重搜。直连音源的三块状态同步清空，避免旧音源的数据串到新音源标题下。
        .onChange(of: sourceCenter.current) { value in
            opened = nil
            tracks = []
            tracksError = ""
            directHomeSource = nil
            directSongs = []
            directSongsError = ""
            directSongsCursor = nil
            directSongsLoading = true
            directCharts = []
            directChartsError = ""
            directChartsLoading = true
            directPlaylists = []
            directPlaylistsError = ""
            directPlaylistsLoading = true
            if value == .netease {
                Task { await loadNeteaseHome() }
            } else {
                Task { await loadDirectHome(value) }
            }
            if searchMode { scheduleSearch(trimmed) }
        }
        // 单音源 ⇄ 多音源：搜索模式下立刻重搜
        .onChange(of: sourceCenter.searchAllSources) { _ in
            if searchMode { scheduleSearch(trimmed) }
        }
        .onDisappear { searchTask?.cancel() }
        .sheet(isPresented: $showLogin) { NeteaseLoginSheet() }
        // 「切换音源」面板（顶栏小圆按钮）
        .sheet(isPresented: $showSourcePicker) { MusicSourcePickerSheet() }
        // 「登录态」面板（顶栏右侧胶囊）：当前音源登录态 + 四渠道选择登录
        .sheet(isPresented: $showLoginState) {
            MusicSourceLoginSheet(onOpenMine: {
                // 面板收起后再开整屏「我的」—— 两个 present 叠在一起系统会吞掉后一个
                showLoginState = false
                let target = currentSource
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    mineSource = target
                    showMine = true
                }
            })
        }
        // 整屏「我的」：点右上角头像进来。用 `fullScreenCover` 而不是在本页叠一层 ZStack —
        // 本页根 `ZStack` 里那个 `AppBackground().ignoresSafeArea()` 会把尺寸算歪（见 2.97 事故），
        // 叠在里面的子视图会跟着一起偏；`fullScreenCover` 拿到的是真正的屏幕尺寸。
        .fullScreenCover(isPresented: $showMine) {
            if mineSource == .netease {
                NeteaseMineView { list in
                    // 点歌单 → 关掉「我的」→ 回到本页直接打开曲目（不新增第二套曲目列表）
                    showMine = false
                    opened = list
                    tracks = []
                    tracksError = ""
                    Task { await loadTracks(list) }
                }
            } else {
                // 酷狗 / QQ音乐 / 汽水音乐：通用「我的」页（资料卡 + 我喜欢的音乐 + 我创建的歌单，页内点歌播放）
                MusicMineView(source: mineSource)
            }
        }
        // 排行榜全屏二级页。同样用 `fullScreenCover`：本页根 ZStack 里有
        // `AppBackground().ignoresSafeArea()`（会把尺寸算歪），叠在里面的子视图会跟着偏。
        .fullScreenCover(isPresented: $showToplist) {
            NeteaseToplistView { list in
                showToplist = false
                opened = list
                tracks = []
                tracksError = ""
                Task { await loadTracks(list) }
            }
        }
        // 「切换账号」：账号详情页已经 signOut 并发出信号，这里负责关掉「我的」再把登录面板拉起来。
        // 中间留 0.45s —— fullScreenCover 正在收起时立刻 present sheet，系统会吞掉这次 present。
        .onReceive(NotificationCenter.default.publisher(for: NeteaseAccountSwitch.requested)) { _ in
            showMine = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                if !ncSession.loggedIn { showLogin = true }
            }
        }
        .task {
            // 按当前音源拉推荐：网易云走 NeteaseAPI；汽水 / 酷狗 / QQ 走各自上游的推荐接口（互不冒充）。
            if currentSource == .netease {
                await loadNeteaseHome()
            } else {
                await loadDirectHome(currentSource)
            }
            // 拉取三家直连音源的登录态（没登录 / 凭据缺失静默）
            await sourceCenter.refreshRemoteLoginStates()
        }
    }

    /// 网易云首页四路并发（原来只拉歌单，所以整页除了歌单卡片什么都没有）。
    /// 用 async let 而不是串行 await：新歌 / 排行榜 / 我的音乐任何一路挂了，其余照常出来。
    /// 非网易云音源直接返回（各自走直连音源推荐页 `loadDirectHome`）。
    @MainActor
    private func loadNeteaseHome() async {
        guard currentSource == .netease else { return }
        async let playlistsJob: Void = loadPlaylists()
        async let newsongsJob: Void = loadNewsongs()
        async let topsJob: Void = loadTops()
        async let mineJob: Void = loadMine()
        _ = await (playlistsJob, newsongsJob, topsJob, mineJob)
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 8) {
            // 2026-12-16：左上角胶囊文案「网易云」→「返回音乐」（用户原话：「左上角那个改成返回音乐」）。
            // 2026-12-17 内嵌化：走宿主回调切回播放页（同一页内的返回，不再是关掉一层 fullScreenCover）。
            AEBackPill(title: "返回音乐") { onBack() }

            Spacer(minLength: 0)

            // 2026-12-16：头像旁边那颗圆形小图标 →「切换音源」入口
            // （用户原话：「头像旁边左边第二个箭头那个改成切换音源」）。
            Button {
                showSourcePicker = true
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.ae(size: 12.5, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(AE.textSecondary.opacity(0.10)))
                    .overlay(Circle().stroke(AE.textSecondary.opacity(0.14), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换音源，当前是\(currentSource.title)")

            loginStateButton
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    // MARK: 登录态（当前音源）

    /// 顶栏右侧胶囊 = **当前音源的登录态**（用户原话：「第三个登录态，登录态的话默认是当前的一个音源的一个登录态」）。
    /// 点进去开 `MusicSourceLoginSheet`：
    /// - 没登录 → 选渠道登录（酷狗 / QQ音乐 / 网易云 / 汽水音乐）；
    /// - 已登录 → 展示该渠道已登录状态，可退出 / 换号 / 进「我的音乐」。
    ///
    /// 网易云的搜索 / 播放仍然**匿名可用**，登录只是让会员曲、「我喜欢的」这些能用上。
    private var loginStateButton: some View {
        let state = sourceCenter.loginState(for: currentSource)
        return Button {
            // 2026-12-17：已登录的直连音源（酷狗 / QQ / 汽水）点头像 / 昵称胶囊直接进「我的」页
            // （资料卡 + 我喜欢的音乐 + 我创建的歌单，账号切换 / 退出登录也在那一页）；
            // 未登录 / 网易云仍开登录态面板（网易云的「我的设置」入口在面板里的「我的音乐」）。
            if state.loggedIn, currentSource != .netease {
                mineSource = currentSource
                showMine = true
            } else {
                showLoginState = true
            }
        } label: {
            HStack(spacing: 5) {
                // 当前音源的标识色点（网易云红 / QQ音乐黄 / 酷狗蓝 / 汽水绿）
                Circle()
                    .fill(currentSource.themeColor)
                    .frame(width: 7, height: 7)
                if state.loggedIn, currentSource == .netease { ncAvatar }
                Text(loginStateText(state))
                    .font(.ae(size: 10.5, weight: .medium))
                    .foregroundStyle(state.loggedIn ? AE.accent : AE.textSecondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 8, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.7))
            }
            .padding(.leading, state.loggedIn ? 6 : 9)
            .padding(.trailing, 9)
            .padding(.vertical, state.loggedIn ? 3 : 5)
            .background(Capsule().fill(AE.textSecondary.opacity(0.10)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(loginStateText(state))
    }

    /// 胶囊文案：已登录显示昵称（没有昵称就「<音源> · 已登录」）；未登录显示「<音源> · 未登录」
    private func loginStateText(_ state: MusicLoginState) -> String {
        if state.loggedIn {
            return state.nickname.isEmpty ? "\(currentSource.title) · 已登录" : state.nickname
        }
        return "\(currentSource.title) · 未登录"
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
            .font(.ae(size: 10, weight: .semibold))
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
                .font(.ae(size: 14, weight: .medium))
                .foregroundStyle(AE.textSecondary)

            TextField("搜歌 / 歌手 / 专辑", text: $query)
                .font(.ae(size: 14))
                .foregroundStyle(AE.textPrimary)
                .submitLabel(.search)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.ae(size: 15))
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

    // MARK: 搜索音源条（单选音源 + 多音源同时搜索）

    /// 搜索框下面那一行：`网易云 | QQ音乐 | 酷狗 | 汽水音乐 | 多音源`。
    /// 单点某个音源 = 切当前音源并只搜它；点「多音源」= 四个音源并发一起搜（再点一次关掉）。
    /// 搜索中切也会立刻按新范围重搜（`.onChange(of: sourceCenter.current / .searchAllSources)`）。
    private var searchSourceBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(MusicSource.allCases) { source in
                    sourceChip(source)
                }
                multiSourceChip
            }
            .padding(.vertical, 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sourceChip(_ source: MusicSource) -> some View {
        let on = !sourceCenter.searchAllSources && currentSource == source
        return Button {
            sourceCenter.searchAllSources = false
            if sourceCenter.current != source { sourceCenter.current = source }
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(source.themeColor)
                    .frame(width: 6, height: 6)
                Text(source.title)
                    .font(.ae(size: 11.5, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? AE.textPrimary : AE.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Capsule().fill(on ? source.themeColor.opacity(0.16) : AE.textSecondary.opacity(0.08)))
            .overlay(Capsule().stroke(on ? source.themeColor.opacity(0.55) : Color.clear, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切到\(source.title)搜索\(on ? "，当前已选中" : "")")
    }

    private var multiSourceChip: some View {
        let on = sourceCenter.searchAllSources
        return Button {
            sourceCenter.searchAllSources.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.ae(size: 10.5, weight: .semibold))
                Text("多音源")
                    .font(.ae(size: 11.5, weight: on ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(on ? AE.accent : AE.textSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Capsule().fill(on ? AE.accent.opacity(0.16) : AE.textSecondary.opacity(0.08)))
            .overlay(Capsule().stroke(on ? AE.accent.opacity(0.55) : Color.clear, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "多音源同时搜索已开启，点一下关闭" : "多音源同时搜索，点一下开启")
    }

    // MARK: 直连音源推荐页（汽水 / 酷狗 / QQ，2026-12-17）

    /// 非网易云音源（汽水 / 酷狗 / QQ）的推荐页：三块各自独立加载，数据全部来自该音源自己的上游接口，
    /// 不拿网易云数据冒充、不写死假数据；样式复用网易云那套（newsongCard / playlistCard / playlistBlock）。
    /// `ready` = 当前这批数据确实属于 `source`（切源时同步清空，不会把上一家的歌挂在新音源名下）。
    private func directSourceHome(_ source: MusicSource) -> some View {
        let ready = directHomeSource == source
        return VStack(alignment: .leading, spacing: 16) {
            directSongBlock(source, ready: ready)
            directChartBlock(source, ready: ready)
            directPlaylistBlock(source, ready: ready)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 推荐页小节标题（和 `sectionTitle` 同一套字号；汽水多一个「换一批」）
    private func directHeader(_ title: String, note: String, actionTitle: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.ae(size: 15, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Text(note)
                .font(.ae(size: 10.5))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(action: action) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise")
                            .font(.ae(size: 9.5, weight: .semibold))
                        Text(actionTitle)
                            .font(.ae(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(AE.accent)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(actionTitle)
            }
        }
        .padding(.horizontal, 2)
    }

    /// 推荐歌曲：汽水 = song-tab 实时推荐（cursor 递增换一批）；酷狗 = 每日推荐；QQ = 巅峰榜·热歌榜（匿名真数据）
    @ViewBuilder
    private func directSongBlock(_ source: MusicSource, ready: Bool) -> some View {
        let canRefresh = ready && source == .soda && !directSongsLoading && directSongsCursor != nil && directSongsError.isEmpty
        let refreshAction: (() -> Void)? = canRefresh
            ? { Task { await loadDirectSongs(source: source, cursor: directSongsCursor) } }
            : nil
        // 每家的数据来源不同，标题按真实来源写，不混着叫
        let title = source == .soda ? "推荐歌曲" : (source == .kugou ? "每日推荐" : "热歌推荐")
        let note = source == .soda ? "实时推荐 · 点一首直接播"
            : (source == .kugou ? "酷狗每日推荐 · 点一首直接播" : "QQ音乐热歌榜 · 点一首直接播")
        VStack(alignment: .leading, spacing: 12) {
            directHeader(title, note: note,
                         actionTitle: canRefresh ? "换一批" : nil,
                         action: refreshAction)
            if !ready || directSongsLoading {
                loadingRow
            } else if !directSongsError.isEmpty {
                errorLine(directSongsError) { Task { await loadDirectSongs(source: source, cursor: directSongsCursor ?? "1") } }
            } else if directSongs.isEmpty {
                emptyLine("\(source.title)这次没给推荐歌曲，点上面搜索试试")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(directSongs.indices, id: \.self) { index in
                            Button {
                                Task { await player.playInQueue(directSongs, startAt: index) }
                            } label: {
                                newsongCard(directSongs[index])
                            }
                            .buttonStyle(AevisPressStyle(scale: 0.95))
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    /// 排行榜：点开 = `openPlaylist(list)` → 复用 `playlistBlock` 看整单曲目（能直接点播）
    @ViewBuilder
    private func directChartBlock(_ source: MusicSource, ready: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            directHeader("排行榜", note: "点开看曲目")
            if !ready || directChartsLoading {
                loadingRow
            } else if !directChartsError.isEmpty {
                errorLine(directChartsError) { Task { await loadDirectCharts(source: source) } }
            } else if directCharts.isEmpty {
                emptyLine("\(source.title)这次没给排行榜")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(directCharts.prefix(8)) { list in
                            Button {
                                openPlaylist(list)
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

    /// 推荐歌单：点开 = `openPlaylist(list)` → 复用 `playlistBlock` 看整单曲目；汽水可「换一批」（mix 每次随机）
    @ViewBuilder
    private func directPlaylistBlock(_ source: MusicSource, ready: Bool) -> some View {
        let canRefresh = ready && source == .soda && !directPlaylistsLoading && directPlaylistsError.isEmpty
        let refreshAction: (() -> Void)? = canRefresh
            ? { Task { await loadDirectPlaylists(source: source) } }
            : nil
        VStack(alignment: .leading, spacing: 12) {
            directHeader("推荐歌单", note: "点开看曲目",
                         actionTitle: canRefresh ? "换一批" : nil,
                         action: refreshAction)
            if !ready || directPlaylistsLoading {
                loadingRow
            } else if !directPlaylistsError.isEmpty {
                errorLine(directPlaylistsError) { Task { await loadDirectPlaylists(source: source) } }
            } else if directPlaylists.isEmpty {
                emptyLine("\(source.title)这次没给推荐歌单，点上面搜索试试")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(directPlaylists) { list in
                            Button {
                                openPlaylist(list)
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

    /// 打开歌单 / 榜单曲目：先清空上一单的曲目和错误，再按这个 list 的 source 拉曲目
    private func openPlaylist(_ list: NeteasePlaylist) {
        opened = list
        tracks = []
        tracksError = ""
        tracksLoading = true
        Task { await loadTracks(list) }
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
                            openPlaylist(list)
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
                    .font(.ae(size: 12.5))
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
        // 同 id 不同音源不是同一首（多音源后 id 空间各自独立）
        let current = player.song?.id == song.id && player.song?.source == song.source
        return VStack(alignment: .leading, spacing: 6) {
            CoverImage(url: song.cover, size: 108, radius: 16,
                       cacheKey: MusicArtworkCache.songKey(song.id))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: current && player.isPlaying ? "waveform" : "play.fill")
                        .font(.ae(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Color.black.opacity(0.42), in: Circle())
                        .padding(6)
                }

            Text(song.name)
                .font(.ae(size: 12.5, weight: current ? .semibold : .medium))
                .foregroundStyle(current ? AE.accent : AE.textPrimary)
                .lineLimit(1)
                .frame(width: 108, alignment: .leading)

            Text(song.artist)
                .font(.ae(size: 10.5))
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
            // 用户要的层级：主页（推荐页）往下滑能看到「排行榜」这一块，
            // **点它进全屏的排行榜二级页**（三列渐变网格，`NeteaseToplistView`），
            // 二级页里点某个榜单才打开曲目 —— 所以这里所有点击都统一进二级页，不在这里直接开单。
            HStack(spacing: 8) {
                Text("排行榜")
                    .font(.ae(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
                Button { showToplist = true } label: {
                    HStack(spacing: 3) {
                        Text("全部")
                            .font(.ae(size: 11.5, weight: .medium))
                        Image(systemName: "chevron.right")
                            .font(.ae(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(AE.accent)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看全部排行榜")
            }
            .padding(.horizontal, 2)

            if topsLoading {
                loadingRow
            } else if !topsError.isEmpty || tops.isEmpty {
                Text("排行榜没拿到")
                    .font(.ae(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(tops.prefix(6)) { list in
                            Button {
                                showToplist = true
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
                                openPlaylist(list)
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
                            .font(.ae(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 19, height: 19)
                            .background(Color.red.opacity(0.86), in: Circle())
                            .padding(7)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    // 曲目数未知（酷狗推荐歌单 / QQ 推荐歌单上游不回首数）不显示「▶ 0」
                    if list.trackCount > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "play.fill").font(.ae(size: 8, weight: .bold))
                            Text("\(list.trackCount)")
                                .font(.ae(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.42), in: Capsule())
                        .padding(7)
                    }
                }

            Text(list.name)
                .font(.ae(size: 12.5, weight: .medium))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(width: 132, alignment: .leading)

            Text(playlistCardMeta(list))
                .font(.ae(size: 10.5))
                .foregroundStyle(AE.textSecondary)
        }
        .frame(width: 132)
    }

    /// 卡片副标题：有播放数就显示播放数（网易云口径不变）；没有就显示曲目数；都没有给一句来源名，
    /// 不显示「0 次播放」这种假数据。
    private func playlistCardMeta(_ list: NeteasePlaylist) -> String {
        if list.playCount > 0 { return "\(list.playCountText) 次播放" }
        if list.trackCount > 0 { return "\(list.trackCount) 首" }
        return list.source == .netease ? "0 次播放" : "\(list.source.title)歌单"
    }

    /// 曲目页头部的副标题：只拼上游真实给的数字（曲目数 / 播放数），都没有就落来源名
    private func playlistMeta(_ list: NeteasePlaylist) -> String {
        var parts: [String] = []
        if list.trackCount > 0 { parts.append("\(list.trackCount) 首") }
        if list.playCount > 0 { parts.append("\(list.playCountText) 次播放") }
        if parts.isEmpty { return list.source == .netease ? "0 首" : "\(list.source.title)歌单" }
        return parts.joined(separator: " · ")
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
                    // 2026-12-14：这一处是**卡片内的面包屑**（从歌单曲目退回推荐列表），
                    // 不在页面顶栏，所以不套 38pt 玻璃胶囊（会把卡片撑变形）——
                    // 只把 SF Symbol 换成同一套自绘 chevronLeft。size 13 = 画布边长
                    // （字形实际 3.0×5.4pt，旁边是 12pt 文字，不会超出字高）；lineWidth 2.0
                    // 是像素线宽，换算回画布 2.0×24/13 ≈ 3.7 单位，笔画重量对齐胶囊那颗。
                    AEIcon(name: .chevronLeft, size: 13, lineWidth: 2.0)
                    Text(list.source == .netease ? "推荐歌单" : "返回\(list.source.title)推荐")
                        .font(.ae(size: 12, weight: .medium))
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
                        .font(.ae(size: 15.5, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(2)
                    Text(playlistMeta(list))
                        .font(.ae(size: 11.5))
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
                    .font(.ae(size: 13, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if searching { ProgressView().controlSize(.mini) }
                else if !results.isEmpty {
                    Text(resultMulti ? "\(resultClusters.count) 首" : "\(results.count) 首")
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                }
            }

            // 这屏结果是在哪个范围搜的（单音源 / 多音源）
            Text(resultMulti
                 ? "多音源同时搜索：同一首歌多个音源都有时，点音源标签选一个播放"
                 : "当前音源：\(currentSource.title)")
                .font(.ae(size: 10.5))
                .foregroundStyle(AE.textSecondary)

            if !searchError.isEmpty {
                errorLine(searchError) { Task { await runSearch(trimmed) } }
            } else if !resultMulti {
                // 单音源：只搜当前音源；上游失败走 searchError（上游真实 msg）
                if results.isEmpty {
                    if !searching { emptyLine("\(currentSource.title)没搜到，换个关键词或音源试试") }
                } else {
                    songList(results)
                }
            } else {
                // 多音源：失败的那几路单独列出来（不影响已成功的）；同歌多源合成一簇让用户挑
                if !resultFailures.isEmpty { failureBlock }
                if resultClusters.isEmpty {
                    if !searching { emptyLine("这些音源都没搜到，换个关键词试试") }
                } else {
                    ForEach(resultClusters) { cluster in
                        clusterRow(cluster)
                    }
                }
            }
        }
    }

    /// 多音源结果的一首歌：**明显标出哪些音源有**（彩色音源标签 + N 个音源都有），
    /// 每个音源标签都是按钮 —— 点哪个就用哪个音源播放，绝不静默替用户挑一个。
    private func clusterRow(_ cluster: MusicSongCluster) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 11) {
                CoverImage(url: cluster.cover, size: 46, radius: 10,
                           cacheKey: cluster.versions.first.map { MusicArtworkCache.songKey($0.song.id) })

                VStack(alignment: .leading, spacing: 2) {
                    Text(cluster.name)
                        .font(.ae(size: 13.5, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text(cluster.artist + (cluster.album.isEmpty ? "" : " · \(cluster.album)"))
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)

                Text(cluster.durationText)
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .monospacedDigit()
            }

            HStack(spacing: 6) {
                ForEach(cluster.versions) { version in
                    Button {
                        // 用户点哪个音源标签，就用那个音源的这一条结果播放
                        Task { await player.play(version.song) }
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(version.source.themeColor)
                                .frame(width: 6, height: 6)
                            Text(version.source.title)
                                .font(.ae(size: 10.5, weight: .semibold))
                            Image(systemName: "play.fill")
                                .font(.ae(size: 8))
                        }
                        .foregroundStyle(version.source.themeColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(version.source.themeColor.opacity(0.13)))
                        .overlay(Capsule().stroke(version.source.themeColor.opacity(0.45), lineWidth: 1))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("用\(version.source.title)播放\(cluster.name)")
                }
                Spacer(minLength: 0)
                Text(cluster.sourceNote)
                    .font(.ae(size: 10))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, material: .ultraThinMaterial)
    }

    /// 多音源搜索里失败的那几路：显示该音源上游的真实失败原因，不拖累其它源的结果
    private var failureBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(resultFailures) { failure in
                HStack(alignment: .top, spacing: 6) {
                    Circle()
                        .fill(failure.source.themeColor)
                        .frame(width: 6, height: 6)
                        .padding(.top, 4)
                    Text(failure.message)
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AE.textSecondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
        // 同 id 不同音源不是同一首（多音源后 id 空间各自独立）
        let current = player.song?.id == song.id && player.song?.source == song.source
        return HStack(spacing: 11) {
            CoverImage(url: song.cover, size: 46, radius: 10,
                       cacheKey: MusicArtworkCache.songKey(song.id))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(song.name)
                        .font(.ae(size: 13.5, weight: current ? .semibold : .regular))
                        .foregroundStyle(current ? AE.accent : AE.textPrimary)
                        .lineLimit(1)
                    if song.isPaid {
                        Text("VIP")
                            .font(.ae(size: 8.5, weight: .bold))
                            .foregroundStyle(AE.warm)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(AE.warm.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                }
                HStack(spacing: 5) {
                    Text(song.artist)
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                    if !song.album.isEmpty {
                        Text("·")
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                        Text(song.album)
                            .font(.ae(size: 11))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            Text(song.durationText)
                .font(.ae(size: 11))
                .foregroundStyle(AE.textSecondary)
                .monospacedDigit()

            // 正在播这首 → 换成一个「正在播」的图标
            // ⚠️ 别加 `.symbolEffect`：那是 iOS 17+ API，部署目标是 16.0，裸调用编译就挂。
            Image(systemName: current && player.isPlaying ? "waveform" : "play.circle")
                .font(.ae(size: 17, weight: .regular))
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
                        .font(.ae(size: 11))
                    Text(player.errorText)
                        .font(.ae(size: 11.5))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(AE.warm)
            }

            HStack(spacing: 11) {
                CoverImage(url: player.song?.cover, size: 42, radius: 10,
                           cacheKey: player.song.map { MusicArtworkCache.songKey($0.id) })

                VStack(alignment: .leading, spacing: 2) {
                    Text(player.song?.name ?? "")
                        .font(.ae(size: 13, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text(playSubtitle)
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if player.isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Button { player.toggle() } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.ae(size: 31))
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
                .font(.ae(size: 15, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Text(note)
                .font(.ae(size: 10.5))
                .foregroundStyle(AE.textSecondary)
            Spacer(minLength: 0)
        }
    }

    private var loadingRow: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("正在加载…")
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func emptyLine(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 12.5))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 26)
    }

    /// 错误行：一句人话 + 重试。文案已经是具体的（超时 / 没版权 / 接口变了），不再二次包装。
    private func errorLine(_ text: String, retry: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.ae(size: 11))
                .foregroundStyle(AE.warm)
                .padding(.top, 1)
            Text(text)
                .font(.ae(size: 12))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: retry) {
                Text("重试")
                    .font(.ae(size: 11.5, weight: .semibold))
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

    /// 防抖 0.4s：输入框每敲一个字都会触发，等用户手停再搜。
    /// 2026-12-16：搜索走 `MusicSourceRouter`（单音源 = 当前音源；多音源 = 四个并发聚合）。
    private func scheduleSearch(_ value: String) {
        searchTask?.cancel()
        let q = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            searching = false
            searchError = ""
            results = []
            resultClusters = []
            resultFailures = []
            resultMulti = false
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
        let multi = sourceCenter.searchAllSources
        let source = sourceCenter.current
        resultMulti = multi

        if multi {
            // 多音源并发聚合：单源失败只记进 resultFailures，不影响其它音源的结果
            let outcome = await MusicSourceRouter.searchAll(keyword: q,
                                                            sources: MusicSource.allCases,
                                                            limitPerSource: 20)
            // 结果回来时用户可能已经改了词 / 切了范围 —— 只认当前输入框 + 当前搜索范围
            guard q == trimmed, sourceCenter.searchAllSources else { return }
            results = outcome.hits
            // 同歌多源合成一簇：界面把「哪些音源有」列出来，让用户点选音源播放
            resultClusters = outcome.clusters
            resultFailures = outcome.failures
            searchError = ""
            searching = false
            return
        }

        do {
            let rows = try await MusicSourceRouter.search(keyword: q, source: source, limit: 30)
            // 结果回来时用户可能已经改了词 / 切了音源 —— 只认当前输入框里那个 + 当前音源
            guard q == trimmed, !sourceCenter.searchAllSources, sourceCenter.current == source else { return }
            results = rows
            resultClusters = []
            resultFailures = []
            searchError = ""
            searching = false
        } catch {
            if Task.isCancelled { return }
            guard q == trimmed, !sourceCenter.searchAllSources, sourceCenter.current == source else { return }
            results = []
            resultClusters = []
            resultFailures = []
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

    // MARK: 直连音源推荐页加载（汽水 / 酷狗 / QQ 各自的真推荐接口）

    /// 三路并发：推荐歌曲 / 排行榜 / 推荐歌单。任何一路挂了只记自己的 error，另外两块照常显示。
    @MainActor
    private func loadDirectHome(_ source: MusicSource) async {
        guard source != .netease else { return }
        directHomeSource = source
        directSongs = []
        directSongsError = ""
        directSongsCursor = nil
        directSongsLoading = true
        directCharts = []
        directChartsError = ""
        directChartsLoading = true
        directPlaylists = []
        directPlaylistsError = ""
        directPlaylistsLoading = true
        async let songsJob: Void = loadDirectSongs(source: source, cursor: "1")
        async let chartsJob: Void = loadDirectCharts(source: source)
        async let playlistsJob: Void = loadDirectPlaylists(source: source)
        _ = await (songsJob, chartsJob, playlistsJob)
    }

    @MainActor
    private func loadDirectSongs(source: MusicSource, cursor: String?) async {
        guard source == currentSource, directHomeSource == source else { return }
        directSongsLoading = true
        directSongsError = ""
        do {
            let result = try await MusicSourceRouter.recommendSongs(source: source, limit: 12, cursor: cursor)
            guard source == currentSource, directHomeSource == source else { return }
            directSongs = result.songs
            directSongsCursor = result.nextCursor
        } catch {
            guard source == currentSource, directHomeSource == source else { return }
            directSongsError = message(error)
        }
        directSongsLoading = false
    }

    @MainActor
    private func loadDirectCharts(source: MusicSource) async {
        guard source == currentSource, directHomeSource == source else { return }
        directChartsLoading = true
        directChartsError = ""
        do {
            let rows = try await MusicSourceRouter.hotCharts(source: source)
            guard source == currentSource, directHomeSource == source else { return }
            directCharts = rows
        } catch {
            guard source == currentSource, directHomeSource == source else { return }
            directChartsError = message(error)
        }
        directChartsLoading = false
    }

    @MainActor
    private func loadDirectPlaylists(source: MusicSource) async {
        guard source == currentSource, directHomeSource == source else { return }
        directPlaylistsLoading = true
        directPlaylistsError = ""
        do {
            let rows = try await MusicSourceRouter.recommendPlaylists(source: source, limit: 12)
            guard source == currentSource, directHomeSource == source else { return }
            directPlaylists = rows
        } catch {
            guard source == currentSource, directHomeSource == source else { return }
            directPlaylistsError = message(error)
        }
        directPlaylistsLoading = false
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
            // 网易云歌单走现有接口；汽水 / 酷狗 / QQ 的歌单与榜单按 list.source 路由到各自 provider（不串源）
            let rows: [NeteaseSong]
            if list.source == .netease {
                rows = try await NeteaseAPI.playlistSongs(id: list.id)
            } else {
                rows = try await MusicSourceRouter.playlistTracks(list)
            }
            // 用户可能已经退回去看别的歌单了
            guard opened?.id == list.id, opened?.source == list.source else { return }
            tracks = rows
        } catch {
            guard opened?.id == list.id, opened?.source == list.source else { return }
            tracksError = message(error)
        }
        tracksLoading = false
    }

    private func message(_ error: Error) -> String {
        // 直连音源的业务错误（酷狗 20028 / QQ 需 cookie 等）走 APIClient 统一文案：真实 msg 优先
        if let e = error as? APIError, let text = e.errorDescription { return text }
        if let e = error as? MusicSourceError, let text = e.errorDescription { return text }
        if let e = error as? NeteaseError, let text = e.errorDescription { return text }
        // 真正的传输层失败才说网络；上游业务错误（上面几类）一律原样透传，不糊成「网络错误」
        if let e = error as? URLError {
            switch e.code {
            case .timedOut:
                return "请求超时，稍后再试"
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
                 .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed:
                return "没有网络，检查一下连接"
            default:
                return "网络请求失败（\(e.code.rawValue)）"
            }
        }
        if let text = (error as? LocalizedError)?.errorDescription, !text.isEmpty { return text }
        return currentSource == .netease ? "网易云接口变了，等更新后再试" : "接口好像变了，等更新后再试"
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
                .font(.ae(size: size * 0.32, weight: .medium))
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
/// 合并后 `MusicPlayerView` 也要用（一起听块在那一页里），所以从 `private` 放开成模块内可见。
struct DuoAvatar: View {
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
                .font(.ae(size: size * 0.38, weight: .medium))
                .foregroundStyle(AE.textSecondary)
        }
    }

    private var letter: String {
        let trimmed = initial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }
}
