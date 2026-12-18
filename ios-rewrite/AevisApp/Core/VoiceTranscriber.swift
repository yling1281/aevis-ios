import Foundation
import Speech
import AVFoundation

/// 语音 → 文字（2026-12-14）。
///
/// 为什么必须转文字：用户口径是「发**原声**语音其实也就是转文字后给 AI，AI 拿到的东西还是文字，
/// 它只是知道了你这个状态是语音」。所以**音频字节永远不上行**，只上行文字：
///   · 原声模式：气泡是语音条（可播），发给模型的是 `[语音消息 0:05] <转写文本>`；
///   · 文字模式：气泡就是文字，发给模型的是纯文本。
///
/// 三条路，按顺序尝试：
/// 1. **后端 ASR** —— `POST /v1/asr`（字段见 `APIClient.transcribeVoice`）。
///    ⚠️ 后端**目前没有**这个接口，所以 `APIClient.voiceASRReady` 是 `false`，这段不会发请求；
///    接口上线后把那一个常量改成 `true` 即可，调用点 / 参数 / 返回解析都已经写好。
/// 2. **系统识别** —— `SFSpeechURLRecognitionRequest(url:)` 对录音文件整段识别。
///    支持端上识别时强制端上（不联网也能转），否则走苹果听写服务。
///    注意：这里识别的是**文件**，不是麦克风实时流 —— 和 `AVAudioRecorder` 不抢输入节点。
/// 3. **手输兜底** —— 上面都拿不到文字就返回空串，界面弹「可编辑」确认页（`VoiceDraft`），
///    用户自己敲字再发。**绝不能发一条没有文字的语音给 AI。**
enum VoiceTranscriber {
    /// 整段识别，返回空串表示「没转出来，请手输」。
    static func transcribe(url: URL, token: String?) async -> String {
        if APIClient.voiceASRReady {
            // TODO(后端)：接口上线后这里就是主路径。后端返回 `{"text": "…"}` 或 `{"data":{"text":"…"}}`
            // 两种信封 `APIClient.transcribeVoice` 都认；失败（404 / 未部署）自动走系统识别。
            if let text = try? await APIClient.transcribeVoice(fileURL: url, token: token) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return await appleTranscribe(url: url)
    }

    // MARK: - 系统识别

    private static func appleTranscribe(url: URL) async -> String {
        guard await speechAuthorized() else { return "" }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              recognizer.isAvailable else { return "" }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        // 端上识别可用就别上传给苹果：录音文件本来就在本机，隐私上更干净，也不吃网速。
        // 2026-12-18：用户反馈「打电话语音识别老是不准」——端上中文识别（iOS 本地模型）准确率
        // 明显低于苹果听写服务。这里改成优先走苹果服务端识别（联网时），只有拿不到网络才退回端上。
        request.requiresOnDeviceRecognition = false

        return await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            let once = ResumeOnce(cont)
            // 返回值是一个 `SFSpeechRecognitionTask`：识别器自己会持有它，这里不用留引用。
            _ = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    once.finish(result.bestTranscription.formattedString)
                } else if error != nil {
                    once.finish("")
                }
            }
            // 12 秒还没完就别让用户干等：直接进「手动输入」那一档（任务自己会在后台收尾）。
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { once.finish("") }
        }
    }

    /// 语音识别权限（没定过就弹一次系统框）。
    private static func speechAuthorized() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .denied, .restricted:
            return false
        default:
            return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                SFSpeechRecognizer.requestAuthorization { status in
                    cont.resume(returning: status == .authorized)
                }
            }
        }
    }
}

/// `CheckedContinuation` 只允许 resume 一次：识别回调 + 超时兜底会从两条路进来，用它挡住第二次。
/// （重复 resume 会直接崩，`RecognitionTask` 的超时路径一定会踩到。）
private final class ResumeOnce {
    private let lock = NSLock()
    private var done = false
    private let cont: CheckedContinuation<String, Never>

    init(_ cont: CheckedContinuation<String, Never>) {
        self.cont = cont
    }

    func finish(_ text: String) {
        lock.lock()
        if done {
            lock.unlock()
            return
        }
        done = true
        lock.unlock()
        cont.resume(returning: text)
    }
}
