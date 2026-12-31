import Foundation
import AVFoundation
import Combine
import UIKit
import Speech

/// 语音通话（2026-12-17；2026-12-30 稳定性重做）。
///
/// 链路：分段录音（静音检测自动收尾）→ 语音识别（用文字给我方字幕）→ `/v1/llm/chat` 取角色回复
/// （对方字幕）→ 优先 `MiniMaxVoice.synth`（用户自己的 Key，角色音色）合成播放；
/// 未配置 / 合成失败 / 播放失败 → 自动退回系统中文语音 `AVSpeechSynthesizer`，保证「一定会回话」。
/// 2026-12-30：新增「原生语音模式」（`MiniMaxVoice.nativeMode`）—— 用户可在设置里打开，
/// 通话始终用系统原生中文语音，完全不调用 MiniMax。
///
/// 2026-12-30 修的问题：
///   · 没申请麦克风 / 语音识别权限 → 现在会弹框，拒绝时明确提示去设置；
///   · 录音失败、没听清、识别服务不可用全部静默 return → 现在给出提示并短暂停顿后重试，不再空转/卡死；
///   · 模型失败/空回复只写一行小字 → 现在给出提示、退避后重试；
///   · MiniMax 没配 Key 或失败就整轮抛错（表现为「不会回复」）→ 现在自动降级系统语音；
///   · 挂断时重复写入通话记录（CallView 点挂断会经 CallKit 再回调一次 `.aevisCallEnded`）→ 现在 end 幂等。
///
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
    /// 当前阶段：正在听 / 识别中 / 思考中 / 合成中 / 播放中
    @Published private(set) var stage = ""
    @Published private(set) var errorText = ""
    /// 提示类信息（例如「未配置 MiniMax，当前用系统声音」），不算错误，不打断通话。
    @Published private(set) var voiceNotice = ""
    @Published var minimized = false

    private let callRecorder = CallVoiceRecorder()
    private let systemSpeaker = SystemVoiceSpeaker()
    private var player: AVAudioPlayer?
    private var loopTask: Task<Void, Never>?
    private var history: [[String: String]] = []
    private let audio = AVAudioSession.sharedInstance()
    private var observers: [NSObjectProtocol] = []
    /// 这通电话的方向：true = 我拨给他（录为 outbound），false = 他打给我（录为 inbound）。
    /// 由 `start(persona:direction:)` 在每通电话开始时写入。
    private var isOutgoingCall = true
    /// 这通电话的原始对话（按发生顺序，只记已经落定的发言）：
    /// 我识别出来的话 → ("user", 文本)；对方成功给出的回复 → ("assistant", 回复原文)。
    /// 挂断时整段写进通话记录的 `transcript`，并作为 `Msg.content`（上下文用）。
    private var callTurns: [(role: String, content: String)] = []

    private override init() {
        super.init()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .aevisCallAnswered, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleCallKitAnswered() }
        })
        observers.append(nc.addObserver(forName: .aevisCallEnded, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.phase == .connected else { return }
                self.end()
            }
        })
    }

    // MARK: - 对外

    /// 拨出（或接听远端来电）一通语音电话。
    /// - Parameters:
    ///   - persona: 通话角色。
    ///   - direction: `true`（默认）= 我拨出；`false` = 对方来电（CallKit 接听）。
    ///     只影响这通电话怎么记进聊天记录：拨出记 `.outbound`（右上角气泡），来电记 `.inbound`（左上角气泡）。
    func start(persona: Persona, direction: Bool = true) {
        guard phase == .idle else { return }
        self.persona = persona
        self.isOutgoingCall = direction
        self.callTurns = []
        self.errorText = ""
        self.voiceNotice = ""
        self.stage = ""
        self.captions = []
        self.history = []
        self.muted = false
        self.minimized = false
        self.speaking = false
        self.listening = false
        self.statusText = "正在接通…"
        self.phase = .connected
        self.connectedAt = Date()
        self.statusText = ""
        if persona.id.isEmpty && persona.persona.isEmpty {
            // 从 CallKit 来电进来的（没有 persona 对象）：用 id 兜底
            self.persona = Persona(id: "", name: persona.name.isEmpty ? "Aevis" : persona.name, avatar: persona.avatar, persona: "")
        }
        do {
            try audio.setCategory(.playAndRecord, mode: .voiceChat,
                                  options: [.allowBluetooth, .defaultToSpeaker])
            try audio.setActive(true)
        } catch {
            // 不吞错：录音那一步还会再检查一次，这里先让用户看到原因。
            errorText = "音频会话启动失败：\(error.localizedDescription)"
        }
        // 告诉系统：这通电话接起来了
        VoIPCallCenter.shared.markConnected(name: self.persona.name)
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

    /// 挂断。幂等：CallView 点挂断会经 CallKit 再回调一次 `.aevisCallEnded`，旧代码会记两条通话记录。
    func end() {
        guard phase != .idle else { return }
        let dur = connectedAt.map { Int(Date().timeIntervalSince($0)) } ?? 0
        let pid = persona.id
        loopTask?.cancel()
        loopTask = nil
        callRecorder.stop()
        systemSpeaker.stop()
        player?.stop()
        player = nil
        speaking = false
        listening = false
        phase = .idle
        minimized = false
        connectedAt = nil
        statusText = ""
        stage = ""
        errorText = ""
        voiceNotice = ""
        VoIPCallCenter.shared.markEnded()
        try? audio.setActive(false, options: [.notifyOthersOnDeactivation])
        if !pid.isEmpty {
            recordCall(pid: pid, seconds: dur, outgoing: isOutgoingCall, turns: callTurns)
        }
        callTurns = []
    }

    /// 通话记录气泡：挂断后往聊天里插一条「已取消 📞 / 通话时长 mm:ss」，点它可以直接再打。
    /// 2026-12-31：
    ///   - 方向：`outgoing == true`（我打的）存 `.outbound`，气泡在右边；否则 `.inbound`，气泡在左边；
    ///   - 内容：整通电话的原始对话（user = 我识别出的话，assistant = 对方说的话）存进 `transcript`，
    ///     同时写进 `Msg.content` —— 这样这段对话会随聊天上下文一起提供给 AI（不再 `skip = true` 丢掉），
    ///     但界面上仍由 `CallRecordBubble` 以一条通话时长气泡呈现，不会把原始文字刷在聊天框里。
    private func recordCall(pid: String, seconds: Int, outgoing: Bool,
                            turns: [(role: String, content: String)]) {
        let status = seconds < 2 ? "已取消" : String(format: "通话时长 %02d:%02d", seconds / 60, seconds % 60)
        var info = CallRecordInfo(status: status, seconds: seconds)
        info.direction = outgoing ? .outbound : .inbound
        info.transcript = turns.map { CallRecordTurn(role: $0.role, content: $0.content) }
        guard let data = try? JSONEncoder().encode(info),
              let raw = String(data: data, encoding: .utf8) else { return }
        var msgs = LocalStore.load(pid: pid)
        var m = Msg(role: "assistant", content: Self.transcriptText(status: status, turns: info.transcript))
        m.call = raw
        m.ts = Date().timeIntervalSince1970
        m.skip = false   // 保留进模型上下文（2026-12-31：通话内容也要让 AI 记得）
        msgs.append(m)
        LocalStore.save(pid: pid, msgs: msgs)
        NotificationCenter.default.post(name: .aevisCallRecorded, object: pid)
    }

    /// 给模型看的通话记录正文：标题行（通话时长/方向）+ 下面逐行原始对话。
    /// 仅用于 `Msg.content`（`rawModelContent(for:)` 对 `m.call` 非空直接返回它）；
    /// 界面气泡不读这段文字，只看 `CallRecordInfo`。
    nonisolated static func transcriptText(status: String, turns: [CallRecordTurn]) -> String {
        var lines: [String] = [status]
        for t in turns {
            let body = t.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            lines.append((t.role == "user" ? "用户：" : "对方：") + body)
        }
        return lines.joined(separator: "\n")
    }

    func toggleMute() { muted.toggle() }

    func toggleMinimized() { minimized.toggle() }

    func clearError() { errorText = "" }

    private func handleCallKitAnswered() {
        // CallKit 来电被接听时，persona 由 VoIPCallCenter 的 payload 带过来（已用本机角色库补全）
        let p = VoIPCallCenter.shared.incomingPersona
        // 系统来电界面接听 = 他打给我 → 记 inbound（气泡在左上角）。
        start(persona: p, direction: false)
    }

    // MARK: - 通话循环

    private func startLoop() {
        loopTask?.cancel()
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.phase == .connected else { break }
                if self.muted {
                    self.stage = "已静音"
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    continue
                }
                await self.turn()
            }
        }
    }

    /// 用户能看懂的短提示；显示在通话页状态位置。
    private func message(of error: Error) -> String {
        if let e = error as? CallVoiceError, let d = e.errorDescription { return d }
        if let e = error as? LocalizedError, let d = e.errorDescription, !d.isEmpty { return d }
        return error.localizedDescription
    }

    /// 提示 + 短暂等待再重试，避免空转（挂断时立刻返回）。
    private func pauseAfterProblem(_ msg: String, seconds: Double = 1.6) async {
        guard phase == .connected, !Task.isCancelled else { return }
        errorText = msg
        stage = ""
        let until = Date().addingTimeInterval(seconds)
        while Date() < until && !Task.isCancelled && phase == .connected {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func turn() async {
        guard phase == .connected else { return }
        errorText = ""
        stage = "正在听你说…"
        listening = true
        let url: URL
        do {
            url = try await recordChunk()
        } catch {
            listening = false
            if let e = error as? CallVoiceError, case .cancelled = e { return }
            await pauseAfterProblem(message(of: error))
            return
        }
        listening = false
        guard phase == .connected else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        stage = "识别中…"
        defer { try? FileManager.default.removeItem(at: url) }

        do {
            let text = try await CallVoiceASR.recognize(url: url, token: Session.shared.token)
            await handleRecognized(text)
        } catch {
            if let e = error as? CallVoiceError, case .cancelled = e { return }
            // 没听清：自动再听一次，仍不行再提示。
            if let e = error as? CallVoiceError, case .noSpeech = e {
                stage = "没听清，正在再听一次…"
                try? await Task.sleep(nanoseconds: 400_000_000)
                if phase == .connected, !muted, let url2 = try? await recordChunk() {
                    defer { try? FileManager.default.removeItem(at: url2) }
                    if let text2 = try? await CallVoiceASR.recognize(url: url2, token: Session.shared.token), !text2.isEmpty {
                        await handleRecognized(text2)
                        return
                    }
                }
            }
            await pauseAfterProblem(message(of: error))
        }
    }

    /// 拿到用户这句话后的：显示字幕 → 问模型 → 显示回复 → 播放（MiniMax 优先，失败/未配置自动系统语音）。
    private func handleRecognized(_ text: String) async {
        guard phase == .connected else { return }
        errorText = ""
        append(.me, text)
        let reply: String
        do {
            stage = "思考中…"
            let raw = try await ask(text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { throw CallVoiceError.emptyReply }
            reply = raw
        } catch {
            if Task.isCancelled || phase != .connected { return }
            // 这轮失败：把刚塞进 history 的 user 消息撤掉，下一轮用户重说不会重复。
            if let last = history.last, last["role"] == "user" { history.removeLast() }
            await pauseAfterProblem("回复失败：" + message(of: error), seconds: 2.0)
            return
        }
        append(.them, reply)
        // 通话原文：这一轮落定后记进这通电话的 transcript（挂断时随通话记录一起保存）。
        callTurns.append((role: "user", content: text))
        callTurns.append((role: "assistant", content: reply))
        speaking = true
        defer { speaking = false }
        await speak(reply)
    }

    /// 录音一段，返回文件 URL；失败抛 `CallVoiceError`（权限 / 音频 / 没听清）。
    private func recordChunk() async throws -> URL {
        guard phase == .connected else { throw CallVoiceError.cancelled }
        let ok = await CallVoiceRecorder.ensureMicPermission()
        guard ok else {
            let st = AVAudioSession.sharedInstance().recordPermission
            throw CallVoiceError.notAuthorized(st == .denied
                ? "没有麦克风权限，请到 系统设置 → Aevis 打开「麦克风」"
                : "麦克风权限未开启，没法听到你说话")
        }
        guard phase == .connected else { throw CallVoiceError.cancelled }
        let url = try callRecorder.begin(category: [.allowBluetooth, .defaultToSpeaker])
        do {
            // 2026-12-18 起不再固定录 5 秒（会把一句话拦腰切断）。
            // 等开口最多 8 秒；开口后静音超过 1.0 秒收尾；一句话最长 15 秒。
            let size = try await callRecorder.capture(maxWait: 8, maxSpeak: 15, hangover: 1.0)
            if size <= 2000 {
                try? FileManager.default.removeItem(at: url)
                if Task.isCancelled { throw CallVoiceError.cancelled }
                throw CallVoiceError.noSpeech
            }
            return url
        } catch {
            callRecorder.stop()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private func ask(_ text: String) async throws -> String {
        guard let token = Session.shared.token else { throw VoiceError(message: "未登录") }
        history.append(["role": "user", "content": text])
        if history.count > 20 { history.removeFirst(history.count - 20) }
        var model = UserDefaults.standard.string(forKey: "aevisModel_\(persona.id)") ?? ""
        // 生图模型（id 带 -image）只走 `/v1/llm/image`；通话回复是文本链路，
        // 选到生图模型时回退成空串（由 /v1/llm/chat 按服务端默认模型处理）。
        if APIClient.isImageModel(model) { model = "" }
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

    /// 说话：优先 MiniMax（用户自己的 Key + 角色音色）；未配置 / 合成失败 / 播放失败 → 系统中文语音兜底。
    /// 只有挂断或 Task 被取消才中断；正常播完或被系统静音打断后返回继续听。
    private func speak(_ text: String) async {
        guard phase == .connected, !Task.isCancelled else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var fallbackReason = ""
        if MiniMaxVoice.nativeMode {
            // 原生语音模式（用户在设置里明确选择）：直接用系统原生中文语音，不调用 MiniMax、不需要 Key。
            voiceNotice = "原生语音模式 · 使用系统原生语音回复"
            stage = "播放中（系统原生语音）…"
            await systemSpeaker.speak(trimmed)
            return
        }
        if MiniMaxVoice.directConfigured {
            do {
                stage = "MiniMax 合成语音…"
                let data = try await MiniMaxVoice.synth(text: trimmed, voice: MiniMaxVoice.voice(forPersona: persona.id), token: Session.shared.token)
                guard phase == .connected, !Task.isCancelled else { return }
                stage = "播放中…"
                let p = try AVAudioPlayer(data: data)
                player = p
                p.prepareToPlay()
                guard p.play() else { throw VoiceError(message: "语音播放器启动失败") }
                while p.isPlaying && !Task.isCancelled && phase == .connected {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                }
                player?.stop()
                player = nil
                if Task.isCancelled || phase != .connected { return }
                voiceNotice = ""
                return
            } catch {
                player?.stop()
                player = nil
                if Task.isCancelled || phase != .connected { return }
                fallbackReason = message(of: error)
            }
        } else {
            fallbackReason = "未配置 MiniMax Key"
        }
        // 系统中文语音兜底：保证这轮一定有声音回复（不消耗 MiniMax 额度）。
        voiceNotice = fallbackReason.isEmpty ? "使用系统语音回复" : "\(fallbackReason)，已改用系统语音回复"
        stage = "播放中（系统语音）…"
        await systemSpeaker.speak(trimmed)
        if Task.isCancelled || phase != .connected { return }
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
/// 兼容旧记录：`direction` / `transcript` 可能缺省，分别回落 `.outbound` 与空数组。
struct CallRecordInfo: Codable {
    /// 通话方向：outbound = 我拨出（气泡在右上角），inbound = 来电（气泡在左上角）。
    enum Direction: String, Codable {
        case outbound
        case inbound
    }

    var status: String
    var seconds: Int
    var direction: Direction
    /// 通话原文：按发生顺序交替记录 user（我）与 assistant（对方）。
    var transcript: [CallRecordTurn]

    private enum CodingKeys: String, CodingKey {
        case status, seconds, direction, transcript
    }

    init(status: String, seconds: Int,
         direction: Direction = .outbound,
         transcript: [CallRecordTurn] = []) {
        self.status = status
        self.seconds = seconds
        self.direction = direction
        self.transcript = transcript
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(String.self, forKey: .status)
        seconds = try c.decodeIfPresent(Int.self, forKey: .seconds) ?? 0
        direction = try c.decodeIfPresent(Direction.self, forKey: .direction) ?? .outbound
        transcript = try c.decodeIfPresent([CallRecordTurn].self, forKey: .transcript) ?? []
    }

    static func decode(_ raw: String) -> CallRecordInfo? {
        guard let d = raw.data(using: .utf8),
              let v = try? JSONDecoder().decode(CallRecordInfo.self, from: d) else { return nil }
        return v
    }
}

/// 通话原文里的一句：role = "user"（我，经识别）或 "assistant"（对方，模型回复）。
struct CallRecordTurn: Codable, Equatable {
    var role: String
    var content: String
}

extension Notification.Name {
    /// 通话结束写了一条记录气泡 → 聊天页收到后重新读本地消息。
    static let aevisCallRecorded = Notification.Name("aevisCallRecorded")
}

// MARK: - 2026-12-30 新增：通话语音引擎（录音 / 识别 / 系统语音兜底）
// 说明：直接写在本文件里而不是新建文件 —— 工程是传统 pbxproj，新文件要手工登记引用才进编译。

// MARK: 通话语音错误（用户能看懂的话）

enum CallVoiceError: LocalizedError {
    case notAuthorized(String)
    case audio(String)
    case noSpeech
    case emptyReply
    case cancelled

    var errorDescription: String? {
        switch self {
        case .notAuthorized(let m): return m
        case .audio(let m): return m
        case .noSpeech: return "没听清，请再说一遍"
        case .emptyReply: return "对方没有回复出内容，请再说一遍"
        case .cancelled: return nil
        }
    }
}

// MARK: 系统语音播放（MiniMax 不可用时的兜底）

/// `AVSpeechSynthesizer` 的 async 封装：保活 + 只 resume 一次 + 可被 `stop()` 打断。
/// `@MainActor`：合成器回调和状态都只在主线程碰，避免 continuation 跨线程 double-resume。
@MainActor
final class SystemVoiceSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var cont: CheckedContinuation<Void, Never>?
    private var finished = false
    private var activeUtterance: AVSpeechUtterance?
    private var speakToken: UUID?

    override init() {
        super.init()
        synth.delegate = self
    }

    /// 朗读一段中文文字，正常播完或被 `stop()` 打断后都返回（不抛错）。
    func speak(_ text: String) async {
        stop()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        finished = false
        let utt = AVSpeechUtterance(string: String(trimmed.prefix(1200)))
        utt.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utt.rate = 0.5
        utt.pitchMultiplier = 1.0
        utt.volume = 1.0
        activeUtterance = utt
        let token = UUID()
        speakToken = token
        // 看门狗：系统合成器偶发不回调 didFinish/didCancel，估算时长到点强行收尾，绝不把通话循环卡死。
        let expected = Double(min(trimmed.count, 1200)) * 0.24 + 4.0
        DispatchQueue.main.asyncAfter(deadline: .now() + expected) { [weak self] in
            Task { @MainActor in
                guard let self, self.speakToken == token else { return }
                // 看门狗到时仍在说：真的停掉合成器再放行，避免边播边录。
                if self.synth.isSpeaking || self.synth.isPaused { self.synth.stopSpeaking(at: .immediate) }
                self.stop()
            }
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            self.cont = c
            self.synth.speak(utt)
        }
        activeUtterance = nil
        speakToken = nil
    }

    /// 立刻打断朗读并让等待返回。
    func stop() {
        if synth.isSpeaking || synth.isPaused { synth.stopSpeaking(at: .immediate) }
        speakToken = nil
        finish()
    }

    private func finish() {
        if finished { return }
        finished = true
        let c = cont
        cont = nil
        c?.resume()
    }

    // AVSpeechSynthesizerDelegate（主线程回调）
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.activeUtterance === utterance else { return }
            self.finish()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.activeUtterance === utterance else { return }
            self.finish()
        }
    }
}

// MARK: 录音

/// 录一段通话音频。由 `CallSession` 持有；挂断时 `stop()` 立刻停录。
/// 注意：用 `AVAudioSession.recordPermission`（iOS 17 才有的 `AVAudioApplication` 在 16 上不存在）。
@MainActor
final class CallVoiceRecorder {
    private(set) var recorder: AVAudioRecorder?
    private(set) var lastError: String = ""

    /// 麦克风权限：没定过就弹系统框；拒绝/受限返回 false（调用方给出「去设置」提示，不再空转）。
    static func ensureMicPermission() async -> Bool {
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                AVAudioSession.sharedInstance().requestRecordPermission { ok in
                    cont.resume(returning: ok)
                }
            }
        @unknown default:
            return false
        }
    }

    /// 权限 / 分类 / 录音器任意一步失败都抛 `CallVoiceError.audio`（不再 try? 吞掉）。
    func begin(category: AVAudioSession.CategoryOptions) throws -> URL {
        lastError = ""
        stop()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: category)
            try session.setActive(true)
        } catch {
            lastError = "音频会话启动失败：\(error.localizedDescription)"
            throw CallVoiceError.audio(lastError)
        }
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
            r.prepareToRecord()
            guard r.record() else {
                lastError = "录音器启动失败（可能被其他 App 或系统占用了麦克风）"
                throw CallVoiceError.audio(lastError)
            }
            recorder = r
            return url
        } catch let e as CallVoiceError {
            throw e
        } catch {
            lastError = "录音器创建失败：\(error.localizedDescription)"
            throw CallVoiceError.audio(lastError)
        }
    }

    /// 录一句：等到开口（最多 `maxWait` 秒）；说过话后静音超过 `hangover` 秒就收尾；
    /// 一直没开口或超过 `maxSpeak` 秒也会收尾。返回录音文件字节数。挂断/取消时抛 `.cancelled`。
    func capture(maxWait: TimeInterval, maxSpeak: TimeInterval, hangover: TimeInterval) async throws -> Int {
        let start = Date()
        var lastLoud: Date?
        defer { stop() }
        while true {
            if Task.isCancelled { throw CallVoiceError.cancelled }
            guard let r = recorder, r.isRecording else {
                if Task.isCancelled { throw CallVoiceError.cancelled }
                lastError = "录音意外中断了"
                throw CallVoiceError.audio(lastError)
            }
            r.updateMeters()
            let power = r.averagePower(forChannel: 0)
            let now = Date()
            if power > -42 { lastLoud = now }
            if let loud = lastLoud {
                if now.timeIntervalSince(loud) > hangover && now.timeIntervalSince(start) > 1.2 { break }
                if now.timeIntervalSince(start) > maxSpeak { break }
            } else if now.timeIntervalSince(start) > maxWait {
                break
            }
            do {
                try await Task.sleep(nanoseconds: 120_000_000)
            } catch {
                throw CallVoiceError.cancelled
            }
        }
        let url = recorder?.url
        stop()
        guard let url else { return 0 }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        return size
    }

    func stop() {
        recorder?.stop()
        recorder = nil
    }
}

// MARK: 识别

enum CallVoiceASR {
    /// 通话里的语音转文字：返回文字或抛 `CallVoiceError`（区分权限拒绝 / 服务不可用 / 没听清 / 已挂断），
    /// 不再用空串表示一切。最多 `timeout` 秒。
    static func recognize(url: URL, token: String?, timeout: TimeInterval = 13) async throws -> String {
        if APIClient.voiceASRReady, let token, !token.isEmpty {
            if let text = try? await APIClient.transcribeVoice(fileURL: url, token: token) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return try await apple(url: url, timeout: timeout)
    }

    private static func speechAuth() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .denied, .restricted:
            return false
        default:
            return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                SFSpeechRecognizer.requestAuthorization { st in cont.resume(returning: st == .authorized) }
            }
        }
    }

    private static func apple(url: URL, timeout: TimeInterval) async throws -> String {
        if Task.isCancelled { throw CallVoiceError.cancelled }
        guard await speechAuth() else {
            throw CallVoiceError.notAuthorized("没有语音识别权限，请到 系统设置 → Aevis 打开「语音识别」")
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")), recognizer.isAvailable else {
            throw CallVoiceError.audio("语音识别服务暂时不可用，请稍后再试")
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        request.requiresOnDeviceRecognition = false

        // 只 resume 一次的结果盒子 + 识别任务盒子（挂断时取消识别，立刻放行等待）。
        let once = SpeechResultOnce()
        let box = SpeechTaskBox()
        let raw: String = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
                once.install(cont)
                if box.isCancelled { once.finish(""); return }
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        once.finish(result.bestTranscription.formattedString)
                    } else if error != nil {
                        once.finish("")
                    }
                }
                box.set(task)
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { once.finish("") }
            }
        } onCancel: {
            // 挂断（Task 取消）时：取消底层识别 + 立刻放行等待，不等回调也不等 13 秒超时。
            box.cancel()
            once.finish("")
        }
        box.clear()
        if Task.isCancelled { throw CallVoiceError.cancelled }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CallVoiceError.noSpeech }
        return trimmed
    }
}

/// 识别结果的“只完成一次”盒子：回调 / 超时 / 取消三方都调 `finish`，只有第一个生效。
private final class SpeechResultOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Never>?
    private var finished = false
    private var queued: String?

    func install(_ c: CheckedContinuation<String, Never>) {
        lock.lock()
        if let q = queued {
            queued = nil
            finished = true
            lock.unlock()
            c.resume(returning: q)
            return
        }
        continuation = c
        lock.unlock()
    }

    func finish(_ s: String) {
        lock.lock()
        if finished { lock.unlock(); return }
        finished = true
        let c = continuation
        continuation = nil
        if c == nil { queued = s }
        lock.unlock()
        c?.resume(returning: s)
    }
}

/// 识别任务盒子：挂断（Task 取消）→ `cancel()` 把底层识别也取消；晚到的 set 立即取消。
private final class SpeechTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: SFSpeechRecognitionTask?
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func set(_ t: SFSpeechRecognitionTask) {
        lock.lock()
        task = t
        let c = cancelled
        lock.unlock()
        if c { t.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let t = task
        lock.unlock()
        t?.cancel()
    }

    func clear() {
        lock.lock()
        task = nil
        lock.unlock()
    }
}
