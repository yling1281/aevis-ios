import Foundation
import CryptoKit
import Security
import UIKit

// MARK: - 米家云端（按公开的小米账号 / MIoT 云协议在客户端直连实现）
//
// 安全约定：
//   - 账号凭据（userId / serviceToken / ssecurity）只存本机 Keychain（仅本机、不参与备份同步），
//     **不经过 Aevis 服务器、不写日志、不做 iCloud 同步**；
//   - 请求走 HTTPS（api.io.mi.com），全程 RC4 加密传输（与米家官方 App 同一套算法）；
//   - 扫码登录获取的 token 只用于拉设备列表与 MIoT 属性读写，cookie 登录的「手环/运动健康云端数据」暂未实现。

// MARK: - 模型

/// 米家云端账号。三个字段都是敏感凭据，只在内存与 Keychain 中出现。
struct XiaomiCloudAccount: Codable, Equatable {
    var userId: String
    var serviceToken: String
    var ssecurity: String
    /// 仅用于阅读的备注（如「小米账号」）
    var name: String = "小米账号"
    /// 0 = 中国大陆
    var country: String = "cn"
}

/// 米家云端家庭。
struct XiaomiHome: Identifiable, Equatable {
    let id: String
    let name: String
    let owner: String
}

/// 米家云端设备（列表接口返回的字段精简版）。
struct XiaomiCloudDevice: Identifiable, Equatable {
    let did: String
    let name: String
    let model: String
    let homeId: String
    let homeName: String
    let owner: String
    let isOnline: Bool
    let localip: String
    let mac: String
    let token: String
    let category: String
    let parentId: String?
    /// 米家官方 App 里显示的房间名（可能为空）
    let roomName: String

    var id: String { did }
    var hasLocalToken: Bool { token.count == 32 && token.allSatisfy { $0.isHexDigit } }
}

enum XiaomiCloudError: LocalizedError {
    case notLoggedIn
    case http(Int, String)
    case badResponse(String)
    case crypto
    case network(String)
    case timeout
    case cancelled

    var errorDescription: String? {
        switch self {
        case .notLoggedIn: return "还没有登录米家云端账号"
        case .http(let code, let msg): return "米家服务器返回 HTTP \(code)\(msg.isEmpty ? "" : "：\(msg)")"
        case .badResponse(let s): return "米家返回内容无法解析：\(s)"
        case .crypto: return "密钥或签名计算失败（本地）"
        case .network(let s): return "网络错误：\(s)"
        case .timeout: return "米家服务器没有在预期时间内响应"
        case .cancelled: return "已取消"
        }
    }
}

// MARK: - 底层加密：RC4（小米用自定义方式丢弃前 1024 字节密钥流）

enum XiaomiRC4 {
    /// RC4：先丢弃前 1024 字节密钥流，再对 data 逐字节异或（米家云端加密/解密同函数）。
    static func crypt(data: Data, key: Data, drop: Int = 1024) -> Data {
        guard !key.isEmpty else { return Data() }
        var s = [UInt8](repeating: 0, count: 256)
        for i in 0..<256 { s[i] = UInt8(i) }
        var j: UInt8 = 0
        for i in 0..<256 {
            j = j &+ s[i] &+ key[i % key.count]
            s.swapAt(i, Int(j))
        }
        var i: UInt8 = 0
        j = 0
        var left = drop
        var out = Data(capacity: data.count)
        for b in data {
            // 生成下一字节流；丢弃的前 drop 个不产出
            var gen: UInt8 = 0
            var done = false
            while !done {
                i = i &+ 1
                j = j &+ s[Int(i)]
                s.swapAt(Int(i), Int(j))
                let k = s[Int(s[Int(i)] &+ s[Int(j)])]
                if left > 0 { left -= 1 } else { gen = k; done = true }
            }
            out.append(b ^ gen)
        }
        return out
    }
}

// MARK: - 小米云 API 客户端（每个实例持有一个账号，线程安全靠不可变字段）

final class XiaomiCloudClient: @unchecked Sendable {
    let account: XiaomiCloudAccount

    /// 每次请求随机生成一个 UA 里的 agent 后缀，降低被风控概率（与参考实现一致）。
    private static let uaAgent: String = {
        let lower = (0..<18).map { _ in Character(UnicodeScalar(UInt8.random(in: 97...122))) }
        let upper = (0..<13).map { _ in Character(UnicodeScalar(UInt8.random(in: 65...69))) }
        return String(lower) + "-" + String(upper) + " APP/com.xiaomi.mihome APPV/10.5.201"
    }()

    init(account: XiaomiCloudAccount) {
        self.account = account
    }

    var apiBase: String {
        let c = account.country.lowercased()
        if c.isEmpty || c == "cn" { return "https://api.io.mi.com/app" }
        return "https://\(c).api.io.mi.com/app"
    }

    // MARK: 签名

    private static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    private static func base64(_ data: Data) -> String { data.base64EncodedString() }

    private static func randomNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, 8, &bytes)
        var d = Data(bytes)
        let minutes = UInt32(Date().timeIntervalSince1970 / 60)
        d.append(UInt8((minutes >> 24) & 0xff))
        d.append(UInt8((minutes >> 16) & 0xff))
        d.append(UInt8((minutes >> 8) & 0xff))
        d.append(UInt8(minutes & 0xff))
        return base64(d)
    }

    private static func signedNonce(ssecurity: String, nonce: String) throws -> String {
        guard let sec = Data(base64Encoded: ssecurity), let non = Data(base64Encoded: nonce) else {
            throw XiaomiCloudError.crypto
        }
        return base64(sha256(sec + non))
    }

    /// SHA1(f"{METHOD.upper()}&{path}&k=v&...&signed_nonce}") → base64
    private static func signature(method: String, url: String, signedNonce: String, params: [String: String]) -> String {
        let path: String
        if let r = url.range(of: "com") {
            path = String(url[r.upperBound...]).replacingOccurrences(of: "/app/", with: "/")
        } else {
            path = url
        }
        var parts: [String] = [method.uppercased(), path]
        for k in params.keys.sorted() { parts.append("\(k)=\(params[k] ?? "")") }
        parts.append(signedNonce)
        let str = parts.joined(separator: "&")
        let digest = Insecure.SHA1.hash(data: Data(str.utf8))
        return base64(Data(digest))
    }

    /// 与参考实现逐步对齐的加密参数生成：
    /// 1) 对明文 params 求一次签名 rc4_hash__；
    /// 2) 把明文 params 每个值 RC4 加密 → 得到加密字段；
    /// 3) 对 rc4_hash__ 本身也 RC4 加密后作为字段；
    /// 4) 用「加密后的全部字段（含 rc4_hash__ 密文）」再签一次得到 signature；
    /// 5) 附加明文 ssecurity 与 _nonce。
    private func encryptParams(url: String, signedNonce: String, nonce: String, plain: [String: String]) throws -> [String: String] {
        guard let keyData = Data(base64Encoded: signedNonce) else { throw XiaomiCloudError.crypto }
        func enc(_ s: String) -> String { XiaomiCloudClient.base64(XiaomiRC4.crypt(data: Data(s.utf8), key: keyData)) }
        let rc4Hash = Self.signature(method: "POST", url: url, signedNonce: signedNonce, params: plain)
        var out: [String: String] = [:]
        for (k, v) in plain { out[k] = enc(v) }
        out["rc4_hash__"] = enc(rc4Hash)
        out["signature"] = Self.signature(method: "POST", url: url, signedNonce: signedNonce, params: out)
        out["ssecurity"] = account.ssecurity
        out["_nonce"] = nonce
        return out
    }

    // MARK: 请求

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpAdditionalHeaders = [
            "Accept-Encoding": "identity",
            "Content-Type": "application/x-www-form-urlencoded",
            "x-xiaomi-protocal-flag-cli": "PROTOCAL-HTTP2",
            "MIOT-ENCRYPT-ALGORITHM": "ENCRYPT-RC4",
        ]
        cfg.timeoutIntervalForRequest = 20
        return URLSession(configuration: cfg)
    }()

    private static func formEncoded(_ s: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private func cookieHeader() -> String {
        [
            "userId=\(account.userId)",
            "yetAnotherServiceToken=\(account.serviceToken)",
            "serviceToken=\(account.serviceToken)",
            "locale=en_GB",
            "timezone=GMT+02:00",
            "is_daylight=1",
            "dst_offset=3600000",
            "channel=MI_APP_STORE",
        ].joined(separator: "; ")
    }

    /// 加密调用一个米家云端 API：`endpoint` 形如 `/v2/homeroom/gethome`。
    /// 返回值是解密后的 JSON 顶层字典。
    func call(_ endpoint: String, data: [String: Any]) throws -> [String: Any] {
        let url = apiBase + endpoint
        let dataStr: String
        if let d = try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]),
           let s = String(data: d, encoding: .utf8) {
            dataStr = s
        } else {
            throw XiaomiCloudError.crypto
        }
        let nonce = Self.randomNonce()
        let signedNonce: String
        do { signedNonce = try Self.signedNonce(ssecurity: account.ssecurity, nonce: nonce) }
        catch { throw XiaomiCloudError.crypto }

        let fields = try encryptParams(url: url, signedNonce: signedNonce, nonce: nonce, plain: ["data": dataStr])
        let query = fields.keys.sorted().map { "\(Self.formEncoded($0))=\(Self.formEncoded(fields[$0] ?? ""))" }.joined(separator: "&")
        guard var comps = URLComponents(string: url) else { throw XiaomiCloudError.crypto }
        comps.percentEncodedQuery = query
        guard let finalURL = comps.url else { throw XiaomiCloudError.crypto }

        var req = URLRequest(url: finalURL)
        req.httpMethod = "POST"
        req.setValue(Self.uaAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader(), forHTTPHeaderField: "Cookie")
        // 参考实现把 fields 作为 query 发送（requests params=fields），body 为空。
        req.httpBody = Data()

        let box = ResponseBox()
        let sem = DispatchSemaphore(value: 0)
        let task = Self.session.dataTask(with: req) { d, r, e in
            box.data = d; box.response = r; box.error = e
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 30) == .timedOut {
            task.cancel()
            throw XiaomiCloudError.timeout
        }
        let resultData = box.data
        let resultResp = box.response
        if let e = box.error {
            let ns = e as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorTimedOut { throw XiaomiCloudError.timeout }
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { throw XiaomiCloudError.cancelled }
            throw XiaomiCloudError.network(e.localizedDescription)
        }
        guard let http = resultResp as? HTTPURLResponse, let body = resultData else {
            throw XiaomiCloudError.badResponse("空的响应")
        }
        guard http.statusCode == 200 else {
            throw XiaomiCloudError.http(http.statusCode, String(data: body.prefix(200), encoding: .utf8) ?? "")
        }
        guard let text = String(data: body, encoding: .utf8) else { throw XiaomiCloudError.badResponse("非文本响应") }
        let decKey = try Self.signedNonce(ssecurity: account.ssecurity, nonce: nonce)
        guard let keyData = Data(base64Encoded: decKey), let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            // 少数接口（如 /sts）会以明文 JSON 返回
            if let j = try? JSONSerialization.jsonObject(with: body) as? [String: Any] { return j }
            throw XiaomiCloudError.badResponse(String(text.prefix(160)))
        }
        let plain = XiaomiRC4.crypt(data: raw, key: keyData)
        guard let obj = try? JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
            throw XiaomiCloudError.badResponse(String(data: plain.prefix(160), encoding: .utf8) ?? "解密后不是 JSON")
        }
        return obj
    }

    /// dataTask 回调在后台线程写、调用线程读，用一个极小盒子隔离（semaphore 已建立 happens-before）。
    private final class ResponseBox: @unchecked Sendable {
        var data: Data?
        var response: URLResponse?
        var error: Error?
    }

    // MARK: 业务接口

    func homes() throws -> [XiaomiHome] {
        let j = try call("/v2/homeroom/gethome", data: ["fg": true, "fetch_share": true, "fetch_share_dev": true, "limit": 300, "app_ver": 7])
        guard let result = j["result"] as? [String: Any] else {
            throw XiaomiCloudError.badResponse(errorCode(j))
        }
        let list = result["homelist"] as? [[String: Any]] ?? []
        return list.compactMap { h in
            guard let id = numberString(h["id"]) else { return nil }
            return XiaomiHome(id: id, name: (h["name"] as? String) ?? "我的家", owner: numberString(h["owner"]) ?? account.userId)
        }
    }

    /// 拉取所有家庭下的设备；失败的家庭跳过（如共享家庭无权限）。返回 (设备, 被跳过的家庭数)。
    func devices() throws -> (devices: [XiaomiCloudDevice], skippedHomes: Int) {
        let hs = try homes()
        var all: [XiaomiCloudDevice] = []
        var skipped = 0
        for h in hs {
            do {
                let j = try call("/v2/home/home_device_list", data: ["home_owner": h.owner, "home_id": h.id, "limit": 200, "get_split_device": true, "support_smart_home": true])
                guard let result = j["result"] as? [String: Any] else { skipped += 1; continue }
                let list = result["device_info"] as? [[String: Any]] ?? []
                for d in list {
                    guard let did = numberString(d["did"]) else { continue }
                    let device = XiaomiCloudDevice(
                        did: did,
                        name: (d["name"] as? String) ?? "未命名设备",
                        model: (d["model"] as? String) ?? "",
                        homeId: h.id, homeName: h.name, owner: h.owner,
                        isOnline: (d["isOnline"] as? Bool) ?? ((d["isOnline"] as? NSNumber)?.boolValue ?? false),
                        localip: (d["localip"] as? String) ?? "",
                        mac: (d["mac"] as? String) ?? "",
                        token: (d["token"] as? String) ?? "",
                        category: (d["category"] as? String) ?? "",
                        parentId: numberString(d["parent_id"]),
                        roomName: (d["room_name"] as? String) ?? ""
                    )
                    all.append(device)
                }
            } catch {
                skipped += 1
            }
        }
        return (all, skipped)
    }

    // MARK: MIoT 属性读写

    struct PropResult {
        let did: String
        let siid: Int
        let piid: Int
        let code: Int
        let value: Any?
        let message: String
    }

    /// 读取一组属性。datas 每项 `["did": String, "siid": Int, "piid": Int]`。
    func getProps(_ items: [[String: Any]]) throws -> [PropResult] {
        let j = try call("/miotspec/prop/get", data: ["datas": items, "params": [] as [Any]])
        guard let result = j["result"] as? [[String: Any]] else { throw XiaomiCloudError.badResponse(errorCode(j)) }
        return result.compactMap { r in
            guard let did = numberString(r["did"]), let siid = (r["siid"] as? NSNumber)?.intValue, let piid = (r["piid"] as? NSNumber)?.intValue else { return nil }
            return PropResult(did: did, siid: siid, piid: piid, code: (r["code"] as? NSNumber)?.intValue ?? -1, value: r["value"], message: codeText((r["code"] as? NSNumber)?.intValue ?? -1))
        }
    }

    /// 写入一个属性。返回 (code, 说明)。
    func setProp(did: String, siid: Int, piid: Int, value: Any) throws -> (code: Int, message: String) {
        let j = try call("/miotspec/prop/set", data: ["datas": [["did": did, "siid": siid, "piid": piid, "value": value]]])
        guard let result = j["result"] as? [[String: Any]], let r = result.first else { throw XiaomiCloudError.badResponse(errorCode(j)) }
        let code = (r["code"] as? NSNumber)?.intValue ?? -1
        return (code, codeText(code))
    }

    /// 执行一个动作。返回 (code, 说明)。
    func action(did: String, siid: Int, aiid: Int, input: [Any]) throws -> (code: Int, message: String) {
        let j = try call("/miotspec/action", data: ["did": did, "siid": siid, "aiid": aiid, "in": input])
        guard let result = j["result"] as? [String: Any] else { throw XiaomiCloudError.badResponse(errorCode(j)) }
        let code = (result["code"] as? NSNumber)?.intValue ?? -1
        return (code, codeText(code))
    }

    private func errorCode(_ j: [String: Any]) -> String {
        var parts: [String] = []
        if let c = j["code"] { parts.append("code=\(c)") }
        if let m = j["message"] as? String, !m.isEmpty { parts.append(m) }
        return parts.isEmpty ? "缺少 result 字段" : parts.joined(separator: " ")
    }

    private func codeText(_ code: Int) -> String {
        switch code {
        case 0: return "成功"
        case -40001: return "设备离线或未响应"
        case -40002: return "属性不存在"
        case -40003: return "设备不支持该操作"
        case -70401000: return "云服务暂时不可用"
        case -70401001: return "云端超时"
        default: return code < 0 ? "失败（code=\(code)）" : "成功"
        }
    }
}

/// 把 JSON 里的数字/字符串统一成字符串。
func numberString(_ v: Any?) -> String? {
    if let s = v as? String { return s.isEmpty ? nil : s }
    if let n = v as? NSNumber { return n.stringValue }
    return nil
}

// MARK: - 账号存储（Keychain）与登录态

@MainActor
final class XiaomiCloudCenter: ObservableObject {
    static let shared = XiaomiCloudCenter()

    private let service = "com.aevis.xiaomi.cloud"
    private let accountKey = "session"

    @Published private(set) var account: XiaomiCloudAccount?
    @Published private(set) var homes: [XiaomiHome] = []
    @Published private(set) var devices: [XiaomiCloudDevice] = []
    @Published var lastError: String = ""
    @Published private(set) var loading = false
    @Published private(set) var lastSync: Date?
    @Published private(set) var skippedHomes = 0

    private init() { loadAccount() }

    var isLoggedIn: Bool { account != nil }

    func loadAccount() {
        guard let raw = Keychain.read(service: service, account: accountKey),
              let data = raw.data(using: .utf8),
              let acc = try? JSONDecoder().decode(XiaomiCloudAccount.self, from: data) else {
            account = nil
            return
        }
        account = acc
    }

    /// 登录成功后保存会话并立即拉一次设备列表。凭据只写 Keychain。
    func saveSession(_ acc: XiaomiCloudAccount) {
        if let data = try? JSONEncoder().encode(acc), let s = String(data: data, encoding: .utf8) {
            Keychain.write(service: service, account: accountKey, value: s)
        }
        account = acc
        homes = []
        devices = []
        lastError = ""
        lastSync = nil
    }

    func logout() {
        Keychain.delete(service: service, account: accountKey)
        account = nil
        homes = []
        devices = []
        lastError = ""
        lastSync = nil
        skippedHomes = 0
    }

    /// 刷新家庭与设备列表。`force` 为 false 时 60 秒内不重复拉取。
    func refresh(force: Bool = false) async {
        guard let acc = account else { lastError = "还没有登录米家云端账号"; return }
        if loading { return }
        if !force, let t = lastSync, Date().timeIntervalSince(t) < 60, !devices.isEmpty { return }
        loading = true
        lastError = ""
        defer { loading = false }
        let client = XiaomiCloudClient(account: acc)
        do {
            let res = try await Task.detached(priority: .userInitiated) { () -> (homes: [XiaomiHome], devices: [XiaomiCloudDevice], skipped: Int) in
                let hs = try client.homes()
                let (ds, skipped) = try client.devices()
                return (hs, ds, skipped)
            }.value
            homes = res.homes
            devices = res.devices
            skippedHomes = res.skipped
            lastSync = Date()
        } catch {
            lastError = (error as? XiaomiCloudError)?.errorDescription ?? error.localizedDescription
        }
    }

    func device(named raw: String) -> XiaomiCloudDevice? {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return nil }
        if let exact = devices.first(where: { $0.name == q }) { return exact }
        let lower = q.lowercased()
        if let ci = devices.first(where: { $0.name.lowercased() == lower || $0.did == q }) { return ci }
        return devices.first(where: { $0.name.lowercased().contains(lower) || $0.model.lowercased().contains(lower) })
    }

    /// 给 UI 与 AI 工具用的统一入口：读属性。
    func readProp(did: String, siid: Int, piid: Int) async -> (ok: Bool, text: String) {
        guard let acc = account else { return (false, "还没有登录米家云端账号。请打开 Aevis「设置 → 连接器 → 米家账号」用米家 App 扫码登录。") }
        let client = XiaomiCloudClient(account: acc)
        do {
            let r = try await Task.detached(priority: .userInitiated) { try client.getProps([["did": did, "siid": siid, "piid": piid]]) }.value
            guard let first = r.first else { return (false, "米家没有返回结果") }
            if first.code == 0 {
                return (true, describeValue(first.value))
            }
            return (false, "读取失败：\(first.message)")
        } catch {
            return (false, (error as? XiaomiCloudError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func writeProp(did: String, siid: Int, piid: Int, value: Any) async -> (ok: Bool, text: String) {
        guard let acc = account else { return (false, "还没有登录米家云端账号。请打开 Aevis「设置 → 连接器 → 米家账号」用米家 App 扫码登录。") }
        let client = XiaomiCloudClient(account: acc)
        do {
            let r = try await Task.detached(priority: .userInitiated) { try client.setProp(did: did, siid: siid, piid: piid, value: value) }.value
            return (r.code == 0, r.code == 0 ? "已写入并生效" : "写入失败：\(r.message)")
        } catch {
            return (false, (error as? XiaomiCloudError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func describeValue(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        if let b = v as? Bool { return b ? "true" : "false" }
        if let arr = v as? [Any] { return arr.map { describeValue($0) }.joined(separator: ", ") }
        return v.map { String(describing: $0) } ?? "（空）"
    }

    // MARK: AI 工具入口（mihomeCloud 分类）

    /// 列出云端设备（不含 token 等敏感字段）。
    func toolDevices() async -> String {
        guard isLoggedIn else { return "还没有登录米家云端账号。请让用户打开 Aevis「设置 → 连接器 → 米家账号（云端）」，用米家 App 扫码登录后再试。" }
        if devices.isEmpty || Date().timeIntervalSince(lastSync ?? .distantPast) > 60 { await refresh(force: true) }
        if devices.isEmpty { return lastError.isEmpty ? "米家云端没有读到设备。" : "拉取米家云端设备失败：\(lastError)" }
        var lines = ["米家云端设备（共 \(devices.count) 台，来自 \(homes.count) 个家庭）："]
        for d in devices {
            lines.append("- \(d.name)｜型号 \(d.model.isEmpty ? "未知" : d.model)｜\(d.isOnline ? "在线" : "离线")｜家庭 \(d.homeName)\(d.roomName.isEmpty ? "" : " / \(d.roomName)")")
        }
        lines.append("操作用 device 名称传上面列出的设备名即可（did 内部使用，不要向用户展示）。")
        return lines.joined(separator: "\n")
    }

    func resolveDevice(_ raw: String) async -> XiaomiCloudDevice? {
        if devices.isEmpty || Date().timeIntervalSince(lastSync ?? .distantPast) > 60 { await refresh(force: true) }
        return device(named: raw)
    }

    func toolRead(device raw: String, siid: Int, piid: Int) async -> String {
        guard isLoggedIn else { return "还没有登录米家云端账号，请让用户到「设置 → 连接器 → 米家账号（云端）」扫码登录。" }
        guard let d = await resolveDevice(raw) else { return "没有找到叫「\(raw)」的云端设备。请先调用 mihome_cloud_devices 查看可用设备与准确名称。" }
        if !d.isOnline { return "设备「\(d.name)」当前离线，云端无法读取。可以如实告诉用户设备离线。" }
        let r = await readProp(did: d.did, siid: siid, piid: piid)
        return r.ok ? "「\(d.name)」siid=\(siid) piid=\(piid) 当前值：\(r.text)" : "读取「\(d.name)」属性失败：\(r.text)"
    }

    func toolWrite(device raw: String, siid: Int, piid: Int, value: Any) async -> String {
        guard isLoggedIn else { return "还没有登录米家云端账号，请让用户到「设置 → 连接器 → 米家账号（云端）」扫码登录。" }
        guard let d = await resolveDevice(raw) else { return "没有找到叫「\(raw)」的云端设备。请先调用 mihome_cloud_devices 查看可用设备与准确名称。" }
        if !d.isOnline { return "设备「\(d.name)」当前离线，云端无法写入。可以如实告诉用户设备离线。" }
        let r = await writeProp(did: d.did, siid: siid, piid: piid, value: value)
        return r.ok ? "已向「\(d.name)」写入 siid=\(siid) piid=\(piid) 新值，设备返回成功。" : "写入「\(d.name)」属性失败：\(r.text)"
    }

    func toolAction(device raw: String, siid: Int, aiid: Int, input: [Any]) async -> String {
        guard isLoggedIn, let acc = account else { return "还没有登录米家云端账号，请让用户到「设置 → 连接器 → 米家账号（云端）」扫码登录。" }
        guard let d = await resolveDevice(raw) else { return "没有找到叫「\(raw)」的云端设备。请先调用 mihome_cloud_devices 查看可用设备与准确名称。" }
        if !d.isOnline { return "设备「\(d.name)」当前离线，云端无法执行动作。" }
        let client = XiaomiCloudClient(account: acc)
        let did = d.did
        do {
            let r = try await Task.detached(priority: .userInitiated) { try client.action(did: did, siid: siid, aiid: aiid, input: input) }.value
            return r.code == 0 ? "已对「\(d.name)」执行动作 siid=\(siid) aiid=\(aiid)，设备返回成功。" : "执行「\(d.name)」动作失败：\(r.message)"
        } catch {
            return "执行「\(d.name)」动作失败：\((error as? XiaomiCloudError)?.errorDescription ?? error.localizedDescription)"
        }
    }
}

// MARK: - 扫码登录（米家长轮询登录协议）

/// 一次扫码登录会话。生命周期：start() → 展示 `qrURL` 或 `loginURL` → poll() 等待用户扫码确认 → 拿到 location → 换 serviceToken → 保存。
@MainActor
final class XiaomiQrLogin: ObservableObject {
    enum State: Equatable {
        case idle
        case starting
        case waiting           // 已拿到二维码，等待扫码
        case scanned           // 已扫码，等用户在手机上点确认（协议层拿不到，只是 UI 提示）
        case exchanging        // 已确认，正在换 serviceToken
        case success
        case failed(String)
        case expired
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var qrImageURL: String = ""
    @Published private(set) var loginURL: String = ""
    /// 参考实现直接加载 `qr` 图片地址展示；如果图片加载失败，UI 可用 `loginURL` 自行生成二维码。
    private var lpURL: String = ""
    private var timeoutSeconds: Int = 300
    private var deadline: Date?
    private var pollTask: Task<Void, Never>?

    var isWaiting: Bool {
        if case .waiting = state { return true }
        return false
    }

    func start() {
        pollTask?.cancel()
        qrImageURL = ""
        loginURL = ""
        state = .starting
        pollTask = Task { [weak self] in
            await self?.run()
        }
    }

    func cancel() {
        pollTask?.cancel()
        pollTask = nil
        if state != .success { state = .idle }
    }

    private func run() async {
        do {
            let info = try await Self.fetchLoginInfo()
            try Task.checkCancellation()
            qrImageURL = info.qr
            loginURL = info.loginUrl
            lpURL = info.lp
            timeoutSeconds = info.timeout
            deadline = Date().addingTimeInterval(TimeInterval(max(60, info.timeout)))
            state = .waiting
            try await pollLoop()
        } catch is CancellationError {
            if state != .success { state = .idle }
        } catch {
            if state != .success { state = .failed((error as? XiaomiCloudError)?.errorDescription ?? error.localizedDescription) }
        }
    }

    private struct LoginInfo {
        let qr: String
        let loginUrl: String
        let lp: String
        let timeout: Int
    }

    private static func stripPrefix(_ s: String) -> Data { Data(s.replacingOccurrences(of: "&&&START&&&", with: "").utf8) }

    private static func fetchLoginInfo() async throws -> LoginInfo {
        let millis = Int(Date().timeIntervalSince1970 * 1000)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let qs = [
            ("_qrsize", "480"),
            ("qs", "?sid=xiaomiio&_json=true"),
            ("callback", "https://sts.api.io.mi.com/sts"),
            ("_hasLogo", "false"),
            ("sid", "xiaomiio"),
            ("serviceParam", ""),
            ("_locale", "zh_CN"),
            ("_dc", String(millis)),
        ].map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.1)" }.joined(separator: "&")
        guard let url = URL(string: "https://account.xiaomi.com/longPolling/loginUrl?" + qs) else { throw XiaomiCloudError.badResponse("loginUrl") }
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw XiaomiCloudError.http((resp as? HTTPURLResponse)?.statusCode ?? 0, "")
        }
        guard let text = String(data: data, encoding: .utf8), let obj = try? JSONSerialization.jsonObject(with: stripPrefix(text)) as? [String: Any],
              let qr = obj["qr"] as? String, let login = obj["loginUrl"] as? String, let lp = obj["lp"] as? String else {
            throw XiaomiCloudError.badResponse("登录二维码接口返回格式异常")
        }
        return LoginInfo(qr: qr, loginUrl: login, lp: lp, timeout: Int((obj["timeout"] as? NSNumber)?.intValue ?? 300))
    }

    private func pollLoop() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 40
        let session = URLSession(configuration: cfg)
        var scannedNoticed = false
        while !Task.isCancelled {
            if let d = deadline, Date() > d { state = .expired; return }
            var req = URLRequest(url: URL(string: lpURL)!)
            req.timeoutInterval = 40
            do {
                let (data, resp) = try await session.data(for: req)
                if let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                    guard let text = String(data: data, encoding: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: XiaomiQrLogin.stripPrefix(text)) as? [String: Any] else {
                        continue
                    }
                    // 已扫码但未确认：返回 201 / 或 code=0 但没有 location
                    guard let location = obj["location"] as? String, !location.isEmpty,
                          let userId = numberString(obj["userId"]),
                          let ssecurity = obj["ssecurity"] as? String, !ssecurity.isEmpty else {
                        if !scannedNoticed { scannedNoticed = true }
                        // 短暂等待后重试
                        try await Task.sleep(nanoseconds: 800_000_000)
                        continue
                    }
                    state = .exchanging
                    let acc = try await Self.exchange(location: location, userId: userId, ssecurity: ssecurity)
                    try Task.checkCancellation()
                    XiaomiCloudCenter.shared.saveSession(acc)
                    state = .success
                    await XiaomiCloudCenter.shared.refresh(force: true)
                    return
                } else {
                    try await Task.sleep(nanoseconds: 1_500_000_000)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                // 网络抖动：等 1.5s 再试，直到超时
                try await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        throw CancellationError()
    }

    private static func exchange(location: String, userId: String, ssecurity: String) async throws -> XiaomiCloudAccount {
        guard let url = URL(string: location) else { throw XiaomiCloudError.badResponse("location 无效") }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpCookieStorage = nil
        let session = URLSession(configuration: cfg)
        var req = URLRequest(url: url)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "content-type")
        let (data, resp) = try await session.data(for: req)
        _ = data
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw XiaomiCloudError.http((resp as? HTTPURLResponse)?.statusCode ?? 0, "")
        }
        var token = ""
        if let fields = http.allHeaderFields as? [String: Any] {
            for (_, v) in fields {
                let s = "\(v)"
                if s.contains("serviceToken=") {
                    for part in s.components(separatedBy: "; ") where part.hasPrefix("serviceToken=") {
                        token = String(part.dropFirst("serviceToken=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            }
        }
        if token.isEmpty, let setCookies = http.value(forHTTPHeaderField: "Set-Cookie") {
            for line in setCookies.components(separatedBy: "\n") {
                if let r = line.range(of: "serviceToken=") {
                    let rest = line[r.upperBound...]
                    token = String(rest.split(separator: ";").first ?? "")
                }
            }
        }
        guard !token.isEmpty else { throw XiaomiCloudError.badResponse("没有拿到 serviceToken（登录未完成）") }
        return XiaomiCloudAccount(userId: userId, serviceToken: token, ssecurity: ssecurity, name: "小米账号", country: "cn")
    }
}
