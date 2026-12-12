import Foundation
import CommonCrypto

// MARK: - 网易云音乐（客户端本地直连 music.163.com）
//
// 2026-12-12 用户要求：「网易云的那个你也要做一下」。
//
// 为什么直连而不是走自家后端：用户明确要「客户端直连、别过我们服务器」——
// 省带宽，也符合之前定的技术方向（音乐本来就不该占我们中转）。
//
// 协议来自仓库里 12 个逆向脚本（`build_user/_netease_spike*.py`）的实测结论，
// 这里**只搬结论、不再猜**：
//
// 1. 端点：`POST https://music.163.com/eapi<路径去掉 /api 前缀>`
//    —— `/api/cloudsearch/pc` → `/eapi/cloudsearch/pc`
// 2. body：表单只有一个字段 `params=<加密串>`
// 3. eapi 加密：AES-128-ECB + PKCS7 补位到 16 的倍数，key = `e82ckenh8dichen8`，
//    密文输出**大写 hex**
// 4. 明文格式：`<path>-36cd479b6b5-<json>-36cd479b6b5-<md5>`
// 5. md5 签名：`md5("nobody" + path + "use" + json + "md5forencrypt")`，小写
// 6. 头：iPhone Safari UA + `Referer: https://music.163.com/` +
//    `Cookie: os=ios; appver=8.10.90`，body 里再带一组公开的设备头（os/deviceId/appver/…）
//
// ⚠️ 这套 `os=ios; appver=8.10.90` 是**公开的游客头**，不是任何人的账号 Cookie，
//    这里不存、也不要存 MUSIC_U / __csrf。
//
// 实测（2026-12-12，`_netease_ios_verify.py` / `_netease_ios_play.py`）：
//   · cloudsearch        → code=200，5 条，songCount=270，分页 offset 生效
//   · song/enhance/url/v1→ 免费曲 code=200 拿到 mp3（128k/320k），版权锁曲 code=404 + url=null
//   · personalized/playlist → code=200，6 条推荐歌单
//   · v6/playlist/detail → code=200，102 首，trackCount=102
//
// ATS：工程 `NSAllowsArbitraryLoads=false`，而网易云回给我们的**图片和音频都是 http://**。
// 实测这些 CDN（p1/p2.music.126.net、m70x/m80x.music.126.net）**https 同样能取**，
// 所以这里统一把 `http://` 改写成 `https://`，不去动 Info.plist 的 ATS 白名单。

// MARK: - 错误

/// 第三方接口的失败语义。**别复用 `APIClient.userFacingMessage`**——
/// 那是自家后端的错误码表，套在网易云上只会输出「网络不太稳定」这种糊话（用户极其反感）。
enum NeteaseError: LocalizedError, Equatable {
    /// 请求超时
    case timeout
    /// 没网 / 连不上 / DNS 挂了
    case offline
    /// 连上了但报错（HTTP 非 200）
    case http(Int)
    /// 歌曲没有播放地址：无版权 / 需付费 / 下架
    case noCopyright
    /// 返回不是预期 JSON，或字段结构变了
    case changed
    /// 解析成功但内容是空的
    case empty

    var errorDescription: String? {
        switch self {
        case .timeout:
            return "网络不给力，稍后再试"
        case .offline:
            return "没有网络，检查一下连接"
        case .http(let code):
            return "网易云返回了错误（\(code)）"
        case .noCopyright:
            return "这首歌没有版权"
        case .changed:
            return "网易云接口变了，等更新后再试"
        case .empty:
            return "这里暂时没有内容"
        }
    }
}

// MARK: - 模型

/// 一首歌（够列表展示 + 拿播放地址用）。
struct NeteaseSong: Identifiable, Equatable {
    let id: Int64
    let name: String
    /// 多个歌手用 `/` 连（对齐网易云 App 的显示习惯）
    let artist: String
    let album: String
    /// 时长（毫秒）。网易云回 null 时是 0
    let durationMs: Int64
    let cover: URL?
    /// 网易云 `fee`：0 免费 / 1 VIP / 4 付费专辑 / 8 低码率免费。
    /// 只用来在列表上标一个「VIP」小角标，**不**作为能不能播的判据（能不能播看 `song/url`）。
    let fee: Int

    var isPaid: Bool { fee == 1 || fee == 4 }

    /// `03:47`
    var durationText: String {
        guard durationMs > 0 else { return "--:--" }
        let total = Int(durationMs / 1000)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    var seconds: Double { max(Double(durationMs) / 1000, 0) }
}

/// 推荐歌单卡片。
struct NeteasePlaylist: Identifiable, Equatable {
    let id: Int64
    let name: String
    let cover: URL?
    let trackCount: Int
    let playCount: Int

    /// `4.9 万`（网易云自己的写法，超过 1 亿才用「亿」）
    var playCountText: String {
        if playCount >= 100_000_000 { return String(format: "%.1f 亿", Double(playCount) / 100_000_000) }
        if playCount >= 10_000 { return String(format: "%.1f 万", Double(playCount) / 10_000) }
        return "\(playCount)"
    }
}

// MARK: - 缓存

/// 两个短 TTL 缓存（都在 actor 里，跨线程安全）。
///
/// - 搜索：10 分钟。同一个词反复进出页面不该每次都打网易云。
/// - 播放地址：**5 分钟**。`song/url` 回的是带时效签名的临时链接（`vuutv` 参数），
///   实测 `expi=1200`（20 分钟）就失效，缓存 5 分钟足够安全、又不至于每次点都重新取。
actor NeteaseCache {
    static let shared = NeteaseCache()

    private var search: [String: (at: Date, songs: [NeteaseSong])] = [:]
    private var urls: [Int64: (at: Date, url: URL)] = [:]
    private var lists: [String: (at: Date, playlists: [NeteasePlaylist])] = [:]
    private var details: [Int64: (at: Date, songs: [NeteaseSong])] = [:]
    /// 歌词基本不变，缓存一天；只留最近 30 首，别让缓存无限长。
    private var lyrics: [Int64: (at: Date, text: String)] = [:]

    private let searchTTL: TimeInterval = 600
    private let urlTTL: TimeInterval = 300
    private let listTTL: TimeInterval = 900

    func searchHit(_ key: String) -> [NeteaseSong]? {
        guard let row = search[key], Date().timeIntervalSince(row.at) < searchTTL else { return nil }
        return row.songs
    }

    func putSearch(_ key: String, _ songs: [NeteaseSong]) {
        search[key] = (Date(), songs)
        // 别让缓存无限长：超过 40 个关键词就把最老的一半清掉（够用，不做 LRU）
        if search.count > 40 {
            for k in search.keys.prefix(20) { search.removeValue(forKey: k) }
        }
    }

    func urlHit(_ id: Int64) -> URL? {
        guard let row = urls[id], Date().timeIntervalSince(row.at) < urlTTL else { return nil }
        return row.url
    }

    func putURL(_ id: Int64, _ url: URL) { urls[id] = (Date(), url) }

    func playlistsHit(_ key: String) -> [NeteasePlaylist]? {
        guard let row = lists[key], Date().timeIntervalSince(row.at) < listTTL else { return nil }
        return row.playlists
    }

    func putPlaylists(_ key: String, _ value: [NeteasePlaylist]) { lists[key] = (Date(), value) }

    func detailHit(_ id: Int64) -> [NeteaseSong]? {
        guard let row = details[id], Date().timeIntervalSince(row.at) < listTTL else { return nil }
        return row.songs
    }

    func putDetail(_ id: Int64, _ songs: [NeteaseSong]) { details[id] = (Date(), songs) }

    func lyricHit(_ id: Int64) -> String? {
        guard let row = lyrics[id], Date().timeIntervalSince(row.at) < 86_400 else { return nil }
        return row.text
    }

    func putLyric(_ id: Int64, _ text: String) {
        lyrics[id] = (Date(), text)
        if lyrics.count > 30 {
            for k in lyrics.keys.prefix(10) { lyrics.removeValue(forKey: k) }
        }
    }
}

// MARK: - 接口

/// 网易云客户端直连封装。四个接口，全部 `async throws`，**View 里不碰 JSON**。
///
/// ```
/// let songs = try await NeteaseAPI.search(keyword: "成全")
/// let url   = try await NeteaseAPI.songURL(id: songs[0].id)
/// let lists = try await NeteaseAPI.recommendPlaylists()
/// let songs = try await NeteaseAPI.playlistSongs(id: lists[0].id)
/// ```
enum NeteaseAPI {
    /// eapi 固定 key（公开的，网易云官方客户端里写死的那一个）
    private static let eapiKey = "e82ckenh8dichen8"
    /// 分隔符，也是官方客户端写死的
    private static let separator = "-36cd479b6b5-"
    private static let base = "https://music.163.com"
    /// 游客头：iOS 端版本号。**不是账号凭据**。
    private static let guestCookie = "os=ios; appver=8.10.90"
    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"

    /// 独立 session：网易云不认我们自家线路/证书锁定那一套，不能复用 `APIClient` 的 session。
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpAdditionalHeaders = ["Accept-Language": "zh-CN,zh;q=0.9"]
        return URLSession(configuration: cfg)
    }()

    // MARK: 搜索

    /// 搜歌。`offset` 是分页用的（每页 `limit` 首）。
    static func search(keyword: String, limit: Int = 30, offset: Int = 0) async throws -> [NeteaseSong] {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let key = "\(q)|\(limit)|\(offset)"
        if let hit = await NeteaseCache.shared.searchHit(key) { return hit }

        let json = try await eapi("/api/cloudsearch/pc", [
            "s": q, "type": 1, "limit": limit, "offset": offset, "total": true
        ])
        guard let result = json["result"] as? [String: Any] else { throw NeteaseError.changed }
        let rows = (result["songs"] as? [[String: Any]]) ?? []
        let songs = rows.compactMap(parseSong)
        // 网易云搜不到时回的是 `songCount=0` + 没有 songs：这是「空」，不是「接口坏了」
        if songs.isEmpty, (number(result["songCount"]) ?? 0) > 0 { throw NeteaseError.changed }
        await NeteaseCache.shared.putSearch(key, songs)
        return songs
    }

    // MARK: 播放地址

    /// 拿一个能直接喂给 `AVPlayer` 的地址。
    ///
    /// - 返回 `url == null` 或 `code == 404` → `.noCopyright`（无版权 / 需付费 / 下架），
    ///   调用方负责提示「这首歌没有版权」，**不要当成网络错误**。
    /// - 地址有时效性，所以这里缓存 5 分钟；过期后重新取。
    static func songURL(id: Int64, level: String = "exhigh") async throws -> URL {
        if let hit = await NeteaseCache.shared.urlHit(id) { return hit }

        let json = try await eapi("/api/song/enhance/player/url/v1", [
            "ids": "[\(id)]", "level": level, "encodeType": "mp3"
        ])
        guard let rows = json["data"] as? [[String: Any]] else { throw NeteaseError.changed }
        guard let first = rows.first else { throw NeteaseError.changed }
        // 没有 url 就是没版权，这是正常业务结果，不算「接口变了」
        guard let raw = first["url"] as? String, !raw.isEmpty else { throw NeteaseError.noCopyright }
        guard let url = httpsURL(raw) else { throw NeteaseError.changed }
        await NeteaseCache.shared.putURL(id, url)
        return url
    }

    // MARK: 推荐歌单

    /// 推荐歌单（无需登录）。网易云自己按游客给一份。
    static func recommendPlaylists(limit: Int = 10) async throws -> [NeteasePlaylist] {
        let key = "personalized|\(limit)"
        if let hit = await NeteaseCache.shared.playlistsHit(key) { return hit }

        let json = try await eapi("/api/personalized/playlist", [
            "limit": limit, "total": true, "n": 1000
        ])
        guard let rows = json["result"] as? [[String: Any]] else {
            // 未登录时极少数情况下 `result` 会被换成别的结构 → 明确报「接口变了」
            throw NeteaseError.changed
        }
        let lists = rows.compactMap(parsePlaylist)
        await NeteaseCache.shared.putPlaylists(key, lists)
        return lists
    }

    // MARK: 歌单曲目

    /// 歌单里的歌。
    ///
    /// 用 `v6/playlist/detail`：比 v3 多回 `trackCount`，且 `tracks` 就是完整的（实测 102/102）。
    /// 上千首的超大歌单网易云会截断 `tracks`，只给 `trackIds` —— 那种情况这里返回已拿到的部分，
    /// 不额外再打 `song/detail`（这一轮先不做，留在风险里）。
    static func playlistSongs(id: Int64, limit: Int = 1000) async throws -> [NeteaseSong] {
        if let hit = await NeteaseCache.shared.detailHit(id) { return hit }

        let json = try await eapi("/api/v6/playlist/detail", ["id": id, "n": limit, "s": 8])
        guard let playlist = json["playlist"] as? [String: Any] else { throw NeteaseError.changed }
        let rows = (playlist["tracks"] as? [[String: Any]]) ?? []
        let songs = rows.compactMap(parseSong)
        await NeteaseCache.shared.putDetail(id, songs)
        return songs
    }

    // MARK: 歌词（LRC 原文）

    /// 拿歌词的 LRC 原文。纯音乐 / 无版权时网易云回 `nolyric` 或空串 —— 都当「没有歌词」，
    /// 返回空串而不是抛错，调用方只需要判断 `isEmpty`。
    static func lyric(id: Int64) async throws -> String {
        if let hit = await NeteaseCache.shared.lyricHit(id) { return hit }

        let json = try await eapi("/api/song/lyric", ["id": id, "lv": -1, "kv": -1, "tv": -1])
        if let flag = number(json["nolyric"]), flag == 1 { return "" }
        guard let lrc = json["lrc"] as? [String: Any] else {
            // `uncollected`（未收录歌词）也走到这里
            return ""
        }
        let text = (lrc["lyric"] as? String) ?? ""
        if !text.isEmpty { await NeteaseCache.shared.putLyric(id, text) }
        return text
    }

    // MARK: - eapi 传输
    /// 打一次 eapi 端点，返回解析好的顶层 JSON。
    private static func eapi(_ path: String, _ payload: [String: Any]) async throws -> [String: Any] {
        var body = payload
        body["header"] = headerBlock()

        // 序列化必须**和加密用的是同一段文本**：md5 签的是这段文本本身，
        // 所以 `.sortedKeys` 只是为了稳定（同一份 payload 每次生成同样的密文，便于排查）。
        let jsonData: Data
        do {
            jsonData = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        } catch {
            throw NeteaseError.changed
        }
        guard let text = String(data: jsonData, encoding: .utf8) else { throw NeteaseError.changed }

        let digest = md5Hex("nobody" + path + "use" + text + "md5forencrypt")
        let plain = path + separator + text + separator + digest
        guard let hex = aesECBHex(plain) else { throw NeteaseError.changed }

        // `/api/xxx` → `/eapi/xxx`
        let eapiPath = "/eapi" + String(path.dropFirst(4))
        guard let url = URL(string: base + eapiPath) else { throw NeteaseError.changed }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        req.setValue(guestCookie, forHTTPHeaderField: "Cookie")
        req.setValue("ios", forHTTPHeaderField: "os")
        req.setValue("8.10.90", forHTTPHeaderField: "appver")
        req.setValue("2081090", forHTTPHeaderField: "versioncode")
        req.httpBody = Data(("params=" + hex).utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw mapError(error)
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NeteaseError.http(http.statusCode)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let dict = obj as? [String: Any] else {
            throw NeteaseError.changed
        }
        // 顶层 code 不为 200 只有几种：登录态失效（这里没登录）、被限流、参数不对
        if let code = number(dict["code"]), code != 200, code != 0 {
            throw NeteaseError.http(Int(code))
        }
        return dict
    }

    /// 公开设备头（`_netease_spike11.py` 里那组）。`deviceId` 按安装生成一次并持久化，
    /// 只是让服务端觉得这是个固定设备，**不含任何账号信息**。
    private static func headerBlock() -> [String: Any] {
        ["osver": "17.0",
         "deviceId": deviceID,
         "appver": "8.10.90",
         "versioncode": "2081090",
         "mobilename": "iPhone14,3",
         "buildver": "1799200000",
         "resolution": "1170x2532",
         "__csrf": "",
         "os": "ios",
         "channel": "",
         "requestId": "0_\(Int(Date().timeIntervalSince1970))"]
    }

    private static let deviceID: String = {
        let key = "aevisNeteaseDeviceID"
        if let v = UserDefaults.standard.string(forKey: key), !v.isEmpty { return v }
        let v = UUID().uuidString
        UserDefaults.standard.set(v, forKey: key)
        return v
    }()

    // MARK: - 加解密

    /// AES-128-ECB + PKCS7 → 大写 hex。失败返回 nil（key 固定，正常不会失败）。
    ///
    /// 用 `CommonCrypto` 而不是 CryptoKit：CryptoKit 没有 ECB 模式，网易云这套就是 ECB。
    private static func aesECBHex(_ plain: String) -> String? {
        let keyBytes = Array(eapiKey.utf8)
        let data = Array(plain.utf8)
        guard !data.isEmpty, keyBytes.count == kCCKeySizeAES128 else { return nil }

        // 输出上限 = 输入 + 一个 block（PKCS7 最多补 16 字节）
        var out = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let status = CCCrypt(CCOperation(kCCEncrypt),
                             CCAlgorithm(kCCAlgorithmAES),
                             CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode),
                             keyBytes, keyBytes.count,
                             nil,                       // ECB 不用 IV
                             data, data.count,
                             &out, out.count,
                             &moved)
        guard status == kCCSuccess else { return nil }
        return out.prefix(moved).map { String(format: "%02X", $0) }.joined()
    }

    /// 小写 md5 hex（签名用）
    ///
    /// `CC_MD5` 在 iOS 13+ 被标了 deprecated（"use CryptoKit"），但 CryptoKit 没有 MD5；
    /// 网易云这套签名就是 md5，所以继续用 CommonCrypto，最多一条 deprecation 警告，不影响编译。
    private static func md5Hex(_ text: String) -> String {
        let data = Array(text.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        CC_MD5(data, CC_LONG(data.count), &digest)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 解析

    /// `http://` → `https://`（ATS 不放行明文，而这些 CDN 实测 https 都能取）。
    private static func httpsURL(_ raw: String) -> URL? {
        var s = raw
        if s.hasPrefix("http://") { s = "https://" + s.dropFirst("http://".count) }
        return URL(string: s)
    }

    fileprivate static func parseSong(_ d: [String: Any]) -> NeteaseSong? {
        guard let id = int64(d["id"]), id > 0 else { return nil }
        guard let name = d["name"] as? String, !name.isEmpty else { return nil }
        // 新版字段是 ar / al；老版是 artists / album。两个都认，接口改字段时不至于整页空。
        let artists = (d["ar"] as? [[String: Any]]) ?? (d["artists"] as? [[String: Any]]) ?? []
        let artist = artists.compactMap { $0["name"] as? String }.joined(separator: "/")
        let album = (d["al"] as? [String: Any]) ?? (d["album"] as? [String: Any]) ?? [:]
        let pic = (album["picUrl"] as? String) ?? ""
        return NeteaseSong(
            id: id,
            name: name,
            artist: artist.isEmpty ? "未知歌手" : artist,
            album: (album["name"] as? String) ?? "",
            durationMs: int64(d["dt"]) ?? int64(d["duration"]) ?? 0,
            cover: httpsURL(pic),
            fee: Int(int64(d["fee"]) ?? 0)
        )
    }

    private static func parsePlaylist(_ d: [String: Any]) -> NeteasePlaylist? {
        guard let id = int64(d["id"]), id > 0 else { return nil }
        guard let name = d["name"] as? String, !name.isEmpty else { return nil }
        return NeteasePlaylist(
            id: id,
            name: name,
            cover: httpsURL((d["picUrl"] as? String) ?? (d["coverImgUrl"] as? String) ?? ""),
            trackCount: Int(int64(d["trackCount"]) ?? 0),
            playCount: Int(int64(d["playCount"]) ?? 0)
        )
    }

    private static func int64(_ any: Any?) -> Int64? {
        if let n = any as? NSNumber { return n.int64Value }
        if let s = any as? String { return Int64(s) }
        return nil
    }

    private static func number(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }

    /// 网络错误 → 人能看懂的三种说法（超时 / 没网 / 其它）。
    private static func mapError(_ error: Error) -> NeteaseError {
        if let e = error as? NeteaseError { return e }
        guard let urlError = error as? URLError else { return .offline }
        switch urlError.code {
        case .timedOut:
            return .timeout
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
             .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed:
            return .offline
        default:
            return .http(urlError.errorCode)
        }
    }
}
