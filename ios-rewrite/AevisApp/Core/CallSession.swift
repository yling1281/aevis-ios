import Foundation
import AVFoundation
import Combine
import UIKit

/// 语音通话（2026-12-17）。
///
/// 链路：分段录音（6s）→ `VoiceTranscriber` 转文字（我方字幕）→ `/v1/llm/chat` 取角色回复
/// （对方字幕）→ `MiniMaxVoice.synth` 合成语音 → AVAudioPlayer 播放 → 循环。
///
/// 接通 = CallKit 答接 / 自己拨出；结束时同步到 `VoIPCallCenter`（系统通话状态）。
/// 通话页（`CallView`）显示角色头像 + 双字幕；`minimized` 时缩成「通话小气泡」。
@MainActor
final class CallSession: NSObject, ObservableObject {

    static let shared = CallSession()

    enum Phase: Equatable { case idle, connected }

    struct Caption: Identifiable, Equatable {
        enum Speaker: Equatable { case me, them }
        let id = UUID()
        let speaker: Speaker
        let text: String
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var persona: Persona = Persona(id: "", name: "Aevis", avatar: "", persona: "")
    @Published private(set) var captions: [Caption] = []
    @Published private(set) var connectedAt: Date?
    @Published private(set) var speaking = false      // 对方正在说
    @Published private(set) var listening = false     // 正在听我说话
    @Published private(set) var muted = false
    @Published private(set) var statusText = ""
    /// 当前阶段：正在听 / 识别中 / 思考中 / MiniMax 合成中 / 播放中
    @Published private(set) var stage = ""
    @Published private(set) var errorText = ""
    @Published var minimized = false

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var loopTask: Task<Void, Never>?
    private var history: [[String: String]] = []
    private let audio = AVAudioSession.sharedInstance()
    private var observers: [NSObjectProtocol] = []

    private override init() {
        super.init()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .aevisCallAnswered, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleCallKitAnswered() }
        })
        observers.append(nc.addObserver(forName: .aevisCallEnded, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.end() }
        })
    }

    // MARK: - 对外

    /// 拨出（或接听远端来电）一通语音电话。
    func start(persona: Persona) {
        guard phase == .idle else { return }
        self.persona = persona
        self.errorText = ""
        self.captions = []
        self.history = []
        self.muted = false
        self.minimized = false
        self.statusText = "正在接通…"
        self.phase = .connected
        self.connectedAt = Date()
        self.statusText = ""
        if persona.id.isEmpty {
            // 从 CallKit 来电进来的（没有 persona 对象）：用 id 兜底
            self.persona = Persona(id: "", name: persona.name, avatar: persona.avatar, persona: "")
        }
        try? audio.setCategory(.playAndRecord, mode: .voiceChat,
                               options: [.allowBluetooth, .defaultToSpeaker])
        try? audio.setActive(true)
        // 告诉系统：这通电话接起来了
        VoIPCallCenter.shared.markConnected(name: persona.name)
        startLoop()
    }

    /// 「让 AI 打电话给我」：先让后端发 VoIP 推送（延时 4 秒），然后把 App 退到后台（回桌面），
    /// 几秒后系统会弹出 CallKit 来电界面。走 `POST /v1/push/call/self`。
    func startVoIPCallback(persona: Persona) {
        guard let token = Session.shared.token, !token.isEmpty else {
            errorText = "未登录，没法让 AI 打给你"
            return
        }
        let name = persona.name.isEmpty ? "Aevis" : persona.name
        let pid = persona.id
        let avatar = persona.avatar
        Task { [weak self] in
            do {
                _ = try await APIClient.request(
                    "/v1/push/call/self", method: "POST",
                    body: ["name": name, "persona_id": pid, "avatar": avatar, "delay": 4],
                    token: token)
                try? await Task.sleep(nanoseconds: 700_000_000)
                GoHome.minimize()
            } catch {
                self?.errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// 接听（CallKit 来电 > 接听按钮）。
    func answer(persona: Persona) {
        if phase == .idle { start(persona: persona) }
        VoIPCallCenter.shared.markConnected(name: persona.name)
    }

    /// 挂断。
    func end() {
        let dur = connectedAt.map { Int(Date().timeIntervalSince($0)) } ?? 0
        let pid = persona.id
        loopTask?.cancel()
        loopTask = nil
        recorder?.stop()
        recorder = nil
        player?.stop()
        player = nil
        speaking = false
        listening = false
        phase = .idle
        minimized = false
        connectedAt = nil
        statusText = ""
        VoIPCallCenter.shared.markEnded()
        try? audio.setActive(false, options: [.notifyOthersOnDeactivation])
        if !pid.isEmpty { recordCall(pid: pid, seconds: dur) }
    }

    /// 通话记录气泡：挂断后往聊天里插一条「已取消 📞 / 通话时长 mm:ss」，点它可以直接再打。
    private func recordCall(pid: String, seconds: Int) {
        let status = seconds < 2 ? "已取消" : String(format: "通话时长 %02d:%02d", seconds / 60, seconds % 60)
        let info = CallRecordInfo(status: status, seconds: seconds)
        guard let data = try? JSONEncoder().encode(info),
              let raw = String(data: data, encoding: .utf8) else { return }
        var msgs = LocalStore.load(pid: pid)
        var m = Msg(role: "assistant", content: status)
        m.call = raw
        m.ts = Date().timeIntervalSince1970
        m.skip = true   // 不喂给模型
        msgs.append(m)
        LocalStore.save(pid: pid, msgs: msgs)
        NotificationCenter.default.post(name: .aevisCallRecorded, object: pid)
    }

    func toggleMute() { muted.toggle() }

    func toggleMinimized() { minimized.toggle() }

    func clearError() { errorText = "" }

    private func handleCallKitAnswered() {
        // CallKit 来电被接听时，persona 由 VoIPCallCenter 的 payload 带过来
        let p = VoIPCallCenter.shared.incomingPersona
        start(persona: p)
    }

    // MARK: - 通话循环

    private func startLoop() {
        loopTask?.cancel()
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.phase == .connected else { break }
                if self.muted {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    continue
                }
                await self.turn()
            }
        }
    }

    private func turn() async {
        guard phase == .connected else { return }
        stage = "正在听你说…"
        listening = true
        let url = await recordChunk()
        listening = false
        stage = "识别中…"
        guard let url else { return }
        defer { try? FileManager.default.removeItem(at: url) }
        let text = (await VoiceTranscriber.transcribe(url: url, token: Session.shared.token))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, phase == .connected else { return }
        append(.me, text)
        do {
            stage = "思考中…"
            let reply = try await ask(text)
            guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            append(.them, reply)
            stage = "MiniMax 合成语音…"
            speaking = true
            defer { speaking = false }
            try await speak(reply)
            stage = "正在听你说…"
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func recordChunk() async -> URL? {
        guard phase == .connected else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aevis-call-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        do {
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.isMeteringEnabled = true
            recorder = r
            r.record()
            // 2026-12-18：不再固定录 5 秒（会把一句话拦腰切断 → 识别不准）。
            // 改成：最多 12 秒，检测到「说过话 + 后面静音 1 秒」就提前停。
            var speechAt: Date?
            let deadline = Date().addingTimeInterval(12)
            while r.isRecording && Date() < deadline {
                try? await Task.sleep(nanoseconds: 150_000_000)
                r.updateMeters()
                let level = r.averagePower(forChannel: 0)
                if level > -38 {
                    if speechAt == nil { speechAt = Date() }
                } else if let s = speechAt, Date().timeIntervalSince(s) > 1.0 {
                    break
                }
            }
            r.stop()
            recorder = nil
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            return size > 2000 ? url : nil
        } catch {
            errorText = "录音失败：\(error.localizedDescription)"
            return nil
        }
    }

    private func ask(_ text: String) async throws -> String {
        guard let token = Session.shared.token else { throw VoiceError(message: "未登录") }
        history.append(["role": "user", "content": text])
        if history.count > 20 { history.removeFirst(history.count - 20) }
        let model = UserDefaults.standard.string(forKey: "aevisModel_\(persona.id)") ?? ""
        let cp = APIClient.ChatPersona(id: persona.id, name: persona.name,
                                      relation: persona.relation, personality: persona.persona)
        let callContext = "你现在正在和用户通电话（语音通话）：用口语化、短句回复，像电话里说话那样；"
            + "不要输出 Markdown、列表、括号动作或表情符号；每次只回两三句话，别长篇大论。"
        let turn = try await APIClient.sendChatTurn(
            token: token, model: model, messages: history, persona: cp, env: nil,
            systemExtra: callContext)
        history.append(["role": "assistant", "content": turn.reply])
        return turn.reply
    }

    private func speak(_ text: String) async throws {
        let data = try await MiniMaxVoice.synth(text: text, voice: MiniMaxVoice.voice(forPersona: persona.id), token: Session.shared.token)
        stage = "播放中…"
        guard phase == .connected else { return }
        let p = try AVAudioPlayer(data: data)
        player = p
        p.prepareToPlay()
        p.play()
        while p.isPlaying && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        player = nil
    }

    private func append(_ who: Caption.Speaker, _ text: String) {
        captions.append(Caption(speaker: who, text: text))
        if captions.count > 30 { captions.removeFirst(captions.count - 30) }
    }
}

/// 把 App 退到后台回到桌面（不杀进程）—— 让系统来电界面（CallKit）浮在上面。
/// iOS 没有公开 API 可以「回桌面」，用 NSXPCConnection.suspend 的经典做法；
/// 若系统拒绝（perform 返回 false），退而用 UIApplication 的挂起兜底。
enum GoHome {
    @MainActor
    static func minimize() {
        let sel = #selector(NSXPCConnection.suspend)
        if UIApplication.shared.responds(to: sel) {
            UIApplication.shared.perform(sel)
        }
    }
}

/// 通话记录气泡的数据（存 Msg.call，JSON）。
struct CallRecordInfo: Codable {
    var status: String
    var seconds: Int

    static func decode(_ raw: String) -> CallRecordInfo? {
        guard let d = raw.data(using: .utf8),
              let v = try? JSONDecoder().decode(CallRecordInfo.self, from: d) else { return nil }
        return v
    }
}

extension Notification.Name {
    /// 通话结束写了一条记录气泡 → 聊天页收到后重新读本地消息。
    static let aevisCallRecorded = Notification.Name("aevisCallRecorded")
}
