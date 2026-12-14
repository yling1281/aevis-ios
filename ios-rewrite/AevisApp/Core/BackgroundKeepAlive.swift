import Foundation
import AVFoundation
import BackgroundTasks
import UIKit

/// 无声音频后台保活（静音保活）。
///
/// 侧载 unsigned IPA（不进 App Store），Info.plist 已声明 `UIBackgroundModes: audio`。
/// 系统规则（Apple 文档）：只要 App 在**持续播放音频**，退后台就不会被挂起；
/// 一旦播放停止，系统会在几秒内把进程挂起 / 回收。所以：
///
/// - **不能「播一下停一下」**：停的那一下就是进程被挂起的窗口，之后定时器 / 网络全部
///   停摆，直到用户再切回前台。必须用 `numberOfLoops = -1` 连续循环播放。
/// - 音频是**代码生成的 1 秒近静音正弦 WAV**（44.1kHz / 单声道 / 16-bit，幅度 ±4 LSB
///   ≈ -78 dBFS，满刻度的 0.012%，任何音量下都听不见）。以前是全 0 PCM + volume 0；
///   现在改成「非零但不可闻」的信号、播放器音量回到 1.0 —— 音频管线里流过的是真实
///   非零样本，不是数字静音、也不是被 volume 0 抹平的输出，但听感上完全无声。
/// - `AVAudioSession` 类别 `.playback` + `.mixWithOthers`：不打断用户正在听的音乐/视频。
///
/// 自愈（2026-12-14 补）：
/// 1. 监听 `AVAudioSession.interruptionNotification`：来电 / Siri / 别的 App 抢占音频会话
///    结束后立刻重建播放器接着播；
/// 2. 监听 `AVAudioSession.mediaServicesWereResetNotification`：媒体服务崩溃重置后重建；
/// 3. 5 秒一次的看门狗：发现 `player.isPlaying == false` 就自动重启，不让保活静默失效。
@MainActor
final class BackgroundKeepAlive: ObservableObject {
    static let shared = BackgroundKeepAlive()
    static let keepAliveKey = "aevisKeepAlive"

    /// 默认开启（用户明确「我知道代价」）。key 不存在时 `bool(forKey:)` 会误判成 false，
    /// 所以这里用 object 判空，缺失才返回 true；用户手动关过则尊重已存的 false。
    static var isEnabled: Bool {
        if let v = UserDefaults.standard.object(forKey: keepAliveKey) as? Bool { return v }
        return true
    }

    /// 音乐播放器是否已经接管了这条共享音频会话（2026-12-13 补）。
    ///
    /// 全 App 只有一个 `AVAudioSession`，保活和音乐共用。音乐一旦接管，
    /// 保活这边**既不再改类别、也不再 deactivate**，否则会踩两个真 bug：
    ///
    /// 1. 保活把类别改成 `.playback + .mixWithOthers` → 系统不认本 App 是主音频 App，
    ///    `MPNowPlayingInfoCenter` 写的内容进不了控制中心 / 锁屏的「正在播放」
    ///    （用户报的「为什么系统那里没有」就是这个根）。
    /// 2. 保活 `stop()` 里的 `setActive(false)` 会把整个 App 的会话停掉，
    ///    正在放的歌当场被系统暂停（用户报的「退出再进来歌就暂停」）。
    ///
    /// 由 `MusicPlayer.activateSession()` 在真正接管时置 true，之后不再复位：
    /// 类别已经是音乐设的 `.playback`，保活照样能在后台跑，只是不再抢所有权。
    /// `nonisolated(unsafe)`：只被 `MusicView`（主线程）写一次，别处只读，
    /// 但 `VoiceAudioSession.endRecording()` 是 nonisolated 静态函数，
    /// 走 main-actor 隔离会让 Release 编译直接报错（run 214 就是这么挂的）。
    nonisolated(unsafe) static var musicOwnsSession = false

    private var player: AVAudioPlayer?
    private var playing = false
    private var silentURL: URL?
    /// 用户是否期望保活（`start()` 后 true，`stop()` 后 false）。看门狗只在期望保活时自愈；
    /// 保活被用户关掉后绝不能被看门狗「复活」。
    private var desired = false
    /// 5 秒巡检一次：播放器被系统暂停 / 打断没恢复时自动重建。
    private var watchdog: Timer?
    /// 音频会话是否正处于被打断状态（来电 / Siri / 别的 App 占用）。
    /// 打断期间看门狗不去抢会话（抢也激活不了，只会刷失败日志），等 `.ended` 再重建。
    private var interrupted = false
    /// 音频打断 / 媒体服务重置监听令牌（start 时装，stop 时拆）。
    private var observers: [NSObjectProtocol] = []

    func start() {
        desired = true
        interrupted = false
        installObservers()
        startWatchdog()
        // 已经在播 → 幂等返回；「playing == true 但实际被暂停」不算在播，往下重建。
        if let p = player, playing, p.isPlaying { return }
        rebuildPlayer()
    }

    /// 停旧播放器 → 激活会话 → 起新的静音循环播放器。失败只记日志，由看门狗下次重试。
    private func rebuildPlayer() {
        player?.stop()
        player = nil
        playing = false
        do {
            try activateSession()
            let url = try makeSilentWAVIfNeeded()
            let p = try AVAudioPlayer(contentsOf: url)
            p.numberOfLoops = -1
            // 样本本身只有 ±4 LSB（≈ -78 dBFS），音量给满也听不见；
            // 不再用 volume = 0，避免「输出被抹成数字静音」。
            p.volume = 1
            p.prepareToPlay()
            guard p.play() else {
                throw NSError(domain: "AevisKeepAlive", code: -1,
                              userInfo: [NSLocalizedDescriptionKey: "静音播放器启动失败"])
            }
            player = p
            playing = true
            NSLog("[KeepAlive] 静音后台音频已启动")
        } catch {
            NSLog("[KeepAlive] 启动失败：\(error.localizedDescription)")
        }
    }

    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        // 音乐已经接管会话时，类别必须保持音乐设的 `.playback`（不带 .mixWithOthers），
        // 否则控制中心 / 锁屏的「正在播放」会被系统判成「非主音频 App」而不显示。
        if !BackgroundKeepAlive.musicOwnsSession {
            // .mixWithOthers：不打断用户正在听的音乐/视频。
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
        try session.setActive(true)
    }

    func stop() {
        desired = false
        watchdog?.invalidate()
        watchdog = nil
        removeObservers()
        guard playing || player != nil else { return }
        player?.stop()
        player = nil
        playing = false
        // ⚠️ 音乐在放时**绝对不能** setActive(false)：全 App 共用一条会话，
        // 这一句会把正在播的歌一起停掉（用户报的「退出再进来歌就暂停」的根）。
        if !BackgroundKeepAlive.musicOwnsSession {
            try? AVAudioSession.sharedInstance().setActive(false,
                                                          options: [.notifyOthersOnDeactivation])
        }
        NSLog("[KeepAlive] 静音后台音频已停止")
    }

    // MARK: - 看门狗

    private func startWatchdog() {
        guard watchdog == nil else { return }
        watchdog = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.watchdogTick() }
        }
    }

    private func watchdogTick() {
        guard desired, !interrupted else { return }
        if let p = player, playing, p.isPlaying { return }
        NSLog("[KeepAlive] 巡检发现静音播放已停（打断/被系统暂停），自动重启")
        rebuildPlayer()
    }

    // MARK: - 音频会话打断 / 媒体服务重置

    private func installObservers() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            Task { @MainActor in self?.handleInterruption(type) }
        })
        observers.append(nc.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleMediaServicesReset() }
        })
    }

    private func removeObservers() {
        let nc = NotificationCenter.default
        for token in observers { nc.removeObserver(token) }
        observers.removeAll()
    }

    /// 来电 / Siri / 别的 App 抢占音频会话。
    /// - `.began`：系统会暂停我们的播放器，这里只记日志，等打断结束；
    /// - `.ended`：立刻重建播放器接着播。不看 `.shouldResume` —— 保活语义是「后台在线」，
    ///   只要用户没关开关（desired）就恢复；真被长期占用时看门狗每 5 秒兜底重试。
    private func handleInterruption(_ type: AVAudioSession.InterruptionType) {
        guard desired else { return }
        switch type {
        case .began:
            interrupted = true
            NSLog("[KeepAlive] 音频会话被打断（来电/Siri/其它 App），等待打断结束")
        case .ended:
            interrupted = false
            NSLog("[KeepAlive] 音频打断结束，恢复静音播放")
            rebuildPlayer()
        @unknown default:
            break
        }
    }

    /// 媒体服务崩溃重置（系统级）：旧播放器 / 会话全部失效 → 重建。
    private func handleMediaServicesReset() {
        NSLog("[KeepAlive] 媒体服务重置，重建静音播放器")
        player?.stop()
        player = nil
        playing = false
        if desired { rebuildPlayer() }
    }

    // MARK: - 近静音 WAV 生成

    /// 生成 1 秒近静音 WAV（RIFF/PCM，16-bit 单声道 44100Hz）。
    ///
    /// 样本 = 440Hz 正弦 × 幅度 4（±4 / 32768 ≈ -78 dBFS）：
    /// 听感上完全无声，但不是全 0 PCM，也不是 volume 0 的静音输出。
    /// 文件名带 v2：旧的 `aevis-silence.wav`（全 0 样本）可能还在 tmp 里，换个名字避免复用旧文件。
    private func makeSilentWAVIfNeeded() throws -> URL {
        if let url = silentURL, FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        let sampleRate: UInt32 = 44_100
        let channels: UInt16 = 1
        let bits: UInt16 = 16
        let seconds = 1
        let frames = Int(sampleRate) * seconds
        let blockAlign = channels * bits / 8
        let byteRate = sampleRate * UInt32(blockAlign)
        let dataSize = UInt32(frames) * UInt32(blockAlign)

        var data = Data()
        data.append(contentsOf: Array("RIFF".utf8))
        appendLE(36 + dataSize, to: &data)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendLE(UInt32(16), to: &data)
        appendLE(UInt16(1), to: &data)              // PCM
        appendLE(channels, to: &data)
        appendLE(sampleRate, to: &data)
        appendLE(byteRate, to: &data)
        appendLE(blockAlign, to: &data)
        appendLE(bits, to: &data)
        data.append(contentsOf: Array("data".utf8))
        appendLE(dataSize, to: &data)

        // 近静音样本：±4 LSB 的 440Hz 正弦（-78 dBFS）。
        let amplitude = 4.0
        let omega = 2.0 * Double.pi * 440.0 / Double(sampleRate)
        var samples = Data(capacity: Int(dataSize))
        for i in 0..<frames {
            let v = Int16((sin(omega * Double(i)) * amplitude).rounded())
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { samples.append(contentsOf: $0) }
        }
        data.append(samples)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aevis-keepalive-v2.wav")
        try data.write(to: url, options: .atomic)
        silentURL = url
        return url
    }

    private func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }
}

/// BGAppRefreshTask 兜底：即使静音音频被系统挂起/杀掉，也能隔一段时间被唤醒拉消息。
enum BackgroundRefresh {
    static let identifier = "cn.lingyu.aevis.refresh"

    static func register() {
        let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refresh)
        }
        NSLog("[BGRefresh] register \(ok ? "ok" : "failed") id=\(identifier)")
    }

    static func schedule() {
        let req = BGAppRefreshTaskRequest(identifier: identifier)
        // 系统只保证「不早于」这个时间，实际唤醒由 iOS 决定。
        req.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(req)
            NSLog("[BGRefresh] scheduled")
        } catch {
            NSLog("[BGRefresh] schedule failed: \(error.localizedDescription)")
        }
    }

    private static func handle(_ task: BGAppRefreshTask) {
        // 先把下一次排上，避免这次失败后彻底断掉。
        schedule()
        let work = Task { @MainActor in
            await ProactiveCenter.shared.poll()
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = {
            work.cancel()
        }
    }
}
