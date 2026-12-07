import Foundation
import UIKit
import UserNotifications

extension Notification.Name {
    /// 点击本地通知 → MainTabView / ChatListView 打开对应角色聊天。
    static let aevisOpenPersonaChat = Notification.Name("aevisOpenPersonaChat")
}

/// 系统通知（本地通知）统一入口。
///
/// 没有苹果开发者账号 → 不接 APNs；App 在前台/刚回前台时由 `ProactiveCenter`
/// 拉服务端消息后发本地通知。权限**不在冷启动弹**，只在用户第一次进设置页时请求。
@MainActor
final class PushCenter: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = PushCenter()

    /// 系统通知是否已授权（设置页可展示）。
    @Published private(set) var authorized = false
    /// 点通知后待打开的角色；MainTabView/ChatListView 消费后清空。
    @Published private(set) var pendingPersonaID: String?
    @Published private(set) var pendingPersonaName: String?
    /// 当前正在看的聊天页角色（ChatView onAppear/onDisappear 维护）。
    /// 用于 AI 回复通知规则：前台且正停在这个角色聊天页时不弹横幅。
    @Published private(set) var currentOpenPersonaID: String?

    private var installed = false
    private let askedKey = "aevisPushAsked"

    /// App 启动时尽早挂 delegate（冷启动点通知也能拿到回调）。
    func install() {
        guard !installed else { return }
        installed = true
        UNUserNotificationCenter.current().delegate = self
        refreshAuthorization()
    }

    func refreshAuthorization() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let ok = settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
                || settings.authorizationStatus == .ephemeral
            Task { @MainActor in self.authorized = ok }
        }
    }

    /// 惰性请求权限：第一次进设置页调用；用户拒绝过就不再骚扰（去系统设置里改）。
    func requestAuthorizationIfNeeded() {
        install()
        if UserDefaults.standard.bool(forKey: askedKey) {
            refreshAuthorization()
            return
        }
        UserDefaults.standard.set(true, forKey: askedKey)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            Task { @MainActor in self.authorized = granted }
        }
    }

    /// 发一条本地通知。`personaID` 写进 userInfo，点击后能回到对应聊天。
    func notify(title: String, body: String, personaID: String?, personaName: String?, badge: Int? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let badge { content.badge = NSNumber(value: max(0, badge)) }
        if let personaID {
            content.userInfo = ["persona_id": personaID, "persona_name": personaName ?? ""]
        }
        let req = UNNotificationRequest(
            identifier: "aevis-proactive-\(UUID().uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.5, repeats: false)
        )
        UNUserNotificationCenter.current().add(req)
    }

    /// 点击通知：记录目标角色并广播，由主界面切 tab / 打开 ChatView。
    func handleTap(personaID: String, personaName: String) {
        guard !personaID.isEmpty else { return }
        pendingPersonaID = personaID
        pendingPersonaName = personaName
        NotificationCenter.default.post(name: .aevisOpenPersonaChat, object: nil,
                                        userInfo: ["persona_id": personaID,
                                                   "persona_name": personaName])
    }

    func clearPending() {
        pendingPersonaID = nil
        pendingPersonaName = nil
    }

    func setChatVisible(_ personaID: String) {
        currentOpenPersonaID = personaID
    }

    func clearChatVisible(_ personaID: String) {
        if currentOpenPersonaID == personaID { currentOpenPersonaID = nil }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // App 在前台也显示横幅 + 声音 + 角标（否则用户看不到主动消息）。
        [.banner, .sound, .badge]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        let pid = (info["persona_id"] as? String) ?? ""
        let name = (info["persona_name"] as? String) ?? ""
        await MainActor.run {
            PushCenter.shared.handleTap(personaID: pid, personaName: name)
        }
    }
}

/// 只负责把通知 delegate 尽早装上。
@MainActor
final class AevisAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PushCenter.shared.install()
        // BGAppRefreshTask 必须在 didFinishLaunching 返回前注册。
        BackgroundRefresh.register()
        BackgroundRefresh.schedule()
        return true
    }
}
