import Foundation
import AVFoundation
import BackgroundTasks
import UIKit

/// 无声音频后台保活。
///
/// 侧载 unsigned IPA（不进 App Store），Info.plist 已声明 `UIBackgroundModes: audio`。
/// 音频是**代码生成的 1 秒全 0 PCM WAV**（44.1kHz / 单声道 / 16-bit），
/// 播放器 volume 也设为 0 —— 双保险，绝对没有可听声音。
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

    func start() {
        guard !playing else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            // 音乐已经接管会话时，类别必须保持音乐设的 `.playback`（不带 .mixWithOthers），
            // 否则控制中心 / 锁屏的「正在播放」会被系统判成「非主音频 App」而不显示。
            if !BackgroundKeepAlive.musicOwnsSession {
                // .mixWithOthers：不打断用户正在听的音乐/视频。
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            }
            try session.setActive(true)

            let url = try makeSilentWAVIfNeeded()
            let p = try AVAudioPlayer(contentsOf: url)
            p.numberOfLoops = -1
            p.volume = 0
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

    func stop() {
        guard playing else { return }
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

    /// 生成 1 秒静音 WAV（RIFF/PCM，16-bit 单声道 44100Hz，样本全 0）。
    private func makeSilentWAVIfNeeded() throws -> URL {
        if let url = silentURL, FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        let sampleRate: UInt32 = 44_100
        let channels: UInt16 = 1
        let bits: UInt16 = 16
        let seconds = 1
        let blockAlign = channels * bits / 8
        let byteRate = sampleRate * UInt32(blockAlign)
        let dataSize = UInt32(sampleRate) * UInt32(seconds) * UInt32(blockAlign)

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
        data.append(Data(count: Int(dataSize)))     // 全 0 样本

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aevis-silence.wav")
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
