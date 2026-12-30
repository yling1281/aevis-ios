import Foundation

/// MiniMax 语音（用户自填 API Key）+ 音色克隆。
///
/// 2026-12-17 用户口径：「打电话需要让用户填 MiniMax，克隆那个也要接上」。
/// 配置存 UserDefaults（设置页「语音通话」里填 key / group；model / voice 有默认值）。
/// 填了 key + group → 直连 MiniMax（花用户自己的额度）；
/// 没填 → 不回落服务端（2026-12-18 起：后台 MiniMax 要扣费）；通话里由 `CallSession.speak`
/// 自动改用系统中文语音 `AVSpeechSynthesizer` 兜底，仍然保证有声音回复。
/// 2026-12-30：新增 `nativeMode`（原生语音模式）显式开关 —— 打开后通话始终只用系统原生中文语音。
enum MiniMaxVoice {

    private static let kKey = "aevisMiniMaxKey"
    private static let kGroup = "aevisMiniMaxGroup"
    private static let kModel = "aevisMiniMaxModel"
    private static let kVoice = "aevisMiniMaxVoice"
    private static let kNative = "aevisVoiceNativeMode"

    /// 原生语音模式（2026-12-30 用户口径「原生模式 / 原生态」）。
    ///
    /// 打开后：打电话始终用系统原生中文语音 `AVSpeechSynthesizer` 回复 —— 不调用 MiniMax、
    /// 不需要填 Key、不消耗任何额度。关闭时（默认）：填了 MiniMax 就用角色音色；没填或失败
    /// 仍会自动退回系统原生语音，不会没声音。
    static var nativeMode: Bool {
        get { UserDefaults.standard.bool(forKey: kNative) }
        set { UserDefaults.standard.set(newValue, forKey: kNative) }
    }

    static var apiKey: String {
        get { UserDefaults.standard.string(forKey: kKey) ?? "" }
        set { UserDefaults.standard.set(
            newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: kKey) }
    }
    static var groupId: String {
        get { UserDefaults.standard.string(forKey: kGroup) ?? "" }
        set { UserDefaults.standard.set(
            newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: kGroup) }
    }
    static var model: String {
        get {
            let v = (UserDefaults.standard.string(forKey: kModel) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return v.isEmpty ? "speech-02-hd" : v
        }
        set { UserDefaults.standard.set(
            newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: kModel) }
    }
    static var voiceId: String {
        get {
            let v = (UserDefaults.standard.string(forKey: kVoice) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return v.isEmpty ? "female-shaonv" : v
        }
        set { UserDefaults.standard.set(
            newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: kVoice) }
    }
    static var directConfigured: Bool { !apiKey.isEmpty && !groupId.isEmpty }

    // MARK: - 人设级音色（角色设置里「选择声音」）
    static func voice(forPersona personaID: String) -> String {
        let v = (UserDefaults.standard.string(forKey: "aevisVoice_" + personaID) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? voiceId : v
    }
    static func setVoice(_ v: String, forPersona personaID: String) {
        UserDefaults.standard.set(v.trimmingCharacters(in: .whitespacesAndNewlines),
                                  forKey: "aevisVoice_" + personaID)
    }
    /// 已克隆的音色 id 列表（本机存，克隆成功/启用时追加）。
    static var clonedVoices: [String] {
        get { (UserDefaults.standard.stringArray(forKey: "aevisClonedVoices") ?? []) }
        set { UserDefaults.standard.set(newValue, forKey: "aevisClonedVoices") }
    }
    static func addClonedVoice(_ id: String) {
        guard !id.isEmpty else { return }
        var list = clonedVoices
        if !list.contains(id) { list.append(id); clonedVoices = list }
    }

    static let defaultVoice = "female-shaonv"

    // MARK: - TTS

    /// 合成语音（mp3 字节）。**只用用户自己的 MiniMax Key**，不再回落我们服务端。
    /// 2026-12-18 用户：「后台的 minimax 是要扣费的」→ 没自己填 key 就不发语音，直接报错提示去设置。
    static func synth(text: String, voice: String? = nil, token: String? = nil) async throws -> Data {
        let v = (voice ?? voiceId).trimmingCharacters(in: .whitespacesAndNewlines)
        guard directConfigured else {
            throw VoiceError(message: "请先在「设置 → 语音通话 · MiniMax」填你自己的 API Key 和 GroupId")
        }
        return try await directSynth(text: text, voice: v.isEmpty ? defaultVoice : v)
    }

    private static func baseURL(group: String) -> URL {
        let g = group.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? group
        return URL(string: "https://api.minimax.chat/v1/t2a_v2?GroupId=\(g)")!
    }

    private static func directSynth(text: String, voice: String) async throws -> Data {
        var req = URLRequest(url: baseURL(group: groupId), timeoutInterval: 60)
        req.httpMethod = "POST"
        req.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model,
            "text": String(text.prefix(1200)),
            "stream": false,
            "voice_setting": ["voice_id": voice, "speed": 1.0, "vol": 1.0, "pitch": 0],
            "audio_setting": ["sample_rate": 32000, "bitrate": 128000, "format": "mp3"],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw VoiceError(message: "MiniMax TTS 失败（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let br = json["base_resp"] as? [String: Any],
           let code = br["status_code"] as? Int, code != 0 {
            let msg = (br["status_msg"] as? String) ?? "MiniMax 拒绝"
            throw VoiceError(message: "MiniMax：\(msg)")
        }
        guard let d = json["data"] as? [String: Any],
              let hex = d["audio"] as? String,
              let bytes = hexData(hex), !bytes.isEmpty else {
            throw VoiceError(message: "MiniMax 没返回音频")
        }
        return bytes
    }

    private static func serverSynth(text: String, voice: String, token: String?) async throws -> Data {
        let base = APIClient.activeLine.base
        guard let url = URL(string: base + "/v1/tts/speech") else {
            throw VoiceError(message: "线路暂不可用")
        }
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token, !token.isEmpty {
            req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": "", "voice": voice, "input": text, "response_format": "mp3",
        ])
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw VoiceError(message: "语音服务没开通（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        return data
    }

    private static func hexData(_ hex: String) -> Data? {
        var out = Data(capacity: hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            guard let b = UInt8(hex[idx..<next], radix: 16) else { return nil }
            out.append(b)
            idx = next
        }
        return out
    }

    // MARK: - 音色克隆（MiniMax voice_clone）
    //
    // 流程：上传一段人声样本 → 拿 file_id → 用 file_id 克隆出 voice_id。
    // 两者都要 GroupId + Bearer key（用户自填的）。
    // 克隆出的 voice_id 之后直接填进设置里的「音色 ID」用。

    /// 上传人声样本，返回 `file_id`。
    static func uploadSample(fileURL: URL) async throws -> String {
        guard directConfigured else { throw VoiceError(message: "先填 MiniMax API Key 和 GroupId") }
        let boundary = "----aevis" + UUID().uuidString
        var body = Data()
        func add(_ s: String) { body.append(s.data(using: .utf8)!) }
        add("--\(boundary)\r\n")
        add("Content-Disposition: form-data; name=\"purpose\"\r\n\r\n")
        add("voice_clone\r\n")
        add("--\(boundary)\r\n")
        add("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileURL.lastPathComponent)\"\r\n")
        add("Content-Type: audio/mpeg\r\n\r\n")
        body.append((try Data(contentsOf: fileURL)))
        add("\r\n--\(boundary)--\r\n")

        let g = groupId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? groupId
        guard let url = URL(string: "https://api.minimax.chat/v1/files/upload?GroupId=\(g)") else {
            throw VoiceError(message: "上传地址无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let (data, _) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let fid = json["file_id"] as? String, !fid.isEmpty { return fid }
        // 有些版本包在 data 里
        if let d = json["data"] as? [String: Any], let fid = d["file_id"] as? String, !fid.isEmpty {
            return fid
        }
        let msg = ((json["base_resp"] as? [String: Any])?["status_msg"] as? String) ?? "上传失败"
        throw VoiceError(message: "样本上传失败：\(msg)")
    }

    struct CloneResult {
        let voiceID: String
        /// MiniMax 返回的**试听音频链接**（demo_audio）—— 用它试听，不触发每音色克隆费。
        let demoAudio: String
    }

    /// 用 file_id 克隆音色。传 text（预览文本）+ model 时 MiniMax 会返回 demo_audio 试听链接；
    /// 按 MiniMax 文档：这种「预览试听」只按字数收 T2A 费用，**不会激活克隆音色、也不扣 9.9 的每音色克隆费**
    /// —— 9.9 是在这个 voice_id 第一次真正用于 T2A 合成时才扣。
    static func cloneVoice(fileID: String, voiceID: String,
                           sampleText: String = "",
                           previewText: String = "你好呀，我是你的伙伴。今天想聊点什么？") async throws -> CloneResult {
        guard directConfigured else { throw VoiceError(message: "先填 MiniMax API Key 和 GroupId") }
        let g = groupId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? groupId
        guard let url = URL(string: "https://api.minimax.chat/v1/voice_clone?GroupId=\(g)") else {
            throw VoiceError(message: "克隆地址无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "file_id": Int(fileID) ?? fileID,
            "voice_id": voiceID,
            "text": previewText,
            "model": model,
            "need_noise_reduction": false,
            "need_volume_normalization": false,
            "aigc_watermark": false,
        ]
        let st = sampleText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !st.isEmpty {
            body["text_validation"] = String(st.prefix(200))
            body["accuracy"] = 0.6
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            let msg = ((json["base_resp"] as? [String: Any])?["status_msg"] as? String) ?? "HTTP \(http.statusCode)"
            throw VoiceError(message: "克隆失败：\(msg)")
        }
        if let br = json["base_resp"] as? [String: Any],
           let code = br["status_code"] as? Int, code != 0 {
            throw VoiceError(message: "克隆失败：\((br["status_msg"] as? String) ?? "MiniMax 拒绝")")
        }
        let demo = (json["demo_audio"] as? String) ?? ""
        return CloneResult(voiceID: voiceID, demoAudio: demo)
    }
}

struct VoiceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
