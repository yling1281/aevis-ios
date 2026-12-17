import AVFoundation
import Foundation
import MediaPlayer

#if canImport(UIKit)
import UIKit
#endif

/// 独立播放器。
///
/// 用 AVPlayer 直接播网易给的临时地址 ——
/// 不接 Apple Music，也不需要额外的音乐 App，
/// 所以它在后台、在锁屏都能继续放（音频会话设成 `.playback`）。
///
/// 锁屏和灵动岛要显示的东西都通过 `MPNowPlayingInfoCenter` 发布，
/// ta之后要做灵动岛，直接用这里的数据就行。
///
/// ## ⚠️ 为什么整个类都是 `@MainActor`（2026-09-26 修的真凶）
/// 在这之前它**没有任何线程归属**。而调用方是这么写的：
///
/// ```swift
/// Task { @MainActor in
///     await player.play(results)      // ← 这行看着像在主线程跑
/// }
/// ```
///
/// **不是的。** `play` 是个 nonisolated 的 `async` 函数，`await` 一个
/// nonisolated async 函数会让它**跳回全局并发池执行** —— 那个 `@MainActor`
/// 只管住了调用点，管不住函数体。
/// 于是 `queue = …`、`isPlaying = …`、AVPlayer、`MPNowPlayingInfoCenter`
/// 全都在后台线程上被碰。**在后台线程发布 `@Published` 在 iOS 26 上是硬崩**，
/// 不是警告。
///
/// 加上 `@MainActor` 之后，`play` 的**函数体**也在主 actor 上跑，
/// 中途 `await` 网络回来还会自动回到主线程 —— 这才是原本想要的效果。
@MainActor
final class MusicPlayer: NSObject, ObservableObject {

    static let shared = MusicPlayer()

    @Published private(set) var queue: [MusicTrack] = []
    @Published private(set) var index: Int = -1
    @Published private(set) var isPlaying = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var lyric: String = ""
    @Published private(set) var errorText: String?

    /// 留一句话给界面显示。
    /// `errorText` 保持只读（免得各处乱改它），只在这里开一个写入口 ——
    /// 快捷指令让ta放歌时，「没登录」「没找到」这些得说出来。
    func note(_ text: String?) {
        errorText = text
    }

    /// 换歌时回调，给「一起听」用 —— ta可以就着这首歌说点什么。
    var onTrackChanged: ((MusicTrack) -> Void)?

    private var player: AVPlayer?
    private var timeObserver: Any?
    /// 上面那个观察者**注册在哪台 player 上**。
    ///
    /// ⚠️ 必须和 `timeObserver` **成对保存**。踩过的血案（用户报「点歌就闪退」）：
    /// `loadCurrent()` 是先把 `player` 换成新的、再调 `observeProgress`，
    /// 而里面用 `self.player?.removeTimeObserver(旧token)` —— 拿**旧 token**
    /// 去**新的 player** 上移除，AVFoundation 直接抛异常，App 当场闪退。
    /// 路径极短：搜歌 → 点一首 → 再点一首（第二次 `loadCurrent` 必炸）。
    private var observedPlayer: AVPlayer?
    private var loadingTask: Task<Void, Never>?

    /// 因为「没版权 / 要会员」连着自动跳了几首。
    ///
    /// 有些歌网易直接回 `url: null`（code 404/403），点下去只会弹个错。
    /// 与其让用户一首首手点，不如自动往后跳 —— 但**必须限次数**：
    /// 歌单里全是 VIP 歌时，不限制就会一路空转到递归里出不来。
    private var autoSkipCount = 0

    /// 锁屏 / 灵动岛上那张封面图。`[曲目 id: 画好的图]`。
    ///
    /// 缓存是必要的：它每次发布都得**现算一遍**（`MPMediaItemArtwork` 是按
    /// 请求的尺寸回图的），一首歌来回暂停几次就重复下载，纯浪费。
    private var artworkCache: [String: MPMediaItemArtwork] = [:]
    private var artworkTask: Task<Void, Never>?

    /// 上一次发布出去的时长。用来判断"时长从 0 变成真值了没有" ——
    /// 变了就必须重发一次，否则锁屏上那条进度条**永远拖不动**。
    private var publishedDuration: Double = -1
    /// 上一次发布出去的时间点，配合上面那个判断"差得够不够多"。
    private var lastElapsed: Double = -1

    var current: MusicTrack? {
        guard queue.indices.contains(index) else { return nil }
        return queue[index]
    }

    private override init() {
        super.init()
        // ⚠️ **这里刻意不碰音频会话。**
        //
        // 以前 `init` 里就 `setCategory` + `setActive(true)`，等于 App 一启动
        // 就把音频通道抢过来 —— 而用户此刻很可能正在听**别的 App** 的歌。
        // （老代码带着 `.mixWithOthers` 所以不打断别人，但那个选项正是
        //  「锁屏上没有播放控件」的根因，见 `AudioSession` 开头，不能留。）
        //
        // 所以会话的配置全部挪到"真的要放了"的那一刻：`loadCurrent` / `resume`
        // 里各调一次 `AudioSession.activateForPlayback()`。
        configureRemoteCommands()
    }

    // MARK: - 音频会话与远程控制

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        // ⚠️ 锁屏/耳机线控的回调**不在主线程**上 ——
        // 直接 `self?.resume()` 就是从后台线程改 `@Published`（跟上面说的同一个坑）。
        // 每个都得跳回主线程。
        //
        // ⚠️ `isEnabled = true` 不是多余的：命令默认是关的，虽然"加一个 target"
        //    通常顺手把它打开，但**只是通常** —— 显式写一句，锁屏上的按钮
        //    才不会时灰时亮。
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.playCommand.isEnabled = true

        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.pauseCommand.isEnabled = true

        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggle() }
            return .success
        }
        center.togglePlayPauseCommand.isEnabled = true

        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.next() }
            return .success
        }
        center.nextTrackCommand.isEnabled = true

        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.previous() }
            return .success
        }
        center.previousTrackCommand.isEnabled = true

        // 锁屏上那条进度条能拖 —— 不接这个回调的话，拖了没反应（还会弹回去）。
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let position = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self?.seek(toSeconds: position.positionTime) }
            return .success
        }
        center.changePlaybackPositionCommand.isEnabled = true
    }

    // MARK: - 播放控制

    /// 换一批歌并从第一首开始。
    func play(_ tracks: [MusicTrack], startingAt start: Int = 0) async {
        guard !tracks.isEmpty else { return }
        BlackBox.step("点了播放（\(tracks.count) 首，从第 \(start + 1) 首起）")
        queue = tracks
        index = min(max(start, 0), tracks.count - 1)
        await loadCurrent()
    }

    /// 接着当前队列放某一首。
    func play(queue tracks: [MusicTrack], index target: Int) async {
        guard tracks.indices.contains(target) else { return }
        BlackBox.step("点了第 \(target + 1) 首（队列 \(tracks.count) 首）")
        queue = tracks
        index = target
        await loadCurrent()
    }

    func resume() {
        // ⚠️ 先抢回会话**再**播。中间被 TTS / 录音借走过（它们换了类别），
        //    不还回来系统就不认这台 App 在放声音 —— 歌在响、锁屏却是空的。
        AudioSession.activateForPlayback()
        player?.play()
        isPlaying = true
        AudioSession.setMusicPlaying(true)
        updateNowPlaying()
    }

    func pause() {
        player?.pause()
        isPlaying = false
        // ⚠️ 这里只改"谁在借用"的账本，**不动类别**：
        //    锁屏上的暂停态控件还得留着（那是正常的，整条歌不会因此消失）。
        AudioSession.setMusicPlaying(false)
        updateNowPlaying()
    }

    func toggle() {
        isPlaying ? pause() : resume()
    }

    func next() async {
        guard !queue.isEmpty else { return }
        autoSkipCount = 0
        index = (index + 1) % queue.count
        await loadCurrent()
    }

    func previous() async {
        guard !queue.isEmpty else { return }
        autoSkipCount = 0
        index = (index - 1 + queue.count) % queue.count
        await loadCurrent()
    }

    /// 失败后用户点「重试」走这里。
    /// 不动队列、不动 index，就是把当前这首重新取一次地址再放。
    func retry() async {
        guard current != nil else { return }
        BlackBox.step("重试当前这首")
        autoSkipCount = 0
        errorText = nil
        await loadCurrent()
    }

    func seek(to ratio: Double) {
        guard let player, duration > 0 else { return }
        let target = CMTime(seconds: ratio * duration, preferredTimescale: 600)
        player.seek(to: target)
        // 拖完进度条要把新位置发布出去 —— 不然后台那条进度条还停在上一次的值上
        progress = min(max(ratio * duration, 0), duration)
        updateNowPlaying()
    }

    /// 锁屏上拖进度条走的是这个（`changePlaybackPositionCommand`）。
    func seek(toSeconds seconds: Double) {
        guard let player, duration > 0, seconds.isFinite else { return }
        let clamped = min(max(seconds, 0), duration)
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600))
        progress = clamped
        updateNowPlaying()
    }

    func stop() {
        loadingTask?.cancel()
        // ⚠️ 趁 player 还活着先把观察者摘掉 —— 下面 `player = nil` 之后就再也没机会了
        // （那颗 token 只能交回注册它的那台实例）。
        if let timeObserver, let old = observedPlayer {
            old.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        observedPlayer = nil
        player?.pause()
        player = nil
        isPlaying = false
        queue = []
        index = -1
        progress = 0
        duration = 0
        lyric = ""
        AudioSession.setMusicPlaying(false)
        artworkTask?.cancel()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - 加载

    private func loadCurrent() async {
        guard let track = current else { return }

        // 黑匣子：点歌这条链最容易崩，每一步都留一行 ——
        // 下次再闪退，看最后停在哪一行就知道死在哪了。
        BlackBox.step("点歌《\(track.title)》")

        loadingTask?.cancel()
        errorText = nil
        progress = 0
        // 时长来自接口，偶尔会是 0 或者 NaN（网易那边偶尔就不给）。
        // 后面进度条是拿它做除数的，所以这里就夹成「一个正常的非负数」。
        duration = track.duration.isFinite && track.duration > 0 ? track.duration : 0
        lyric = ""

        onTrackChanged?(track)

        // 歌词是附属信息，拿不到不影响播放。
        // ⚠️ 这个 `Task` 在 `@MainActor` 的类里创建 → 它本身就在主 actor 上，
        // 所以 `self.lyric = …` 不需要再 `MainActor.run`（以前那句是多余的）。
        let lyricTask = Task { [id = track.id] in
            if let text = try? await NeteaseClient.shared.lyric(for: id) {
                self.lyric = text
            }
        }

        do {
            let url = try await NeteaseClient.shared.playableURL(for: track.id)
            BlackBox.step("拿到播放地址，建播放器")
            let item = AVPlayerItem(url: url)
            let newPlayer = AVPlayer(playerItem: item)
            player = newPlayer
            observeProgress(of: newPlayer)
            // ⚠️ **激活会话要在 `play()` 之前。** 反过来写的话，那句 `play()`
            //    有可能落在"会话还没准备好"的空档里，系统就不认这次播放 ——
            //    表现同样是"歌在响、锁屏上没有控件"。
            AudioSession.activateForPlayback()
            newPlayer.play()
            isPlaying = true
            AudioSession.setMusicPlaying(true)
            updateNowPlaying()
            loadArtwork(for: track)
            BlackBox.step("已经在放了")
            autoSkipCount = 0
        } catch {
            BlackBox.failure("放歌失败", detail: error.localizedDescription)
            errorText = error.localizedDescription
            isPlaying = false

            // 没版权 / 要会员的歌，网易直接回 url: null。
            // 与其让用户对着错误一句句手点下一首，不如自动往后跳 ——
            // 但最多连跳 3 首，歌单全是 VIP 时不能空转。
            if autoSkipCount < 3, queue.count > 1 {
                autoSkipCount += 1
                BlackBox.step("这首放不了，自动跳下一首（第 \(autoSkipCount) 次）")
                errorText = nil
                index = (index + 1) % queue.count
                await loadCurrent()
                return
            }
        }

        _ = lyricTask
    }

    private func observeProgress(of player: AVPlayer) {
        // ⚠️ 摘观察者必须用**当初注册它的那台实例**（见 `observedPlayer` 的说明）。
        // 顺带解释另一个症状：旧观察者以前从来没被真正摘掉过，
        // 于是一路活着继续回调 —— 上一首的状态盖到下一首上、还会反复触发 next()，
        // 表现就是「歌自己乱跳」。
        if let timeObserver, let old = observedPlayer {
            // 这里就是上次「点歌闪退」的案发现场，留一行日志 ——
            // 万一还有别的路径会崩，黑匣子里能看见它到底走到没走到这一句。
            BlackBox.log("摘掉上一首的进度观察者")
            old.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        observedPlayer = nil

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: interval,
            queue: .main
        ) { [weak self, weak player] time in
            // ⚠️ `assumeIsolated` 不是装饰。
            // 这个回调**跑在 `.main` 队列上**（上面那行 `queue: .main`），
            // 但回调类型本身不是 `@MainActor` 的 —— 编译器不认，
            // 于是下面读 `self.progress` 这些会报
            //「main actor-isolated property cannot be accessed from outside of the actor」。
            // `assumeIsolated` 就是在告诉编译器"已经站在这儿了"：
            // 队列既然是 .main 就不会 trap；万一哪天写错了，
            // 它会当场崩（而不是偷偷在后台改状态）—— 这正是我们要的。
            MainActor.assumeIsolated {
                guard let self, let player else { return }
                // 换歌之后旧 player 的回调可能还在路上 —— 只认当前这首。
                guard player === self.observedPlayer else { return }

                // ⚠️ 必须挡一下 NaN。AVPlayer 在"还没就绪 / 流有问题 / 刚 seek"这些时刻
                // 会给一个 NaN 的时间，而 NaN 会顺着 progress 一路传到界面的 Slider 上 ——
                // **NaN 进 SwiftUI 就是崩溃**。这里拦一道，比在界面里到处防要省事。
                let seconds = time.seconds
                if seconds.isFinite, seconds >= 0 {
                    self.progress = seconds
                }

                let total = player.currentItem?.duration.seconds ?? 0
                if total.isFinite, total > 0 {
                    self.duration = total
                }
                // 锁屏那条进度得跟着走。**不是每个 tick 都发** ——
                // 系统已经按 `MPNowPlayingInfoPropertyPlaybackRate` 自己往前推了，
                // 每 0.5 秒再喂一次纯属白烧电。只在"差得多"或"时长刚变"时补一次。
                self.syncNowPlayingProgress()
                // 放完了自动下一首
                if let item = player.currentItem, item.status == .readyToPlay,
                   self.duration > 0, self.progress >= self.duration - 0.4 {
                    Task { await self.next() }
                }
            }
        }
        observedPlayer = player
    }

    /// 把「现在在放什么」发布给系统 —— 锁屏、控制中心、灵动岛那圈控件全靠它。
    ///
    /// ## ⚠️ 这里有三个"少了就看不见控件"的坑
    /// 1. **时长不能是 0。** 网易偶尔不给时长，而 `0` 会被系统当成
    ///    "这是段流、没有进度" —— 控件上那条进度条就没了。拿接口给的
    ///    `track.duration` 兜一下。
    /// 2. **`MPNowPlayingInfoPropertyMediaType` 要说是音频。**
    ///    不写这一句，系统有时候把它当"别的东西"，对我们的占位就没那么硬。
    /// 3. **封面要给。** 锁屏那块最显眼的位置就是它，空着会显得像坏了。
    private func updateNowPlaying() {
        guard let track = current else { return }

        // ⚠️ 锁屏 / 控制中心那套只认「正常的数」。
        // 把 NaN 或者无穷大塞进去是**没有意义的**，所以先夹一下 ——
        // 上一处 NaN 已经在进度回调里挡掉了，这里是同一路的第二道。
        let total = resolvedDuration
        let safeProgress = progress.isFinite && progress >= 0 ? progress : 0
        publishedDuration = total
        lastElapsed = safeProgress

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: total,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: safeProgress,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            // ⚠️ 包成 `NSNumber` 而不是直接塞 `UInt`：这本字典最终要过
            //    ObjC 那一层，值类型得是能桥过去的 —— 显式写出来省得踩桥接的坑。
            MPNowPlayingInfoPropertyMediaType: NSNumber(
                value: MPNowPlayingInfoMediaType.audio.rawValue
            )
        ]
        if let artwork = artworkCache[track.id] {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// 发布给系统用的时长。
    ///
    /// 优先用**播放器实测**的（更准），拿不到才退回接口给的
    /// —— 网易那边偶尔就是不给时长，而 `0` 会被系统当成"这是段流、没有进度"。
    private var resolvedDuration: Double {
        if duration.isFinite, duration > 0 { return duration }
        if let track = current, track.duration.isFinite, track.duration > 0 {
            return track.duration
        }
        return 0
    }

    /// 进度回调里的"顺手对一下时间"。
    ///
    /// 只在**差得明显**的时候才重发：系统按 `playbackRate` 自己往前推，
    /// 每 0.5 秒喂一次纯属白烧电；但**时长刚拿到真值**那一次必须发，
    /// 否则锁屏上那条进度条永远拖不动（用户拖了会弹回去）。
    private func syncNowPlayingProgress() {
        guard MPNowPlayingInfoCenter.default().nowPlayingInfo != nil else { return }
        // ⚠️ 这里的时长必须和 `updateNowPlaying` **用同一个算法**
        //    （`resolvedDuration`）。不然"退回接口时长"那条路上，
        //    两边永远对不上，就会变成每 0.5 秒重发一次，白烧电。
        if abs(publishedDuration - resolvedDuration) > 0.5 { updateNowPlaying(); return }
        // 5 秒兜一次底：卡顿（缓冲）时播放器其实停了，而系统还在按
        // `playbackRate` 往前推时间 —— 不兜这一下，锁屏上那条就走了。
        if abs(progress - lastElapsed) > 5 { updateNowPlaying() }
    }

    /// 把封面取回来塞进锁屏。
    ///
    /// ⚠️ 这里**不能用 `AsyncImage`** —— 那个只在 SwiftUI 的界面里活，
    ///    锁屏那块是系统画的，只认 `MPMediaItemArtwork`。
    ///    取不到（没封面 / 断网）就静默跳过，界面那边本来就有渐变圆盘兜底。
    private func loadArtwork(for track: MusicTrack) {
        artworkTask?.cancel()
        guard artworkCache[track.id] == nil, let url = track.coverURL else { return }

        artworkTask = Task { [id = track.id] in
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
            // 换歌了 —— 这张图已经过期，别把它贴到新歌上
            guard !Task.isCancelled, self.current?.id == id else { return }
            #if canImport(UIKit)
            guard let image = UIImage(data: data) else { return }
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.artworkCache[id] = artwork
            self.updateNowPlaying()
            #else
            _ = data
            #endif
        }
    }

    // MARK: - 截图自检
    //
    // CI 上跑的是模拟器：没有网易云登录、也放不出声。播放界面要是空着，
    // 截出来就是一片「还没在放歌」，没法确认界面做对了没有。
    // 所以塞一首假歌进去 —— **只在 Debug 生效**，真机上没有这条路。

    #if DEBUG
    func seedDemo() {
        queue = [
            MusicTrack(
                id: "0",
                title: "晴天",
                artist: "周杰伦",
                album: "叶惠美",
                duration: 269,
                url: nil
            )
        ]
        index = 0
        duration = 269
        progress = 62
        lyric = """
        [00:00.00] 晴天 - 周杰伦
        [00:58.00] 故事的小黄花
        [01:02.00] 从出生那年就飘着
        [01:06.00] 童年的荡秋千
        [01:10.00] 随记忆一直晃到现在
        """
        isPlaying = true
    }
    #endif

    // MARK: - 给播放界面和「一起听」用的歌词

    /// 解析好的歌词（`[mm:ss.xx] 内容` 那套格式）。
    ///
    /// **缓存一份**：一首歌的歌词好几 KB、上百行，而 `progress` 每 0.5 秒跳一次，
    /// 每次都重新解析会白白烧掉不少 CPU —— 播放界面上会明显看到卡顿。
    private var lineCache: (source: String, lines: [(time: Double, text: String)]) = ("", [])

    private var lyricLines: [(time: Double, text: String)] {
        if lineCache.source == lyric { return lineCache.lines }
        let lines = Self.parse(lyric)
        lineCache = (lyric, lines)
        return lines
    }

    /// 唱到第几句了。没有就是 nil。
    ///
    /// ## 为什么要**提前**一点（2026-12 用户点名）
    /// 用户原话：「歌词高亮慢半拍，听到的时候字还没到位置」。
    ///
    /// 这不是时间轴错了，是**动效本身要时间**：滚到下一行要 0.28 秒、
    /// 字号从 15 变 18 再叠一层，等眼睛看见的时候已经唱过去半个字了。
    /// 所以比较时用 `progress + lookAhead` —— 等于把整条歌词轴**整体提前**一点点。
    ///
    /// 0.25 秒是"刚好跟手"的那一档：再小还是慢、再大就会在上一句还没唱完时
    /// 抢先跳到下一句。用户要调就改这一个常量（0.1~0.5 之间都合理）。
    static let lyricLookAhead: Double = 0.25

    var lyricCursor: Int? {
        let lines = lyricLines
        guard !lines.isEmpty else { return nil }
        return lines.lastIndex(where: { $0.time <= progress + Self.lyricLookAhead })
    }

    /// 当前这一句歌词（去掉时间轴）。ta可以就着这句吐槽。
    var currentLyricLine: String? {
        guard let index = lyricCursor else { return nil }
        return lyricLines[index].text
    }

    /// 下一句（播放界面里做「下一句」的小字用）。
    var nextLyricLine: String? {
        guard let index = lyricCursor, index + 1 < lyricLines.count else { return nil }
        return lyricLines[index + 1].text
    }

    /// **整份歌词**（带时间轴），给「网易云那种整屏滚动歌词」用。
    ///
    /// 2026-10-31 按用户截图5 加的：网易云的播放器歌词是**一整屏往下滚**、
    /// 当前那行放大高亮，其余的淡着 —— 不是只显示当前行 + 下一行。
    ///
    /// ⚠️ 这里返回的是**副本**：内部那份是缓存的 `lineCache`，
    /// 直接把它的数组暴露出去的话，视图层排序会污染缓存（虽然 SwiftUI
    /// 不会真的改，但为了保险还是给一份新的）。
    var scrollLyricLines: [(time: Double, text: String)] {
        lyricLines.map { (time: $0.time, text: $0.text) }
    }

    /// 把 `[01:23.45] 歌词内容` 拆成「几秒 + 文字」。
    ///
    /// 认不出来的行直接跳过 —— 歌词文件里常有 `[ti:]`、`[by:]` 这类元信息。
    private static func parse(_ raw: String) -> [(time: Double, text: String)] {
        raw.split(separator: "\n").compactMap { line -> (Double, String)? in
            guard let closing = line.firstIndex(of: "]") else { return nil }

            // ⚠️ 这一行挡的是**闪退**，不是格式问题。
            // 如果 `]` 正好在行首，下面那个 `index(after: startIndex)` 会**越过** closing，
            // 切片的起点比终点还靠后 → 范围非法 → 直接崩。
            //
            // 踩过：修好歌词接口之后，「点歌就闪退」。因为以前歌词根本拿不到，
            // 这段代码从来没有真正执行过 —— 一个潜伏了很久的崩溃被"修好"给暴露了。
            guard closing > line.startIndex else { return nil }

            let stamp = line[line.index(after: line.startIndex)..<closing]
            let parts = stamp.split(separator: ":")
            guard parts.count == 2,
                  let minutes = Double(parts[0]),
                  let seconds = Double(parts[1]) else { return nil }

            let text = line[line.index(after: closing)...]
                .trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            return (minutes * 60 + seconds, text)
        }
    }
}
