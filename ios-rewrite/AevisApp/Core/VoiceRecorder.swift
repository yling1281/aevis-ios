import Foundation
import AVFoundation

/// 一条录好的语音。`url` 是**磁盘上的绝对路径**（只在内存里用，落盘走 `VoiceStore.relative`）。
struct VoiceClip: Equatable {
    var url: URL
    var duration: Double
}

/// 语音文件的本机存储（2026-12-14）。
///
/// 位置：`Documents/u-<账号>/voice/v-<uuid>.m4a` —— 复用 `AccountScope` 的账号隔离目录，
/// 换账号不会串台（和 `convs.json` / `aevis-personas.json` 同一套规则，见 `AccountScope`）。
///
/// ⚠️ 消息里存的是**相对**路径（`voice/v-xxx.m4a`），不是绝对路径：
/// iOS 每次升级 / 重装 App，沙盒容器的 UUID 都会变，存绝对路径的历史语音全都放不出来。
enum VoiceStore {
    /// 账号目录下的子目录名。
    private static let folder = "voice"

    static func directory() -> URL {
        let url = AccountScope.dir.appendingPathComponent(folder, isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    /// 录音要写的新文件（`voice/v-<uuid>.m4a`）。
    static func newFileURL() -> URL {
        directory().appendingPathComponent("v-\(UUID().uuidString).m4a")
    }

    /// 绝对路径 → 落盘用的相对路径。
    static func relative(_ url: URL) -> String {
        folder + "/" + url.lastPathComponent
    }

    /// 相对路径 → 现在真正可读的绝对路径；文件不在就返回 nil（不假装能播）。
    static func resolve(_ relative: String) -> URL? {
        guard !relative.isEmpty else { return nil }
        // 防御：早期万一有人存了绝对路径，直接按绝对路径判断，别拼成奇怪的东西。
        let url = relative.hasPrefix("/") ? URL(fileURLWithPath: relative)
                                          : AccountScope.file(relative)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func remove(_ relative: String) {
        guard !relative.isEmpty else { return }
        let url = relative.hasPrefix("/") ? URL(fileURLWithPath: relative)
                                          : AccountScope.file(relative)
        try? FileManager.default.removeItem(at: url)
    }
}

/// 录音用的音频会话开关（2026-12-14）。
///
/// 全 App **只有一条** `AVAudioSession`（见 `BackgroundKeepAlive` 顶部的说明），
/// 所以这里只做「进录音改类别 / 出录音改回去」，**绝不** `setActive(false)` ——
/// 那一句会把用户正在听的歌和后台保活一起停掉。
enum VoiceAudioSession {
    static func beginRecording() throws {
        let session = AVAudioSession.sharedInstance()
        // .defaultToSpeaker：不戴耳机时从外放出，避免用户按住说话时声音走听筒；
        // .duckOthers：压低正在放的音乐，别直接掐断。
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.defaultToSpeaker, .duckOthers, .allowBluetooth])
        try session.setActive(true)
    }

    /// 录完还原成「播放」类别，和保活 / 音乐播放器保持一致。
    static func endRecording() {
        let session = AVAudioSession.sharedInstance()
        // 音乐接管过会话时不能再带 .mixWithOthers，否则控制中心「正在播放」会消失。
        let options: AVAudioSession.CategoryOptions =
            BackgroundKeepAlive.musicOwnsSession ? [] : [.mixWithOthers]
        try? session.setCategory(.playback, mode: .default, options: options)
    }
}

/// 语音录制（2026-12-14 重做）。
///
/// 和旧实现的分工：旧 `SpeechInput` 是 **AVAudioEngine + 实时识别**，只能把字打进输入框，
/// 没有音频文件、发不出语音条。现在改成 `AVAudioRecorder` 真录音：
///   · `.m4a` / AAC / **16kHz 单声道** / 32kbps —— 一分钟约 240KB，语音足够清楚；
///   · 松手拿到 `VoiceClip(url, duration)`，转写在 `VoiceTranscriber` 里对**文件**做，
///     两者不抢麦克风（这一点很关键：AVAudioEngine tap 和 AVAudioRecorder 同时开会互相踩）；
///   · 上滑取消 = 删文件，不留垃圾。
///
/// ⚠️ 所有对外状态都在主线程改：`Timer` 挂在 `RunLoop.main`，界面回调本来就在主线程。
final class VoiceRecorder: NSObject, ObservableObject {
    /// 正在录。
    @Published private(set) var isRecording = false
    /// 已录秒数（`AVAudioRecorder.currentTime`，比自己数 Date 准）。
    @Published private(set) var elapsed: Double = 0
    /// 波形：最近 N 个音量采样（0…1），界面直接画。
    @Published private(set) var levels: [CGFloat] = Array(repeating: 0.08, count: VoiceRecorder.barCount)
    /// 给用户看的一行提示（没权限 / 太短 / 设备不可用）。
    @Published private(set) var errorText = ""
    /// 录到 60 秒被自动收尾时 +1：界面据此把这段发出去，否则文件会烂在磁盘上。
    @Published private(set) var autoFinishTick = 0

    /// 最长 60 秒（微信同款上限，也避免一条语音把上下文撑爆）。
    static let maxSeconds: Double = 60
    /// 太短的阈值：松手即判「说话时间太短」，整段丢弃。
    static let minSeconds: Double = 0.8
    /// 波形柱子数量。
    static let barCount = 26

    private var recorder: AVAudioRecorder?
    private var fileURL: URL?
    private var ticker: Timer?
    private var autoClip: VoiceClip?
    /// 提示的「代次」：2.2 秒后自动清掉，但如果期间又冒了新的提示就不清（免得把新错误抹掉）。
    private var errorToken = 0

    /// 当前是否已有麦克风权限（不弹框，纯查询）。
    var hasPermission: Bool {
        AVAudioSession.sharedInstance().recordPermission == .granted
    }

    // MARK: - 开始

    /// 手指按下。权限没定过的话**先只弹授权框**，不在回调里偷偷开录——
    /// 那时用户多半已经松手了，录出来的是一段没人要的音频。
    func begin() {
        guard !isRecording else { return }
        errorText = ""
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            startNow()
        case .undetermined:
            session.requestRecordPermission { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted {
                        self.flash("麦克风已授权，请再按住说话")
                    } else {
                        self.errorText = "没有麦克风权限，去「设置 → Aevis」里打开"
                    }
                }
            }
        default:
            errorText = "没有麦克风权限，去「设置 → Aevis」里打开"
        }
    }

    private func startNow() {
        let url = VoiceStore.newFileURL()
        // 16k 单声道 AAC：语音识别和回放都够用，体积只有 44.1k 的三分之一。
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        do {
            try VoiceAudioSession.beginRecording()
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.isMeteringEnabled = true
            guard r.record() else {
                throw NSError(domain: "AevisVoice", code: -1,
                              userInfo: [NSLocalizedDescriptionKey: "录音启动失败"])
            }
            recorder = r
            fileURL = url
            elapsed = 0
            levels = Array(repeating: 0.08, count: Self.barCount)
            isRecording = true
            startTicker()
        } catch {
            NSLog("[Voice] start failed: \(error.localizedDescription)")
            errorText = "录不了音：\(error.localizedDescription)"
            VoiceAudioSession.endRecording()
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - 结束 / 取消

    /// 松手：停录并交付。太短 / 没在录 → nil（界面据此不发送）。
    @discardableResult
    func finish() -> VoiceClip? {
        guard isRecording, let r = recorder else { return nil }
        let duration = max(0.1, r.currentTime)
        r.stop()
        stopTicker()
        isRecording = false
        VoiceAudioSession.endRecording()
        recorder = nil
        let url = fileURL
        fileURL = nil
        guard let url, duration >= Self.minSeconds else {
            if let url { try? FileManager.default.removeItem(at: url) }
            if duration < Self.minSeconds {
                flash("说话时间太短")
            } else {
                clearError()
            }
            return nil
        }
        return VoiceClip(url: url, duration: duration)
    }

    /// 上滑取消 / 切回键盘：停录 + 删文件。
    func cancel() {
        guard isRecording else { return }
        recorder?.stop()
        stopTicker()
        isRecording = false
        VoiceAudioSession.endRecording()
        recorder = nil
        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
        fileURL = nil
        elapsed = 0
        levels = Array(repeating: 0.08, count: Self.barCount)
        errorText = ""
    }

    /// 60 秒自动收尾的那一段（取一次就没了）。
    func takeAutoClip() -> VoiceClip? {
        let clip = autoClip
        autoClip = nil
        return clip
    }

    func clearError() {
        if !errorText.isEmpty { errorText = "" }
        errorToken += 1
    }

    /// 冒一条会自己消失的提示（「说话时间太短」这类，不该一直挂在聊天页上）。
    private func flash(_ text: String) {
        errorText = text
        errorToken += 1
        let token = errorToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            guard let self, self.errorToken == token else { return }
            self.errorText = ""
        }
    }

    // MARK: - 计时 / 波形

    private func startTicker() {
        stopTicker()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        guard let r = recorder, isRecording else { return }
        elapsed = r.currentTime
        r.updateMeters()
        // averagePower 是 -160…0 dB；-45…0 映射到 0…1，低于 -45 当静音。
        let db = r.averagePower(forChannel: 0)
        let norm = CGFloat(max(0, min(1, (Double(db) + 45) / 45)))
        var next = levels
        next.removeFirst()
        next.append(max(0.08, norm))
        levels = next
        if elapsed >= Self.maxSeconds {
            autoClip = finish()
            if autoClip != nil { autoFinishTick += 1 }
        }
    }

    /// 麦克风被来电等打断时，`AVAudioRecorder` 会自己停 —— 这里兜一手，别让界面停在「录音中」。
    func refreshInterrupted() {
        guard isRecording, let r = recorder, !r.isRecording else { return }
        autoClip = finish()
        if autoClip != nil { autoFinishTick += 1 }
    }
}
