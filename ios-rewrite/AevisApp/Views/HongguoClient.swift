// 红果短剧 · 官方网页版登录 + 真实数据客户端扩展（2026-12-30）
//
// 口径：走**红果短剧官方网页版**（hongguoduanju.com，aid=513755）的登录与数据，不是本机模拟账号：
//   · 官方护照网页接口：GET  /passport/web/get_qrcode/      → data.qrcode（真实官方二维码）+ token + expire_time；响应带 passport_csrf_token Cookie
//   · 轮询：            POST /passport/web/check_qrconnect/ → data.status = new / scanned / confirmed / expired
//                        confirmed 时响应头 Set-Cookie 下发 sessionid / sessionid_ss / sid_tt 等 → 存为官方网页登录态
//   · 校验：            GET  /passport/account/info/v2/?aid=513755 → 返回 user_id 等（未登录 error_code 13）
//   · 用已登录的抖音 App 扫这个官方二维码确认（官方页面文案：「请使用已登录账号的设备扫码」/「抖音 APP」）
// 登录后读取官方网页版接口：
//   · GET /api/pc/profile              → 账号资料
//   · GET /api/pc/liked-list           → 我喜欢的（收藏/点赞）列表
//   · GET /api/pc/bookshelf-list       → 我的书架（追剧/收藏）列表
//   · GET /api/pc/watch-history        → 观看记录
//   · GET /api/pc/danmaku              → 真实弹幕（items[].offset_time_ms/content）
//   · GET /api/social/?series_id=&episode= → 真实评论 / 剧评
// 网页版没有公开的写接口（点赞/收藏/预约/发弹幕写入被风控/未暴露），这些按钮只是本机记录并明确标注「本机」。

import SwiftUI
import AVFoundation
import UIKit

// MARK: - 官方网页版登录态（官方 Cookie 持久化）

struct HongguoOfficialSession: Codable, Equatable {
    var cookies: [String: String] = [:]
    var nickname: String = ""
    var avatar: String = ""
    var userId: String = ""
    /// 官方登录态：sessionid（或同源别名 sessionid_ss）
    var sessionID: String {
        let a = cookies["sessionid"] ?? ""
        if !a.isEmpty { return a }
        return cookies["sessionid_ss"] ?? ""
    }
    var loggedIn: Bool { !sessionID.isEmpty }
    var cookieHeader: String { cookies.keys.sorted().map { "\($0)=\(cookies[$0] ?? "")" }.joined(separator: "; ") }
}

enum HongguoSessionStore {
    private static let key = "aevisHongguoOfficialSession"
    static func load() -> HongguoOfficialSession {
        guard let raw = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(HongguoOfficialSession.self, from: raw) else { return HongguoOfficialSession() }
        return s
    }
    @discardableResult
    static func save(_ s: HongguoOfficialSession) -> Bool {
        guard let d = try? JSONEncoder().encode(s) else { return false }
        UserDefaults.standard.set(d, forKey: key)
        UserDefaults.standard.synchronize()
        // 回读校验：写进去以后能原样读出来才算保存成功
        guard let raw2 = UserDefaults.standard.data(forKey: key),
              let back = try? JSONDecoder().decode(HongguoOfficialSession.self, from: raw2),
              back.sessionID == s.sessionID, !s.sessionID.isEmpty else { return false }
        return true
    }
    static func clear() { UserDefaults.standard.removeObject(forKey: key); UserDefaults.standard.synchronize() }
}

// 本机交互状态（网页版没有公开写接口的部分，只存在本机；不代表官方账号数据）
enum HongguoLocalStore {
    static func reservations() -> [String: [String: String]] {
        (UserDefaults.standard.dictionary(forKey: "aevisHongguoReservations") as? [String: [String: String]]) ?? [:]
    }
    static func isReserved(_ id: String) -> Bool { reservations()[id] != nil }
    static func toggleReserve(_ d: HongguoDrama) {
        var m = reservations()
        if m[d.id] != nil { m.removeValue(forKey: d.id) }
        else { m[d.id] = ["title": d.title, "cover": d.cover, "episodes": d.episodeRightText] }
        UserDefaults.standard.set(m, forKey: "aevisHongguoReservations")
    }
    private static func setStringSet(_ key: String, _ id: String) -> Bool {
        var arr = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        if arr.contains(id) { arr.remove(id); UserDefaults.standard.set(Array(arr), forKey: key); return false }
        arr.insert(id); UserDefaults.standard.set(Array(arr), forKey: key); return true
    }
    static func contains(_ key: String, _ id: String) -> Bool { Set(UserDefaults.standard.stringArray(forKey: key) ?? []).contains(id) }
    static func isLiked(_ id: String) -> Bool { contains("aevisHongguoLikes", id) }
    static func toggleLike(_ id: String) -> Bool { setStringSet("aevisHongguoLikes", id) }
    static func isFavorite(_ id: String) -> Bool { contains("aevisHongguoFavorites", id) }
    static func toggleFavorite(_ id: String) -> Bool { setStringSet("aevisHongguoFavorites", id) }
    static func danmaku(for vid: String) -> [String] {
        let m = (UserDefaults.standard.dictionary(forKey: "aevisHongguoDanmaku") as? [String: [String]]) ?? [:]
        return m[vid] ?? []
    }
    static func addDanmaku(_ text: String, for vid: String) {
        var m = (UserDefaults.standard.dictionary(forKey: "aevisHongguoDanmaku") as? [String: [String]]) ?? [:]
        var arr = m[vid] ?? []; arr.append(text); m[vid] = Array(arr.suffix(60))
        UserDefaults.standard.set(m, forKey: "aevisHongguoDanmaku")
    }
    /// 自动记录到本机的最近观看（官方观看记录写入接口未公开）
    static func rememberWatch(_ title: String, seriesID: String, episode: Int) {
        var arr = (UserDefaults.standard.array(forKey: "aevisHongguoLocalHistory") as? [[String: String]]) ?? []
        arr.removeAll { $0["id"] == seriesID }
        arr.insert(["id": seriesID, "title": title, "episode": "\(episode)", "at": "\(Int(Date().timeIntervalSince1970))"], at: 0)
        UserDefaults.standard.set(Array(arr.prefix(30)), forKey: "aevisHongguoLocalHistory")
    }
    static func localHistory() -> [[String: String]] {
        (UserDefaults.standard.array(forKey: "aevisHongguoLocalHistory") as? [[String: String]]) ?? []
    }
}

// MARK: - 官方护照扫码登录 + 官方网页版数据

struct HongguoOfficialQR: Equatable {
    let qrDataURL: String
    let token: String
    let cookie: String
    let expiresIn: Int
}

struct HongguoAccountProfile: Equatable {
    var nickname: String = ""
    var avatar: String = ""
    var userId: String = ""
}

struct HongguoDramaItem: Identifiable, Hashable {
    let id: String
    let title: String
    let cover: String
    let subtitle: String
    let kind: String      // 喜欢 / 追剧 / 本机
}

struct HongguoDanmakuItem: Identifiable, Hashable {
    let id: String
    let timeMs: Int
    let text: String
}

/// 专用 URLSession：`httpShouldSetCookies = false` 自己管 Cookie；代理里拦下 302 并记录 302 响应的 Set-Cookie
/// （URLSession.shared 自动跟随后 `allHeaderFields` 是最终响应的，官方确认后的 sessionid 就在 302 的 Set-Cookie 里，之前因此丢登录态）。
final class HongguoCookieTransport: NSObject, URLSessionTaskDelegate {
    static let shared = HongguoCookieTransport()
    private var jar: [String: String] = [:]
    private let lock = NSLock()
    private var session: URLSession!

    override init() {
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.httpCookieAcceptPolicy = .never
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    func reset() { lock.lock(); jar = [:]; lock.unlock() }
    func cookies() -> [String: String] { lock.lock(); defer { lock.unlock() }; return jar }
    func merge(_ extra: [String: String]) { lock.lock(); for (k, v) in extra where !v.isEmpty { jar[k] = v }; lock.unlock() }
    func header() -> String {
        lock.lock(); defer { lock.unlock() }
        return jar.keys.sorted().filter { !(jar[$0] ?? "").isEmpty }.map { "\($0)=\(jar[$0] ?? "")" }.joined(separator: "; ")
    }

    /// 解析 Set-Cookie（可能是多行拼接）；用系统 HTTPCookie 解析，能正确处理 Expires 里的逗号
    static func absorbCookies(from http: URLResponse?, url: URL?) -> [String: String] {
        guard let h = http as? HTTPURLResponse else { return [:] }
        let target = url ?? h.url ?? URL(string: "https://hongguoduanju.com/")!
        var out: [String: String] = [:]
        var rawValues: [String] = []
        for (k, v) in h.allHeaderFields {
            guard let name = k as? String, name.lowercased() == "set-cookie" else { continue }
            if let arr = v as? [String] { rawValues.append(contentsOf: arr) } else { rawValues.append("\(v)") }
        }
        for raw in rawValues {
            let lines = raw.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            // 先尝试整块给系统解析（多行 Set-Cookie 拼在一起时系统能拆多条）
            let parsed = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": lines.joined(separator: ", ")], for: target)
            if !parsed.isEmpty {
                for c in parsed where !c.value.isEmpty { out[c.name] = c.value }
                continue
            }
            for line in lines {
                let first = line.components(separatedBy: ";").first ?? line
                let kv = first.components(separatedBy: "=")
                guard kv.count >= 2 else { continue }
                let name = kv[0].trimmingCharacters(in: .whitespaces)
                let value = kv.dropFirst().joined(separator: "=").trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, !value.isEmpty { out[name] = value }
            }
        }
        return out
    }

    func absorb(_ http: URLResponse?, url: URL? = nil) {
        let got = Self.absorbCookies(from: http, url: url)
        if !got.isEmpty { merge(got) }
    }

    /// 不自动跟随 302：先把 302 的 Set-Cookie 吃掉，再把请求交还调用方决定下一跳
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        absorb(response, url: response.url)
        completionHandler(nil)
    }

    func send(urlString: String, method: String = "GET", cookie: String? = nil, body: String? = nil, timeout: TimeInterval = 15) async throws -> (Data, HTTPURLResponse?) {
        guard let u = URL(string: urlString) else { throw HongguoError.badURL }
        var req = URLRequest(url: u)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue(HongguoOfficial.ua, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue("https://hongguoduanju.com/", forHTTPHeaderField: "Referer")
        req.setValue("https://hongguoduanju.com", forHTTPHeaderField: "Origin")
        let cookieValue = cookie ?? header()
        if !cookieValue.isEmpty { req.setValue(cookieValue, forHTTPHeaderField: "Cookie") }
        if let body {
            req.httpBody = body.data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await session.data(for: req)
        let http = resp as? HTTPURLResponse
        absorb(http, url: u)
        return (data, http)
    }
}

struct HongguoOfficial {
    static let base = "https://hongguoduanju.com"
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    static let iidKey = "aevisHongguoPassportIID"
    static let aid = "513755"

    static func iid() -> String {
        let d = UserDefaults.standard
        if let s = d.string(forKey: iidKey), s.count >= 10 { return s }
        var s = "7"; for _ in 0..<15 { s += String(Int.random(in: 0...9)) }
        d.set(s, forKey: iidKey); return s
    }
    static func passportQuery() -> String {
        "?aid=\(aid)&passport_jssdk_version=2.4.13&passport_jssdk_type=normal&is_from_ttaccountsdk=1&next=https://hongguoduanju.com&need_logo=false&need_short_url=false&is_frontier=true&is_new_login=1&iid=\(iid())"
    }
    static func parseSetCookies(_ http: HTTPURLResponse?) -> [String: String] {
        guard let http = http else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            guard let name = k as? String, name.lowercased() == "set-cookie" else { continue }
            for line in "\(v)".components(separatedBy: "\n") {
                let first = line.components(separatedBy: ";").first ?? line
                let kv = first.components(separatedBy: "=")
                guard kv.count >= 2 else { continue }
                out[kv[0].trimmingCharacters(in: .whitespaces)] = kv.dropFirst().joined(separator: "=")
            }
        }
        return out
    }
    static func parseCookies(_ header: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in header.components(separatedBy: ";") {
            let kv = part.components(separatedBy: "=")
            guard kv.count >= 2 else { continue }
            out[kv[0].trimmingCharacters(in: .whitespaces)] = kv.dropFirst().joined(separator: "=").trimmingCharacters(in: .whitespaces)
        }
        return out
    }
    static func request(_ url: String, method: String = "GET", cookie: String = "", body: String? = nil, timeout: TimeInterval = 15) async throws -> (Data, HTTPURLResponse?) {
        guard let u = URL(string: url) else { throw HongguoError.badURL }
        var req = URLRequest(url: u)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue("https://hongguoduanju.com/", forHTTPHeaderField: "Referer")
        req.setValue("https://hongguoduanju.com", forHTTPHeaderField: "Origin")
        if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if let body {
            req.httpBody = body.data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let http = resp as? HTTPURLResponse
            let st = http?.statusCode ?? 0
            guard (200..<400).contains(st) else { throw HongguoError.network("官方接口返回 \(st)") }
            return (data, http)
        } catch let e as HongguoError { throw e } catch { throw HongguoError.network(error.localizedDescription) }
    }
    static func json(_ data: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }
    static func str(_ any: Any?) -> String {
        if let s = any as? String { return s }
        if let n = any as? NSNumber { return n.stringValue }
        return ""
    }

    // ---- 1) 官方扫码：取二维码 ----
    static func qrStart() async throws -> HongguoOfficialQR {
        HongguoCookieTransport.shared.reset()
        let (data, http) = try await HongguoCookieTransport.shared.send(urlString: base + "/passport/web/get_qrcode/" + passportQuery(), cookie: "")
        let root = json(data)
        let payload = root["data"] as? [String: Any] ?? [:]
        let token = str(payload["token"])
        let qr = str(payload["qrcode"])
        guard !token.isEmpty, qr.hasPrefix("data:image/") else { throw HongguoError.parse("官方扫码接口没返回二维码") }
        let expireAt = Int(str(payload["expire_time"])) ?? 0
        let ttl = expireAt > 0 ? max(0, expireAt - Int(Date().timeIntervalSince1970)) : 300
        // 保留 get_qrcode 的 Set-Cookie（passport_csrf_token 等），轮询必须带上
        if let h = http { HongguoCookieTransport.shared.absorb(h, url: URL(string: base + "/passport/web/get_qrcode/")) }
        let cookie = HongguoCookieTransport.shared.header()
        return HongguoOfficialQR(qrDataURL: qr, token: token, cookie: cookie, expiresIn: ttl)
    }

    // ---- 2) 轮询扫码状态 ----
    /// 返回 (status, 新 cookie 字典)；status: new / scanned / confirmed / expired / refused / mfa / error
    /// 官方确认后先返回 redirect_url，**必须再 GET 这一跳**才会在 302 的 Set-Cookie 里下发 sessionid（同 SodaServer）。
    static func qrPoll(_ qr: HongguoOfficialQR, cookieOverride: String? = nil) async throws -> (status: String, cookies: [String: String]) {
        let transport = HongguoCookieTransport.shared
        let baseCookie = cookieOverride ?? qr.cookie
        if !baseCookie.isEmpty { transport.merge(parseCookies(baseCookie)) }
        let url = base + "/passport/web/check_qrconnect/" + passportQuery()
        let body = "need_logo=false&need_short_url=false&is_frontier=true&token=\(qr.token.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? qr.token)&is_new_login=1&next=https://hongguoduanju.com"
        let (data, http) = try await transport.send(urlString: url, method: "POST", cookie: baseCookie, body: body)
        let payload = json(data)["data"] as? [String: Any] ?? [:]
        var status = str(payload["status"]).lowercased()
        let code = str(payload["error_code"]).isEmpty ? str(payload["status_code"]).lowercased() : str(payload["error_code"]).lowercased()
        let desc = str(payload["description"])
        if code == "2046" || str(payload["account_flow"]).lowercased() == "verify" { return ("mfa", transport.cookies()) }
        if status.isEmpty { status = code }
        if ["3", "confirmed"].contains(status) { status = "confirmed" }
        else if ["2", "scanned"].contains(status) { status = "scanned" }
        else if ["4", "5", "refused", "expired"].contains(status) || code == "4" || desc.contains("过期") || desc.contains("失效") { status = "refused" }
        else if status == "1" { status = "new" }

        // 确认后：响应头 Location 或 body.redirect_url 指向下一跳，跟过去收 sessionid
        var location = http?.value(forHTTPHeaderField: "Location") ?? ""
        if !location.isEmpty, location.hasPrefix("/") { location = base + location }
        func looksLikeConfirmed() -> Bool { status == "confirmed" || (!location.isEmpty && status.isEmpty) }
        if looksLikeConfirmed(), transport.cookies()["sessionid"]?.isEmpty != false, transport.cookies()["sessionid_ss"]?.isEmpty != false {
            var redirect = location
            if redirect.isEmpty {
                redirect = str(payload["redirect_url"])
                if redirect.isEmpty { redirect = str(payload["redirect_uri"]) }
                if redirect.isEmpty { redirect = str(payload["redirectUrl"]) }
                if redirect.isEmpty, let extra = payload["extra"] as? String, let d = extra.data(using: .utf8), let ej = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                    redirect = str(ej["redirect_url"]); if redirect.isEmpty { redirect = str(ej["redirect_uri"]) }
                }
            }
            if !redirect.isEmpty, redirect.hasPrefix("http") {
                // 手动跟最多 5 跳（每次只吸收 Set-Cookie，不自动跟）
                var hopURL = redirect
                for _ in 0..<5 {
                    let (_, hopHTTP) = try await transport.send(urlString: hopURL, method: "GET", cookie: transport.header())
                    if transport.cookies()["sessionid"]?.isEmpty == false || transport.cookies()["sessionid_ss"]?.isEmpty == false { break }
                    var next = hopHTTP?.value(forHTTPHeaderField: "Location") ?? ""
                    if next.hasPrefix("/") { next = base + next }
                    if next.isEmpty || !next.hasPrefix("http") { break }
                    hopURL = next
                }
            }
            if transport.cookies()["sessionid"]?.isEmpty == false || transport.cookies()["sessionid_ss"]?.isEmpty == false { status = "confirmed" }
        }
        // 哪怕 status 还是 confirmed 但这次没拿到 sessionid，也返回 confirmed，让外层下一轮继续轮询（官方可能下一轮才下发）
        return (status, transport.cookies())
    }

    // ---- 3) 账号信息校验（登录态）----
    static func accountInfo(cookie: String) async throws -> HongguoAccountProfile? {
        let (data, _) = try await HongguoOfficial.request(base + "/passport/account/info/v2/?aid=\(aid)", cookie: cookie)
        let root = json(data)
        let d = root["data"] as? [String: Any] ?? [:]
        let err = Int(str(d["error_code"])) ?? 0
        var uid = str(d["user_id"]).isEmpty ? str(d["user_id_str"]) : str(d["user_id"])
        if uid.isEmpty || uid == "0" { uid = str(d["uid"]) }
        if err != 0 || uid.isEmpty || uid == "0" { return nil }
        var out = HongguoAccountProfile()
        out.userId = uid
        out.nickname = str(d["screen_name"]); if out.nickname.isEmpty { out.nickname = str(d["name"]) }; if out.nickname.isEmpty { out.nickname = str(root["name"]) }
        out.avatar = str(d["avatar_url"]); if out.avatar.isEmpty { out.avatar = str(d["avatar_uri"]) }
        return out
    }

    // ---- 4) 官方账号资料 ----
    static func profile(session: HongguoOfficialSession) async throws -> HongguoAccountProfile {
        let (data, _) = try await request(base + "/api/pc/profile", cookie: session.cookieHeader)
        let root = json(data)
        let p = root["profile"] as? [String: Any] ?? [:]
        var out = HongguoAccountProfile()
        out.userId = str(p["userId"]).isEmpty ? str(p["user_id"]) : str(p["userId"])
        out.nickname = str(p["nickname"]); if out.nickname.isEmpty { out.nickname = str(p["nickName"]) }
        if out.nickname.isEmpty { out.nickname = str(p["name"]) }
        out.avatar = str(p["avatarUrl"]); if out.avatar.isEmpty { out.avatar = str(p["avatar_url"]) }
        if out.avatar.isEmpty { out.avatar = str(p["avatarUri"]) }
        return out
    }

    // ---- 5) 官方列表：喜欢 / 追剧 ----
    static func list(kind: String, session: HongguoOfficialSession) async throws -> [HongguoDramaItem] {
        let path = kind == "likes" ? "/api/pc/liked-list" : "/api/pc/bookshelf-list"
        let (data, _) = try await request(base + path + "?offset=0&count=50", cookie: session.cookieHeader)
        let root = json(data)
        if (root["isSuccess"] as? Bool) != true { throw HongguoError.network("官方\(kind == "likes" ? "喜欢" : "追剧")列表未返回（登录态可能过期）") }
        let d = root["data"] as? [String: Any] ?? [:]
        let items = d["items"] as? [[String: Any]] ?? []
        var out: [HongguoDramaItem] = []
        for it in items {
            if kind == "likes" {
                let detail = it["series_detail"] as? [String: Any] ?? [:]
                let sid = str(it["item_id"]).isEmpty ? str(detail["series_id"]) : str(it["item_id"])
                var title = str(detail["series_name"]); if title.isEmpty { title = str(it["title"]) }
                guard !sid.isEmpty, !title.isEmpty else { continue }
                out.append(HongguoDramaItem(id: sid, title: title, cover: str(detail["series_cover"]), subtitle: str(detail["episode_right_text"]), kind: "喜欢"))
            } else {
                let sid = str(it["series_id"]); let title = str(it["series_title"])
                guard !sid.isEmpty, !title.isEmpty else { continue }
                out.append(HongguoDramaItem(id: sid, title: title, cover: str(it["series_cover_url"]).isEmpty ? str(it["series_cover"]) : str(it["series_cover_url"]), subtitle: str(it["episode_right_text"]), kind: "追剧"))
            }
        }
        return out
    }

    // ---- 6) 官方弹幕（真实，匿名可读）----
    static func danmaku(vid: String, seriesID: String, duration: Double) async throws -> [HongguoDanmakuItem] {
        let dur = Int(max(60, min(duration.isFinite && duration > 0 ? duration : 300, 4 * 3600)))
        let q = "series_id=\(seriesID)&item_id=\(vid.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? vid)&start_time=0&end_time=\(dur + 5)&video_duration=\(dur + 5)&count=200&offset=0"
        let (data, _) = try await request(base + "/api/pc/danmaku?" + q)
        let root = json(data)
        guard (root["isSuccess"] as? Bool) == true else { return [] }
        let d = root["data"] as? [String: Any] ?? [:]
        let arr = d["items"] as? [[String: Any]] ?? []
        var out: [HongguoDanmakuItem] = []
        for (i, it) in arr.enumerated() {
            let txt = str(it["content"]); if txt.isEmpty { continue }
            var ms = Int(str(it["offset_time_ms"])) ?? 0
            if ms == 0 { ms = (Int(str(it["offset_time"])) ?? 0) * 1000 }
            let id = str(it["id"]).isEmpty ? "dm-\(i)" : str(it["id"])
            out.append(HongguoDanmakuItem(id: id, timeMs: max(0, ms), text: txt))
        }
        return out.sorted { $0.timeMs < $1.timeMs }
    }

    // ---- 7) 退出官方登录态（尽力而为）----
    static func logout(session: HongguoOfficialSession) async {
        _ = try? await request(base + "/passport/web/logout/?aid=\(aid)", method: "POST", cookie: session.cookieHeader, body: "next=https://hongguoduanju.com")
        _ = try? await request(base + "/passport/web/logout/" + passportQuery(), cookie: session.cookieHeader)
    }
}

// MARK: - 官方网页版登录 Sheet（扫码 / 粘贴 Cookie）

struct HongguoLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var qr: HongguoOfficialQR?
    @State private var statusText = "正在获取官方登录二维码…"
    @State private var errorText = ""
    @State private var phase: Phase = .waiting
    @State private var flowGeneration = 0
    @State private var showCookie = false
    @State private var cookieText = ""
    @State private var busy = false
    var onDone: (HongguoOfficialSession) -> Void
    private enum Phase { case waiting, scanned, done, expired, failed }

    var body: some View {
        ZStack {
            AppBackground().ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("登录红果短剧").font(.ae(size: 18, weight: .bold)).foregroundStyle(AE.textPrimary)
                        Text("红果短剧官方网页版 · 抖音扫码").font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                    }
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(AE.textSecondary).frame(width: 32, height: 32).background(Circle().fill(AE.textSecondary.opacity(0.12))) }.buttonStyle(.plain)
                }
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("这是红果短剧官网 hongguoduanju.com 的官方登录二维码（与浏览器里点「登录」看到的是同一个）。请用手机上**已登录的抖音 App** 扫码并确认；登录态只保存在本机。").font(.ae(size: 12)).foregroundStyle(AE.textSecondary).fixedSize(horizontal: false, vertical: true)
                        VStack(spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 16).fill(Color.white).frame(width: 220, height: 220)
                                if let qr, let img = qrImage(qr.qrDataURL) {
                                    Image(uiImage: img).interpolation(.none).resizable().scaledToFit().frame(width: 204, height: 204).opacity(phase == .expired || phase == .done ? 0.25 : 1)
                                } else {
                                    ProgressView()
                                }
                            }.overlay(RoundedRectangle(cornerRadius: 16).stroke(AE.textSecondary.opacity(0.15), lineWidth: 0.6))
                            Text(statusText).font(.ae(size: 12.5, weight: .medium)).foregroundStyle(phase == .expired || phase == .failed ? Color.hex(0xE5484D) : AE.textSecondary).multilineTextAlignment(.center)
                            if !errorText.isEmpty { Text(errorText).font(.ae(size: 11.5)).foregroundStyle(Color.hex(0xE5484D)).multilineTextAlignment(.center) }
                            if phase == .expired || phase == .failed {
                                Button("刷新二维码") { flowGeneration += 1 }.font(.ae(size: 13, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 20).frame(height: 38).background(Capsule().fill(AE.accentDeep)).buttonStyle(.plain)
                            }
                        }.frame(maxWidth: .infinity).padding(.vertical, 4)
                        Button { showCookie.toggle() } label: { Text(showCookie ? "收起粘贴 Cookie" : "扫码不方便？粘贴官方网页 Cookie 登录").font(.ae(size: 12, weight: .semibold)).foregroundStyle(AE.accentDeep) }.buttonStyle(.plain)
                        if showCookie {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("在已登录 hongguoduanju.com 的浏览器里复制完整 Cookie（须含 sessionid=…）粘贴到这里。").font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary)
                                TextField("sessionid=...; ...", text: $cookieText).font(.system(size: 12)).textInputAutocapitalization(.never).autocorrectionDisabled().padding(10).background(RoundedRectangle(cornerRadius: 12).fill(AE.textPrimary.opacity(0.06)))
                                Button { Task { await submitCookie() } } label: { Text(busy ? "正在验证…" : "用 Cookie 登录").font(.ae(size: 13, weight: .semibold)).foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 40).background(RoundedRectangle(cornerRadius: 12).fill(AE.accentDeep)) }.buttonStyle(.plain).disabled(busy)
                            }
                        }
                    }
                }
            }.padding(20).padding(.top, 12)
        }
        .task(id: flowGeneration) { await runFlow() }
    }

    private func qrImage(_ dataURL: String) -> UIImage? {
        guard let comma = dataURL.firstIndex(of: ",") else { return nil }
        let b64 = String(dataURL[dataURL.index(after: comma)...])
        guard let d = Data(base64Encoded: b64) else { return nil }
        return UIImage(data: d)
    }

    private func setPhase(_ p: Phase, _ text: String, error: String = "") {
        phase = p; statusText = text; errorText = error
    }

    /// 整个扫码流程：取码 → 每 2 秒轮询（直到确认且拿到 sessionid）→ 校验账号 → 保存并回读 → 回调
    private func runFlow() async {
        await MainActor.run { qr = nil; setPhase(.waiting, "正在获取官方登录二维码…") }
        do {
            let q = try await HongguoOfficial.qrStart()
            if Task.isCancelled { return }
            await MainActor.run {
                qr = q
                setPhase(.waiting, "请用已登录的抖音 App 扫码（有效期约 \(max(1, q.expiresIn / 60)) 分钟）")
            }
            var merged = HongguoOfficial.parseCookies(q.cookie)
            let deadline = Date().addingTimeInterval(TimeInterval(max(30, q.expiresIn > 0 ? q.expiresIn : 300)))
            var confirmRounds = 0
            while !Task.isCancelled {
                if Date() > deadline {
                    await MainActor.run { if phase != .done { setPhase(.expired, "二维码已过期，点下方刷新重新获取") } }
                    return
                }
                let res: (status: String, cookies: [String: String])
                do { res = try await HongguoOfficial.qrPoll(q, cookieOverride: nil) }
                catch is CancellationError { return }
                catch { // 偶发网络错误：等下一次
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
                for (k, v) in res.cookies where !v.isEmpty { merged[k] = v }
                let hasSession = !(merged["sessionid"] ?? "").isEmpty || !(merged["sessionid_ss"] ?? "").isEmpty
                switch res.status {
                case "scanned":
                    await MainActor.run { if phase == .waiting { setPhase(.scanned, "已扫码，请在手机上点确认登录") } }
                case "mfa":
                    await MainActor.run { if phase != .done { setPhase(.failed, "需要二次验证，请在汽水 App 完成验证后重试") } }
                    return
                case "refused":
                    await MainActor.run { if phase != .done { setPhase(.expired, "二维码已过期或被拒绝，点下方刷新重新获取") } }
                    return
                case "confirmed":
                    if hasSession {
                        let session = finish(cookies: merged)
                        await complete(session)
                        return
                    }
                    confirmRounds += 1
                    await MainActor.run { if phase != .done { setPhase(.scanned, "已确认，正在获取登录态…") } }
                    if confirmRounds >= 8 {
                        await MainActor.run { if phase != .done { setPhase(.failed, "已确认但官方没有下发登录态，请点刷新重新扫码") } }
                        return
                    }
                default:
                    break
                }
                if Task.isCancelled { return }
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            }
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            await MainActor.run { if phase != .done { setPhase(.failed, "获取官方登录二维码失败：\((error as? LocalizedError)?.errorDescription ?? "网络异常")") } }
        }
    }

    private func finish(cookies: [String: String]) -> HongguoOfficialSession {
        var s = HongguoOfficialSession(); s.cookies = cookies; return s
    }

    private func complete(_ base: HongguoOfficialSession) async {
        do {
            let info = try? await HongguoOfficial.accountInfo(cookie: base.cookieHeader)
            let p = try? await HongguoOfficial.profile(session: base)
            var s = base
            s.nickname = (p?.nickname.isEmpty == false ? p!.nickname : nil) ?? (info?.nickname.isEmpty == false ? info!.nickname : nil) ?? "红果用户"
            s.avatar = (p?.avatar.isEmpty == false ? p!.avatar : nil) ?? (info?.avatar.isEmpty == false ? info!.avatar : nil) ?? ""
            s.userId = (p?.userId.isEmpty == false ? p!.userId : nil) ?? (info?.userId.isEmpty == false ? info!.userId : nil) ?? ""
            guard !s.sessionID.isEmpty else {
                await MainActor.run { setPhase(.failed, "登录确认了但没拿到 sessionid，请点刷新重新扫码") }
                return
            }
            let saved = HongguoSessionStore.save(s)
            guard saved else {
                await MainActor.run { setPhase(.failed, "登录态保存失败，请重试") }
                return
            }
            await MainActor.run {
                phase = .done; statusText = "登录成功"; errorText = ""
                onDone(s); dismiss()
            }
        } catch {
            await MainActor.run { setPhase(.failed, "登录态校验失败：\((error as? LocalizedError)?.errorDescription ?? "网络异常")") }
        }
    }

    private func submitCookie() async {
        let raw = cookieText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.contains("sessionid=") else { errorText = "Cookie 里需要包含 sessionid=…（官方网页版登录后的完整 Cookie）"; return }
        busy = true; defer { busy = false }
        errorText = ""
        let s = finish(cookies: HongguoOfficial.parseCookies(raw))
        await complete(s)
    }
}

// MARK: - 评论 / 剧评（官方 /api/social 真实数据）

struct HongguoReview: Identifiable, Hashable {
    let id: String
    let user: String
    let avatar: String
    let content: String
    let digg: String
    let time: String
    let rating: Int?
}

struct HongguoSocialData {
    var reviews: [HongguoReview] = []
    var comments: [HongguoReview] = []
    var reviewTotal: Int = 0
    var commentTotal: Int = 0
}

extension HongguoAPI {
    static func fetchSocial(seriesID: String, episode: Int) async throws -> HongguoSocialData {
        let urlStr = "https://hongguoduanju.com/api/social/?series_id=\(seriesID)&episode=\(max(1, episode))"
        let (data, _) = try await HongguoOfficial.request(urlStr, timeout: 15)
        let obj = HongguoOfficial.json(data)
        func parse(_ key: String) -> (rows: [HongguoReview], total: Int) {
            let grp = obj[key] as? [String: Any] ?? [:]
            let arr = grp["reviews"] as? [[String: Any]] ?? []
            let total = Int(HongguoOfficial.str(grp["total_count"])) ?? arr.count
            let rows: [HongguoReview] = arr.enumerated().map { (i, r) in
                let ts = Double(HongguoOfficial.str(r["create_time"])) ?? 0
                let df = DateFormatter(); df.locale = Locale(identifier: "zh_CN"); df.dateFormat = "MM-dd HH:mm"
                let time = ts > 0 ? df.string(from: Date(timeIntervalSince1970: ts)) : ""
                let rid = HongguoOfficial.str(r["review_id"])
                return HongguoReview(id: rid.isEmpty ? "\(key)-\(i)" : rid, user: HongguoOfficial.str(r["user_name"]), avatar: HongguoOfficial.str(r["user_avatar"]), content: HongguoOfficial.str(r["content"]), digg: HongguoOfficial.str(r["digg_count"]), time: time, rating: r["rating"] == nil ? nil : MusicDirectParse.int(r["rating"]))
            }
            return (rows, total)
        }
        let r = parse("reviews"); let c = parse("comments")
        return HongguoSocialData(reviews: r.rows, comments: c.rows, reviewTotal: r.total, commentTotal: c.total)
    }

    static func fetchHotRankTitles() async -> [HongguoDrama] {
        guard let url = URL(string: "https://hongguoduanju.com/rank/hot-drama") else { return [] }
        var req = URLRequest(url: url); req.setValue(HongguoOfficial.ua, forHTTPHeaderField: "User-Agent"); req.timeoutInterval = 15
        guard let (data, _) = try? await URLSession.shared.data(for: req), let html = String(data: data, encoding: .utf8),
              let json = try? routerData(from: html), let ld = json["loaderData"] as? [String: Any] else { return [] }
        var content: [String: Any] = [:]
        for (_, v) in ld {
            if let d = v as? [String: Any], let c = d["content"] as? [String: Any] { content = c; break }
            if let d = v as? [String: Any], d["rankList"] != nil { content = d; break }
        }
        if content.isEmpty {
            for (_, v) in ld {
                if let d = v as? [String: Any], let s = d["content"] as? String, let cd = s.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: cd)) as? [String: Any] { content = o; break }
            }
        }
        let list = content["rankList"] as? [[String: Any]] ?? []
        return list.compactMap { row -> HongguoDrama? in
            let sid = HongguoOfficial.str(row["seriesId"]).isEmpty ? HongguoOfficial.str(row["id"]) : HongguoOfficial.str(row["seriesId"])
            let title = HongguoOfficial.str(row["title"])
            guard !sid.isEmpty, !title.isEmpty else { return nil }
            return HongguoDrama(id: sid, title: title, cover: HongguoOfficial.str(row["cover"]), episodeCount: 0, episodeRightText: "", intro: "", tags: ["热播榜"], categoryName: "热播榜", categoryKey: "all")
        }
    }
}

// MARK: - 评论 / 剧评面板

struct HongguoCommentsSheet: View {
    let seriesID: String
    let episode: Int
    let title: String
    @Environment(\.dismiss) private var dismiss
    @State private var data = HongguoSocialData()
    @State private var loading = true
    @State private var errorText = ""
    @State private var tab = 0

    var body: some View {
        ZStack {
            AppBackground().ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Text(title + " · " + (tab == 0 ? "评论" : "剧评")).font(.ae(size: 16, weight: .bold)).foregroundStyle(AE.textPrimary).lineLimit(1)
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(AE.textSecondary).frame(width: 32, height: 32).background(Circle().fill(AE.textSecondary.opacity(0.12))) }.buttonStyle(.plain)
                }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
                Picker("", selection: $tab) {
                    Text("本集评论 \(data.commentTotal)").tag(0)
                    Text("剧评 \(data.reviewTotal)").tag(1)
                }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.bottom, 8)
                if loading { ProgressView().padding(30) }
                else if !errorText.isEmpty { Text(errorText).font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary).padding(24) }
                else {
                    let rows = tab == 0 ? data.comments : data.reviews
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if rows.isEmpty { Text("这一栏官网暂时没有返回内容").font(.ae(size: 12.5)).foregroundStyle(AE.textSecondary).padding(.top, 24) }
                            ForEach(rows) { r in reviewRow(r) }
                        }.padding(.horizontal, 16).padding(.vertical, 8)
                    }
                }
            }
        }
        .task { await load() }
    }

    private func reviewRow(_ r: HongguoReview) -> some View {
        HStack(alignment: .top, spacing: 10) {
            AsyncImage(url: URL(string: r.avatar)) { ph in
                if case .success(let img) = ph { img.resizable().scaledToFill() } else { Circle().fill(AE.accentSoft) }
            }.frame(width: 34, height: 34).clipShape(Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(r.user).font(.ae(size: 12.5, weight: .semibold)).foregroundStyle(AE.textPrimary).lineLimit(1)
                    if let rt = r.rating, rt > 0 { Text("\(rt)分").font(.ae(size: 10.5, weight: .semibold)).foregroundStyle(Color.hex(0xE5484D)) }
                    Spacer()
                    if !r.time.isEmpty { Text(r.time).font(.ae(size: 10)).foregroundStyle(AE.textSecondary) }
                }
                Text(r.content).font(.ae(size: 13)).foregroundStyle(AE.textPrimary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    Image(systemName: "hand.thumbsup").font(.system(size: 10)).foregroundStyle(AE.textSecondary)
                    Text(r.digg).font(.ae(size: 10.5)).foregroundStyle(AE.textSecondary)
                }
            }
        }
        .padding(11).frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 14)
    }

    private func load() async {
        loading = true; errorText = ""
        defer { loading = false }
        do { data = try await HongguoAPI.fetchSocial(seriesID: seriesID, episode: episode) }
        catch { errorText = "评论加载失败：\((error as? LocalizedError)?.errorDescription ?? "网络异常")" }
    }
}

// MARK: - AI 剧情分析 + 按人设对话

struct HongguoAISheet: View {
    let title: String
    let intro: String
    let episode: Int
    let tags: [String]
    let episodeCount: Int
    @Environment(\.dismiss) private var dismiss
    @State private var analysis = ""
    @State private var analyzing = true
    @State private var analysisError = ""
    @State private var chat: [(role: String, text: String)] = []
    @State private var input = ""
    @State private var sending = false
    @State private var model = ""
    @State private var personaName = ""
    @State private var persona: APIClient.ChatPersona? = nil

    var body: some View {
        ZStack {
            AppBackground().ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AI 剧情分析 · 和人设聊这段剧情").font(.ae(size: 15.5, weight: .bold)).foregroundStyle(AE.textPrimary)
                        Text(personaName.isEmpty ? "还没有人设，会以普通 AI 助手回答" : "以人设「\(personaName)」的口吻陪你聊").font(.ae(size: 10.5)).foregroundStyle(AE.textSecondary)
                    }
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(AE.textSecondary).frame(width: 32, height: 32).background(Circle().fill(AE.textSecondary.opacity(0.12))) }.buttonStyle(.plain)
                }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("剧情分析（AI）", systemImage: "sparkles").font(.ae(size: 13, weight: .semibold)).foregroundStyle(AE.accentDeep)
                            Text("《\(title)》第 \(episode) 集\(episodeCount > 0 ? " / 共 \(episodeCount) 集" : "")").font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                            if analyzing { HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("正在读剧情简介并分析…").font(.ae(size: 12)).foregroundStyle(AE.textSecondary) } }
                            else if !analysisError.isEmpty { Text(analysisError).font(.ae(size: 12)).foregroundStyle(Color.hex(0xE5484D)) }
                            else { Text(analysis).font(.ae(size: 13)).foregroundStyle(AE.textPrimary).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).glassCard(cornerRadius: 14)
                        ForEach(Array(chat.enumerated()), id: \.offset) { _, m in
                            HStack { if m.role == "user" { Spacer(minLength: 40) }
                                Text(m.text).font(.ae(size: 13)).foregroundStyle(m.role == "user" ? .white : AE.textPrimary).padding(.horizontal, 12).padding(.vertical, 9).background(RoundedRectangle(cornerRadius: 14).fill(m.role == "user" ? AE.accentDeep : AE.textPrimary.opacity(0.06)))
                                if m.role != "user" { Spacer(minLength: 40) }
                            }
                        }
                        if sending { HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("\(personaName.isEmpty ? "AI" : personaName) 正在回复…").font(.ae(size: 12)).foregroundStyle(AE.textSecondary) } }
                        if chat.isEmpty && !analyzing {
                            Text("可以问问「\(personaName.isEmpty ? "TA" : personaName)」：如果是你，会怎么处理这一集里的局面？").font(.ae(size: 11.5)).foregroundStyle(AE.textSecondary).padding(.top, 2)
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 8)
                }
                HStack(spacing: 8) {
                    TextField("和 TA 聊聊这段剧情…", text: $input).textFieldStyle(.roundedBorder)
                    Button { Task { await send() } } label: { Image(systemName: "paperplane.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).frame(width: 38, height: 38).background(Circle().fill(AE.accentDeep)) }.buttonStyle(.plain).disabled(sending || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(.horizontal, 16).padding(.vertical, 10)
            }
        }
        .task { await prepare() }
    }

    private func ensureModel() async -> String {
        if !model.isEmpty { return model }
        if let list = try? await APIClient.llmModels() { model = list.defaultID.isEmpty ? (list.models.first?.id ?? "") : list.defaultID }
        return model
    }

    private func contextText() -> String {
        var s = "短剧：《\(title)》\n当前第 \(episode) 集\(episodeCount > 0 ? "（全 \(episodeCount) 集）" : "")\n"
        if !tags.isEmpty { s += "标签：\(tags.joined(separator: "、"))\n" }
        if !intro.isEmpty { s += "官方剧情简介：\(intro)\n" } else { s += "官方暂无剧情简介（只有剧名与集数）。\n" }
        return s
    }

    private func prepare() async {
        let token = Session.shared.token ?? ""
        if let p = PersonaStore.all().first {
            personaName = p.name
            persona = APIClient.ChatPersona(id: p.id, name: p.name, relation: p.relation.isEmpty ? "lover" : p.relation, personality: p.persona.isEmpty ? p.tagline : p.persona, appearance: "", worldview: "")
        }
        let m = await ensureModel()
        guard !token.isEmpty, !m.isEmpty else {
            analyzing = false
            analysisError = "请先登录 Aevis 账号后再使用 AI 剧情分析"
            return
        }
        let sys = "你是短剧剧情分析师。根据给出的剧名、标签和官方简介，梳理核心人物动机、冲突、悬念与看点；只依据给出的信息，不编造具体台词或未提供的剧情细节；输出 3~5 条简洁要点，180 字以内，中文。"
        do {
            let turn = try await APIClient.sendChatTurn(token: token, model: m,
                messages: [["role": "system", "content": sys], ["role": "user", "content": "请分析这段剧情：\n" + contextText()]],
                temperature: 0.5, persona: nil, env: nil, extra: ["internal": true], systemExtra: nil)
            analysis = turn.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if analysis.isEmpty { analysisError = "AI 没有返回分析内容，请稍后再试" }
        } catch {
            analysisError = "分析失败：\((error as? LocalizedError)?.errorDescription ?? "网络异常")"
        }
        analyzing = false
    }

    private func send() async {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        input = ""
        chat.append((role: "user", text: text))
        sending = true
        defer { sending = false }
        let token = Session.shared.token ?? ""
        let m = await ensureModel()
        guard !token.isEmpty, !m.isEmpty else { chat.append((role: "assistant", text: "请先登录 Aevis 账号后再对话")); return }
        let extraSys = "\n\n[一起看短剧] 当前正在看：《\(title)》第 \(episode) 集。官方剧情简介：\(intro.isEmpty ? "暂无" : intro)\n用户想和你聊这段剧情。请保持你的人设与说话风格，自然地回应；不要复述系统说明。"
        do {
            let turn = try await APIClient.sendChatTurn(token: token, model: m,
                messages: [["role": "user", "content": text]], temperature: 0.8, persona: persona, env: nil, extra: nil, systemExtra: extraSys)
            let reply = turn.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            chat.append((role: "assistant", text: reply.isEmpty ? "（对方没有说话）" : reply))
        } catch {
            chat.append((role: "assistant", text: "发送失败：\((error as? LocalizedError)?.errorDescription ?? "网络异常")"))
        }
    }
}

// MARK: - 增强版播放页（全屏 / 点击显隐 / 拖动进度 / 点赞收藏 / 真实弹幕 / 评论 / AI）

final class HGPlayerModel: ObservableObject {
    let player = AVPlayer()
    @Published var isPlaying = false
    @Published var current: Double = 0
    @Published var duration: Double = 0
    @Published var fill = false
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var timeObserver: Any?
    var onEnd: (() -> Void)?
    var onError: ((String) -> Void)?

    init() {
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] _ in self?.onEnd?() }
        failObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let err = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            self?.onError?(err ?? "视频播放失败，可能是网络不稳定")
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.3, preferredTimescale: 600), queue: .main) { [weak self] t in
            guard let self else { return }
            if t.seconds.isFinite { self.current = max(0, t.seconds) }
            if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 { self.duration = d }
        }
    }
    deinit {
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        if let o = failObserver { NotificationCenter.default.removeObserver(o) }
        if let t = timeObserver { player.removeTimeObserver(t) }
    }
    func load(_ url: URL) {
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        current = 0; duration = 0
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play(); isPlaying = true
    }
    func toggle() { if isPlaying { player.pause(); isPlaying = false } else { player.play(); isPlaying = true } }
    func seek(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        let t = CMTime(seconds: seconds, preferredTimescale: 600)
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        current = seconds
    }
    func stop() { player.pause(); player.replaceCurrentItem(with: nil); isPlaying = false }
}

private struct HGVideoSurface: UIViewRepresentable {
    let player: AVPlayer
    let fill: Bool
    func makeUIView(context: Context) -> HGVideoUIView {
        let v = HGVideoUIView(); v.backgroundColor = .black; v.playerLayer.player = player; v.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect; return v
    }
    func updateUIView(_ uiView: HGVideoUIView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
        uiView.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    }
}
final class HGVideoUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// 飞过屏幕的弹幕：在给定时间 y 从右到左；由播放页按当前播放时间触发
private struct HGDmTextView: View {
    let text: String
    let y: CGFloat
    @State private var x: CGFloat
    init(text: String, y: CGFloat, startX: CGFloat) { self.text = text; self.y = y; _x = State(initialValue: startX) }
    var body: some View {
        Text(text).font(.ae(size: 14, weight: .semibold)).foregroundColor(.white).shadow(color: .black.opacity(0.7), radius: 1.5, x: 0, y: 1).fixedSize().position(x: x, y: y)
            .onAppear { withAnimation(.linear(duration: 8.0)) { x = -220 } }
    }
}

private struct HGFlying: Identifiable { let id: String; let text: String; let y: CGFloat }

struct HongguoPlayerScreen: View {
    let episode: HongguoEpisode
    let title: String
    let seriesID: String
    let all: [HongguoEpisode]
    let intro: String
    var onClose: () -> Void

    @StateObject private var ctl = HGPlayerModel()
    @State private var current: HongguoEpisode
    @State private var errorText = ""
    @State private var loading = true
    @State private var showControls = true
    @State private var liked = false
    @State private var favorited = false
    @State private var danmakuOn = true
    @State private var danmakuText = ""
    @State private var officialDanmaku: [HongguoDanmakuItem] = []
    @State private var localDanmaku: [String] = []
    @State private var flying: [HGFlying] = []
    @State private var nextIndex = 0
    @State private var firedIds = Set<String>()
    @State private var showComments = false
    @State private var showAI = false
    @State private var dragging = false
    @State private var dragValue: Double = 0
    @State private var info: HongguoDramaDetail?
    @State private var screenW: CGFloat = 390

    init(episode: HongguoEpisode, title: String, seriesID: String, all: [HongguoEpisode], intro: String, onClose: @escaping () -> Void) {
        self.episode = episode; self.title = title; self.seriesID = seriesID; self.all = all; self.intro = intro; self.onClose = onClose
        _current = State(initialValue: episode)
    }

    private var idx: Int { all.firstIndex(where: { $0.vid == current.vid }) ?? 0 }
    private var hasPrev: Bool { idx > 0 }
    private var hasNext: Bool { idx + 1 < all.count }
    private var shownTime: Double { dragging ? dragValue : ctl.current }
    private var likeCountText: String { let base = Int(info?.likeCount ?? 0) + (liked ? 1 : 0); return base > 10000 ? String(format: "%.1f万", Double(base) / 10000.0) : "\(base)" }
    private var favCountText: String { let base = Int(info?.favoriteCount ?? 0) + (favorited ? 1 : 0); return base > 10000 ? String(format: "%.1f万", Double(base) / 10000.0) : "\(base)" }

    var body: some View {
        GeometryReader { geo in
        ZStack {
            Color.black.ignoresSafeArea()
            HGVideoSurface(player: ctl.player, fill: ctl.fill).ignoresSafeArea()
            // 弹幕层（官方真实弹幕 + 本机发送）
            if danmakuOn {
                ZStack(alignment: .topLeading) {
                    ForEach(flying) { it in
                        HGDmTextView(text: it.text, y: it.y, startX: screenW + 120).id(it.id)
                    }
                }.frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading).allowsHitTesting(false)
            } else { EmptyView() }
            if loading && errorText.isEmpty { ProgressView().tint(.white) }
            if !errorText.isEmpty {
                VStack(spacing: 10) {
                    Text(errorText).foregroundColor(.white).font(.ae(size: 13)).multilineTextAlignment(.center)
                    Button("重试") { beginPlayback(current) }.foregroundColor(.white).padding(.horizontal, 18).frame(height: 34).background(Capsule().fill(Color.white.opacity(0.2))).buttonStyle(.plain)
                }.padding(.horizontal, 24)
            }
            if showControls {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Button { close() } label: { Image(systemName: "chevron.left").font(.system(size: 15, weight: .bold)).foregroundColor(.white).frame(width: 38, height: 38).background(Circle().fill(Color.black.opacity(0.45))) }.buttonStyle(.plain).accessibilityLabel("返回")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.ae(size: 14, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                            Text("第 \(current.index) 集 · 共 \(all.count) 集可试看").font(.ae(size: 10.5)).foregroundColor(.white.opacity(0.75))
                        }
                        Spacer()
                        Button { withAnimation { ctl.fill.toggle() } } label: { HStack(spacing: 4) { Image(systemName: ctl.fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").font(.system(size: 12, weight: .bold)); Text(ctl.fill ? "适应" : "全屏").font(.ae(size: 11.5, weight: .semibold)) }.foregroundColor(.white).padding(.horizontal, 10).frame(height: 34).background(Capsule().fill(Color.black.opacity(0.45))) }.buttonStyle(.plain).accessibilityLabel(ctl.fill ? "退出全屏填充" : "全屏填充")
                    }.padding(.horizontal, 14).padding(.top, 8)
                    Spacer()
                    Button { ctl.toggle() } label: { Image(systemName: ctl.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 24, weight: .bold)).foregroundColor(.white).frame(width: 64, height: 64).background(Circle().fill(Color.black.opacity(0.42))) }.buttonStyle(.plain).accessibilityLabel(ctl.isPlaying ? "暂停" : "播放")
                    Spacer()
                    VStack(spacing: 10) {
                        HStack(spacing: 8) {
                            Text(fmt(shownTime)).font(.system(size: 11, design: .monospaced)).foregroundColor(.white).frame(width: 42, alignment: .leading)
                            Slider(value: Binding(get: { shownTime }, set: { v in dragging = true; dragValue = v }), in: 0...max(1, ctl.duration), onEditingChanged: { ed in
                                dragging = ed
                                if !ed { ctl.seek(dragValue) }
                            }).tint(.white)
                            Text(fmt(ctl.duration)).font(.system(size: 11, design: .monospaced)).foregroundColor(.white).frame(width: 42, alignment: .trailing)
                        }
                        HStack(spacing: 0) {
                            Button { switchTo(-1) } label: { VStack(spacing: 3) { Image(systemName: "backward.end.fill").font(.system(size: 15)); Text("上一集").font(.ae(size: 10.5)) }.foregroundColor(hasPrev ? .white : .white.opacity(0.32)).frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.plain).disabled(!hasPrev)
                            Button { ctl.seek(max(0, ctl.current - 15)) } label: { VStack(spacing: 3) { Image(systemName: "gobackward.15").font(.system(size: 16)); Text("后退15秒").font(.ae(size: 10.5)) }.foregroundColor(.white).frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.plain)
                            Button { switchTo(1) } label: { VStack(spacing: 3) { Image(systemName: "forward.end.fill").font(.system(size: 15)); Text("下一集").font(.ae(size: 10.5)) }.foregroundColor(hasNext ? .white : .white.opacity(0.32)).frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.plain).disabled(!hasNext)
                        }
                        HStack(spacing: 0) {
                            actBtn(icon: liked ? "hand.thumbsup.fill" : "hand.thumbsup", text: likeCountText) { liked = HongguoLocalStore.toggleLike(seriesID) }
                            actBtn(icon: favorited ? "star.fill" : "star", text: "本机收藏 \(favCountText)") { favorited = HongguoLocalStore.toggleFavorite(seriesID) }
                            actBtn(icon: "text.bubble", text: "评论") { showComments = true }
                            actBtn(icon: danmakuOn ? "captions.bubble.fill" : "captions.bubble", text: "弹幕 \(officialDanmaku.count)") { danmakuOn.toggle() }
                            actBtn(icon: "sparkles", text: "AI 分析") { showAI = true }
                        }
                        HStack(spacing: 8) {
                            TextField("", text: $danmakuText, prompt: Text("发一条弹幕（仅本机显示）").foregroundColor(.white.opacity(0.55))).font(.ae(size: 12.5)).foregroundColor(.white).padding(.horizontal, 12).frame(height: 34).background(Capsule().fill(Color.white.opacity(0.14)))
                            Button("发送") { sendDanmaku() }.font(.ae(size: 12.5, weight: .semibold)).foregroundColor(.white).padding(.horizontal, 14).frame(height: 34).background(Capsule().fill(AE.accentDeep)).buttonStyle(.plain).disabled(danmakuText.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }.padding(.horizontal, 14).padding(.bottom, 18).padding(.top, 24)
                    .background(LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.72)], startPoint: .top, endPoint: .bottom))
                }
                .transition(.opacity)
            }
            if !showControls && errorText.isEmpty && !loading {
                Color.clear.contentShape(Rectangle()).ignoresSafeArea().onTapGesture { withAnimation(.easeInOut(duration: 0.18)) { showControls = true } }
            }
        }
        .onAppear { screenW = geo.size.width }
        }
        .statusBarHidden(true)
        .onTapGesture { withAnimation(.easeInOut(duration: 0.18)) { showControls.toggle() } }
        .onAppear {
            liked = HongguoLocalStore.isLiked(seriesID); favorited = HongguoLocalStore.isFavorite(seriesID)
            ctl.onEnd = { if let i = all.firstIndex(where: { $0.vid == current.vid }), all.indices.contains(i + 1) { switchTo(1) } else { ctl.isPlaying = false } }
            ctl.onError = { msg in DispatchQueue.main.async { loading = false; errorText = msg } }
            beginPlayback(current); loadInfo(); loadDanmaku(current); loadLocalDanmaku()
            HongguoLocalStore.rememberWatch(title, seriesID: seriesID, episode: current.index)
        }
        .onDisappear { ctl.stop() }
        .sheet(isPresented: $showComments) { HongguoCommentsSheet(seriesID: seriesID, episode: current.index, title: title) }
        .sheet(isPresented: $showAI) { HongguoAISheet(title: title, intro: intro, episode: current.index, tags: info?.tags ?? [], episodeCount: info?.episodeCount ?? 0) }
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in tickDanmaku() }
    }

    private func actBtn(icon: String, text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { VStack(spacing: 3) { Image(systemName: icon).font(.system(size: 17)); Text(text).font(.ae(size: 9.5)).lineLimit(1) }.foregroundColor(.white).frame(maxWidth: .infinity, minHeight: 46) }.buttonStyle(.plain)
    }

    private func fmt(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "00:00" }
        let t = Int(s); return String(format: "%02d:%02d", t / 60, t % 60)
    }

    private func loadLocalDanmaku() { localDanmaku = HongguoLocalStore.danmaku(for: current.vid) }

    private func loadDanmaku(_ ep: HongguoEpisode) {
        officialDanmaku = []; flying = []; firedIds = []; nextIndex = 0
        let sid = seriesID; let vid = ep.vid
        Task {
            let rows = (try? await HongguoOfficial.danmaku(vid: vid, seriesID: sid, duration: ctl.duration > 0 ? ctl.duration : 180)) ?? []
            await MainActor.run { if current.vid == vid { officialDanmaku = rows; nextIndex = 0 } }
        }
    }

    private func tickDanmaku() {
        guard danmakuOn, ctl.isPlaying else { return }
        let nowMs = Int(shownTime * 1000)
        // 官方弹幕：到点就发射（窗口 100ms~1.2s 内未发过的）
        var guardCount = 0
        while nextIndex < officialDanmaku.count && guardCount < 8 {
            let dm = officialDanmaku[nextIndex]
            if dm.timeMs <= nowMs + 350 {
                if dm.timeMs >= nowMs - 2000 && !firedIds.contains(dm.id) {
                    firedIds.insert(dm.id)
                    let y = CGFloat(80 + (abs(dm.id.hashValue) % 6) * 30)
                    flying.append(HGFlying(id: "o-" + dm.id, text: dm.text, y: y))
                }
                nextIndex += 1; guardCount += 1
            } else { break }
        }
        // 本机弹幕：按时间循环撒（每 6 秒一条）
        if !localDanmaku.isEmpty {
            let slot = Int(shownTime / 6.0)
            let key = "l-\(slot)"
            if !firedIds.contains(key) {
                firedIds.insert(key)
                let txt = localDanmaku[slot % localDanmaku.count]
                flying.append(HGFlying(id: key + "-\(UUID().uuidString.prefix(4))", text: txt, y: CGFloat(80 + (slot % 5) * 30)))
            }
        }
        // 清理飞出屏幕的
        if flying.count > 24 { flying = Array(flying.suffix(24)) }
    }

    private func sendDanmaku() {
        let t = danmakuText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        danmakuText = ""
        danmakuOn = true
        HongguoLocalStore.addDanmaku(t, for: current.vid)
        localDanmaku = HongguoLocalStore.danmaku(for: current.vid)
        flying.append(HGFlying(id: "mine-\(UUID().uuidString.prefix(6))", text: t, y: 96))
    }

    private func loadInfo() {
        Task {
            if let d = try? await HongguoAPI.fetchDetail(seriesID: seriesID) { await MainActor.run { info = d } }
        }
    }

    private func beginPlayback(_ ep: HongguoEpisode) {
        loading = true; errorText = ""
        ctl.load(ep.mp4)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { if current.vid == ep.vid { loading = false } }
    }

    private func switchTo(_ off: Int) {
        let j = idx + off
        guard all.indices.contains(j) else { return }
        current = all[j]
        loadDanmaku(current); loadLocalDanmaku()
        HongguoLocalStore.rememberWatch(title, seriesID: seriesID, episode: current.index)
        beginPlayback(current)
    }

    private func close() {
        ctl.stop()
        if all.indices.contains(idx + 1) { UserDefaults.standard.set("\(title)|\(all[idx + 1].vid)", forKey: "aevisHongguoLastWatched") }
        onClose()
    }
}
