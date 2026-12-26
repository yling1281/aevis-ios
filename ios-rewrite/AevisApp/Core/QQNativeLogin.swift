import Foundation
#if canImport(TencentOpenAPI)
import TencentOpenAPI

/// QQ 原生 SDK 登录（2026-12-26）。
/// 流程：TencentOAuth(appId: 1906403793).authorize → QQ 回调 aevis 的 URL scheme
/// `tencent1906403793://...` → 取 accessToken + openId → POST /v1/auth/qq/exchange（原生分支）。
@MainActor
final class QQNativeLogin: NSObject, ObservableObject, TencentSessionDelegate {
    static let appId = "1906403793"
    static let shared = QQNativeLogin()

    @Published var busy = false
    @Published var error = ""
    @Published var needBind: [String: Any]? = nil

    private var oauth: TencentOAuth?
    private var completion: ((APIClient.LoginResult?) -> Void)?
    private var bindToken: String? = nil
    private var bindDone: ((Bool, String) -> Void)? = nil

    func start(completion: @escaping (APIClient.LoginResult?) -> Void) {
        guard !busy else { return }
        self.bindToken = nil
        self.bindDone = nil
        self.completion = completion
        self.error = ""
        self.needBind = nil
        busy = true
        guard let appIdURL = URL(string: "tencent\(Self.appId)://") else { error = "QQ 未配置"; busy = false; completion(nil); return }
        let o = TencentOAuth(appId: Self.appId, andRedirectURI: appIdURL, andDelegate: self)
        oauth = o
        o?.authorize()
    }

    /// 已登录态绑定 QQ：授权后调 /v1/auth/qq/bind-session。
    func startBind(token: String, completion: @escaping (Bool, String) -> Void) {
        guard !busy else { return }
        self.bindToken = token
        self.bindDone = completion
        self.completion = nil
        self.error = ""
        busy = true
        guard let appIdURL = URL(string: "tencent\(Self.appId)://") else { error = "QQ 未配置"; busy = false; completion(false, "QQ 未配置"); return }
        let o = TencentOAuth(appId: Self.appId, andRedirectURI: appIdURL, andDelegate: self)
        oauth = o
        o?.authorize()
    }

    /// 在 AppDelegate / onOpenURL 里调，把回调交给 SDK。
    func handle(_ url: URL) -> Bool {
        guard let o = oauth else { return false }
        return TencentOAuth.handleOpen(url, delegate: self)
    }

    // MARK: - TencentSessionDelegate
    func tencentDidLogin() {
        guard let o = oauth, let token = o.accessToken, let openId = o.openId, !token.isEmpty else {
            finish(nil, "QQ 授权失败")
            return
        }
        if let bt = bindToken, let done = bindDone {
            Task {
                do {
                    let r = try await APIClient.qqBindSession(accessToken: token, openId: openId, token: bt)
                    busy = false; bindToken = nil; bindDone = nil
                    done(true, r.nickname)
                } catch {
                    busy = false; bindToken = nil; bindDone = nil
                    self.error = error.localizedDescription
                    done(false, error.localizedDescription)
                }
            }
            return
        }
        Task {
            do {
                let r = try await APIClient.qqNativeExchange(accessToken: token, openId: openId)
                finish(r, nil)
            } catch {
                finish(nil, error.localizedDescription)
            }
        }
    }

    func tencentDidNotLogin(_ cancelled: Bool) {
        finish(nil, cancelled ? "已取消 QQ 登录" : "QQ 登录失败")
    }

    func tencentDidNotNetWork() {
        finish(nil, "网络异常，QQ 登录失败")
    }

    private func finish(_ r: APIClient.LoginResult?, _ err: String?) {
        busy = false
        if let err { error = err }
        completion?(r)
        completion = nil
    }
}
#else
@MainActor
final class QQNativeLogin: NSObject, ObservableObject {
    static let shared = QQNativeLogin()
    @Published var busy = false
    @Published var error = "QQ 原生 SDK 未接入"
    func start(completion: @escaping (APIClient.LoginResult?) -> Void) { completion(nil) }
    func startBind(token: String, completion: @escaping (Bool, String) -> Void) { completion(false, "QQ 原生 SDK 未接入") }
    func handle(_ url: URL) -> Bool { false }
}
#endif
