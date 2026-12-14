import Foundation
import AVFoundation

/// 语音条播放器（2026-12-14）。
///
/// 全 App 共用一个实例：同一条语音不会两条同时在放，切页面回来也能停干净。
/// 播放进度走 `progress`（0…1），气泡那条波形按进度上色，不额外画进度条。
///
/// ⚠️ 会话类别只用 `.playback + .mixWithOthers`：和 `BackgroundKeepAlive`（静音保活）、
/// 音乐播放器共用**同一条** `AVAudioSession`，这里不 `setActive(false)`，
/// 否则退到后台 / 播完一条语音会把正在放的歌停掉。
final class VoicePlayer: NSObject, ObservableObject {
    static let shared = VoicePlayer()

    /// 正在播的那条消息 id（nil = 没在播）。
    @Published private(set) var playingID: UUID?
    /// 当前进度 0…1。
    @Published private(set) var progress: Double = 0

    private var player: AVAudioPlayer?
    private var ticker: Timer?
    private var currentID: UUID?

    private override init() { super.init() }

    func isPlaying(_ id: UUID) -> Bool { playingID == id }

    /// 点一下：正在放这条就停，否则从头放。
    func toggle(id: UUID, url: URL) {
        if currentID == id, player?.isPlaying == true {
            stop()
            return
        }
        play(id: id, url: url)
    }

    func play(id: UUID, url: URL) {
        stop()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.prepareToPlay()
            guard p.play() else { return }
            player = p
            currentID = id
            playingID = id
            progress = 0
            startTicker()
        } catch {
            NSLog("[Voice] play failed: \(error.localizedDescription)")
            stop()
        }
    }

    func stop() {
        ticker?.invalidate()
        ticker = nil
        if player?.isPlaying == true { player?.stop() }
        player = nil
        currentID = nil
        playingID = nil
        progress = 0
    }

    private func startTicker() {
        let t = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            guard let self, let p = self.player else { return }
            let total = p.duration > 0 ? p.duration : 1
            self.progress = max(0, min(1, p.currentTime / total))
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }
}

extension VoicePlayer: AVAudioPlayerDelegate {
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        // 回调可能在非主线程：状态一定要回主线程改，否则 SwiftUI 会报「Publishing changes…」。
        DispatchQueue.main.async { [weak self] in self?.stop() }
    }
}
