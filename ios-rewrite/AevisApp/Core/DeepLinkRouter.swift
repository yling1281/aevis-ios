import Foundation
import SwiftUI
import UIKit

// MARK: - 统一深链（2026-12-13）
//
// 用户原话：「我们 APP 跳转就是做这个……从外部 H5 或者外部 APP 跳转回来进行一个授权登录，
// 然后那个网页版跳转到浏览器再跳回来……还有就是没有钱啦那个邮件里跳转到 APP 里面，
// 还有就是通知点击能进对应角色的聊天框。还有就是活动页跳转到 APP。
// 我们只是做好模板，到时候云端可以下发那些的。」
//
// 所以这里**不是**给每个业务写一条硬编码跳转，而是三层：
// 1. `DeepLinkPage` —— 客户端认得的**页面**只有 9 个，URL 只负责指出「去哪个页面、带什么参数」；
// 2. `DeepLinkRouter.routes` —— 云端 `GET /v1/app/routes` 下发的**路由表**（`mail.exhausted` →
//    `{page:"shop",params:{}}`）。以后加一条「邮件/短链/推送」跳转，只改服务端，不发版；
// 3. `pending` —— **App 在后台 / 冷启动、主界面还没建好、甚至还没登录时先挂起**，
//    等 `MainTabView` 真的出现在屏幕上（并且有 token）再执行一次。
//
// 第 3 条是这次的重点（用户原话：「点击的话它其实就要立马弹那个，它在后台就要弹出来，
// 而不是点进再点进前台再弹出来」）。以前的写法是「收到 URL 就地改状态」——
// 主界面还没建好时那些 @State 全都不存在，改了个寂寞，用户看到的就是「点了没反应」。
//
// 约定：
// - 只处理 `aevis://` scheme；`http(s)` 一律不接管（短链落地页自己会唤起 `aevis://…`）；
// - `aevis://pay` / `aevis://login` **不在这里执行**，仍由 `PayReturnCenter` /
//   `LoginReturnCenter` 走它们已有的「查单 / 换 token」链路（见 AevisApp.onOpenURL）；
// - 这里绝不另造导航栈：分发出去的目标由 `MainTabView.applyDeepLink` 落到既有 @State 上。

// MARK: - 页面

/// App 认得的页面。云端路由表里的 `page` 字段必须是这 9 个之一（大小写不敏感，允许别名）。
enum DeepLinkPage: String, CaseIterable {
    case shop
    case chat
    case activity
    case member
    case me
    case notice
    case web
    case pay
    case login

    /// 解析页面名。除了枚举本身，还认一批运营/后端常用的叫法 —— 模板要「云端可下发」，
    /// 就不能要求写后台的人先来读 Swift 枚举名。
    static func from(_ raw: String) -> DeepLinkPage? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        switch key {
        case "shop", "store", "mall", "recharge", "pay_shop":     return .shop
        case "chat", "chats", "message", "messages", "im":        return .chat
        case "activity", "activities", "promo", "campaign":       return .activity
        case "member", "vip", "membership", "sub":                return .member
        case "me", "mine", "profile", "settings", "account":      return .me
        case "notice", "notices", "announcement", "bulletin":     return .notice
        case "web", "browser", "h5", "safari":                    return .web
        case "pay", "payment", "order", "cashier":                return .pay
        case "login", "auth", "oauth", "signin":                  return .login
        default:                                                  return DeepLinkPage(rawValue: key)
        }
    }
}

// MARK: - 目标

/// 一条深链目标：去哪个页面 + 带什么参数（字符串化，模板化下发就够用）。
struct DeepLinkTarget: Equatable {
    var page: DeepLinkPage
    var params: [String: String] = [:]
    /// 命中的云端路由 key（`mail.exhausted` 这类），便于日志与埋点；URL 直连时为 nil。
    var rawRouteKey: String? = nil

    // MARK: 参数便捷读法（多个别名都认，后端不用为端上改名）

    private func value(_ names: [String]) -> String {
        for name in names {
            if let v = params[name], !v.isEmpty { return v }
        }
        // 再试一次大小写不敏感（云端可能写 personaId / personaID）
        for (k, v) in params where !v.isEmpty {
            if names.contains(where: { $0.lowercased() == k.lowercased() }) { return v }
        }
        return ""
    }

    /// 角色 id（`persona` / `persona_id` / `personaId` 都认）。
    var personaID: String { value(["persona", "persona_id", "personaId", "pid"]) }

    /// 角色名（可选，给聊天页标题用；没有就让 ChatListView 兜「角色」）。
    var personaName: String { value(["name", "persona_name", "personaName"]) }

    /// 商城初始 tab。`ShopView` 的索引：0 墨点（充值）/ 1 重置卡 / 2 按次 / 3 聊天额度。
    var shopTabIndex: Int {
        switch value(["tab", "section", "sub"]).lowercased() {
        case "recharge", "points", "point", "topup", "0":   return 0
        case "reset", "resetcard", "reset_card", "1":       return 1
        case "uses", "peruse", "per_use", "count", "2":     return 2
        case "quota", "token", "tokens", "3":               return 3
        default:                                            return 0
        }
    }

    /// 外部网页（只允许 http/https，别的一律不 open —— 防止云端被改成任意 scheme 拉别人 App）。
    var webURL: URL? {
        let raw = value(["url", "link", "h5"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let lowered = raw.lowercased()
        guard lowered.hasPrefix("http://") || lowered.hasPrefix("https://") else { return nil }
        return URL(string: raw)
    }
}

// MARK: - 路由中心

/// 深链路由的唯一入口。`App` 层只做三件事：`handle(url)` / `refresh()` / `uiReadyNow()`。
@MainActor
final class DeepLinkRouter: ObservableObject {
    static let shared = DeepLinkRouter()

    /// 一张待执行的票。`MainTabView` 观察 `ticket?.id` 来消费（消费即清空，视图重建不会重复执行）。
    struct Ticket: Identifiable, Equatable {
        let id: Int
        let target: DeepLinkTarget
    }

    /// 待执行的深链（nil = 没有）。给界面层观察用。
    @Published private(set) var ticket: Ticket?
    /// 挂起中的目标：主界面没就绪 / 没登录时先存这里，就绪后自动执行一次。
    @Published private(set) var pending: DeepLinkTarget?
    /// 云端路由表版本（`data.ver`），只用于日志 / 排查。
    @Published private(set) var routesVersion: String = ""

    /// 云端路由表：`key(lowercased)` → 目标。冷启动先读磁盘缓存，再异步刷新。
    private(set) var routes: [String: DeepLinkTarget] = [:]
    /// 表是否「至少拿到过一次」（内存或磁盘）。活动页开关要用它判断「云端有没有表态」。
    private(set) var routesLoaded = false

    private var seq = 0
    private var refreshing = false
    private var lastRefreshAt: Double = 0
    /// 主界面是否已经建好（`MainTabView.onAppear` 置 true，进程内只置一次）。
    private var uiReady = false

    /// 缓存存活期：路由表是低频配置，7 天足够；拉不到就继续用旧表，绝不清空。
    private static let cacheTTL: TimeInterval = 7 * 24 * 3600
    /// 两次刷新之间的最小间隔（回前台会反复触发，不能变成轮询）。
    private static let minRefreshGap: TimeInterval = 300

    private init() {
        // 冷启动第一帧就要能解析：邮件/推送里的深链可能在 `/v1/app/routes` 回来之前就到了。
        if let cached = APIClient.cachedJSON(.appRoutes) {
            applyRoutes(json: cached, persist: false)
            NSLog("[DeepLink] 读磁盘路由表 \(routes.count) 条 ver=\(routesVersion)")
        }
    }

    // MARK: - URL 解析

    /// 解析 `aevis://<page>?k=v`。认不出来的返回 nil（调用方继续走原有逻辑）。
    ///
    /// 支持的形态：
    /// - `aevis://shop?tab=recharge`        —— host 就是页面名；
    /// - `aevis://chat?persona=<id>`        —— 带参数；
    /// - `aevis://activity/rules`           —— 多一段 path → `params["sub"] = "rules"`；
    /// - `aevis:///activity`                —— host 为空时用 path 第一段兜底（302 常见）；
    /// - `aevis://route?key=mail.exhausted` —— 直接点名云端路由表里的 key；
    /// - `aevis://mail.exhausted`           —— host 本身就是一个路由 key（表里查得到才认）。
    static func parse(_ url: URL) -> DeepLinkTarget? {
        guard url.scheme?.lowercased() == "aevis" else { return nil }

        var params: [String: String] = [:]
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        for item in comps?.queryItems ?? [] {
            let v = item.value ?? ""
            if params[item.name] == nil || !v.isEmpty { params[item.name] = v }
        }

        var host = (url.host ?? "").lowercased()
        var sub = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if host.isEmpty {
            let parts = url.path.split(separator: "/").map(String.init)
            host = (parts.first ?? "").lowercased()
            sub = parts.dropFirst().joined(separator: "/")
        }
        guard !host.isEmpty else { return nil }

        // ① 显式点名路由 key
        if host == "r" || host == "route" || host == "go" {
            let key = (params["key"] ?? sub).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return nil }
            return shared.routeTarget(key) ?? target(fromRouteValue: key, key: key)
        }

        // ② 页面名
        if let page = DeepLinkPage.from(host) {
            var target = DeepLinkTarget(page: page, params: params)
            if !sub.isEmpty { target.params["sub"] = sub.lowercased() }
            return target
        }

        // ③ host 本身是云端路由 key（`aevis://mail.exhausted`）
        if let t = shared.routeTarget(host) { return t }
        return nil
    }

    /// 把云端路由表里的一条 value 变成目标。value 允许两种写法：
    /// - 对象：`{"page":"shop","params":{"tab":"recharge"}}`
    /// - 简写字符串：`"shop?tab=recharge"` / `"activity"`
    static func target(fromRouteValue value: Any?, key: String) -> DeepLinkTarget? {
        if let dict = value as? [String: Any] {
            let pageRaw = (dict["page"] as? String) ?? (dict["to"] as? String) ?? ""
            guard let page = DeepLinkPage.from(pageRaw) else { return nil }
            var params: [String: String] = [:]
            if let raw = dict["params"] as? [String: Any] {
                for (k, v) in raw {
                    let s = textValue(v)
                    if !s.isEmpty { params[k] = s }
                }
            }
            // 兼容把参数直接写在同层的写法（`{"page":"shop","tab":"recharge"}`）
            for (k, v) in dict where k != "page" && k != "params" && k != "to" {
                if params[k] == nil, let s = v as? String, !s.isEmpty { params[k] = s }
            }
            var target = DeepLinkTarget(page: page, params: params)
            target.rawRouteKey = key.isEmpty ? nil : key
            return target
        }
        if let shorthand = value as? String {
            let raw = shorthand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty, let url = URL(string: "aevis://" + raw) else { return nil }
            guard var target = parse(url) else { return nil }
            target.rawRouteKey = key.isEmpty ? nil : key
            return target
        }
        return nil
    }

    /// `Any` → 字符串（路由参数统一按字符串收，模板化下发足够）。
    static func textValue(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "1" : "0" }
            return n.stringValue
        }
        return ""
    }

    // MARK: - 云端路由表

    /// 拉 `GET /v1/app/routes`（免登录）。失败**保留**上一次的表，不清空。
    /// 内部节流 300 秒；`force` 只在「用户刚点了短链」这种场景用。
    func refresh(force: Bool = false) async {
        guard !refreshing else { return }
        let now = Date().timeIntervalSince1970
        if !force, routesLoaded, now - lastRefreshAt < Self.minRefreshGap { return }
        refreshing = true
        lastRefreshAt = now
        defer { refreshing = false }

        do {
            // token: nil —— 这个接口是公开的（邮件/短链落地时用户可能还没登录）
            let json = try await APIClient.request("/v1/app/routes", token: nil)
            applyRoutes(json: json, persist: true)
            NSLog("[DeepLink] 路由表已更新 \(routes.count) 条 ver=\(routesVersion)")
        } catch {
            NSLog("[DeepLink] 路由表拉取失败，沿用 \(routes.count) 条缓存：\(error.localizedDescription)")
        }
    }

    /// 解析并落地路由表。`data.routes` 之外的形态（直接给 routes）也认。
    private func applyRoutes(json: [String: Any], persist: Bool) {
        let d = (json["data"] as? [String: Any]) ?? json
        let ver = (d["ver"] as? String)
            ?? (d["version"] as? String)
            ?? (d["updatedAt"] as? String)
            ?? ""
        guard let raw = (d["routes"] as? [String: Any]) ?? (json["routes"] as? [String: Any]) else {
            return
        }
        var table: [String: DeepLinkTarget] = [:]
        for (key, value) in raw {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !k.isEmpty, let t = Self.target(fromRouteValue: value, key: k) else { continue }
            table[k] = t
        }
        routes = table
        routesLoaded = true
        routesVersion = ver
        if persist { persistRoutes() }
    }

    /// 落盘（走 `HardCache`：自带验签 + TTL + 原子写）。写失败只打日志，不影响本次运行。
    private func persistRoutes() {
        var table: [String: Any] = [:]
        for (k, t) in routes {
            table[k] = ["page": t.page.rawValue, "params": t.params]
        }
        HardCache.saveJSON(.appRoutes,
                           ["ver": routesVersion, "routes": table],
                           ttl: Self.cacheTTL)
    }

    /// 云端 key → 目标。`mail.exhausted.deep` 找不到时逐级退到父级（后端可以只登记大类的兜底）。
    func routeTarget(_ key: String) -> DeepLinkTarget? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !k.isEmpty else { return nil }
        if var t = routes[k] {
            t.rawRouteKey = k
            return t
        }
        var parts = k.split(separator: ".").map(String.init)
        while parts.count > 1 {
            parts.removeLast()
            let parent = parts.joined(separator: ".")
            if var t = routes[parent] {
                t.rawRouteKey = k
                return t
            }
        }
        return nil
    }

    /// 表里有没有这条 key（活动页开关要看它）。
    func hasRoute(_ key: String) -> Bool {
        routeTarget(key) != nil
    }

    /// 直接读某条路由的参数（活动页用它读 `activity.home` 的 `hide` 列表）。
    func params(forRoute key: String) -> [String: String] {
        routeTarget(key)?.params ?? [:]
    }

    /// 云端路由 key → 目标（给推送 / 短链用）。等价于 `shared.routeTarget` 的静态入口。
    static func resolveRouteKey(_ key: String) -> DeepLinkTarget? {
        shared.routeTarget(key)
    }

    // MARK: - 挂起 / 分发

    /// 现在能不能立刻执行：主界面已建好 + 门禁放行 + 已登录。
    /// 三条缺一条都只挂起 —— 未登录时打开 `aevis://chat` 只能是「登录完再进」，
    /// 不能把登录页顶掉、也不能静默丢掉。
    var isReady: Bool {
        uiReady && AppGate.shared.allowed && !(Session.shared.token ?? "").isEmpty
    }

    /// 收到一条目标。能执行就发一张票，不能就挂起（后到的覆盖先到的：用户最后点的才算数）。
    func enqueue(_ target: DeepLinkTarget) {
        if target.page == .web {
            openWeb(target)
            return
        }
        guard isReady else {
            pending = target
            NSLog("[DeepLink] 主界面未就绪，挂起 page=\(target.page.rawValue) key=\(target.rawRouteKey ?? "-")")
            return
        }
        dispatch(target)
    }

    /// 主界面第一次上屏：`MainTabView.onAppear` 调，幂等。
    func uiReadyNow() {
        uiReady = true
        flushPending()
    }

    /// 把挂起的那条执行掉。登录成功 / 主界面上屏 / 回前台都会调，幂等。
    func flushPending() {
        guard isReady, let target = pending else { return }
        pending = nil
        dispatch(target)
    }

    /// 界面层取走一张票（取完即清空，保证只执行一次）。
    func consume() -> DeepLinkTarget? {
        guard let t = ticket else { return nil }
        ticket = nil
        return t.target
    }

    private func dispatch(_ target: DeepLinkTarget) {
        seq &+= 1
        ticket = Ticket(id: seq, target: target)
        NSLog("[DeepLink] 分发 page=\(target.page.rawValue) key=\(target.rawRouteKey ?? "-") params=\(target.params)")
    }

    /// `aevis://` 入口。返回 true = 本路由器接手了（`aevis://pay` / `login` 一律 false，仍走老链路）。
    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard let target = Self.parse(url) else { return false }
        switch target.page {
        case .pay, .login:
            // 查单 / 换 token 是这两条自己的事（要打接口、要处理失败文案），这里绝不插手。
            return false
        case .web:
            openWeb(target)
            return true
        default:
            enqueue(target)
            return true
        }
    }

    private func openWeb(_ target: DeepLinkTarget) {
        guard let url = target.webURL else {
            NSLog("[DeepLink] web 目标缺少合法 url，忽略")
            return
        }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    // MARK: - 推送 / 通知点击

    /// 通知点击的统一入口（`PushCenter.didReceive` 转过来）。userInfo 支持的键：
    /// - `route`            —— 云端路由 key（`push.chat` / `mail.exhausted` …）；
    /// - `url` / `deeplink` —— 一条完整 `aevis://…`；
    /// - `page` [+ `params`] —— 直接指定页面；`params` 可以是 JSON 字符串，也可以是同层扁平键；
    /// - `persona` / `persona_id` —— 打开对应角色聊天（老字段，必须继续认）；
    /// - 都没有 —— 回聊天列表（用户口径：「点通知能调用进对应角色的一个聊天框内」）。
    func handleNotification(_ userInfo: [AnyHashable: Any]) {
        func text(_ keys: [String]) -> String {
            for key in keys {
                if let s = userInfo[key] as? String, !s.isEmpty { return s }
                if let n = userInfo[key] as? NSNumber { return n.stringValue }
            }
            return ""
        }

        let route = text(["route", "routeKey", "route_key"])
        if !route.isEmpty, let t = routeTarget(route) {
            NSLog("[DeepLink] 通知走路由 key=\(route)")
            enqueue(t)
            return
        }

        let rawURL = text(["url", "deeplink", "link"])
        if !rawURL.isEmpty, let url = URL(string: rawURL), handle(url) { return }

        let pageRaw = text(["page"])
        if let page = DeepLinkPage.from(pageRaw) {
            var params: [String: String] = [:]
            if let s = text(["params"]).data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: s)) as? [String: Any] {
                for (k, v) in obj {
                    let value = Self.textValue(v)
                    if !value.isEmpty { params[k] = value }
                }
            }
            // 同层扁平参数（`tab` / `persona` 直接写在 userInfo 里）
            for (k, v) in userInfo {
                guard let key = k as? String, params[key] == nil else { continue }
                let value = Self.textValue(v)
                if !value.isEmpty, ["tab", "persona", "persona_id", "sub"].contains(key) {
                    params[key] = value
                }
            }
            var target = DeepLinkTarget(page: page, params: params)
            if let key = params["persona"] ?? params["persona_id"] { target.params["persona"] = key }
            enqueue(target)
            return
        }

        // 兜底：聊天（有角色就进那个角色的聊天框，没有就聊天列表）
        var params: [String: String] = [:]
        let pid = text(["persona", "persona_id", "personaId"])
        if !pid.isEmpty { params["persona"] = pid }
        let name = text(["persona_name", "personaName", "name"])
        if !name.isEmpty { params["name"] = name }
        enqueue(DeepLinkTarget(page: .chat, params: params))
    }
}

// MARK: - 活动页开关（云端可下发）

/// 活动页四个子入口的开关。
///
/// 用户原话：「每个页面里面都可以单独开关」。判定顺序（任一命中即定）：
/// 1. `GET /v1/growth/config` 的显式布尔（`showInvite` / `showMyCode` / `showRules` / `showMore`，
///    以及 `activityInvite` 这类别名）——运营改配置，不发版；
/// 2. `/v1/app/routes`：`activity.home` 的 `params.hide="invite,more"` 可整块关掉；
///    或表里直接登记了 `activity.invite` 之类子页 key = 开；
/// 3. 老的功能开关 `AevisHosts.featureEnabledOrTrue("activityInvite")`（服务端没配置 = 开）；
/// 4. 全都没有 → **默认全开**（后端还没部署时绝不能整页空白）。
enum ActivityFlags {

    enum Item: String, CaseIterable {
        case invite
        case promo
        case code
        case rules
        case more

        /// 云端路由表里的子页 key。
        var routeKey: String { "activity." + rawValue }

        /// `bootstrap.features` 里的老键名（活动中心第一版就用的这套）。
        var featureKey: String {
            switch self {
            case .invite: return "activityInvite"
            case .promo:  return "activityPromo"
            case .code:   return "activityCode"
            case .rules:  return "activityRules"
            case .more:   return "activityMore"
            }
        }

        /// `growth/config` 里可能出现的布尔键（小写比较，别名都认）。
        var configKeys: [String] {
            switch self {
            case .invite: return ["showinvite", "activityinvite", "invite"]
            case .promo:  return ["showpromo", "showsubmission", "activitypromo", "promo"]
            case .code:   return ["showmycode", "showcode", "activitycode", "mycode"]
            case .rules:  return ["showrules", "activityrules", "rules"]
            case .more:   return ["showmore", "activitymore", "more"]
            }
        }
    }

    /// 某一项现在是否可见。调用方（`ActivityCenterView`）只认这个函数，别在视图里各写一套。
    ///
    /// `@MainActor`：内部要读 `DeepLinkRouter.shared`（MainActor 隔离的单例）与 `Session` 相关状态。
    @MainActor
    static func enabled(_ item: Item, config: GrowthAPI.GrowthConfig?) -> Bool {
        // ① 云端 growth/config 显式表态
        if let switches = config?.switches {
            for key in item.configKeys {
                if let value = switches[key] { return value }
            }
        }

        // ② 云端路由表
        let router = DeepLinkRouter.shared
        let hide = router.params(forRoute: "activity.home")["hide"]
            ?? router.params(forRoute: "activity")["hide"]
            ?? ""
        let hidden = Set(hide
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "|" || $0 == ";" })
            .map { String($0).trimmingCharacters(in: .whitespaces).lowercased() })
        if hidden.contains(item.rawValue) || hidden.contains(item.routeKey) { return false }
        if router.hasRoute(item.routeKey) { return true }

        // ③ 老功能开关（未配置 = 开）→ ④ 默认开
        return AevisHosts.featureEnabledOrTrue(item.featureKey)
    }
}
