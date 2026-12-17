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
            // 2026-12-17：授权后向 APNs 注册，拿 device token（PushCenter 之前只有本地通知）
            if granted {
                DispatchQueue.main.async {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            }
        }
    }

    /// 发一条本地通知。`personaID` 写进 userInfo，点击后能回到对应聊天。
    ///
    /// 2026-12-13 起多一个 `route`：云端可以不下发角色、只给一个路由 key
    /// （`push.chat` / `mail.recharge` / `activity.home` …），点击后由 `DeepLinkRouter`
    /// 按 `/v1/app/routes` 那张表解析 —— 以后加一类通知跳转不用发版。
    func notify(title: String, body: String, personaID: String?, personaName: String?,
                badge: Int? = nil, route: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let badge { content.badge = NSNumber(value: max(0, badge)) }
        var info: [String: Any] = [:]
        if let personaID {
            info["persona_id"] = personaID
            info["persona_name"] = personaName ?? ""
        }
        if let route, !route.isEmpty { info["route"] = route }
        if !info.isEmpty { content.userInfo = info }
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
        // 2026-12-13：点击回调统一交给 `DeepLinkRouter`（通知 = 一种深链）。
        //
        // 为什么不再直接 `handleTap`：
        // 1. 冷启动点通知时主界面还没建好，就地改状态会「点了没反应」—— 路由器会先挂起，
        //    等 `MainTabView.onAppear` 再执行；
        // 2. 云端以后可能只给 `route`（`push.chat` / `activity.home`），不再写死角色 id，
        //    解析逻辑只有一处才不会两套口径。
        // 路由内部对 `persona_id` 的旧格式完全兼容：没 route / 没 page 时默认回 `chat`，
        // 有角色就进那个角色的聊天框，没有就回聊天列表。
        await MainActor.run {
            if info.isEmpty {
                PushCenter.shared.handleTap(personaID: pid, personaName: name)
            } else {
                DeepLinkRouter.shared.handleNotification(info)
            }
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
        // CallKit + PushKit：注册 VoIP 推送（系统来电界面）
        VoIPCallCenter.shared.start()
        // BGAppRefreshTask 必须在 didFinishLaunching 返回前注册。
        BackgroundRefresh.register()
        BackgroundRefresh.schedule()
        return true
    }

    // MARK: - 远程推送

    /// APNs device token：上报后端（/v1/push/register, kind=apns）。
    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        VoIPCallCenter.shared.registerAPNsToken(hex)
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // 模拟器 / 无网络 / 描述文件不带 aps-environment 时会走这里，打印方便排查
        print("[push] APNs 注册失败:", error.localizedDescription)
    }
}
