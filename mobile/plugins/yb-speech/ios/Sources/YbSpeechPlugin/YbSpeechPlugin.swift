import Foundation
import AVFoundation
import Speech
import Capacitor

/**
 * YbSpeech —— 只用系统自带的 Speech 框架，识别全部在设备上跑（requiresOnDeviceRecognition）。
 *
 * JS 契约：
 *   await YbSpeech.isAvailable()  -> { available, offline, authorized, reason }
 *   await YbSpeech.start({ lang: 'zh-CN', preferOffline: true }) -> { text }
 *   await YbSpeech.stop()         -> {}
 */
@objc(YbSpeechPlugin)
public class YbSpeechPlugin: CAPPlugin, CAPBridgedPlugin {

    public let identifier = "YbSpeechPlugin"
    public let jsName = "YbSpeech"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "isAvailable", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "start", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "stop", returnType: CAPPluginReturnPromise)
    ]

    /// 一次识别最多等多久（秒）。超时按「没听到」处理，返回空串。
    private let defaultTimeout: TimeInterval = 15

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var tapInstalled = false

    /// 正在等的 start()；nil 表示没在听
    private var pendingCall: CAPPluginCall?
    private var timeoutItem: DispatchWorkItem?
    private var latestText: String = ""

    // MARK: - isAvailable

    @objc func isAvailable(_ call: CAPPluginCall) {
        let lang = call.getString("lang") ?? "zh-CN"
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: lang)) else {
            let result: [String: Any] = [
                "available": false,
                "offline": false,
                "authorized": false,
                "reason": "locale_not_supported",
                "platform": "ios"
            ]
            call.resolve(result)
            return
        }

        var supportsOnDevice = false
        if #available(iOS 13.0, *) {
            supportsOnDevice = recognizer.supportsOnDeviceRecognition
        }

        let status = SFSpeechRecognizer.authorizationStatus()
        let micGranted = YbSpeechPlugin.microphoneGranted()
        let denied = (status == .denied || status == .restricted) || !micGranted

        // available 只表达「现在就能本地识别」：设备本身支持 on-device + 没被用户拒过
        let available = recognizer.isAvailable && supportsOnDevice && !denied

        var reason = "on_device_ready"
        if !supportsOnDevice {
            reason = "on_device_not_supported"
        } else if denied {
            reason = (status == .notDetermined || !micGranted) ? "permission_not_granted" : "permission_denied"
        } else if !recognizer.isAvailable {
            reason = "recognizer_unavailable"
        }

        let result: [String: Any] = [
            "available": available,
            "offline": supportsOnDevice,
            "authorized": status == .authorized && micGranted,
            "reason": reason,
            "locale": recognizer.locale.identifier,
            "platform": "ios"
        ]
        call.resolve(result)
    }

    // MARK: - start

    @objc func start(_ call: CAPPluginCall) {
        let lang = call.getString("lang") ?? "zh-CN"

        // 已经有一次识别在跑：先把它用空文本收掉，避免 Promise 悬挂
        if pendingCall != nil {
            finish(text: "", resolvePending: true)
        }

        pendingCall = call
        latestText = ""

        requestAuthorization { [weak self] granted in
            guard let self = self else { return }
            DispatchQueue.main.async {
                guard self.pendingCall === call else { return } // 期间被 stop() 了
                if granted {
                    self.beginRecognition(lang: lang, call: call)
                } else {
                    self.pendingCall = nil
                    call.reject("需要语音识别和麦克风权限", "PERMISSION_DENIED")
                }
            }
        }
    }

    private func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            guard status == .authorized else {
                completion(false)
                return
            }
            if #available(iOS 17.0, *) {
                AVAudioApplication.requestRecordPermission { granted in
                    completion(granted)
                }
            } else {
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    completion(granted)
                }
            }
        }
    }

    private static func microphoneGranted() -> Bool {
        if #available(iOS 17.0, *) {
            return AVAudioApplication.shared.recordPermission == .granted
        } else {
            return AVAudioSession.sharedInstance().recordPermission == .granted
        }
    }

    private func beginRecognition(lang: String, call: CAPPluginCall) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: lang)) else {
            fail(call, "这个系统没有 \(lang) 的识别器", "LOCALE_UNSUPPORTED")
            return
        }
        if #available(iOS 13.0, *), !recognizer.supportsOnDeviceRecognition {
            fail(call, "这台设备不支持本地识别（iOS 13 以下或未下载语言包）", "OFFLINE_UNAVAILABLE")
            return
        }

        cleanup()

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            fail(call, "音频会话启动失败：\(error.localizedDescription)", "AUDIO_SESSION")
            return
        }

        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        if #available(iOS 13.0, *) {
            // 关键：只走设备本地，不把音频传出去
            request.requiresOnDeviceRecognition = true
        }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            fail(call, "找不到可用的麦克风输入", "NO_AUDIO_INPUT")
            return
        }

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        tapInstalled = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            fail(call, "录音引擎启动失败：\(error.localizedDescription)", "ENGINE_START_FAILED")
            return
        }

        audioEngine = engine
        recognitionRequest = request

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self = self else { return }
            DispatchQueue.main.async {
                if let result = result {
                    self.latestText = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.finish(text: self.latestText, resolvePending: true)
                    }
                    return
                }
                if error != nil {
                    // 没识别到东西时 SFSpeechRecognizer 直接给 error，这里当成「没听到」
                    self.finish(text: self.latestText, resolvePending: true)
                }
            }
        }

        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.finish(text: self.latestText, resolvePending: true)
        }
        timeoutItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + defaultTimeout, execute: item)

        // 给网页一个「已经开录」的信号（插件方法仍然只在结束时 resolve）
        notifyListeners("started", data: ["onDevice": true])
    }

    // MARK: - stop

    @objc func stop(_ call: CAPPluginCall) {
        finish(text: "", resolvePending: true)
        call.resolve()
    }

    // MARK: - 收尾

    private func finish(text: String, resolvePending: Bool) {
        timeoutItem?.cancel()
        timeoutItem = nil

        let call = pendingCall
        pendingCall = nil

        cleanup()

        if resolvePending, let call = call {
            let payload: [String: Any] = ["text": text]
            call.resolve(payload)
            notifyListeners("ended", data: ["text": text])
        }
    }

    private func fail(_ call: CAPPluginCall, _ message: String, _ code: String) {
        if pendingCall === call {
            pendingCall = nil
        }
        timeoutItem?.cancel()
        timeoutItem = nil
        cleanup()
        call.reject(message, code)
    }

    private func cleanup() {
        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            if tapInstalled {
                engine.inputNode.removeTap(onBus: 0)
                tapInstalled = false
            }
        }
        audioEngine = nil

        recognitionRequest?.endAudio()
        recognitionRequest = nil

        recognitionTask?.cancel()
        recognitionTask = nil

        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            // 没激活过 / 已被别处改掉，忽略
        }
    }
}
