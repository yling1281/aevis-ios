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

    /// 是不是「没写角色名」的占位名（与后端 `_ac_call_placeholder` 同口径）。
    static func isPlaceholderName(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["", "ai", "aevis", "助手", "ai助手", "角色", "小助手"].contains(s)
    }

    private static func firstNonEmpty(_ values: [Any?]) -> String {
        for v in values {
            if let s = v as? String {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
            }
        }
        return ""
    }

    /// 用本机角色库把来电身份补全成完整角色（正文 / 关系 / 头像 / 昵称）。
    ///
    /// 2026-12-30：后端来电 payload 只带 persona_id、昵称、头像，不带人设正文，
    /// 旧代码把 `persona` 写死成空串 → 电话里模型拿不到角色设定、只走默认人格；
    /// 昵称是占位名时也没用本机角色名。现在按 id 查 `PersonaStore`，查不到再按唯一同名匹配。
    static func resolveIncomingPersona(personaID: String, name: String, avatar: String) -> Persona {
        let wantName = isPlaceholderName(name) ? "" : name.trimmingCharacters(in: .whitespacesAndNewlines)
        let wantID = personaID.trimmingCharacters(in: .whitespacesAndNewlines)
        var local: Persona?
        if !wantID.isEmpty { local = PersonaStore.get(id: wantID) }
        if local == nil, !wantName.isEmpty {
            // 两端 id 体系可能不一样（本机 local-xxxx / 云端 PSxxxx）：只认唯一的同名角色，重名不猜。
            let hits = PersonaStore.all().filter {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == wantName
            }
            if hits.count == 1 { local = hits[0] }
        }
        if var p = local {
            let localName = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if isPlaceholderName(localName) {
                p.name = wantName.isEmpty ? "Aevis" : wantName
            }
            if p.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { p.id = wantID }
            if p.avatar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { p.avatar = avatar }
            return p
        }
        return Persona(id: wantID, name: wantName.isEmpty ? "Aevis" : wantName,
                       avatar: avatar, persona: "")
    }

    func reportIncoming(name: String, handle: String, uuid: UUID,
                        personaID: String = "", avatar: String = "") {
        // 先补全角色（本机能找到就用本机昵称/头像/正文），CallKit 和 App 内通话页都用同一个名字。
        let resolved = Self.resolveIncomingPersona(personaID: personaID, name: name, avatar: avatar)
        let displayName = resolved.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = displayName.isEmpty ? "Aevis" : displayName
        let finalHandle = handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? finalName : handle
        meta[uuid] = (finalName, finalHandle)
        activeCallUUID = uuid
        callerName = finalName
        incomingPersona = resolved

        let update = CXCallUpdate()
        update.localizedCallerName = finalName
        update.remoteHandle = CXHandle(type: .generic, value: finalHandle)
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsDTMF = false
        update.supportsGrouping = false
        update.supportsUngrouping = false

        provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
            // 2026-12-30：旧代码 guard error != nil 写反了 —— 成功时反而去清状态，失败时什么都不做。
            // 正确：成功不做事；失败才记日志并清掉这次来电的状态（系统已经不会显示来电了）。
            if let error = error {
                NSLog("[VoIPCallCenter] reportNewIncomingCall failed: %@", error.localizedDescription)
                DispatchQueue.main.async {
                    if self?.activeCallUUID == uuid {
                        self?.activeCallUUID = nil
                        self?.callerName = ""
                    }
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
        // 空字符串不能挡住后面的候选字段（旧写法 `??` 遇到 "" 就停住）。
        let name = Self.firstNonEmpty([d["caller"], d["name"], d["caller_name"]])
        let handleRaw = Self.firstNonEmpty([d["handle"], d["number"]])
        let handle = handleRaw.isEmpty ? name : handleRaw
        let uuidStr = Self.firstNonEmpty([d["uuid"], d["call_id"]])
        let uuid = UUID(uuidString: uuidStr) ?? UUID()
        let pid = Self.firstNonEmpty([d["persona_id"], d["personaId"]])
        let avatar = Self.firstNonEmpty([d["avatar"], d["avatar_url"]])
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
