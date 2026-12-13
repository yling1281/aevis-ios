import Foundation
import Security

/// 会话（2026-11-17，134；133 增强）：token 存 Keychain，邮箱/uid 存 UserDefaults。
///
/// 冷启动自动校验 token（`/v1/me`）：失效（401/403）就清掉登录态回到登录页，
/// 网络失败等其它错误一律保留登录态（离线可用）。登录后统一走 `applyLogin`
/// 顺带把云端聊天记录静默恢复到本机。
final class Session: ObservableObject {
    static let shared = Session()

    @Published private(set) var token: String?
    @Published private(set) var email: String = UserDefaults.standard.string(forKey: "email") ?? ""
    /// 冷启动校验中：UI 可据此显示占位，避免"假登录"闪烁。
    @Published private(set) var validating = false
    /// 当前登录用户的头像（相对路径或绝对 URL，空 = 没设）。ChatView「我」的气泡用它。
    /// 来源：`/v1/me` 的 avatar（登录/冷启动校验时顺手取）。
    @Published private(set) var avatar: String = ""

    /// 被服务端踢回登录页的**原因码**（4113 注销 / 4114 封禁 / 4115 冻结）。
    /// nil = 正常退出或普通掉签（401/4401），登录页不显示任何横幅。
    /// 2026-12-09：用户报「账号被封却只看到登录已过期」，原因就是这里没有保存真实原因。
    @Published private(set) var signOutCode: Int?

    /// 登录页顶部要显示的一句话（来自 `APIError.userFacingMessage`，全工程唯一真源）。
    /// nil = 不显示。注意它**只在登录页**出现，主界面不会再有「登录已过期」的糊弄文案。
    var signOutReason: String? {
        signOutCode.map { APIError.userFacingMessage(code: $0) }
    }

    private let service = "com.aevis.app"
    private let account = "token"
    /// 账号状态通知的订阅句柄（单例常驻，不需要移除；留字段只为可读性 / 将来可取消）。
    private var accountStatusObserver: NSObjectProtocol?

    private init() {
        token = Keychain.read(service: service, account: account)
        // 2026-12-13：老数据（全局 convs.json / 网易云 cookie）只属于「升级时登录的那个账号」，
        // 先把这个 email 记下来，迁移时才有据可查 —— 不然 B 登录会把 A 的聊天搬过去。
        AccountScope.rememberLegacyOwner(UserDefaults.standard.string(forKey: "email") ?? "")
        // 2026-12-12：头像改纯本地后，`avatar` 只在内存里重启就没了 —— 冷启动先把
        // 本机存过的那张接回来（文件是真源，UserDefaults 只记 `local://<id>`）。
        if let saved = UserDefaults.standard.string(forKey: localAvatarKey),
           LocalAvatarStore.isLocal(saved),
           LocalAvatarStore.localImage(saved) != nil {
            avatar = saved
        }
        // 封禁 / 冻结 / 注销：任何接口命中这三个码都会由 `APIClient` 广播到这里，
        // 统一清登录态并记下原因 —— 用户被送回登录页，看到的是真实原因。
        // 主队列投递：`signOut` 会改 @Published，必须回主线程。
        accountStatusObserver = NotificationCenter.default.addObserver(
            forName: .aevisAccountStatusBlocked, object: nil, queue: .main
        ) { [weak self] note in
            guard let code = (note.userInfo?["code"] as? Int) else { return }
            self?.signOut(reasonCode: code)
        }
        // 冷启动自动校验一次；不用改 AevisApp.swift（仅为读 token 决定根视图）。
        Task { await validateOnLaunch() }
    }

    // MARK: - 保留的旧接口（兼容其它文件调用）

    func save(token: String, email: String) {
        Keychain.write(service: service, account: account, value: token)
        UserDefaults.standard.set(email, forKey: "email")
        let previous = self.email
        self.token = token
        self.email = email
        let accountChanged = previous.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            != email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // 只有**换账号**才清掉上一个人的头像；同一账号重登不清 ——
        // 否则断网时 `refreshAvatar` 拉不回来，头像会退回占位。
        if accountChanged { self.avatar = "" }
        restoreLocalAvatar()
        // 2026-12-13：账号落盘之后广播一次 —— 本机数据是按账号分的（`AccountScope`），
        // 聊天记录 / 人设 / 网易云登录态都要当场换成新账号的那份，
        // 不然 B 登录后列表里还挂着 A 的会话。同一账号重登也广播（此时各 Store 会
        // 发现「scope 没变」而只落盘不重载，见 `MusicStore.reloadForAccountScope`），
        // 但**不清**网易云 cookie 罐，免得用户每次重登都要重扫码。
        AccountScope.notifyChanged(purgeNeteaseCookies: accountChanged)
    }

    /// 本机头像的持久化键：按账号隔离（换账号不串图）。
    private var localAvatarKey: String {
        let who = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "aevisLocalAvatar." + (who.isEmpty ? "anon" : who)
    }

    /// 把本机存过的头像接回 `Session.avatar`（冷启动 / 换账号登录后各调一次）。
    /// 文件已经被清掉（重装 / 手动清）就什么都不做，避免留一个指向空文件的串。
    func restoreLocalAvatar() {
        guard let saved = UserDefaults.standard.string(forKey: localAvatarKey),
              LocalAvatarStore.isLocal(saved),
              LocalAvatarStore.localImage(saved) != nil else { return }
        if avatar != saved { avatar = saved }
    }

    /// 退出登录。`reasonCode` 非空（4113/4114/4115）时，登录页顶部会显示对应原因；
    /// 普通退出 / 401 掉签传 nil，横幅不出现。
    func signOut(reasonCode: Int? = nil) {
        Keychain.delete(service: service, account: account)
        self.token = nil
        self.avatar = ""
        self.signOutCode = reasonCode
        // 2026-12-13：token 一没，`AccountScope.key` 立刻回到 `anon`，
        // 这里广播一次让内存里的聊天列表 / 播放器 / 网易云登录态都换成「未登录」那份，
        // 不给下一个登录的人留下上一个人的内容。
        AccountScope.notifyChanged()
    }

    /// 登录页横幅的关闭按钮：清掉原因，不让它一直挂在那儿。
    func clearSignOutReason() {
        if signOutCode != nil { signOutCode = nil }
    }

    /// 视图层拿到错误时调一次：只有账号状态码（4113/4114/4115）才登出并带回原因。
    /// 返回 true 表示已登出（调用方通常会随根视图切到登录页而消失）。
    @MainActor
    @discardableResult
    func signOutIfAccountStatusBlocked(_ error: Error) -> Bool {
        guard let api = error as? APIError, case let .http(code, _) = api,
              APIError.isAccountStatusCode(code) else { return false }
        signOut(reasonCode: code)
        return true
    }

    // MARK: - 新增

    /// 从 `/v1/me` 的返回里取头像（`avatar` 相对路径或绝对 URL）。尽力而为，不抛错。
    ///
    /// 2026-12-12：头像改纯本地后，`local://` 是用户在本机选的、服务端根本不知道，
    /// 所以**绝不**能被 `/v1/me` 里的旧服务端路径盖掉（否则刷新一次头像就"变回去/变空"）。
    /// 老用户手里还是服务端路径的，照旧跟着服务端走（迁移期兼容）。
    private func syncAvatar(from json: [String: Any]) {
        guard !LocalAvatarStore.isLocal(avatar) else { return }
        // request() 已把 data 信封的键补到顶层，也兼容 data 里嵌套的情况
        let d = (json["data"] as? [String: Any]) ?? json
        let a = (d["avatar"] as? String) ?? (json["avatar"] as? String) ?? ""
        if a != avatar { Task { @MainActor in self.avatar = a } }
    }

    /// 换头像成功后同步到全局（首页问候区/聊天「我」的头像都读 `Session.avatar`）。
    /// `avatar` 是 `private(set)`，外部只能通过这个方法改。
    ///
    /// 2026-12-12：本地头像（`local://`）顺手记到 UserDefaults，下次启动才接得回来；
    /// 老的服务端路径不记（服务端自己会给）。
    func applyAvatar(_ path: String) {
        guard avatar != path else { return }
        if LocalAvatarStore.isLocal(path) {
            UserDefaults.standard.set(path, forKey: localAvatarKey)
        }
        Task { @MainActor in self.avatar = path }
    }

    /// 冷启动校验：本地有 token 才校验。只有明确的 401/403 才登出；
    /// 其它错误（断网、超时、解析失败、5xx）保留登录态，保证离线可用。
    ///
    /// 额外：若当前选中线路失败（尤其自签「直连」SSL 失败），自动探测并切到下一条
    /// 可用线路，然后重试一次 —— 避免用户存过 `direct` 后全盘卡死。
    func validateOnLaunch() async {
        guard let token, !token.isEmpty else { return }
        await MainActor.run { self.validating = true }
        defer { Task { @MainActor in self.validating = false } }

        // 先做一次线路自愈（direct 失败自动切走）。这里只在 ping 不通时切换，
        // 不阻塞太久：probe 是 2s 超时、只探当前一条。
        await healActiveLineIfNeeded()

        do {
            let json = try await APIClient.me(token: token)
            syncAvatar(from: json)
            NSLog("[Session] cold-start token valid")
            // 2.8：冷启动预热硬缓存。detached + .utility，不占登录/首帧的 UI 时序；
            // 用户即使一个页面都不点，广场 / 商品 / 会员 / 额度 / 线路配置也已经落盘。
            if !email.isEmpty {
                let preloadToken = token
                let preloadEmail = email
                Task.detached(priority: .utility) {
                    await APIClient.preloadHardCache(token: preloadToken, email: preloadEmail)
                }
            }
        } catch {
            // 401/403 掉签、4401 过期、4113/4114/4115 账号状态 → 清登录态；
            // 只有账号状态类带回原因（封禁 / 冻结 / 注销），登录页据此显示真实文案。
            if let apiErr = error as? APIError, case let .http(code, _) = apiErr,
               APIError.isReloginCode(code) {
                NSLog("[Session] auth failed (\(code)), signOut")
                let reasonCode = APIError.isAccountStatusCode(code) ? code : nil
                await MainActor.run { self.signOut(reasonCode: reasonCode) }
            } else {
                // 网络失败 / 5xx / 解码失败：不当作掉签，保留本地登录态
                NSLog("[Session] me failed, keep login: \(error.localizedDescription)")
            }
        }
    }

    /// `/v1/me` 里 uid 的兼容解析（NSNumber / String / data 信封都能吃）。
    /// 新登录必须先拿到非空 uid 才算账号有效；只有 token 字符串不算。
    private static func meUID(_ json: [String: Any]) -> String {
        let data = (json["data"] as? [String: Any]) ?? json
        if let n = data["uid"] as? NSNumber { return n.stringValue }
        if let s = data["uid"] as? String { return s }
        if let n = json["uid"] as? NSNumber { return n.stringValue }
        if let s = json["uid"] as? String { return s }
        return ""
    }

    /// `/v1/me` 里的邮箱（可能是占位 `@aevis.wx`，那不算真实邮箱）。
    private static func meEmail(_ json: [String: Any]) -> String {
        let data = (json["data"] as? [String: Any]) ?? json
        return ((data["email"] as? String) ?? (json["email"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 微信轮询后判定是否需要先绑邮箱。
    /// 返回 nil = token 无效（别落登录态）；true = 要 push 绑定页；false = 正常登录。
    /// 判据：token 有效（uid 非空）且 `/v1/me` 里邮箱为空或仍是微信占位邮箱。
    func weChatNeedsEmailBind(token: String) async -> Bool? {
        guard !token.isEmpty else { return nil }
        do {
            let json = try await APIClient.me(token: token)
            guard !Self.meUID(json).isEmpty, Self.meUID(json) != "0" else { return nil }
            let mail = Self.meEmail(json)
            return mail.isEmpty || mail.hasSuffix("@aevis.wx")
        } catch {
            NSLog("[Session] 微信 token 校验失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 只验 token 有效性、不写登录态。供「拿到 token 但还没绑邮箱」的中间态使用：
    /// 第三方回跳带 token + need_email=1 时，先验一次，无效就别给用户一个注定失败的绑定页。
    func validateToken(_ token: String) async -> Bool {
        guard !token.isEmpty else { return false }
        do {
            let json = try await APIClient.me(token: token)
            let uid = Self.meUID(json)
            guard !uid.isEmpty, uid != "0" else { return false }
            return true
        } catch {
            NSLog("[Session] validateToken 失败：\(error.localizedDescription)")
            return false
        }
    }

    /// 登录成功统一入口：**先验 token 再落登录态**。
    ///
    /// 2026-12-10 用户反馈「QQ 授权进不到真正账户」根因就是旧实现先 `save()` 再 `me()`，
    /// 且注释写明「失败不影响登录」—— 无效 token 也会被写进 Keychain 并放行主界面。
    /// 现在顺序反过来：`/v1/me` 成功且 uid 非空 → 才 save → 同步头像 → 预热缓存；
    /// 失败则清掉本次残留登录态（不踢已登录的其它账号），返回 false 让调用方给用户明确提示。
    /// 所有登录方式（验证码 / 密码 / 注册 / 微信 / QQ / 扫码）都应改调它。
    ///
    /// 2026-12-10 第二轮（用户报「登录抽风 / 账号莫名登出 / 账号会炸掉」）改两处：
    /// 1. `uid` 非空 → 回跳 URL 里服务端已经认定这个 token 属于该账号
    ///    （`aevis://login?src=wx&token=…&uid=…`），**不再多打一次 `/v1/me`**。
    ///    旧实现每登录一次多一个网络往返，网络抖一下就走进 catch 把自己登出。
    /// 2. `catch` 必须**分类**：只有 401/403/4401/4113/4114/4115 这类「凭证或账号确定无效」
    ///    才 `signOut`；超时 / URLError / 5xx / 解码失败一律 **不登出**，只记日志并返回 false。
    ///    旧实现一把梭 `signOut()` → 删 Keychain 里的 token → App 把自己登出 → 用户重登 →
    ///    服务端同一分钟内堆出 8 个 auth_session（101 主库实测：账号 28 在 06:39–06:40 连开 8 个）。
    @MainActor
    @discardableResult
    func applyLogin(token: String, email: String, uid: String = "") async -> Bool {
        NSLog("[QQLogin] Session.applyLogin 入口 tokenLen=\(token.count) email=\(email.isEmpty ? "<空>" : email) uid=\(uid.isEmpty ? "<空>" : uid)")
        guard !token.isEmpty else { return false }
        let callbackUID = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        if !callbackUID.isEmpty && callbackUID != "0" {
            // 快路径：服务端下发的回跳已带 uid，等于「token 已由服务端确认归属」。
            // 直接落盘，不打 /v1/me —— 少一次往返，也就少一次「网络抖 → 误登出」的机会。
            save(token: token, email: email)
            if signOutCode != nil { signOutCode = nil }
            NSLog("[QQLogin] Session.applyLogin 回跳自带 uid=\(callbackUID)，跳过 /v1/me 直接落盘")
            // 头像不在登录关键路径上：完成后台 best-effort 补拉（refreshAvatar 自己吞错、不阻塞）。
            Task { await self.refreshAvatar() }
        } else {
            // 旧路径（没带 uid 的入口：验证码 / 密码 / 注册 / 重置密码 / QQ code 换 token…）
            do {
                let json = try await APIClient.me(token: token)
                let meUID = Self.meUID(json)
                guard !meUID.isEmpty, meUID != "0" else {
                    // HTTP 200 但拿不到 uid：账号确实无效（不是网络问题），清掉本次残留态。
                    NSLog("[QQLogin] Session.applyLogin /v1/me 没有 uid，判定账号无效")
                    if self.token == nil || self.token == token {
                        signOut(reasonCode: signOutCode)
                    }
                    return false
                }
                // 验证通过才落盘：这一步之前本地登录态绝不能被新 token 污染。
                save(token: token, email: email)
                if signOutCode != nil { signOutCode = nil }
                syncAvatar(from: json)
                NSLog("[QQLogin] Session.applyLogin token 验证通过，登录态已落盘")
            } catch {
                // 关键：只有「确定无效」才登出。网络类错误绝不能删本地 token。
                if Self.isDefinitelyInvalid(error) {
                    NSLog("[QQLogin] Session.applyLogin token 确定无效，清登录态：\(error.localizedDescription)")
                    // 只清本次这条 token 对应的残留态；已登录的其它账号不受影响。
                    if self.token == nil || self.token == token {
                        signOut(reasonCode: signOutCode)
                    }
                } else {
                    NSLog("[QQLogin] Session.applyLogin 校验未完成（网络/解码类，保留登录态）：\(error.localizedDescription)")
                }
                return false
            }
        }
        // 2.71：聊天记录不再从云端回灌，登录后不做任何备份探测。
        // 云端只保留 push（发消息 / 删会话后覆盖写），本地记录就是唯一真相。
        // 2.8：登录成功后空闲预热所有硬缓存；失败各自吞掉，不影响登录结果。
        Task.detached(priority: .utility) {
            await APIClient.preloadHardCache(token: token, email: email)
        }
        NSLog("[QQLogin] Session.applyLogin 结束")
        return true
    }

    /// 「凭证 / 账号**确定**无效」的判据（决定了要不要清本地登录态）。
    ///
    /// 只有 HTTP 侧的 401 / 403 / 4401（token 无效、过期、被 revoke）与账号状态码
    /// 4113 / 4114 / 4115（注销 / 封禁 / 冻结）才算 —— 与冷启动 `validateOnLaunch` 同一套
    /// （`APIError.isReloginCode`）。
    /// 超时、`URLError`、5xx、`APIError.decode`、`.offline` 一律**不算**：这些是「没验成」，
    /// 不是「无效」，按它们登出就是本 bug 的根因。
    private static func isDefinitelyInvalid(_ error: Error) -> Bool {
        guard let apiErr = error as? APIError, case let .http(code, _) = apiErr else { return false }
        return APIError.isReloginCode(code)
    }

    /// 手动刷新头像（头像设置页/登录后补拉）。供 ChatView 在没有头像时兜底调用。
    func refreshAvatar() async {
        guard let token, !token.isEmpty else { return }
        if let json = try? await APIClient.me(token: token) { syncAvatar(from: json) }
    }

    // MARK: - 线路自愈（解决「存过 direct 就全盘 SSL 失败」）

    /// 探测当前线路：不通就按顺序切到下一条可用线（跳过 certFailed/超时/空地址）。
    /// 只用 APIClient 现有 `probe`/`setActiveLine`/`lines`，不新增 APIClient 依赖。
    /// 返回是否发生了切换。probe 单条 2s×3，为免登录卡顿这里**只探当前一条**，
    /// 不通再逐条探下一条（最多 3 条）。
    @discardableResult
    func healActiveLineIfNeeded(force: Bool = false) async -> Bool {
        let current = APIClient.activeLine
        // 非强制（冷启动）时：只对「自签直连」做探测 —— 普通 HTTPS 线路几乎不会坏，
        // 每次登录都探 6s 会明显拖慢启动。direct 才是已知会 SSL 失败的那条。
        if !force && !current.pinning {
            return false
        }
        if case .ok(_) = await APIClient.probe(current) {
            APIClient.clearLineFailed(current.id)   // 探测通过：解除降权
            return false                             // 当前线可用，不动
        }
        // 当前线不可用（direct 自签 SSL 失败 / 超时 / 空）：记失败降权，按回落顺序找下一条能用的
        APIClient.markLineFailed(current.id)
        for line in APIClient.lines where line.id != current.id && !line.base.isEmpty {
            if case .ok(_) = await APIClient.probe(line) {
                APIClient.setActiveLine(line.id)
                APIClient.lastSwitchNote = "当前线路不可用，已切到 \(line.name)"
                NSLog("[Session] healed line: \(current.name) -> \(line.name)")
                return true
            }
        }
        NSLog("[Session] all lines down, keep \(current.name)")
        return false
    }
}

enum Keychain {
    static func write(service: String, account: String, value: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        // AfterFirstUnlock：设备重启解锁一次后即可读，后台也能拿到 token。
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func read(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
