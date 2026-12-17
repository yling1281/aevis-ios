import Foundation
import Combine
import AVFoundation
import CallKit
import PushKit
import UIKit

extension Notification.Name {
    /// 用户在系统来电界面点了「接听」。App 收到后播放角色语音 / 打开聊天。
    static let aevisCallAnswered = Notification.Name("aevisCallAnswered")
    /// 通话结束（拒接 / 挂断 / 超时）。
    static let aevisCallEnded = Notification.Name("aevisCallEnded")
}

/// CallKit + PushKit（VoIP 推送）—— 系统级来电界面。
///
/// 服务端发 VoIP push（apns-topic = com.aevis.ios.voip，apns-push-type = voip）
/// → 系统唤醒进程（被杀死/锁屏也能起）→ PushKit 回调
/// → **立刻** reportNewIncomingCall（iOS 13+ 硬性要求：不报会被系统杀进程、后续推送被丢弃）
/// → 系统原生来电界面（接听 / 拒绝）→ 接听后激活音频会话。
///
/// 注意：CallKit 只负责「来电界面 + 通话状态」。真正的语音内容要靠 App 自己的音频
/// （接听后播放服务端下发的语音消息 / 实时流）。
final class VoIPCallCenter: NSObject, ObservableObject {

    static let shared = VoIPCallCenter()

    @Published private(set) var callerName: String = ""
    @Published private(set) var activeCallUUID: UUID?

    private let registry = PKPushRegistry(queue: .main)
    private let provider: CXProvider
    private let callController = CXCallController()
    private var meta: [UUID: (name: String, handle: String)] = [:]

    /// 来电 payload 里的角色（接听后 `CallSession` 用它显示头像 / 名字）。
    @Published private(set) var incomingPersona: Persona = Persona(id: "", name: "Aevis", avatar: "", persona: "")

    private override init() {
        let cfg = CXProviderConfiguration(localizedName: "Aevis")
        cfg.supportsVideo = false
        cfg.maximumCallGroups = 1
        cfg.maximumCallsPerCallGroup = 1
        cfg.supportedHandleTypes = [.generic, .phoneNumber]
        if let icon = UIImage(named: "AppIcon")?.pngData() {
            cfg.iconTemplateImageData = icon
        }
        provider = CXProvider(configuration: cfg)
        super.init()
        provider.setDelegate(self, queue: .main)
    }

    /// 在 `application(_:didFinishLaunchingWithOptions:)` 里调用。
    func start() {
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
    }

    // MARK: - 来电

    func reportIncoming(name: String, handle: String, uuid: UUID,
                        personaID: String = "", avatar: String = "") {
        meta[uuid] = (name, handle)
        activeCallUUID = uuid
        callerName = name
        incomingPersona = Persona(id: personaID, name: name, avatar: avatar, persona: "")

        let update = CXCallUpdate()
        update.localizedCallerName = name
        update.remoteHandle = CXHandle(type: .generic, value: handle)
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsDTMF = false
        update.supportsGrouping = false
        update.supportsUngrouping = false

        provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
            guard error != nil else { return }
            DispatchQueue.main.async {
                if self?.activeCallUUID == uuid {
                    self?.activeCallUUID = nil
                    self?.callerName = ""
                }
            }
        }
    }

    /// 调试用：不走推送，直接弹系统来电界面（可在设置页 / 测试入口调用）。
    func simulateCall(name: String = "Aevis", handle: String = "Aevis") {
        reportIncoming(name: name, handle: handle, uuid: UUID())
    }

    // MARK: - token 上报

    private func uploadToken(_ token: String, kind: String) {
        guard !token.isEmpty else { return }
        let body: [String: Any] = ["token": token, "kind": kind]
        Task {
            _ = try? await APIClient.request("/v1/push/register", method: "POST",
                                             body: body, token: Session.shared.token)
        }
    }

    /// APNs（普通远程通知）device token 上报。
    func registerAPNsToken(_ token: String) {
        uploadToken(token, kind: "apns")
    }
}

// MARK: - PushKit

extension VoIPCallCenter: PKPushRegistryDelegate {

    func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
        let hex = credentials.token.map { String(format: "%02x", $0) }.joined()
        uploadToken(hex, kind: "voip")
    }

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        // token 失效：下次启动 `start()` 会重新注册；这里也顺手重注册一次
        registry.desiredPushTypes = [.voIP]
    }

    func pushRegistry(_ registry: PKPushRegistry,
                      didReceiveIncomingPushWith payload: PKPushPayload,
                      for type: PKPushType,
                      completion: @escaping () -> Void) {
        let d = payload.dictionaryPayload
        let name = (d["caller"] as? String)
            ?? (d["name"] as? String)
            ?? (d["caller_name"] as? String)
            ?? "Aevis"
        let handle = (d["handle"] as? String)
            ?? (d["number"] as? String)
            ?? name
        let uuidStr = (d["uuid"] as? String) ?? (d["call_id"] as? String) ?? ""
        let uuid = UUID(uuidString: uuidStr) ?? UUID()
        let pid = (d["persona_id"] as? String) ?? (d["personaId"] as? String) ?? ""
        let avatar = (d["avatar"] as? String) ?? (d["avatar_url"] as? String) ?? ""
        reportIncoming(name: name, handle: handle, uuid: uuid, personaID: pid, avatar: avatar)
        completion()
    }
}

// MARK: - 通话状态（给 CallSession 用）

extension VoIPCallCenter {
    /// CallSession 接通/挂断时调：把系统侧的通话状态同步掉。
    func markConnected(name: String) {
        // 来电（已经在 CallKit 里）由 CXAnswerCallAction 接管；拨出时没有 CallKit 通话，这里不用建
    }

    func markEnded() {
        guard let uuid = activeCallUUID else { return }
        activeCallUUID = nil
        callerName = ""
        let action = CXEndCallAction(call: uuid)
        callController.request(CXTransaction(action: action), completion: { _ in })
    }
}

// MARK: - CallKit

extension VoIPCallCenter: CXProviderDelegate {

    func providerDidReset(_ provider: CXProvider) {
        activeCallUUID = nil
        callerName = ""
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        // 接听：满足 CallKit 的音频要求，用通话模式
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .voiceChat,
                                 options: [.allowBluetooth, .defaultToSpeaker])
        try? session.setActive(true)
        NotificationCenter.default.post(name: .aevisCallAnswered, object: nil,
                                        userInfo: ["uuid": action.callUUID.uuidString])
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let uuid = action.callUUID
        meta[uuid] = nil
        if activeCallUUID == uuid {
            activeCallUUID = nil
            callerName = ""
        }
        NotificationCenter.default.post(name: .aevisCallEnded, object: nil,
                                        userInfo: ["uuid": uuid.uuidString])
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        try? audioSession.setActive(true)
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        // 通话结束后系统会反激活音频会话
    }
}
