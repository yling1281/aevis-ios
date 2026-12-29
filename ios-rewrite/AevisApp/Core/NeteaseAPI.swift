import Foundation
import Combine
import CommonCrypto
import Security
import CoreImage
import ImageIO
import UIKit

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
// ⚠️ 这套 `os=ios; appver=8.10.90` 是**公开的游客头**，不是任何人的账号 Cookie。
//
// 7. 登录（2026-12-12 加）：用户原话「APP 内就是本地那个…等于就是直接去获取登录态，
//    这里面的所有东西都是本地的，不经过服务器」。所以四种登录全部**客户端直连**：
//    · App 内 WKWebView 打开网易官方登录页（移动 UA）→ 读 cookie 里的 `MUSIC_U`
//    · App 内 WKWebView 打开 PC 版登录页（桌面 UA）→ 页面自己出二维码
//    · 原生手机号 + 短信验证码（`/weapi/sms/captcha/sent` + `/weapi/login/cellphone`）
//    · 原生扫码（`/weapi/login/qrcode/unikey` + `client/login` 轮询，自己画二维码）
//    登录态只落本机 `UserDefaults`（`activeCookie`），**永远不经过我们自己的后端**。
//    没登录时 `activeCookie == guestCookie`，游客路径一字未变。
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
    /// 接口明确回了业务码（登录相关最常见：400 参数错 / 503 操作频繁 / -460 风控）
    ///
    /// `message` 是网易云**原样**的提示语，界面直接显示，**不许糊成「网络错误」**
    /// （用户原话：「必须把服务端 msg 原样显示给用户」）。
    case server(code: Int, message: String)
    /// 风控（`-460` 网络环境存在风险 / `-462` 要求行为验证 / `8821` 登录过于频繁 /
    /// message 里带「风险」「频繁」「验证」）。**语义上和 `.server` 分开**，
    /// 因为界面要给的下一步不一样：不是「再试一次」，而是「改用官方网页登录」。
    case risk(code: Int, message: String)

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
        case .server(_, let message):
            return message.isEmpty ? "网易云拒绝了这次请求" : message
        case .risk(let code, let message):
            // -2 = 本地判定「过了验证但没拿到登录态」；429 = 我们后端已经写好的人话
            // （「网易云判定这次登录环境有风险」）。这两种文案直接用，别再套一层风控话术。
            if code == -2 || code == 429 { return message }
            // 人话先说清楚「不是你的号有问题」，再给唯一有效的出路。
            // 服务端原话（「检测到您的网络环境存在风险」）附在后面，不隐藏。
            let tail = message.isEmpty ? "" : "（网易云原话：\(message)）"
            return "网易云判定这次登录环境有风险，不是号码的问题。\(tail)"
        }
    }

    /// 风控类错误：界面要换成「改用官方网页登录」这条路
    var isRisk: Bool {
        if case .risk = self { return true }
        return false
    }

    /// 只有「通道本身坏了」才值得换另一套协议再试一次；
    /// 风控 / 业务码不重试——换个通道照样被判风险，只是把风控次数刷高。
    var allowsProtocolFallback: Bool {
        switch self {
        case .changed, .http, .timeout, .offline, .empty: return true
        case .server, .risk, .noCopyright: return false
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

    /// 这首歌来自哪个音源（2026-12-16 多音源）。默认网易云 —— 现有 `NeteaseAPI` 解析出来的
    /// 全是 `.netease`；其它音源的 provider 返回的结果由 `MusicSourceRouter` 统一打标。
    var source: MusicSource = .netease

    /// 源内字符串 id（QQ `songmid` / 酷狗 `FileHash` / 汽水 `track_id`）。
    /// 直连音源取播放地址 / 歌词都用它；网易云 / 本地音频留空 → 用 `id`（Int64）。
    var sourceID: String = ""

    /// 可分享 / 可播放的唯一判据（2026-12-29）：网易云看正数 `id`；QQ / 酷狗 / 汽水看源内 `sourceID`。
    /// 旧代码多处写 `id > 0`，而这三家的 `id` 是 `MusicDirectParse.stableID` 的**稳定负摘要** →
    /// 「酷狗分享不了」「非网易云卡片点开播不了」。统一走这里，别再散落判断。
    var sourceIDOrID: String {
        if source == .netease { return id > 0 ? String(id) : "" }
        return sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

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
    /// 是不是「我收藏的」（`/api/user/playlist` 里网易云自己给的 `subscribed` 字段）。
    /// 「我的」整屏页靠它把歌单分成「我创建的」和「我收藏的」两组 —— 组错了比不分组更难看，
    /// 所以只用接口原值，不靠 `creatorId` 猜。
    var subscribed: Bool = false
    /// 歌单创建者 userId（字符串，接口里是 Int）。只做展示兜底，判定分组仍以 `subscribed` 为准。
    var creatorId: String = ""
    /// 这个歌单 / 榜单来自哪个音源（2026-12-17 汽水 / 酷狗 / QQ 推荐页）。
    /// 网易云歌单默认 `.netease`；其它音源的 `id` 是 `MusicDirectParse.stableID(sourceID)` 的负值，
    /// 点开曲目按 `source` 路由到各自 provider（不串源、不拿网易云数据冒充）。
    var source: MusicSource = .netease
    /// 源内字符串 id（汽水 playlist_id / 酷狗 global_collection_id 或 `rank|rankid|ranktype` / QQ disstid 或 `top|topId`）。
    /// 网易云留空 → 用 `id`（Int64）。
    var sourceID: String = ""

    /// `4.9 万`（网易云自己的写法，超过 1 亿才用「亿」）
    var playCountText: String {
        if playCount >= 100_000_000 { return String(format: "%.1f 亿", Double(playCount) / 100_000_000) }
        if playCount >= 10_000 { return String(format: "%.1f 万", Double(playCount) / 10_000) }
        return "\(playCount)"
    }
}

/// 网易云账号资料（「我的」整屏页顶部）。**只承载展示，不参与登录态判定**。
struct NeteaseUserDetail: Equatable {
    var nickname: String = ""
    var avatar: String = ""
    var uid: String = ""
    var follows: Int = 0
    var fans: Int = 0
    var level: Int = 0
    var listenSongs: Int = 0
    var isVip: Bool = false
}

// MARK: - 歌词文档（逐行 + 词曲信息）

/// 一条「作词 / 作曲 / 编曲 …」。
///
/// 用户原话：「你也没有搞」+ 截图里只有「作词：熊珂珂 / 作曲：熊珂珂」——
/// 那两行本来就是网易云 LRC 开头的**无时间戳文本行**（`作词 : X`），
/// 旧解析只认 `[mm:ss]`，于是把它们连同正文一起丢了。
/// 这里把它们单独抽出来，**绝不拿歌手名兜底**：没有就空着，界面不显示这一行。
struct MusicLyricCredit: Equatable, Identifiable {
    let role: String
    let text: String
    var id: String { role + "|" + text }
}

/// 一首歌的歌词文档：LRC 里 `[ti:]` / `[ar:]` 头 + 词曲信息 + 逐行歌词。
struct MusicLyricDocument: Equatable {
    /// `[ti:…]`
    var title: String = ""
    /// `[ar:…]`
    var artist: String = ""
    var credits: [MusicLyricCredit] = []
    var lines: [MusicLyricLine] = []

    var isEmpty: Bool { lines.isEmpty }

    /// `作词 熊珂珂 · 作曲 熊珂珂`（只拼真实解析到的；没有就空串，界面不显示）
    var creditSummary: String {
        credits.prefix(3).map { "\($0.role) \($0.text)" }.joined(separator: " · ")
    }

    /// 只取用户最关心的两行：作词 / 作曲
    var writerLine: String {
        let wanted = ["作词", "作曲"]
        let rows = wanted.compactMap { role in credits.first { $0.role == role } }
        return rows.map { "\($0.role)：\($0.text)" }.joined(separator: "　")
    }
}

// MARK: - 封面本地缓存（Caches/aevis-music/<key>.jpg）

/// 封面只下一次，之后**永远读本地**。
///
/// 用户原话：「这个图片你应该是本地有缓存的，实时向那边拉取是有点麻烦的」。
/// 旧版每行一个 `AsyncImage`：列表一滚就重发请求、断网直接空块。
/// 这里三层：内存 `NSCache` → 磁盘 `Caches/aevis-music/<key>.jpg` → 网络（成功即落盘）。
/// 锁屏封面 / 灵动岛小图也走这里，避免同一张图下三次。
final class MusicArtworkCache {
    static let shared = MusicArtworkCache()

    /// 列表 / 播放页默认降采样长边。网易云封面原图常见 800~1400px，
    /// 全尺寸解码后每张要 2~7 MB 位图；这里按显示尺寸只留需要的像素。
    static let defaultMaxPixel: CGFloat = 640

    private let memory = NSCache<NSString, UIImage>()
    private let io = DispatchQueue(label: "aevis.music.artwork", qos: .utility)

    /// 解码专用队列：**并发上限 4**，qos `.utility`（低优先级，绝不跟 UI 抢 CPU）。
    ///
    /// 用户报障「网易云第一次进去卡爆了」——首屏 12 张封面同时进来时，
    /// 旧版 12 个全尺寸解码会堆在同一时刻；这里把并发压在 4 个以内，
    /// 而且全部不在主线程，主线程只负责最后拿结果。
    private let decodeQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "aevis.music.decode"
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .utility
        return q
    }()

    private let dir: URL

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        dir = caches.appendingPathComponent("aevis-music", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        memory.countLimit = 80
    }

    /// 文件名只允许字母 / 数字 / 短横；其余一律转 `_`（key 由我们生成，这里只是保险）
    private func safeKey(_ key: String) -> String {
        let allowed = key.map { ch -> Character in
            (ch.isLetter || ch.isNumber || ch == "-") ? ch : "_"
        }
        return String(allowed).prefix(64).isEmpty ? "cover" : String(allowed.prefix(64))
    }

    private func fileURL(_ key: String) -> URL {
        dir.appendingPathComponent(safeKey(key) + ".jpg")
    }

    /// 同步内存命中：列表滚动复用最先走这里，不打磁盘、不发请求。
    func memoryImage(for key: String) -> UIImage? {
        guard !key.isEmpty else { return nil }
        return memory.object(forKey: key as NSString)
    }

    /// 后台解码 + 降采样到长边 `maxPixel`，避免全尺寸位图占内存、占主线程。
    ///
    /// 用 `CGImageSourceCreateThumbnailAtIndex`（`kCGImageSourceShouldCacheImmediately`）：
    /// 一次就解出目标尺寸，不会先把原图整张解到内存再缩。
    nonisolated private static func downsampled(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        let src = CGImageSourceCreateWithData(data as CFData, nil)
        guard let src else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// 把「解码」这件事挪出调用方上下文（见 `remoteImage` 注释），并发上限由 `decodeQueue` 兜住。
    private func decoded(_ data: Data, maxPixel: CGFloat) async -> UIImage? {
        await withCheckedContinuation { (cont: CheckedContinuation<UIImage?, Never>) in
            decodeQueue.addOperation {
                cont.resume(returning: Self.downsampled(data, maxPixel: maxPixel))
            }
        }
    }

    /// 磁盘 → 内存（异步，不卡主线程）
    ///
    /// 磁盘里存的是**原图**（以后想要大图随时还能拿），这里读出来就地降采样，
    /// 只让内存里这份变小 —— 旧版 `UIImage(contentsOfFile:)` 是全尺寸解码。
    func storedImage(for key: String, maxPixel: CGFloat = MusicArtworkCache.defaultMaxPixel) async -> UIImage? {
        if let hit = memoryImage(for: key) { return hit }
        guard !key.isEmpty else { return nil }
        let url = fileURL(key)
        let image: UIImage? = await withCheckedContinuation { (cont: CheckedContinuation<UIImage?, Never>) in
            decodeQueue.addOperation {
                // mappedIfSafe：只建立映射，不整份拷进堆
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                    cont.resume(returning: nil)
                    return
                }
                cont.resume(returning: Self.downsampled(data, maxPixel: maxPixel))
            }
        }
        if let image { memory.setObject(image, forKey: key as NSString) }
        return image
    }

    /// 网络 → 落盘 → 内存。失败返回 nil（调用方用占位，不报错）。
    ///
    /// ⚠️ 「第一次进网易云卡爆」的根因就在解码这一行：
    /// 这个方法是从 `CoverImage.load()`（View 方法，隐式 `@MainActor`）调用的，
    /// 非 actor-isolated 的 async 函数会**继承调用方上下文**，所以旧版的
    /// `UIImage(data:)` 实际是在主线程做全尺寸解码；首屏 12 张封面一起解，主线程直接被占满。
    /// 现在解码全程在 `decodeQueue`（并发 4、utility）上，主线程只拿现成的 UIImage。
    func remoteImage(for key: String, url: URL?,
                     maxPixel: CGFloat = MusicArtworkCache.defaultMaxPixel) async -> UIImage? {
        guard let url, !key.isEmpty else { return nil }
        let t0 = CFAbsoluteTimeGetCurrent()
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        guard let image = await decoded(data, maxPixel: maxPixel) else { return nil }
        memory.setObject(image, forKey: key as NSString)
        let path = fileURL(key)
        // 落盘永远写**原始 data**，不写降采样后的 JPEG（以后想要大图还拿得到）
        io.async { try? data.write(to: path, options: .atomic) }
        let cost = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        // 只在明显偏慢时打一行，别刷屏
        if cost > 150 { print("[artwork] slow \(key) \(Int(cost))ms") }
        return image
    }

    /// 统一入口：内存 → 磁盘 → 网络（网络挂了就退回磁盘旧图）
    func image(for key: String, url: URL?,
               maxPixel: CGFloat = MusicArtworkCache.defaultMaxPixel) async -> UIImage? {
        if let hit = memoryImage(for: key) { return hit }
        if let disk = await storedImage(for: key, maxPixel: maxPixel) { return disk }
        return await remoteImage(for: key, url: url, maxPixel: maxPixel)
    }

    /// 每首歌一个稳定 key
    static func songKey(_ id: Int64) -> String { "song-\(id)" }
    /// 歌单封面（和歌曲 id 不混）
    static func playlistKey(_ id: Int64) -> String { "pl-\(id)" }
    /// 只有 URL 没有 id 时（例如搜到的歌单封面）用 djb2 摘要做 key：跨进程稳定，不用 Swift 随机化 hash
    static func urlKey(_ url: URL) -> String {
        var hash: UInt64 = 5381
        for byte in url.absoluteString.utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        return "url-" + String(hash, radix: 16)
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
    /// 推荐新歌：5 分钟。`personalized/newsong` 是网易云**按天/按时段**刷的，
    /// 缓存太久会让用户觉得「一直没变」，太短又变成每次进页面都打一次。
    private var newsongs: [String: (at: Date, songs: [NeteaseSong])] = [:]
    /// 歌词基本不变，缓存一天；只留最近 30 首，别让缓存无限长。
    private var lyrics: [Int64: (at: Date, text: String)] = [:]
    /// 解析好的歌词文档（含词曲信息），同样缓存一天
    private var documents: [Int64: (at: Date, doc: MusicLyricDocument)] = [:]

    private let searchTTL: TimeInterval = 600
    private let urlTTL: TimeInterval = 300
    private let listTTL: TimeInterval = 900
    /// 推荐新歌专用 TTL（5 分钟，比歌单短：新歌本来就是「今天推什么」）
    private let newsongTTL: TimeInterval = 300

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

    /// 推荐新歌命中（5 分钟）
    func newsongsHit(_ key: String) -> [NeteaseSong]? {
        guard let row = newsongs[key], Date().timeIntervalSince(row.at) < newsongTTL else { return nil }
        return row.songs
    }

    /// 推荐新歌落缓存。只留最近 8 组（`limit` 不同算不同键），别让 actor 无限长。
    func putNewsongs(_ key: String, _ songs: [NeteaseSong]) {
        newsongs[key] = (Date(), songs)
        if newsongs.count > 8 {
            for k in newsongs.keys.prefix(4) { newsongs.removeValue(forKey: k) }
        }
    }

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

    func docHit(_ id: Int64) -> MusicLyricDocument? {
        guard let row = documents[id], Date().timeIntervalSince(row.at) < 86_400 else { return nil }
        return row.doc
    }

    func putDoc(_ id: Int64, _ doc: MusicLyricDocument) {
        documents[id] = (Date(), doc)
        if documents.count > 30 {
            for k in documents.keys.prefix(10) { documents.removeValue(forKey: k) }
        }
    }

    /// 换账号：把「跟账号走」的缓存清掉。
    ///
    /// 推荐歌单 / 推荐新歌是 `personalized/*`，返回的是这个网易云号的内容；
    /// 搜索也可能是登录后才有的结果。歌词、播放地址跟歌走，不涉及串号，保留。
    func clearForAccountScope() {
        search.removeAll()
        lists.removeAll()
        newsongs.removeAll()
        details.removeAll()
    }
}

// MARK: - 接口

/// 一次登录成功后的账号信息（只用于界面展示；真凭据在 `NeteaseAPI.sessionCookie`）。
struct NeteaseLoginProfile: Equatable {
    var nickname: String = ""
    var avatar: String = ""
    var uid: String = ""

    var isEmpty: Bool { nickname.isEmpty && uid.isEmpty }
}

// MARK: - 设备指纹 + 发码频率闸门

/// 「这台设备长什么样」——两套指纹单独放，别在请求处散着写字符串。
///
/// ⚠️ 关于 `NMTID` / `__csrf`（2026-12-13 实测否掉的一条「常识」）：
///   外面流传的做法是「客户端自己生成 32 位 hex 当 NMTID 塞进 cookie，`__csrf` 取同值」。
///   在这台机器上做了 A/B 两轮（`build_user/_nc_risk_probe5.py`，同一分钟内，顺序固定）：
///     cookie 无 NMTID                    → `{"code":503,"message":"验证码错误"}`（风控放行）
///     cookie 有自造 NMTID + `__csrf`      → `{"code":-462,…"verifyType":40…}`（要求行为验证）
///   两轮结果一字不差。结论：**自造 NMTID 本身就是风控特征**，比不带更糟。
///   所以这里只用服务端真正下发过的 `__csrf`（网页登录成功后在 cookie 里），
///   游客态一律空串——空串是实测能过闸门的那个值。
final class NeteaseDevice: @unchecked Sendable {
    static let shared = NeteaseDevice()

    private init() {}

    // MARK: 两套固定指纹

    /// PC 网页指纹（weapi 用）。**不能带 App 的影子**：`os=pc` 才命中网页版协议。
    static let pcUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        + "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    static let pcReferer = "https://music.163.com/"
    static let pcOrigin = "https://music.163.com"

    /// App 指纹（eapi 用）。实测这条路的登录**不被 `-460` 拦**，只是验验证码。
    static let appUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"

    /// 网页版游客 cookie（不含 MUSIC_U，也不含自造 NMTID）
    let pcCookieBase = "os=pc; appver=2.9.7; osver=Mac%20OS%20X"

    /// App 游客 cookie（不含 MUSIC_U，也不含自造 NMTID）
    let appCookieBase = "os=ios; appver=8.10.90"
}

/// 发码频率闸门：**同一个手机号 60 秒内只允许发一次**。
///
/// 为什么要在客户端拦：网易云的风控计数是「每号码每 IP」累加的，
/// 用户连点三下「发送验证码」= 三次请求，第 3 次就已经是 `-462 需要行为验证`，
/// 之后 24 小时这个号基本就废了。UI 上那个 60 秒倒计时只管「按钮能不能点」，
/// 退出面板再进来就归零——所以真正的闸门必须落在这一层。
enum NeteaseLoginGuard {
    /// 冷却时长（秒）
    static let cooldown: TimeInterval = 60

    private static let key = "aevisNeteaseLastCodeSent"
    private static let lock = NSLock()

    /// 还能不能发。返回 `nil` 表示可以；否则是**还要等几秒**。
    static func remainingCooldown(phone: String) -> Int? {
        let stamp = lastSent(phone)
        guard stamp > 0 else { return nil }
        let left = cooldown - (Date().timeIntervalSince1970 - stamp)
        guard left > 0 else { return nil }
        return max(1, Int(left.rounded(.up)))
    }

    static func markSent(phone: String) {
        lock.lock()
        defer { lock.unlock() }
        var map = stored()
        map[phone] = Date().timeIntervalSince1970
        // 只留最近 20 个号码，避免这张表无限长
        if map.count > 20 {
            let keep = map.sorted { $0.value > $1.value }.prefix(20)
            map = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(map, forKey: key)
    }

    private static func lastSent(_ phone: String) -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return stored()[phone] ?? 0
    }

    private static func stored() -> [String: TimeInterval] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: TimeInterval]) ?? [:]
    }
}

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
    /// 游客 cookie：App 指纹（`os=ios; appver=8.10.90`）。**不是账号凭据**。
    private static var guestCookie: String { NeteaseDevice.shared.appCookieBase }
    private static var userAgent: String { NeteaseDevice.appUserAgent }

    // MARK: 登录态（只在本机 UserDefaults，绝不经过自家后端）

    /// 2026-12-13：四个键都按**登录账号**分（`aevisNeteaseCookie#<账号短标识>`）。
    /// 以前是全局键 —— A 在 Aevis 上登录的网易云，B 登录 Aevis 后直接就是 A 的号，
    /// 这既是串号也是隐私问题。调用点（`StoreKey.cookie` 等）一个字都不用改。
    private enum StoreKey {
        static var cookie: String { AccountScope.key("aevisNeteaseCookie") }
        static var nickname: String { AccountScope.key("aevisNeteaseNickname") }
        static var avatar: String { AccountScope.key("aevisNeteaseAvatar") }
        static var uid: String { AccountScope.key("aevisNeteaseUID") }
    }

    /// `MUSIC_U=…; __csrf=…` 整串 cookie。**空串 = 游客态**。
    ///
    /// 四种登录（网页 / 手机号 / PC 扫码 / 直接出码）最终都落到这一个 key 上，
    /// 谁先登录成功都算数（WKWebView 与 URLSession 读的是同一个域的同一批 cookie）。
    static var sessionCookie: String {
        get { UserDefaults.standard.string(forKey: StoreKey.cookie) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: StoreKey.cookie) }
    }

    /// 昵称（顶部「网易云」标题旁显示用）
    static var profileNickname: String {
        get { UserDefaults.standard.string(forKey: StoreKey.nickname) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: StoreKey.nickname) }
    }

    /// 头像 URL（字符串，当前只存展示）
    static var profileAvatar: String {
        get { UserDefaults.standard.string(forKey: StoreKey.avatar) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: StoreKey.avatar) }
    }

    /// 网易云 userId
    static var profileUID: String {
        get { UserDefaults.standard.string(forKey: StoreKey.uid) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: StoreKey.uid) }
    }

    static var isLoggedIn: Bool { !sessionCookie.isEmpty }

    /// 换账号（Aevis 账号）时由 `AccountScope.notifyChanged()` 调一次。
    ///
    /// 登录态本身是**读时现算**的（键里带账号），这里只需要做两件事：
    /// 1. 清掉内存缓存里「按账号推」的几份 `personalized/*`（推荐歌单 / 推荐新歌）和搜索结果，
    ///    否则 B 登录后 5~15 分钟内还能看到 A 的推荐；歌词 / 播放地址跟歌走，留着无妨。
    /// 2. `purgeCookies == true` 时把 `music.163.com` 的 cookie 罐清干净 ——
    ///    WebView 与 `HTTPCookieStorage` 都是设备级的，不清就会出现「B 打开网易云
    ///    网页登录页时直接带着 A 的 MUSIC_U」。
    static func scopeDidChange(purgeCookies: Bool = true) {
        Task { await NeteaseCache.shared.clearForAccountScope() }
        guard purgeCookies else { return }
        purgeCookieJars()
    }

    /// 清 163 的 cookie（URLSession 罐 + WebKit 罐），不碰 UserDefaults 里的按账号 cookie。
    static func purgeCookieJars() {
        if let host = URL(string: "https://music.163.com"),
           let all = HTTPCookieStorage.shared.cookies(for: host) {
            for c in all { HTTPCookieStorage.shared.deleteCookie(c) }
        }
        NeteaseWebCookies.purge()
    }

    /// 真请求用的 cookie。
    ///
    /// 未登录 → **原样返回游客 cookie**（游客路径一个字节都没变）；
    /// 已登录 → 登录态在前，末尾仍补 `os=ios; appver=8.10.90`，
    /// 因为 eapi 的服务端会按 cookie 里的 `os` 决定返回哪套数据结构。
    private static var activeCookie: String {
        sessionCookie.isEmpty ? guestCookie : sessionCookie + "; " + guestCookie
    }

    /// 服务端下发的 `__csrf`（网页登录 / 扫码成功后它就在 cookie 里）。游客态 = 空串。
    ///
    /// **绝对不能自己造一个填进来**：实测自造的 `NMTID` + 同值 `__csrf` 会让
    /// eapi 登录从 `{"code":503,"message":"验证码错误"}`（风控放行）变成
    /// `{"code":-462,…"verifyType":40…}`（要求行为验证），两轮 A/B 完全一致。
    /// 详见 `build_user/_nc_risk_probe5.py` 与 `NeteaseDevice` 的注释。
    private static var csrfToken: String {
        for pair in sessionCookie.split(separator: ";") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            if kv[0].trimmingCharacters(in: .whitespaces) == "__csrf" {
                return kv[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return ""
    }

    /// 退出登录：清掉四个 key，并把 cookie 罐里 163 域的 cookie 一起扔掉，
    /// 否则下次打开网页登录页还认着上一个号。
    static func signOut() {
        let d = UserDefaults.standard
        [StoreKey.cookie, StoreKey.nickname, StoreKey.avatar, StoreKey.uid].forEach {
            d.removeObject(forKey: $0)
        }
        // 两个 cookie 罐一起清，否则下次打开网页登录页还认着上一个号
        purgeCookieJars()
    }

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

    // MARK: 推荐新歌

    /// 推荐新歌（无需登录）。走 eapi `/api/personalized/newsong`，游客也能拿到 12 首。
    ///
    /// ⚠️ 响应里 `result` 每一项**可能是包了一层的**：老形态是 `{"song": {...}, "picUrl": ...}`，
    /// 新形态直接把歌曲字段摊平（`id / name / ar / al / dt`）。两种都认，
    /// 否则换个 region / 换了版本就整块空 —— 用户看到的就是「网易云页什么都没有」。
    ///
    /// 语义和 `recommendPlaylists` 保持一致：`result` 不是数组 → `.changed`（不拿空数组糊过去），
    /// 是数组但解析为空 → 返回空数组，由界面显示一行灰字。
    static func recommendSongs(limit: Int = 12) async throws -> [NeteaseSong] {
        let key = "newsong|\(limit)"
        if let hit = await NeteaseCache.shared.newsongsHit(key) { return hit }

        let json = try await eapi("/api/personalized/newsong", [
            "type": "recommend", "limit": limit, "areaId": 0
        ])
        guard let rows = json["result"] as? [[String: Any]] else { throw NeteaseError.changed }
        let songs = rows.compactMap { row -> NeteaseSong? in
            if let inner = row["song"] as? [String: Any] { return parseSong(inner) }
            return parseSong(row)
        }
        await NeteaseCache.shared.putNewsongs(key, songs)
        return songs
    }

    // MARK: 排行榜

    /// 官方排行榜（飙升榜 / 新歌榜 / 原创榜 …），`/api/toplist/detail` 一次给全。
    ///
    /// 和推荐歌单**共用 `lists` 缓存**，键前缀 `toplist|`，互不覆盖。
    /// `parsePlaylist` 已经认 `coverImgUrl` / `trackCount` / `playCount`，这里不重复造轮子。
    static func toplists() async throws -> [NeteasePlaylist] {
        let key = "toplist|1000"
        if let hit = await NeteaseCache.shared.playlistsHit(key) { return hit }

        let json = try await eapi("/api/toplist/detail", ["n": 1000])
        guard let rows = json["list"] as? [[String: Any]] else { throw NeteaseError.changed }
        let lists = rows.compactMap(parsePlaylist)
        await NeteaseCache.shared.putPlaylists(key, lists)
        return lists
    }

    // MARK: 我的音乐（登录后：我喜欢的音乐 + 我收藏的歌单）

    /// 登录账号自己的歌单列表。第 1 个固定是「我喜欢的音乐」（网易云自己造的），
    /// 后面是用户收藏 / 自建的歌单。
    ///
    /// - 必须**已登录且带 uid**：`uid` 从 `NeteaseAPI.profileUID` 来，空串直接返回 `[]`
    ///   （别拿空 uid 去打接口，那会拿到别人的公开歌单 / 400）。
    /// - **空数组不抛错**：新账号确实可能一个歌单都没有，界面按「整块不出现」处理就行。
    /// - 只有 `playlist` 字段不是数组时才 `.changed`，那是真·接口变了。
    static func userPlaylists(uid: String, limit: Int = 100) async throws -> [NeteasePlaylist] {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let json = try await eapi("/api/user/playlist", [
            "uid": trimmed, "limit": limit, "offset": 0, "includeVideo": true
        ])
        guard let rows = json["playlist"] as? [[String: Any]] else { throw NeteaseError.changed }
        return rows.compactMap(parsePlaylist)
    }

    // MARK: 用户资料（「我的」整屏页顶部的关注 / 粉丝 / 等级 / 累计听歌）

    /// 「我的」页顶部那几行数字。
    ///
    /// **拿不到就整行不显示**（界面按 `detail == nil` 处理），绝不用 0 冒充真实数字 ——
    /// 「0 关注 0 粉丝」比不显示更像 bug。
    static func userDetail(uid: String) async throws -> NeteaseUserDetail {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw NeteaseError.changed }
        let json = try await eapi("/api/v1/user/detail/\(trimmed)", ["all": true])
        guard let dict = json["profile"] as? [String: Any] else { throw NeteaseError.changed }
        // 粉丝数在历史版本里叫过 `followeds`（带 s 的那个才是对的），新版回 `followed`，两个都认
        let fans = int64(dict["followed"]) ?? int64(dict["followeds"]) ?? 0
        return NeteaseUserDetail(
            nickname: (dict["nickname"] as? String) ?? "",
            avatar: (dict["avatarUrl"] as? String) ?? "",
            uid: trimmed,
            follows: Int(int64(dict["follows"]) ?? 0),
            fans: Int(fans),
            level: Int(int64(dict["level"]) ?? 0),
            listenSongs: Int(int64(dict["listenSongs"]) ?? 0),
            isVip: (int64(dict["vipType"]) ?? 0) > 0
        )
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

        // ① eapi（和搜索 / 取地址同一套加密通道）
        var text = ""
        if let json = try? await eapi("/api/song/lyric", ["id": id, "lv": -1, "kv": -1, "tv": -1]) {
            if let flag = number(json["nolyric"]), flag == 1 { return "" }
            if let lrc = json["lrc"] as? [String: Any] {
                text = (lrc["lyric"] as? String) ?? ""
            }
        }
        // ② eapi 拿不到（被限流 / 参数被拒 / 偶发空）→ 退回公开的普通 GET 接口。
        //    实测这条 `api/song/lyric?os=pc` 不需要加密，纯 JSON。**歌词是用户明确要的**，
        //    多一条兜底比"暂无歌词"强。
        if text.isEmpty { text = (try? await lyricByGET(id: id)) ?? "" }
        if !text.isEmpty { await NeteaseCache.shared.putLyric(id, text) }
        return text
    }

    /// `api/song/lyric` 的普通 GET 版（无加密）。失败返回空串。
    private static func lyricByGET(id: Int64) async throws -> String {
        guard let url = URL(string: "\(base)/api/song/lyric?os=pc&id=\(id)&lv=-1&kv=-1&tv=-1") else {
            return ""
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        req.setValue(activeCookie, forHTTPHeaderField: "Cookie")
        let (data, _) = try await session.data(for: req)
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else { return "" }
        guard let lrc = dict["lrc"] as? [String: Any] else { return "" }
        return (lrc["lyric"] as? String) ?? ""
    }

    /// 歌词文档：逐行歌词 + `[ti:]` / `[ar:]` / `作词 作曲` 这些头信息。
    ///
    /// 播放页真正用的是这一份（不是 `lyric(id:)` 的裸文本）——
    /// 裸文本里 `作词 : 熊珂珂` 是**没有时间戳**的普通行，旧解析直接丢了，
    /// 所以用户只看到光秃秃一句「作词/作曲」。
    static func lyricDocument(id: Int64) async throws -> MusicLyricDocument {
        if let hit = await NeteaseCache.shared.docHit(id) { return hit }
        let raw = try await lyric(id: id)
        let doc = parseLyricDocument(raw)
        // 空文档不缓存：下次进来还能重试（网易云偶发几次空响应）
        if !doc.isEmpty || !doc.credits.isEmpty || !doc.title.isEmpty {
            await NeteaseCache.shared.putDoc(id, doc)
            // 顺手把裸文本塞进 short cache，别让两个调用各打一次接口
            if !raw.isEmpty { await NeteaseCache.shared.putLyric(id, raw) }
        }
        return doc
    }

    /// LRC → 文档。规则：
    /// - `[ti:…]` 歌名、`[ar:…]` 歌手、`[by:…]` 忽略（那是 LRC 作者，不是词曲）；
    /// - `作词 : X` / `作曲：X` / `编曲 : X` … 这类**无时间戳**的头部行收进 `credits`，不进歌词正文；
    /// - 正文只认 `[mm:ss.xx]` / `[mm:ss:xx]`，一行多标签展开，按时间升序；
    /// - 拿不到就是空文档，界面显示「暂无歌词」，**不造假**。
    static func parseLyricDocument(_ raw: String) -> MusicLyricDocument {
        var doc = MusicLyricDocument()
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return doc }

        var rows: [(time: Double, text: String)] = []
        var seenCreditRoles: [String: Int] = [:]
        // 头部最多认 40 行：正文里偶尔也会出现「某某：」这种句子，别误收
        var headBudget = 40

        for rawLine in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            headBudget = max(headBudget - 1, 0)

            // 先剥掉行首连续的 [xxx] 标签
            var stamps: [Double] = []
            var meta: [(String, String)] = []
            while line.hasPrefix("["), let close = line.firstIndex(of: "]") {
                let inside = String(line[line.index(after: line.startIndex)..<close])
                line = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
                if let t = lyricTime(inside) {
                    stamps.append(t)
                } else if let colon = inside.firstIndex(of: ":") {
                    let tag = inside[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let value = inside[inside.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    meta.append((tag, String(value)))
                }
            }

            for (tag, value) in meta {
                guard !value.isEmpty else { continue }
                switch tag {
                case "ti": doc.title = value
                case "ar": doc.artist = value
                // `[al:]`（专辑）/ `[by:]`（LRC 作者）/ `[offset:]` 都不参与词曲展示
                default: break
                }
            }

            guard !line.isEmpty else { continue }
            if stamps.isEmpty {
                // 无时间戳 = 头部信息行。只在头部预算内认，并且只认明确的白名单角色
                if headBudget > 0, let credit = parseCreditLine(line) {
                    if let index = seenCreditRoles[credit.role] {
                        // 同一角色多个人（两个作词人分两行）→ 合并
                        doc.credits[index] = MusicLyricCredit(
                            role: credit.role,
                            text: doc.credits[index].text + "/" + credit.text
                        )
                    } else {
                        seenCreditRoles[credit.role] = doc.credits.count
                        doc.credits.append(credit)
                    }
                }
                continue
            }
            for stamp in stamps { rows.append((stamp, line)) }
        }

        rows.sort { $0.0 < $1.0 }
        var out: [MusicLyricLine] = []
        for row in rows {
            if let last = out.last, last.text == row.text, abs(last.time - row.time) < 0.01 { continue }
            out.append(MusicLyricLine(id: out.count, time: row.time, text: row.text))
        }
        doc.lines = out
        return doc
    }

    /// `作词 : 熊珂珂` / `作曲：熊珂珂` / `Lyricist: X` → credit。只认白名单角色。
    private static func parseCreditLine(_ line: String) -> MusicLyricCredit? {
        guard line.count <= 60 else { return nil }
        guard let sep = line.firstIndex(where: { $0 == ":" || $0 == "：" || $0 == "｜" }) else { return nil }
        let role = line[..<sep].trimmingCharacters(in: .whitespaces)
        let value = line[line.index(after: sep)...].trimmingCharacters(in: .whitespaces)
        guard !role.isEmpty, role.count <= 8, !value.isEmpty, value.count <= 48 else { return nil }
        let canonical: String
        switch role.lowercased() {
        case "作词", "词", "lyricist", "lyrics by", "词作者": canonical = "作词"
        case "作曲", "曲", "composer", "music by", "曲作者": canonical = "作曲"
        case "编曲", "arranger", "arranged by": canonical = "编曲"
        case "制作人", "producer", "produced by": canonical = "制作人"
        case "监制", "supervisor": canonical = "监制"
        case "混音", "mix", "mixing", "mixed by": canonical = "混音"
        case "母带", "mastering", "mastered by": canonical = "母带"
        case "吉他", "guitar", "guitars": canonical = "吉他"
        case "和声", "backing vocal", "chorus": canonical = "和声"
        case "录音", "recording", "recorded by": canonical = "录音"
        case "弦乐", "strings": canonical = "弦乐"
        case "出品", "presented by": canonical = "出品"
        case "发行", "op", "sp": canonical = "发行"
        default: return nil
        }
        // 值里不能又带时间戳（说明这不是头行）
        guard !value.contains("[") else { return nil }
        return MusicLyricCredit(role: canonical, text: value)
    }

    /// `00:12.34` / `1:02.5` / `00:12:34` → 秒。不是时间戳返回 nil。
    private static func lyricTime(_ tag: String) -> Double? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let m = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let s = Double(parts[1].trimmingCharacters(in: .whitespaces)),
              m >= 0, s >= 0, s < 60 else { return nil }
        var fraction = 0.0
        if parts.count == 3 {
            let tail = parts[2].trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty, let f = Double("0." + tail) { fraction = f }
        }
        return m * 60 + s + fraction
    }

    // MARK: - eapi 传输
    /// 打一次 eapi 端点，返回解析好的顶层 JSON。
    private static func eapi(_ path: String, _ payload: [String: Any]) async throws -> [String: Any] {
        let (json, _) = try await eapiRaw(path, payload)
        return json
    }

    /// 打一次 eapi 端点，额外把**响应头**带出来。
    ///
    /// 手机号登录已经搬到服务端（见 `sendLoginCode`），这里现在只服务
    /// 搜索 / 播放地址 / 账号资料这些读接口。
    private static func eapiRaw(_ path: String, _ payload: [String: Any])
        async throws -> (json: [String: Any], headers: [AnyHashable: Any]) {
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
        req.setValue(NeteaseDevice.pcReferer, forHTTPHeaderField: "Referer")
        req.setValue(activeCookie, forHTTPHeaderField: "Cookie")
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
        let http = response as? HTTPURLResponse
        if let http, !(200...299).contains(http.statusCode) {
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
        return (dict, http?.allHeaderFields ?? [:])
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
         "__csrf": csrfToken,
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

    /// AES-128-**CBC** + PKCS7 → base64（weapi 用）。
    ///
    /// 与上面的 ECB 版是两套：eapi 用 ECB，weapi 用 CBC + IV `0102030405060708`。
    /// CryptoKit 也没有 CBC（只有 AES.GCM），所以继续走 CommonCrypto。
    private static func aesCBCBase64(_ text: String, key: String) -> String? {
        let keyBytes = Array(key.utf8)
        let ivBytes = Array(weapiIV.utf8)
        let data = Array(text.utf8)
        guard !data.isEmpty,
              keyBytes.count == kCCKeySizeAES128,
              ivBytes.count == kCCBlockSizeAES128 else { return nil }

        var out = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let status = CCCrypt(CCOperation(kCCEncrypt),
                             CCAlgorithm(kCCAlgorithmAES),
                             CCOptions(kCCOptionPKCS7Padding),   // CBC 是默认模式，别再叠 ECBMode
                             keyBytes, keyBytes.count,
                             ivBytes,
                             data, data.count,
                             &out, out.count,
                             &moved)
        guard status == kCCSuccess else { return nil }
        return Data(out.prefix(moved)).base64EncodedString()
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

    // MARK: - 登录（eapi 为主 / weapi 为备；网页登录见 `NeteaseWebLoginView`）
    //
    // 两套协议，**加密不同、指纹不同、风控也不同**：
    //   · weapi（网页版：AES-128-CBC + RSA，`os=pc`）——二维码只有这条路有；
    //   · eapi（App 版：AES-128-ECB，`os=ios`）——手机号发码 / 登录走这条。
    //
    // ⚠️ 2026-12-13 实测（`build_user/_nc_risk_probe*.py`，真打接口，同一台机器同一个 IP）：
    //   POST /weapi/login/cellphone  → {"code":-460,"message":"检测到您的网络环境存在风险，请稍后再试"}
    //   POST /eapi/login/cellphone   → {"code":503,"message":"验证码错误"}   ← 风控闸门放行
    //   POST /eapi/sms/captcha/sent  → {"code":200,"data":true}
    //   也就是说：**手机号登录报「有风险」的根因是走了网页版 weapi 通道**，
    //   不是号码、不是验证码、也不是缺 csrf——补 csrf / NMTID 一点用都没有（已对照过）：
    //     POST /weapi/login/cellphone（补齐 NMTID+__csrf+Origin）→ 仍然 -460
    //     POST /eapi/login/cellphone（cookie 里塞自造 NMTID）     → 反而变成 -462
    //   所以发码 / 登录的主通道改成 eapi；weapi 只在 eapi 通道本身坏掉时兜底。
    //
    // 旧的 weapi 实测（2026-12-12，`build_user/_nc_probe2.py`，仍然有效）：
    //   POST /weapi/login/qrcode/unikey       → {"code":200,"unikey":"a03aaa47-…"}
    //   POST /weapi/login/qrcode/client/login → {"code":801,"message":"等待扫码"}
    //   POST /weapi/sms/captcha/sent（空号）  → {"code":400,"message":"手机号码不符合规范"}
    // 加密串不对时服务端的回应是 **200 + 空 body**（实测），所以「能拿到 JSON」本身就证明加密是对的。

    private static let weapiPresetKey = "0CoJUm6Qyw8W8jud"
    private static let weapiIV = "0102030405060708"
    private static let weapiPubKey = "010001"
    /// RSA 模数（公开的，网页版 JS 里写死的同一个值）
    private static let weapiModulus = "00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d813cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7"
    /// ⚠️ 必须桌面 UA：移动 UA 会被网易云导向「下载 App」页，登录表单/二维码都不出来
    private static var weapiUserAgent: String { NeteaseDevice.pcUserAgent }

    /// 扫码状态（网易云自己的四档，数字就是接口回的业务码）
    enum QRStatus: Int {
        case expired = 800
        case waiting = 801
        case scanned = 802
        case confirmed = 803
    }

    /// 发短信验证码。
    ///
    /// **2026-12-13 用户拍板换方案**：手机号登录这一步改由我们自己的服务端做
    /// （`POST /v1/netease/sms/send`），服务端在国内节点发码、持有网易云会话；
    /// 客户端只拿一个 `ticket`（发码那一轮的游客 cookie 签名），登录时带回去。
    /// 这么做的原因：客户端直连发码在我们这台机器/这条出口上会被网易云记成
    /// 「操作频繁」甚至「环境有风险」，服务器出口是干净的（实测 200）。
    ///
    /// - Returns: 服务端给的一次性 `ticket`，登录时原样带回去（保证同一个 cookie jar）。
    /// - Throws: `.risk` = 网易云风控（界面引导去官方网页登录）；`.server` = 业务错误。
    static func sendLoginCode(phone: String, ctcode: String = "86",
                              token: String) async throws -> String {
        let trimmed = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        // 客户端 60 秒闸门：界面倒计时只管按钮，退出面板再进来就归零，所以这道闸门在逻辑层
        if let left = NeteaseLoginGuard.remainingCooldown(phone: trimmed) {
            throw NeteaseError.server(code: -1, message: "同一号码 \(left) 秒内只能发一次验证码")
        }
        guard !token.isEmpty else {
            throw NeteaseError.server(code: 401, message: "请先登录 Aevis 账号，再连网易云")
        }
        do {
            let json = try await APIClient.request("/v1/netease/sms/send", method: "POST",
                                                  body: ["phone": trimmed, "countrycode": ctcode],
                                                  token: token)
            NeteaseLoginGuard.markSent(phone: trimmed)
            return (json["ticket"] as? String) ?? ""
        } catch {
            let mapped = mapBackend(error)
            if mapped.isRisk { NeteaseLoginGuard.markSent(phone: trimmed) }
            throw mapped
        }
    }

    /// 手机号 + 验证码登录。
    ///
    /// 服务端登录成功后把整串 cookie（含 `MUSIC_U`）回给我们 → `adoptCookie` 落本机 →
    /// **立刻用这个 cookie 直连一次 `/api/nuser/account/get` 硬校验**，拿不到昵称/uid 就报错。
    /// 之后所有音乐请求仍是本地直连 music.163.com，不经过服务器。
    static func loginBySMSCode(phone: String, ctcode: String = "86", captcha: String,
                               ticket: String, token: String) async throws -> NeteaseLoginProfile {
        let trimmed = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw NeteaseError.server(code: 401, message: "请先登录 Aevis 账号，再连网易云")
        }
        let json: [String: Any]
        do {
            json = try await APIClient.request("/v1/netease/sms/login", method: "POST",
                                              body: ["phone": trimmed, "countrycode": ctcode,
                                                     "captcha": captcha,
                                                     "ticket": ticket], token: token)
        } catch {
            throw mapBackend(error)
        }
        let cookie = (json["cookie"] as? String) ?? ""
        guard cookie.contains("MUSIC_U=") else {
            throw NeteaseError.risk(code: -2,
                                    message: "服务端登录成功了，但没拿到 MUSIC_U，请改用官方网页登录")
        }
        adoptCookie(cookie)
        // 服务端顺手回的昵称/头像先落盘（校验失败时也不算白拿）
        if let nick = json["nickname"] as? String, !nick.isEmpty { profileNickname = nick }
        if let avatar = json["avatarUrl"] as? String, !avatar.isEmpty { profileAvatar = avatar }
        if let uid = json["uid"] as? String, !uid.isEmpty { profileUID = uid }

        // 硬校验：真拿这个 cookie 直连一次网易云（不走我们服务器）
        do {
            let profile = try await accountProfile()
            guard !profile.uid.isEmpty || !profile.nickname.isEmpty else {
                throw NeteaseError.changed
            }
            return profile
        } catch {
            // 校验不过 = 这个 cookie 是废的，别把它留成「已登录」
            sessionCookie = ""
            throw NeteaseError.risk(
                code: -2,
                message: "登录态拿到了但校验失败（拿不到昵称/uid），请改用官方网页登录"
            )
        }
    }

    /// 把后端错误翻成网易云语境：429 + 文案带「风险」→ `.risk`（界面给网页登录出路）；
    /// 其余原样保留服务端人话。
    private static func mapBackend(_ error: Error) -> NeteaseError {
        if let e = error as? NeteaseError { return e }
        if let api = error as? APIError {
            switch api {
            case .http(let code, let msg):
                let text = msg.trimmingCharacters(in: .whitespacesAndNewlines)
                if code == 429 && (text.contains("风险") || text.contains("验证")) {
                    return .risk(code: 429, message: text)
                }
                if code == 429 {
                    return .server(code: 429, message: text.isEmpty ? "发得太频繁了，过会儿再试" : text)
                }
                if code == 401 {
                    return .server(code: 401, message: text.isEmpty ? "请先登录 Aevis 账号" : text)
                }
                return .server(code: code,
                               message: text.isEmpty ? "网易云登录服务暂时不可用" : text)
            case .offline:
                return .offline
            case .decode:
                return .changed
            }
        }
        return mapError(error)
    }

    /// 扫码第 1 步：拿 unikey。二维码内容 = `https://music.163.com/login?codekey=<unikey>`
    static func qrcodeUnikey() async throws -> String {
        let (json, _) = try await weapiRaw("/login/qrcode/unikey", ["type": 1])
        try throwIfFailed(json)
        guard let key = json["unikey"] as? String, !key.isEmpty else { throw NeteaseError.changed }
        return key
    }

    /// 扫码第 2 步：轮询一次。`confirmed` 时顺手把 cookie 落盘。
    static func qrcodeCheck(key: String) async throws -> QRStatus {
        let (json, headers) = try await weapiRaw("/login/qrcode/client/login", ["key": key, "type": 1])
        let code = Int(number(json["code"]) ?? 0)
        guard let status = QRStatus(rawValue: code) else {
            throw error(code: code,
                        message: (json["message"] as? String) ?? (json["msg"] as? String) ?? "")
        }
        if status == .confirmed {
            saveLogin(headers: headers, profile: json["profile"] as? [String: Any])
        }
        return status
    }

    /// 网页登录 / PC 扫码读到 `MUSIC_U` 后：把整串 cookie 存下来（昵称稍后异步补）。
    @discardableResult
    static func adoptCookie(_ cookie: String) -> NeteaseLoginProfile {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return NeteaseLoginProfile() }
        sessionCookie = trimmed
        return NeteaseLoginProfile(nickname: profileNickname, avatar: profileAvatar, uid: profileUID)
    }

    /// 拉一次自己的资料（昵称 / 头像 / uid）。失败静默——只影响顶部那行字，不影响听歌。
    ///
    /// 两条通道都试：weapi 的 `/user/account` 先来（登录后立刻就能用，回 profile 最全），
    /// 拿不到（刚换 cookie 那几秒会回 301 / 风控 / 字段改名）再走 eapi 的 `accountProfile()`，
    /// 因为 eapi 认 cookie 里的 `os=ios`，同一时刻常常能拿到。
    @discardableResult
    static func refreshProfile() async -> NeteaseLoginProfile {
        guard !sessionCookie.isEmpty else { return NeteaseLoginProfile() }
        do {
            let (json, _) = try await weapiRaw("/user/account", [:])
            try throwIfFailed(json)
            applyProfile(json["profile"] as? [String: Any])
        } catch {
            // 静默：没网 / 风控 / 接口改字段都不该把「已登录」变成报错
        }
        // weapi 没给全（头像 / uid 缺一个也算）→ 再走 eapi 兜一次
        if profileNickname.isEmpty || profileUID.isEmpty || profileAvatar.isEmpty {
            _ = try? await accountProfile()
        }
        return NeteaseLoginProfile(nickname: profileNickname, avatar: profileAvatar, uid: profileUID)
    }

    /// 打 eapi `/api/nuser/account/get` 拿账号资料（昵称 / 头像 / uid）。
    ///
    /// 用户原话：「网易云登录后应该拿到，就是拿到我的名字，拿到这些」——
    /// 光有 `MUSIC_U` 不算「拿到」，昵称、头像、uid 都要落盘（uid 更是「我的音乐」的前置条件）。
    ///
    /// `userId` 在不同版本里可能是 Int 也可能是 String，两个都认；
    /// 连 `profile` 都没有就 `.changed`（真·接口变了，调用方按「静默」处理即可）。
    static func accountProfile() async throws -> NeteaseLoginProfile {
        let json = try await eapi("/api/nuser/account/get", [:])
        guard let dict = json["profile"] as? [String: Any] else { throw NeteaseError.changed }
        let account = json["account"] as? [String: Any]
        let nickname = (dict["nickname"] as? String) ?? ""
        let avatar = (dict["avatarUrl"] as? String) ?? ""
        var rawUID: Any? = dict["userId"]
        if rawUID == nil || rawUID is NSNull { rawUID = account?["id"] }
        var uid = ""
        if let n = int64(rawUID) {
            uid = String(n)
        } else if let s = rawUID as? String, s != "<null>" {
            uid = s
        }
        guard !nickname.isEmpty || !uid.isEmpty else { throw NeteaseError.changed }
        // 落盘（只覆盖拿到的字段，不把已有的昵称 / 头像清空）
        applyProfile(dict)
        return NeteaseLoginProfile(nickname: nickname.isEmpty ? profileNickname : nickname,
                                   avatar: avatar.isEmpty ? profileAvatar : avatar,
                                   uid: uid.isEmpty ? profileUID : uid)
    }

    /// 打一次 weapi 端点。返回值除了 JSON 还要**响应头**——登录成功后 `MUSIC_U` 只在 `Set-Cookie` 里。
    ///
    /// 指纹按 PC 网页补齐：`Origin` + `Referer` 带尾斜杠（实测少了这两项会被降级成可疑请求）。
    /// `csrf_token` **只在有服务端下发的 `__csrf` 时才带**——自造一个会直接换来 `-462`（见 `NeteaseDevice` 注释）。
    private static func weapiRaw(_ path: String, _ payload: [String: Any])
        async throws -> (json: [String: Any], headers: [AnyHashable: Any]) {
        let csrf = csrfToken
        var body = payload
        if !csrf.isEmpty { body["csrf_token"] = csrf }

        let jsonData: Data
        do {
            jsonData = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        } catch {
            throw NeteaseError.changed
        }
        guard let text = String(data: jsonData, encoding: .utf8) else { throw NeteaseError.changed }

        // 明文 → presetKey 加密一次 → 每次随机的 secretKey 再加密一次；
        // encSecKey 让服务端能解出 secretKey（RSA 明文就是 secretKey 本身）。
        let secret = randomSecretKey()
        guard let stage1 = aesCBCBase64(text, key: weapiPresetKey),
              let stage2 = aesCBCBase64(stage1, key: secret) else { throw NeteaseError.changed }

        guard let url = URL(string: base + "/weapi" + path + "?csrf_token=" + csrf) else {
            throw NeteaseError.changed
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(weapiUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(NeteaseDevice.pcReferer, forHTTPHeaderField: "Referer")
        req.setValue(NeteaseDevice.pcOrigin, forHTTPHeaderField: "Origin")
        req.setValue(weapiCookie, forHTTPHeaderField: "Cookie")
        req.httpBody = Data(("params=" + formEncode(stage2)
                             + "&encSecKey=" + rsaEncSecKey(secret)).utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw mapError(error)
        }
        let http = response as? HTTPURLResponse
        if let http, !(200...299).contains(http.statusCode) { throw NeteaseError.http(http.statusCode) }
        // 加密串不对时网易云的回应是 **200 + 空 body**（实测），别伪装成「网络错误」
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let dict = obj as? [String: Any] else { throw NeteaseError.changed }
        return (dict, http?.allHeaderFields ?? [:])
    }

    /// `code != 200` 一律抛错，把服务端原话带出去（界面直接显示）。
    ///
    /// 风控类单独抛 `.risk`：界面要能把「再试一次」换成「改用官方网页登录」。
    private static func throwIfFailed(_ json: [String: Any]) throws {
        let code = Int(number(json["code"]) ?? 200)
        guard code != 200 else { return }
        let message = (json["message"] as? String) ?? (json["msg"] as? String) ?? ""
        throw error(code: code, message: message)
    }

    /// 业务码 → 错误。风控码 `/ 文案` 命中就升级成 `.risk`。
    ///
    /// 实测见过风控的样子（2026-12-13）：
    ///   `{"code":-460,"message":"检测到您的网络环境存在风险，请稍后再试"}`
    ///   `{"code":-462,"data":{"verifyType":40,"verifyUrl":"https://st.music.163.com/encrypt-pages",…}}`
    ///   老版本还会回 `8821`（登录过于频繁）/ `501`（系统错误，偶尔就是风控挡的）。
    /// ⚠️ `503`（验证码错误）**不是**风控——那只是码填错了，必须原样提示用户重填。
    static func error(code: Int, message: String) -> NeteaseError {
        looksLikeRisk(code: code, message: message)
            ? .risk(code: code, message: message)
            : .server(code: code, message: message)
    }

    /// 只认确定的几种：错误码 + 中文关键词。宁可漏判（当普通业务错）也别把
    /// 「验证码错误」误判成风控——那会让用户白去开网页。
    static func looksLikeRisk(code: Int, message: String) -> Bool {
        switch code {
        case -460, -462, 8821, 509:
            return true
        default:
            break
        }
        let keywords = ["风险", "频繁", "行为验证", "环境异常", "安全验证", "验证一下"]
        return keywords.contains { message.contains($0) }
    }

    /// weapi 用的 cookie：`os=pc` 的游客头 + 登录态（有就带上）。
    private static var weapiCookie: String {
        let base = NeteaseDevice.shared.pcCookieBase
        return sessionCookie.isEmpty ? base : sessionCookie + "; " + base
    }

    /// 16 位随机字母数字（每次请求都换，服务端靠它解第二层 AES）
    private static func randomSecretKey() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var out = ""
        for _ in 0..<16 { out += String(alphabet.randomElement() ?? "a") }
        return out
    }

    /// 表单值转义：base64 里的 `+ / =` 不转会被服务端解成另一串（`+` 还会被当成空格）
    private static func formEncode(_ s: String) -> String {
        var out = ""
        for ch in s {
            switch ch {
            case "+": out += "%2B"
            case "/": out += "%2F"
            case "=": out += "%3D"
            default: out += String(ch)
            }
        }
        return out
    }

    /// `encSecKey` = `(reverse(secretKey) 的字节 → 大整数) ^ 65537 mod n`，左补 0 到 256 位十六进制。
    ///
    /// ⚠️ 2026-12-12 实测纠正：网上流传的 Python 版把「每个字符转 ASCII 再拼成十进制」当大整数，
    ///    那串数**不是同一个数**（字符 `a` 的 97 ≠ 字节 0x61），服务端解出来是乱码 →
    ///    回 `200` + **空 body**。换成「字节拼接」后 unikey 立刻返回 `{"code":200,...}`。
    ///
    /// 没有 BigInt：自己写了个只够用的大整数（`NeteaseBigUInt`，见文件末尾）。
    private static func rsaEncSecKey(_ secretKey: String) -> String {
        let reversedBytes = Array(String(secretKey.reversed()).utf8)
        let cipher = NeteaseBigUInt.modPow(
            base: NeteaseBigUInt.limbs(from: reversedBytes),
            exponent: NeteaseBigUInt.limbs(from: NeteaseBigUInt.hexBytes(weapiPubKey)),
            modulus: NeteaseBigUInt.limbs(from: NeteaseBigUInt.hexBytes(weapiModulus))
        )
        let hex = NeteaseBigUInt.hexString(cipher)
        return String(repeating: "0", count: max(0, 256 - hex.count)) + hex
    }

    /// 从响应头 / cookie 罐里捞出 `MUSIC_U`，存整串 cookie + 昵称头像。
    @discardableResult
    private static func saveLogin(headers: [AnyHashable: Any], profile: [String: Any]?) -> NeteaseLoginProfile {
        let host = URL(string: "https://music.163.com")
        var musicU = ""
        if let host {
            // ① 这次响应的 `Set-Cookie` 里直接挑（最准，就是刚发的那个）
            var fields: [String: String] = [:]
            for (k, v) in headers where (k as? String)?.caseInsensitiveCompare("Set-Cookie") == .orderedSame {
                if let s = v as? String { fields["Set-Cookie"] = s }
            }
            if !fields.isEmpty {
                musicU = HTTPCookie.cookies(withResponseHeaderFields: fields, for: host)
                    .first { $0.name == "MUSIC_U" && !$0.value.isEmpty }?.value ?? ""
            }
        }
        // ② 响应头被合并 / 被 URLSession 直接吃进 cookie 罐时，从罐里捞一次
        if musicU.isEmpty, let host {
            musicU = HTTPCookieStorage.shared.cookies(for: host)?
                .first { $0.name == "MUSIC_U" && !$0.value.isEmpty }?.value ?? ""
        }
        // 收口：四条登录通道（网页 / 手机号 / PC 扫码 / 接口出码）全部走 adoptCookie 落同一个 key，
        // 不允许只更新内存或只弹提示——否则「网页里登上了、回 App 还是没登录」。
        if !musicU.isEmpty { adoptCookie(cookieString(musicU: musicU, host: host)) }
        applyProfile(profile)
        return NeteaseLoginProfile(nickname: profileNickname, avatar: profileAvatar, uid: profileUID)
    }

    /// `music.163.com` 域下所有 cookie 拼成 `a=b; c=d`（同名只留一个，`MUSIC_U` 排第一）。
    ///
    /// 只搬**服务端真的下发过**的 cookie；`__csrf` 若在罐里就自然带上，绝不补造一个
    /// （自造的 `__csrf` / `NMTID` 实测会换来 `-462`）。
    private static func cookieString(musicU: String, host: URL?) -> String {
        var pairs: [String: String] = [:]
        if let host, let all = HTTPCookieStorage.shared.cookies(for: host) {
            for c in all where !c.value.isEmpty && pairs[c.name] == nil { pairs[c.name] = c.value }
        }
        pairs["MUSIC_U"] = musicU
        let rest = pairs.keys.filter { $0 != "MUSIC_U" }.sorted()
        return (["MUSIC_U=\(musicU)"] + rest.map { "\($0)=\(pairs[$0] ?? "")" }).joined(separator: "; ")
    }

    /// 昵称 / 头像 / uid 落盘。接口偶尔回 `null`，一律当没有。
    private static func applyProfile(_ dict: [String: Any]?) {
        guard let dict else { return }
        if let nick = dict["nickname"] as? String, !nick.isEmpty { profileNickname = nick }
        if let avatar = dict["avatarUrl"] as? String, !avatar.isEmpty { profileAvatar = avatar }
        if let uid = dict["userId"] {
            profileUID = String(describing: uid)
            if profileUID == "<null>" { profileUID = "" }
        }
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
        var creator = ""
        if let c = d["creator"] as? [String: Any] {
            if let n = int64(c["userId"]) { creator = String(n) }
        }
        return NeteasePlaylist(
            id: id,
            name: name,
            cover: httpsURL((d["picUrl"] as? String) ?? (d["coverImgUrl"] as? String) ?? ""),
            trackCount: Int(int64(d["trackCount"]) ?? 0),
            playCount: Int(int64(d["playCount"]) ?? 0),
            subscribed: (d["subscribed"] as? Bool) ?? false,
            creatorId: creator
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

// MARK: - 大整数（只为 RSA 服务；1024 位模幂，纯 Swift，不引第三方）
//
// 为什么自己写：`encSecKey` 要做 `m ^ 65537 mod n`，n 是 1024 位。
// Swift 标准库里没有 BigInt，为了这一处引第三方包不值得（工程至今没有第三方依赖）。
//
// 表示法：`[UInt32]` 小端（limbs[0] 是最低 32 位），高位 0 一律裁掉。
// 只实现用得到的几个运算：比较 / 加 / 减 / 左移一位 / 取模 / 加模 / 乘模 / 模幂。
// 量级：1024 位下一次 modPow ≈ 17 次 modMul，实测毫秒级，放主线程也不卡。
fileprivate enum NeteaseBigUInt {
    typealias Limbs = [UInt32]

    /// 大端字节串 → limbs
    static func limbs(from bytes: [UInt8]) -> Limbs {
        guard !bytes.isEmpty else { return [0] }
        var out: Limbs = []
        var end = bytes.count
        while end > 0 {
            let start = max(0, end - 4)
            var v: UInt32 = 0
            for i in start..<end { v = (v << 8) | UInt32(bytes[i]) }
            out.append(v)
            end = start
        }
        return trim(out)
    }

    /// 十六进制串（可带前导 0）→ 大端字节串
    static func hexBytes(_ hex: String) -> [UInt8] {
        var out: [UInt8] = []
        var high: UInt8?
        for ch in hex.unicodeScalars {
            guard let d = digit(ch) else { continue }
            if let h = high {
                out.append((h << 4) | d)
                high = nil
            } else {
                high = d
            }
        }
        if let h = high { out.append(h << 4) }
        return out
    }

    private static func digit(_ s: Unicode.Scalar) -> UInt8? {
        switch s {
        case "0"..."9": return UInt8(s.value - 48)
        case "a"..."f": return UInt8(s.value - 87)
        case "A"..."F": return UInt8(s.value - 55)
        default: return nil
        }
    }

    static func trim(_ a: Limbs) -> Limbs {
        var a = a
        while a.count > 1, a.last == 0 { a.removeLast() }
        return a.isEmpty ? [0] : a
    }

    static func compare(_ a: Limbs, _ b: Limbs) -> Int {
        if a.count != b.count { return a.count < b.count ? -1 : 1 }
        var i = a.count - 1
        while i >= 0 {
            if a[i] != b[i] { return a[i] < b[i] ? -1 : 1 }
            i -= 1
        }
        return 0
    }

    static func add(_ a: Limbs, _ b: Limbs) -> Limbs {
        let n = max(a.count, b.count)
        var out = Limbs(repeating: 0, count: n + 1)
        var carry: UInt64 = 0
        for i in 0..<n {
            let x = i < a.count ? UInt64(a[i]) : 0
            let y = i < b.count ? UInt64(b[i]) : 0
            let s = x + y + carry
            out[i] = UInt32(truncatingIfNeeded: s)
            carry = s >> 32
        }
        out[n] = UInt32(truncatingIfNeeded: carry)
        return trim(out)
    }

    /// 要求 `a >= b`
    static func subtract(_ a: Limbs, _ b: Limbs) -> Limbs {
        var out = a
        var borrow: UInt64 = 0
        for i in 0..<out.count {
            let y = (i < b.count ? UInt64(b[i]) : 0) + borrow
            let x = UInt64(out[i])
            if x >= y {
                out[i] = UInt32(x - y)
                borrow = 0
            } else {
                out[i] = UInt32(truncatingIfNeeded: x &+ (UInt64(1) << 32) &- y)
                borrow = 1
            }
        }
        return trim(out)
    }

    static func shiftLeft1(_ a: Limbs) -> Limbs {
        var out = Limbs(repeating: 0, count: a.count + 1)
        var carry: UInt32 = 0
        for i in 0..<a.count {
            out[i] = (a[i] << 1) | carry
            carry = a[i] >> 31
        }
        out[a.count] = carry
        return trim(out)
    }

    static func bitLength(_ a: Limbs) -> Int {
        var i = a.count - 1
        while i >= 0, a[i] == 0 { i -= 1 }
        if i < 0 { return 0 }
        var v = a[i]
        var bits = 0
        while v > 0 {
            bits += 1
            v >>= 1
        }
        return i * 32 + bits
    }

    static func bit(_ a: Limbs, _ index: Int) -> Bool {
        let limb = index / 32
        guard limb >= 0, limb < a.count else { return false }
        return (a[limb] >> UInt32(index % 32)) & 1 == 1
    }

    /// `a mod m`：二进制长除法（逐位左移一位，够减就减）
    static func mod(_ a: Limbs, _ m: Limbs) -> Limbs {
        let bits = bitLength(a)
        guard bits > 0 else { return [0] }
        var r: Limbs = [0]
        var i = bits - 1
        while i >= 0 {
            r = shiftLeft1(r)
            if bit(a, i) { r[0] |= 1 }
            if compare(r, m) >= 0 { r = subtract(r, m) }
            i -= 1
        }
        return r
    }

    /// `(x + y) mod m`，前提 `x < m`、`y < m`（最多只需减一次）
    static func addMod(_ x: Limbs, _ y: Limbs, _ m: Limbs) -> Limbs {
        let s = add(x, y)
        return compare(s, m) >= 0 ? subtract(s, m) : s
    }

    /// `(a * b) mod m`：逐位「加两倍再按需加 a」，只用 addMod，不建大乘积
    static func mulMod(_ a: Limbs, _ b: Limbs, _ m: Limbs) -> Limbs {
        let bits = bitLength(b)
        guard bits > 0 else { return [0] }
        var r: Limbs = [0]
        var i = bits - 1
        while i >= 0 {
            r = addMod(r, r, m)
            if bit(b, i) { r = addMod(r, a, m) }
            i -= 1
        }
        return r
    }

    static func modPow(base: Limbs, exponent: Limbs, modulus: Limbs) -> Limbs {
        let b = mod(base, modulus)
        let bits = bitLength(exponent)
        guard bits > 0 else { return [1] }
        var r: Limbs = [1]
        if compare(r, modulus) >= 0 { r = mod(r, modulus) }
        var i = bits - 1
        while i >= 0 {
            r = mulMod(r, r, modulus)
            if bit(exponent, i) { r = mulMod(r, b, modulus) }
            i -= 1
        }
        return r
    }

    /// limbs → 小写十六进制（不带前导 0；补到 256 位由调用方做）
    static func hexString(_ a: Limbs) -> String {
        guard let top = a.last else { return "0" }
        var out = String(top, radix: 16)
        if a.count > 1 {
            for i in stride(from: a.count - 2, through: 0, by: -1) {
                out += String(format: "%08x", a[i])
            }
        }
        return out
    }
}

// MARK: - 歌曲评论（2026-12-13 追加，**只读**）
//
// 播放页「热门评论」面板要真实评论，用户明确「不许造假数据」。
//
// 端点：`GET https://music.163.com/api/v1/resource/comments/R_SO_4_<songId>?limit=&offset=`
// - 公开接口，**不需要登录**（带游客 cookie 就是 code=200）；
// - 返回 `hotComments[]`（热门，可能缺）+ `comments[]`（按时间倒序）+ `total`；
// - 每项：`commentId` / `content` / `likedCount` / `time`(ms) / `user.nickname` / `user.avatarUrl`。
//
// ⚠️ 只在本文件**末尾**追加，不动上面的登录 / 风控逻辑（95e8961 刚改过手机号 eapi 那条链路）。

/// 一条网易云评论（只读展示用，不带任何写操作）。
struct NeteaseComment: Identifiable, Equatable {
    let id: Int64
    let nickname: String
    let avatar: URL?
    let content: String
    let likedCount: Int
    /// `2026-12-12`（只到天，评论面板不显示时分）
    let dateText: String
}

extension NeteaseAPI {
    /// 热门评论 + 最新评论（去重后最多 `limit` 条）。
    ///
    /// 失败一律抛出 `NeteaseError`，界面显示「评论加载失败 · 重试」，**不塞假数据**。
    static func comments(id: Int64, limit: Int = 20, offset: Int = 0) async throws -> [NeteaseComment] {
        guard id > 0 else { throw NeteaseError.empty }
        guard let url = URL(string:
            "\(base)/api/v1/resource/comments/R_SO_4_\(id)?limit=\(limit)&offset=\(offset)")
        else { throw NeteaseError.changed }

        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.httpMethod = "GET"
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        req.setValue(activeCookie, forHTTPHeaderField: "Cookie")

        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw NeteaseError.http(http.statusCode)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let json = obj as? [String: Any] else { throw NeteaseError.changed }

        // 业务码：200 正常；其它（含 -460 风控）原样抛给界面
        let code = Int(int64(json["code"]) ?? 0)
        guard code == 200 else {
            let msg = (json["message"] as? String) ?? (json["msg"] as? String) ?? ""
            if looksLikeRisk(code: code, message: msg) {
                throw NeteaseError.risk(code: code, message: msg)
            }
            throw NeteaseError.server(code: code, message: msg)
        }

        let hot = (json["hotComments"] as? [[String: Any]]) ?? []
        let latest = (json["comments"] as? [[String: Any]]) ?? []
        // 一首歌确实可能一条评论都没有：这时返回空数组让界面显示「还没有评论」，不算接口坏了
        if hot.isEmpty, latest.isEmpty, (number(json["total"]) ?? 0) == 0 { return [] }

        var seen = Set<Int64>()
        var out: [NeteaseComment] = []
        for row in hot + latest {
            guard let c = parseComment(row), !seen.contains(c.id) else { continue }
            seen.insert(c.id)
            out.append(c)
            if out.count >= limit { break }
        }
        return out
    }

    private static func parseComment(_ d: [String: Any]) -> NeteaseComment? {
        guard let id = int64(d["commentId"]), id > 0 else { return nil }
        let content = ((d["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }
        let user = (d["user"] as? [String: Any]) ?? [:]
        let nick = (user["nickname"] as? String) ?? "网易云用户"
        let avatar = httpsURL((user["avatarUrl"] as? String) ?? "")
        let liked = Int(int64(d["likedCount"]) ?? 0)
        let ms = number(d["time"]) ?? 0
        let date = Date(timeIntervalSince1970: ms / 1000)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.locale = Locale(identifier: "zh_CN")
        return NeteaseComment(id: id, nickname: nick, avatar: avatar,
                              content: content, likedCount: liked,
                              dateText: fmt.string(from: date))
    }
}

// MARK: - 多音源抽象（2026-12-16：网易云 / QQ音乐 / 酷狗 / 汽水音乐）
//
// 用户原话：「什么酷狗、QQ 网易云、汽水这四个嘛，我们现在不是这四个嘛，打算做」。
// 现状：**只有网易云接了真接口**（`NeteaseAPI`）；QQ音乐 / 酷狗 / 汽水音乐的接口还没给到，
// 先用 `PendingMusicProvider` 占位 —— 任何调用都明确抛「XX音源接口尚未接入」，
// **不崩溃、不假装有数据**。
//
// 后续接新音源只做一件事：写一个 `MusicSourceProvider` 实现（search / songURL / lyric / loginState），
// 在 `MusicSourceRouter.providers` 里把对应的 `PendingMusicProvider` 换掉 ——
// 音源切换 / 登录态 / 单源 & 多音源搜索 / 播放地址 / 分享卡片全部自动跟着走，UI 一行不用改。

/// 四个音源。rawValue 落 `UserDefaults`（当前音源），别改已有 case 的字符串。
enum MusicSource: String, CaseIterable, Codable, Identifiable, Hashable {
    case netease
    case qq
    case kugou
    case soda

    var id: String { rawValue }

    /// 展示名（切换音源 / 登录态 / 分享卡片共用这一个口径）。
    var title: String {
        switch self {
        case .netease: return "网易云"
        case .qq: return "QQ音乐"
        case .kugou: return "酷狗"
        case .soda: return "汽水音乐"
        }
    }

    /// 平台主题色（0xRRGGBB）。用户口径：汽水=绿、QQ音乐=黄、酷狗=蓝、网易云=红。
    /// 分享卡片的播放圆键、音源标识点都用它。
    var themeHex: UInt32 {
        switch self {
        case .netease: return 0xE5453C
        case .qq: return 0xFFC233
        case .kugou: return 0x2F8BFF
        case .soda: return 0x2BCB6E
        }
    }

    /// 主题色圆键上的图标色：黄色太亮、白图标看不清 → QQ音乐用深色，其它用白。
    var themeIconHex: UInt32 {
        switch self {
        case .qq: return 0x2A1F00
        default: return 0xFFFFFF
        }
    }

    /// 登录页里的平台展示名（比 `title` 多一个「音乐」）。
    var loginTitle: String {
        switch self {
        case .netease: return "网易云音乐"
        case .qq: return "QQ音乐"
        case .kugou: return "酷狗音乐"
        case .soda: return "汽水音乐"
        }
    }

    /// 四家全部 iOS 端本地直连：网易云用现有 NeteaseAPI；QQ/酷狗/汽水用各自 provider。
    var isAvailable: Bool { true }

    /// 「选择平台登录」里的顺序（2026-12-16 追加口径：汽水音乐 / QQ音乐 / 网易云音乐 / 酷狗音乐）。
    static let loginPlatformOrder: [MusicSource] = [.soda, .qq, .netease, .kugou]
}

/// 多音源相关的错误。文案直接给用户看，不套自家后端错误码表。
enum MusicSourceError: LocalizedError, Equatable {
    /// 该音源不支持这个动作（例如网易云沿用客户端直连登录页，不走这三家的扫码流程）
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let text): return text
        }
    }
}

/// 某个音源的登录态快照（网易云读真实 cookie + 资料；其余读本机账号 + Keychain 凭据）。
struct MusicLoginState: Equatable {
    var loggedIn: Bool = false
    var nickname: String = ""
    var avatar: String = ""
    var uid: String = ""
    /// 会员状态占位（直连 provider 返回 vip / vipText；网易云没有统一接口时为 nil）
    var vip: Bool? = nil
    var vipText: String = ""
    /// 扫码登录成功后上游下发的凭据（Cookie / sessionid），由 `MusicAccountStore.register` 写入 Keychain。
    /// 2026-12-17 补：之前扫码成功只回报 loggedIn=true，调用方 `register(providerState:for:)` 不带 cookie，
    /// Keychain 里根本没有凭据 → 下一次 `currentCredential(for:)` 仍是空，界面显示登录成功但实际没登录。
    var credential: String? = nil

    static let loggedOut = MusicLoginState()
}

/// 上游返回的二维码（data:image/...;base64 + 轮询 token）
struct MusicQR: Equatable {
    var qrDataURL: String = ""
    var pollToken: String = ""
    var expiresIn: Int = 0
}

/// 官方上游归一化后的歌曲（QQ `songmid` / 酷狗 `FileHash` / 汽水 `track_id` 都是字符串 id）。
struct MusicTrack: Identifiable, Equatable {
    let id: String
    let name: String
    let artists: [String]
    let album: String
    let cover: URL?
    let durationMs: Int64
    let source: MusicSource

    var artistText: String { artists.isEmpty ? "未知歌手" : artists.joined(separator: "/") }

    var durationText: String {
        guard durationMs > 0 else { return "--:--" }
        let total = Int(durationMs / 1000)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// 转成现有界面 / 播放器用的 `NeteaseSong`：
    /// `id` 是稳定的负数（仅作本机缓存键 / 比较），真正的源内 id 放在 `sourceID`。
    var song: NeteaseSong {
        NeteaseSong(id: Self.numericID(id),
                    name: name,
                    artist: artistText,
                    album: album,
                    durationMs: durationMs,
                    cover: cover,
                    fee: 0,
                    source: source,
                    sourceID: id)
    }

    /// FNV-1a 摘要取负值，和网易云 / 本地导入的 id 空间错开。
    private static func numericID(_ text: String) -> Int64 {
        MusicDirectParse.stableID(text)
    }
}

// MARK: - 多账号（每个音源一个账号列表，可并存 / 切换 / 单独退出）
//
// 2026-12-16 追加口径：「网易云 / QQ音乐 / 酷狗 / 汽水音乐 各自支持多个账号登录并存
// （每平台一个账号列表，当前账号可切换，至少能选登录哪个账号、看到每个账号的昵称/会员状态占位、
// 可退出某账号）。数据按 音源 + 账号 存（独立于现有网易云单会话），不要破坏现有网易云登录和后端账号隔离。」
//
// 存储：一份按 **Aevis 账号** 隔离的本机 JSON（`AccountScope.key`），键 = 音源 + 平台 uid。
// 网易云额外存 cookie：切号时回写 `NeteaseAPI.sessionCookie` + `NeteaseSession.refresh()`，
// 现有 `NeteaseSession` / 直连接口 / 后端账号隔离逻辑一行不改。QQ音乐 / 酷狗 / 汽水音乐接口接入后
// 同样的凭据留在各自账号记录里，切换时在此处回写各自 provider 的会话即可。

/// 某个音源下的一个已登录账号。
struct MusicAccount: Codable, Identifiable, Equatable {
    /// `<音源>：<平台 uid>`；uid 还没拿到时用 cookie 的稳定摘要，重复登录 = 更新同一条
    var id: String
    var source: MusicSource
    var uid: String
    var nickname: String
    var avatar: String
    /// 会员状态占位：true 会员 / false 普通 / nil 未同步（本轮不调各平台会员接口）
    var vip: Bool? = nil
    /// 登录方式备注（展示用）
    var loginNote: String = ""
    /// 登录 / 记录时间（Unix 秒）
    var addedAt: Double = 0
    /// 会话凭据（网易云 cookie / 各音源 token）：**只在内存里临时持有**，实际长存 Keychain。
    /// 不参与 Codable → UserDefaults 快照里永远没有 cookie / token。
    var credential: String? = nil

    /// 只持久化展示字段；`credential` 明确排除，Keychain 才是凭据唯一落点。
    private enum CodingKeys: String, CodingKey {
        case id, source, uid, nickname, avatar, vip, loginNote, addedAt
    }

    var displayName: String { nickname.isEmpty ? "已登录账号" : nickname }

    /// 会员状态占位文案（看到每个账号的昵称 / 会员状态）
    var vipText: String {
        guard let vip else { return "会员状态待同步" }
        return vip ? "会员" : "普通用户"
    }
}

/// 每个音源的账号列表 + 当前账号。全局一份，界面通过 `@ObservedObject` 订阅。
@MainActor
final class MusicAccountStore: ObservableObject {
    static let shared = MusicAccountStore()

    /// 登录成功通知：`userInfo["source"] = MusicSource.rawValue`。
    /// 账号页收到立刻弹「登录成功」toast，登录页自己 dismiss 后直接显示该音源账号页。
    static let loginSucceeded = Notification.Name("aevisMusicAccountLoginSucceeded")

    /// 每个音源的账号列表（`音源 → [账号]`）
    @Published private(set) var accounts: [MusicSource: [MusicAccount]] = [:]
    /// 每个音源当前账号 id（nil = 该音源没有当前账号）
    @Published private(set) var activeIDs: [MusicSource: String] = [:]

    private var storageKey: String { AccountScope.key("aevisMusicAccountsV1") }
    private var loadedForKey = ""
    private var scopeObserver: NSObjectProtocol?

    private struct Snapshot: Codable {
        var lists: [String: [MusicAccount]] = [:]
        var active: [String: String] = [:]
    }

    private init() {
        load()
        loadedForKey = storageKey
        // 启动时从 Keychain 恢复每个账号的凭据（App 重启后不用重新登录）
        hydrateCredentials()
        // Aevis 账号切换 → 整份换成新账号的（跟 MusicStore / NeteaseSession 同一口径）
        scopeObserver = NotificationCenter.default.addObserver(
            forName: .aevisAccountScopeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reloadForAccountScope() }
        }
        // 老用户已经有网易云登录态 → 启动时补登记进多账号列表
        reconcileNetease()
    }

    /// 从 Keychain 把凭据填回内存中的 `MusicAccount.credential`（不写盘、不打印）
    private func hydrateCredentials() {
        for source in MusicSource.allCases {
            guard var list = accounts[source] else { continue }
            for index in list.indices {
                list[index].credential = MusicCredentialStore.read(account: list[index])
            }
            accounts[source] = list
        }
    }

    func accounts(for source: MusicSource) -> [MusicAccount] {
        accounts[source] ?? []
    }

    func activeAccount(for source: MusicSource) -> MusicAccount? {
        guard let id = activeIDs[source] else { return nil }
        return accounts[source]?.first { $0.id == id }
    }

    /// 把某个账号设为该音源的当前账号（切换账号）。
    @discardableResult
    func activate(_ accountID: String, for source: MusicSource) -> Bool {
        guard let list = accounts[source],
              let hit = list.first(where: { $0.id == accountID }) else { return false }
        switch source {
        case .netease:
            let cookie = (hit.credential ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cookie.isEmpty else { return false }
            NeteaseAPI.sessionCookie = cookie
            NeteaseAPI.profileNickname = hit.nickname
            NeteaseAPI.profileAvatar = hit.avatar
            NeteaseAPI.profileUID = hit.uid
            // 换号：清上一号的推荐 / 搜索内存缓存和 cookie 罐，别把 A 的歌单带到 B
            NeteaseAPI.scopeDidChange(purgeCookies: true)
            NeteaseSession.shared.refresh()
        case .qq, .kugou, .soda:
            // 三家 provider 每次请求都从 Keychain 按当前账号读凭据，无需内存会话
            guard let credential = MusicCredentialStore.read(account: hit),
                  !credential.isEmpty else { return false }
            break
        }
        activeIDs[source] = accountID
        persist()
        return true
    }

    /// 退出某个账号：从本机账号列表移除。是当前账号就把真实会话切到列表里的下一个 /
    /// 没有下一个就清掉登录态；退出非当前账号不打扰正在用的那个会话。
    func signOut(_ account: MusicAccount) {
        let source = account.source
        guard var list = accounts[source],
              let index = list.firstIndex(where: { $0.id == account.id }) else { return }
        let wasActive = activeIDs[source] == account.id
        // 退出 = 从 Keychain 抹掉凭据（UserDefaults 快照本来就没有）
        MusicCredentialStore.delete(account: account)
        list.remove(at: index)
        accounts[source] = list.isEmpty ? nil : list

        if wasActive {
            if let next = list.first {
                activeIDs[source] = next.id
                activate(next.id, for: source)
                return
            }
            activeIDs[source] = nil
            if source == .netease { NeteaseSession.shared.signOut() }
        }
        persist()
    }

    /// 上游返回鉴权失效（cookie / token 不被接受）→ 清凭据 + 移除该账号，界面提示重新登录。
    func invalidate(_ account: MusicAccount) {
        MusicCredentialStore.delete(account: account)
        signOut(account)
    }

    /// 和网易云真实会话对账：已登录 → 登记进账号列表并标为当前；未登录 → 清当前标记（账号记录保留）。
    /// 登录页成功后 / 账号页出现时 / 启动时都会调；`syncNeteaseSession` 是幂等的。
    func reconcileNetease() {
        syncNeteaseSession(makeActive: NeteaseAPI.isLoggedIn)
    }

    /// 把 `NeteaseAPI` 当前的 cookie + 资料写进账号列表（`音源 + 账号` 一条）。
    /// 同一 uid 重复登录只更新昵称 / 头像 / 凭据，不会生成两个一样的账号。
    func syncNeteaseSession(makeActive: Bool = false) {
        guard NeteaseAPI.isLoggedIn else {
            if activeIDs[.netease] != nil {
                activeIDs[.netease] = nil
                persist()
            }
            return
        }

        let cookie = NeteaseAPI.sessionCookie
        let uid = NeteaseAPI.profileUID.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = "\(MusicSource.netease.rawValue):\(uid.isEmpty ? Self.stableKey(cookie) : uid)"
        var list = accounts[.netease] ?? []
        var index = list.firstIndex(where: { $0.id == id })
        // uid 晚到时（先存了 cookie 摘要、后来资料拉到了）按凭据认回同一条，不生成两个同号
        if index == nil, let byCookie = list.firstIndex(where: { ($0.credential ?? "") == cookie }) {
            let previousID = list[byCookie].id
            list[byCookie].id = id
            if activeIDs[.netease] == previousID { activeIDs[.netease] = id }
            index = byCookie
        }
        if let index = index {
            list[index].uid = uid
            list[index].nickname = NeteaseAPI.profileNickname
            list[index].avatar = NeteaseAPI.profileAvatar
            list[index].credential = cookie
            MusicCredentialStore.save(cookie, account: list[index])
        } else {
            let account = MusicAccount(id: id,
                                       source: .netease,
                                       uid: uid,
                                       nickname: NeteaseAPI.profileNickname,
                                       avatar: NeteaseAPI.profileAvatar,
                                       vip: nil,
                                       loginNote: "网易云官方登录",
                                       addedAt: Date().timeIntervalSince1970,
                                       credential: cookie)
            MusicCredentialStore.save(cookie, account: account)
            list.append(account)
        }
        accounts[.netease] = list
        if makeActive || activeIDs[.netease] == nil || !list.contains(where: { $0.id == activeIDs[.netease] }) {
            activeIDs[.netease] = id
        }
        persist()
    }

    /// 直连音源扫码 / 手动 cookie 登录成功后登记账号（按 音源 + uid 一条，可多账号并存）。
    /// cookie 只在本机账号记录里按需保存，不打印、不上传、不进日志。
    @discardableResult
    func register(providerState: MusicLoginState,
                  for source: MusicSource,
                  cookie: String? = nil) -> MusicAccount {
        let reportedUID = providerState.uid.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = cookie.map { Self.stableKey($0) } ?? ""
        // 上游没回 uid（例如只验了 cookie）→ 用凭据摘要当稳定 uid，Keychain key 才有落点
        let uid = reportedUID.isEmpty ? (fallback.isEmpty ? "pending" : fallback) : reportedUID
        let id = "\(source.rawValue):\(uid)"
        let account = MusicAccount(id: id,
                                   source: source,
                                   uid: uid,
                                   nickname: providerState.nickname,
                                   avatar: providerState.avatar,
                                   vip: providerState.vip,
                                   loginNote: cookie == nil ? "扫码登录" : "手动 Cookie 登录",
                                   addedAt: Date().timeIntervalSince1970,
                                   credential: cookie)
        var list = accounts[source] ?? []
        if let index = list.firstIndex(where: { $0.id == id }) {
            var updated = list[index]
            updated.uid = uid
            updated.nickname = account.nickname
            updated.avatar = account.avatar
            updated.vip = account.vip
            updated.credential = cookie ?? updated.credential
            list[index] = updated
        } else {
            list.append(account)
        }
        accounts[source] = list
        activeIDs[source] = id
        let finalAccount = list.first { $0.id == id } ?? account
        if let cookie, !cookie.isEmpty {
            // 长存 Keychain（key = music.<source>.<uid>）；不写 UserDefaults、不打印
            MusicCredentialStore.save(cookie, account: finalAccount)
        }
        persist()
        return finalAccount
    }

    /// 上游登录态变化时刷新已有账号的昵称 / VIP 占位，不新建账号。
    func applyRemoteState(_ state: MusicLoginState, for source: MusicSource) {
        guard let id = activeIDs[source], var list = accounts[source],
              let index = list.firstIndex(where: { $0.id == id }) else { return }
        let changed = list[index].nickname != state.nickname || list[index].vip != state.vip
        guard changed else { return }
        list[index].nickname = state.nickname.isEmpty ? list[index].nickname : state.nickname
        list[index].avatar = state.avatar.isEmpty ? list[index].avatar : state.avatar
        list[index].vip = state.vip
        accounts[source] = list
        persist()
    }

    func reloadForAccountScope() {
        let key = storageKey
        guard key != loadedForKey else { return }
        accounts = [:]
        activeIDs = [:]
        load()
        loadedForKey = key
        reconcileNetease()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        var lists: [MusicSource: [MusicAccount]] = [:]
        for (raw, list) in snap.lists {
            guard let source = MusicSource(rawValue: raw), !list.isEmpty else { continue }
            lists[source] = list
        }
        accounts = lists
        var active: [MusicSource: String] = [:]
        for (raw, id) in snap.active {
            guard let source = MusicSource(rawValue: raw) else { continue }
            if lists[source]?.contains(where: { $0.id == id }) == true { active[source] = id }
        }
        activeIDs = active
    }

    private func persist() {
        var snap = Snapshot()
        for (source, list) in accounts where !list.isEmpty {
            snap.lists[source.rawValue] = list
        }
        for (source, id) in activeIDs {
            snap.active[source.rawValue] = id
        }
        guard let data = try? JSONEncoder().encode(snap) else { return }
        let d = UserDefaults.standard
        d.set(data, forKey: storageKey)

        // 同步「当前账号」镜像：provider 在非隔离 async 上下文要按 uid 找 Keychain 凭据
        for source in MusicSource.allCases {
            let profilePrefix = "aevisMusicActiveProfile.\(source.rawValue)."
            let uidKey = MusicCredentialStore.activeUIDKey(source)
            if let account = activeIDs[source].flatMap({ id in accounts[source]?.first { $0.id == id } }) {
                d.set(account.uid, forKey: uidKey)
                d.set(account.nickname, forKey: profilePrefix + "nick")
                d.set(account.avatar, forKey: profilePrefix + "avatar")
                if let vip = account.vip {
                    d.set(vip, forKey: profilePrefix + "vip")
                } else {
                    d.removeObject(forKey: profilePrefix + "vip")
                }
            } else {
                d.removeObject(forKey: uidKey)
                d.removeObject(forKey: profilePrefix + "nick")
                d.removeObject(forKey: profilePrefix + "avatar")
                d.removeObject(forKey: profilePrefix + "vip")
            }
        }
    }

    /// uid 还没拿到时用 cookie 的摘要做账号 id（FNV-1a 风格，够稳定就行）
    private static func stableKey(_ text: String) -> String {
        var hash: UInt64 = 1469598103934665603
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(hash, radix: 16)
    }
}

// MARK: - 各音源「我的」（资料卡 / 我喜欢的音乐 / 我创建的歌单，2026-12-17）
//
// 用户原话：「这个不止网易云要做，我现在酷狗可以登也要有这个」——
// 酷狗 / QQ音乐 / 汽水音乐登录后都要有和网易云「我的设置」同形态的「我的」页。
// 数据只从各音源自己的上游拿；拿不到的字段留空 / nil，界面整项不显示，绝不写假 0。

/// 通用音源「我的」资料卡数据（直连 provider 返回自己能拿到的字段）。
struct MusicMineProfile: Equatable {
    var nickname: String = ""
    var avatar: String = ""
    var uid: String = ""
    var vip: Bool? = nil
    /// 关注 / 粉丝 / 累计听歌：上游给了 > 0 的值才填，拿不到为 nil（界面不显示这一项）
    var following: Int? = nil
    var followers: Int? = nil
    var listenCount: Int? = nil
}

/// 通用音源「我的」歌单条目（我喜欢的音乐 / 我创建的歌单 / 我收藏的歌单）。
struct MinePlaylist: Identifiable, Equatable {
    /// 不透明 id：原样交回 `minePlaylistTracks(id:)` 打开曲目
    /// （酷狗 = `mine|<listid>|<global_collection_id>`；QQ = `disstid`）。
    let id: String
    let name: String
    let cover: URL?
    let count: Int
    /// 「我喜欢的音乐」（置顶 + 红心角标）
    let isLiked: Bool
    /// true = 我创建的；false = 我收藏的
    let isCreated: Bool
}

/// 单个音源的接入点。网易云客户端直连；QQ / 酷狗 / 汽水走官方上游。
///
/// 2026-12-16 直连方案：歌曲 id 统一用字符串（QQ `songmid` / 酷狗 `FileHash` / 汽水 `track_id`
/// 都装不进 Int64），搜索返回归一化的 `MusicTrack`，登录态 / 二维码都从各家上游异步读取。
protocol MusicSourceProvider {
    var source: MusicSource { get }
    var isAvailable: Bool { get }
    func search(keyword: String, limit: Int) async throws -> [MusicTrack]
    func songURL(id: String, quality: String?) async throws -> URL
    func lyric(id: String) async throws -> String
    func loginState() async throws -> MusicLoginState
    func loginQRStart() async throws -> MusicQR
    func loginQRPoll(_ token: String) async throws -> MusicLoginState
    /// 手动粘贴 cookie 的登录方式（只有用户主动粘贴时才调用）
    func submitCookie(_ cookie: String) async throws -> MusicLoginState
    // 推荐页（2026-12-17）：**必须声明在 protocol 体内**，只在 extension 里给默认实现的话，
    // 经 `MusicSourceProvider` 存在类型调用会静态分派到默认实现（永远抛「暂不支持」）。
    func recommendSongs(limit: Int, cursor: String?) async throws -> MusicRecommendSongs
    func recommendPlaylists(limit: Int) async throws -> [NeteasePlaylist]
    func hotCharts() async throws -> [NeteasePlaylist]
    func playlistTracks(id: String) async throws -> [MusicTrack]
    // 「我的」（2026-12-17）：同样**必须声明在 protocol 体内**，只在 extension 给默认实现的话
    // 经 `MusicSourceProvider` 存在类型调用会静态分派到默认实现（永远拿到空 / 抛「暂不支持」）。
    func mineProfile() async throws -> MusicMineProfile
    func minePlaylists() async throws -> [MinePlaylist]
    func minePlaylistTracks(id: String) async throws -> [MusicTrack]
}

/// 直连音源推荐歌曲的一批结果（`nextCursor` 非 nil = 还能「换一批」，目前只有汽水 song-tab 支持）。
struct MusicRecommendSongs {
    var songs: [MusicTrack] = []
    var nextCursor: String? = nil
}

/// 推荐页榜单曲目的进程内短缓存：
/// 汽水 `discover` 整包约 1.6MB（榜单曲目已随包带回），点开榜单时直接命中缓存不再重拉；
/// QQ 热歌榜同时出现在「推荐歌曲」和「排行榜」里，也复用同一份。只存内存，杀进程即清。
enum MusicRecommendCache {
    private static let lock = NSLock()
    private static var store: [String: [MusicTrack]] = [:]

    static func get(_ key: String) -> [MusicTrack]? {
        lock.lock(); defer { lock.unlock() }
        return store[key]
    }

    static func put(_ key: String, _ value: [MusicTrack]) {
        lock.lock(); defer { lock.unlock() }
        if store.count >= 40 { store.removeAll() }
        store[key] = value
    }
}

/// 推荐数据（2026-12-17 用户反馈「汽水 / 酷狗 / QQ 推荐页没有」）：
/// 这三家直连音源各自实现自己的真推荐接口；网易云继续走 `NeteaseAPI` 自己的推荐。
/// 默认实现抛「暂不支持」，避免哪个 provider 漏实现时静默显示成空列表。
extension MusicSourceProvider {
    func recommendSongs(limit: Int, cursor: String?) async throws -> MusicRecommendSongs {
        throw MusicSourceError.unsupported("\(source.title)暂时没有推荐歌曲")
    }

    func recommendPlaylists(limit: Int) async throws -> [NeteasePlaylist] {
        throw MusicSourceError.unsupported("\(source.title)暂时没有推荐歌单")
    }

    func hotCharts() async throws -> [NeteasePlaylist] {
        throw MusicSourceError.unsupported("\(source.title)暂时没有排行榜")
    }

    /// 歌单 / 榜单曲目（`id` = 该歌单的 `sourceID`）
    func playlistTracks(id: String) async throws -> [MusicTrack] {
        throw MusicSourceError.unsupported("\(source.title)暂时不支持查看歌单曲目")
    }

    // MARK: 「我的」默认实现（2026-12-17）
    //
    // 没实现的音源：资料返回空白（界面回落到本机账号的昵称 / 头像 / uid，不报错、不造假）；
    // 歌单类如实抛「暂不支持」，界面原样提示，不拿别家数据冒充。

    func mineProfile() async throws -> MusicMineProfile {
        MusicMineProfile()
    }

    func minePlaylists() async throws -> [MinePlaylist] {
        throw MusicSourceError.unsupported("\(source.title)暂不支持展示我的歌单")
    }

    func minePlaylistTracks(id: String) async throws -> [MusicTrack] {
        throw MusicSourceError.unsupported("\(source.title)暂不支持查看歌单曲目")
    }
}

/// 网易云：包现有 `NeteaseAPI`，继续保持客户端直连（登录走现有四入口面板）。
struct NeteaseMusicProvider: MusicSourceProvider {
    let source: MusicSource = .netease
    var isAvailable: Bool { true }

    func search(keyword: String, limit: Int) async throws -> [MusicTrack] {
        var directError: Error?
        do {
            let songs = try await NeteaseAPI.search(keyword: keyword, limit: limit)
            if !songs.isEmpty {
                return songs.map { song in
                    MusicTrack(id: String(song.id),
                               name: song.name,
                               artists: song.artist.isEmpty ? [] : song.artist.components(separatedBy: "/"),
                               album: song.album,
                               cover: song.cover,
                               durationMs: song.durationMs,
                               source: .netease)
                }
            }
        } catch {
            directError = error
        }
        // 2026-12-17 备用路线（零砚指定）：主直连失败/空结果时走 api.bugpk.com/api/163_music 的
        // 公开搜索接口（只兜底搜索/歌词这类元数据；它的播放链接只是 outer/url 公开外链，实测拿不到音频，不兜底 songURL）。
        if let rows = await NeteaseBackup.search(keyword: keyword, limit: limit), !rows.isEmpty {
            return rows.map { song in
                MusicTrack(id: String(song.id),
                           name: song.name,
                           artists: song.artist.isEmpty ? [] : song.artist.components(separatedBy: "/"),
                           album: song.album,
                           cover: song.cover,
                           durationMs: song.durationMs,
                           source: .netease)
            }
        }
        if let directError { throw directError }
        return []
    }

    func songURL(id: String, quality: String?) async throws -> URL {
        guard let numeric = Int64(id) else { throw MusicSourceError.unsupported("网易云歌曲 id 无效") }
        return try await NeteaseAPI.songURL(id: numeric, level: quality ?? "exhigh")
    }

    func lyric(id: String) async throws -> String {
        guard let numeric = Int64(id) else { throw MusicSourceError.unsupported("网易云歌曲 id 无效") }
        do {
            let text = try await NeteaseAPI.lyric(id: numeric)
            if !text.isEmpty { return text }
        } catch {
            if let backup = await NeteaseBackup.lyric(id: numeric), !backup.isEmpty { return backup }
            throw error
        }
        if let backup = await NeteaseBackup.lyric(id: numeric), !backup.isEmpty { return backup }
        return ""
    }

    func loginState() async throws -> MusicLoginState {
        MusicLoginState(loggedIn: NeteaseAPI.isLoggedIn,
                        nickname: NeteaseAPI.profileNickname,
                        avatar: NeteaseAPI.profileAvatar,
                        uid: NeteaseAPI.profileUID)
    }

    // 网易云沿用现有 `NeteaseLoginSheet`（网页 / 手机号 / PC 扫码 / 直接出码），不走官方上游 QR
    func loginQRStart() async throws -> MusicQR {
        throw MusicSourceError.unsupported("网易云请从现有登录入口登录")
    }

    func loginQRPoll(_ token: String) async throws -> MusicLoginState {
        throw MusicSourceError.unsupported("网易云请从现有登录入口登录")
    }

    func submitCookie(_ cookie: String) async throws -> MusicLoginState {
        throw MusicSourceError.unsupported("网易云请从现有登录入口登录")
    }
}

/// 网易云备用路线：`https://api.bugpk.com/api/163_music`（第三方公益接口，GET 无鉴权）。
/// 2026-12-17 实测：`type=search&s=<词>` → `data.songs[{id,name,artists,album,picUrl,duration}]`；
/// `type=lyric&id=<id>` → `data.lrc`；`type=song&id=` → 歌名/歌手/专辑。
/// ⚠ 它的 `type=url` 永远只回 `music.163.com/song/media/outer/url?id=<id>.mp3` 公开外链
/// （实测 5 首全是 721B 的 `{"code":-462}` 验证页，不是音频）→ 只当搜索/歌词的兜底，不碰播放地址。
enum NeteaseBackup {
    static let base = "https://api.bugpk.com/api/163_music"

    private static func getJSON(_ query: String) async -> [String: Any]? {
        guard let url = URL(string: base + "?" + query) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    static func search(keyword: String, limit: Int) async -> [NeteaseSong]? {
        guard !keyword.isEmpty else { return nil }
        let q = "type=search&s=" + MusicDirectParse.queryEncode(keyword)
        guard let obj = await getJSON(q),
              let data = obj["data"] as? [String: Any],
              let songs = data["songs"] as? [[String: Any]] else { return nil }
        let out: [NeteaseSong] = songs.prefix(max(0, limit)).compactMap { row in
            let idText = MusicDirectParse.string(row["id"])
            guard let id = Int64(idText), id > 0 else { return nil }
            let name = MusicDirectParse.string(row["name"])
            guard !name.isEmpty else { return nil }
            let coverText = MusicDirectParse.string(row["picUrl"])
            return NeteaseSong(id: id,
                               name: name,
                               artist: MusicDirectParse.string(row["artists"]),
                               album: MusicDirectParse.string(row["album"]),
                               durationMs: Int64(MusicDirectParse.int(row["duration"])),
                               cover: coverText.isEmpty ? nil : URL(string: coverText),
                               fee: 0)
        }
        return out
    }

    static func lyric(id: Int64) async -> String? {
        let q = "type=lyric&id=" + String(id)
        guard let obj = await getJSON(q),
              let data = obj["data"] as? [String: Any] else { return nil }
        let lrc = MusicDirectParse.string(data["lrc"])
        return lrc.isEmpty ? nil : lrc
    }
}

// MARK: - 音源凭据（Keychain 长存，§6.5）
//
// 只进 Keychain：service = "AevisMusicToken"、account = "music.<source>.<uid>"、
// kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly；存 JSON `{cookie, expiresAt, refreshToken, profile, source, uid}`。
// UserDefaults 快照里没有 cookie / token；日志不打印。

struct MusicStoredCredential: Codable, Equatable {
    var cookie: String = ""
    var expiresAt: Double = 0
    var refreshToken: String = ""
    var nickname: String = ""
    var avatar: String = ""
    var vip: Bool? = nil
    var source: String = ""
    var uid: String = ""
    var needsRelogin: Bool = false
}

enum MusicCredentialStore {
    private static let service = "AevisMusicToken"

    static func activeUIDKey(_ source: MusicSource) -> String { "aevisMusicActiveUID.\(source.rawValue)" }

    static func key(source: MusicSource, uid: String) -> String { "music.\(source.rawValue).\(uid)" }

    /// `MusicAccount.id` 形如 `qq:<uid>` → `music.qq.<uid>`
    static func key(account: MusicAccount) -> String {
        "music." + account.id.replacingOccurrences(of: ":", with: ".")
    }

    // MARK: 底层 Keychain（独立 service + ThisDeviceOnly）

    private static func writeRaw(_ value: String, accountKey: String) {
        guard !value.isEmpty, let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func readRaw(_ accountKey: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func deleteRaw(_ accountKey: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: 读写

    static func save(_ value: String, accountKey: String, source: MusicSource, uid: String, profile: MusicAccount? = nil) {
        guard !value.isEmpty else { return }
        var item = MusicStoredCredential()
        item.cookie = value
        item.source = source.rawValue
        item.uid = uid
        item.expiresAt = Date().timeIntervalSince1970 + 3600
        if let profile {
            item.nickname = profile.nickname
            item.avatar = profile.avatar
            item.vip = profile.vip
        }
        if let data = try? JSONEncoder().encode(item), let text = String(data: data, encoding: .utf8) {
            writeRaw(text, accountKey: accountKey)
        }
    }

    static func save(_ value: String, source: MusicSource, uid: String) {
        save(value, accountKey: key(source: source, uid: uid), source: source, uid: uid)
    }

    static func save(_ value: String, account: MusicAccount) {
        save(value, accountKey: key(account: account), source: account.source, uid: account.uid, profile: account)
    }

    static func readItem(_ accountKey: String) -> MusicStoredCredential? {
        guard let text = readRaw(accountKey) else { return nil }
        if let data = text.data(using: .utf8), let item = try? JSONDecoder().decode(MusicStoredCredential.self, from: data) {
            return item
        }
        return MusicStoredCredential(cookie: text)
    }

    static func readCookie(source: MusicSource, uid: String) -> String? {
        readItem(key(source: source, uid: uid))?.cookie
    }

    static func read(account: MusicAccount) -> String? {
        readItem(key(account: account))?.cookie
    }

    static func delete(account: MusicAccount) {
        deleteRaw(key(account: account))
    }

    /// 标记 needsRelogin（刷新失败保留旧值，不删）
    static func markNeedsRelogin(account: MusicAccount) {
        let k = key(account: account)
        guard var item = readItem(k) else { return }
        item.needsRelogin = true
        if let data = try? JSONEncoder().encode(item), let text = String(data: data, encoding: .utf8) {
            writeRaw(text, accountKey: k)
        }
    }

    // MARK: 非隔离读取（provider 是 async 非隔离上下文）

    static func activeState(for source: MusicSource) -> MusicLoginState {
        let d = UserDefaults.standard
        guard let uid = d.string(forKey: activeUIDKey(source)), !uid.isEmpty else { return .loggedOut }
        let prefix = "aevisMusicActiveProfile.\(source.rawValue)."
        let vip = d.object(forKey: prefix + "vip") as? Bool
        return MusicLoginState(loggedIn: true,
                               nickname: d.string(forKey: prefix + "nick") ?? "",
                               avatar: d.string(forKey: prefix + "avatar") ?? "",
                               uid: uid,
                               vip: vip)
    }

    static func currentCredential(for source: MusicSource) -> String? {
        let d = UserDefaults.standard
        guard let uid = d.string(forKey: activeUIDKey(source)), !uid.isEmpty else { return nil }
        return readCookie(source: source, uid: uid)
    }
}

// MARK: - 直连公共工具（MD5 / SHA1 / UA / 二维码 / JSON）

enum MusicDirectCrypto {
    static func md5(_ text: String) -> String {
        let data = Data(text.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        _ = data.withUnsafeBytes { bytes in
            CC_MD5(bytes.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha1(_ text: String) -> String {
        let data = Data(text.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        _ = data.withUnsafeBytes { bytes in
            CC_SHA1(bytes.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    /// QQ g_tk 用的 hash33：h=5381; h += (h<<5)+ord(ch); h & 0x7fffffff
    static func hash33(_ text: String) -> UInt32 {
        var h: UInt32 = 5381
        for ch in text.unicodeScalars {
            h = (h << 5) &+ h &+ UInt32(ch.value)
        }
        return h & 0x7fffffff
    }

    /// QQ ptqrtoken 用的 hash33：**初值是 0**（2026-12-17 实测：初值 5381 会让 ptqrlogin 返回 HTTP 403，
    /// 初值 0 才返回正常的 ptuiCB）。别和 g_tk 那份混用。
    static func hash33Token(_ text: String) -> UInt32 {
        var h: UInt32 = 0
        for ch in text.unicodeScalars {
            h = (h << 5) &+ h &+ UInt32(ch.value)
        }
        return h & 0x7fffffff
    }

    static func hexToDecimal(_ hex: String) -> String {
        var digits = [0]
        for ch in hex.lowercased() {
            let value: Int
            if let v = Int(String(ch), radix: 16) { value = v } else { continue }
            var carry = value
            for i in 0..<digits.count {
                let n = digits[i] * 16 + carry
                digits[i] = n % 10
                carry = n / 10
            }
            while carry > 0 {
                digits.append(carry % 10)
                carry /= 10
            }
        }
        return digits.reversed().map { String($0) }.joined()
    }

    static func randomString(_ length: Int, upper: Bool = true) -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        let out = (0..<length).map { _ in String(chars[Int.random(in: 0..<chars.count)]) }.joined()
        return upper ? out.uppercased() : out
    }

    static func randomDecimal(_ length: Int) -> String {
        (0..<length).map { _ in String(Int.random(in: 0...9)) }.joined()
    }

    static func decimal(_ value: Int64) -> String { String(value) }
}

enum MusicDirectUA {
    static let chrome = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
    static let chrome120 = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    static let lunaPC = "LunaPC/3.0.0(290101097)"
    static let mobile = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 Mobile/15E148 Safari/604.1"
}

enum MusicDirectParse {
    /// 剥 JSONP 再解析 JSON 对象
    static func object(_ data: Data) throws -> [String: Any] {
        var text = String(data: data, encoding: .utf8) ?? ""
        if let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}") {
            text = String(text[open...close])
        }
        guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let object = value as? [String: Any] else {
            throw APIError.decode("音源返回的数据看不懂（可能改了接口）")
        }
        return object
    }

    static func string(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    static func int(_ value: Any?) -> Int {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String, let parsed = Int(text) { return parsed }
        return 0
    }

    static func bool(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        return int(value) != 0
    }

    static func https(_ raw: String) -> String {
        raw.hasPrefix("http://") ? "https://" + raw.dropFirst("http://".count) : raw
    }

    static func query(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
    }

    /// 严格 query 值编码：在 `.urlQueryAllowed` 基础上再转义 `& = + ? #`。
    /// `.urlQueryAllowed` 会放行 `&`/`=`/`+`，值里带这些字符时会把 query 拆开：
    /// 酷狗扫码 `qrcode_txt=https://h5.kugou.com/.../index.html?appid=1005&` 结尾的 `&`
    /// 直接多切出一个空参数，服务端按解析后的参数重算签名 → `error_code 20006 参数错误`
    /// （2026-12-17 用 Python 复现：放宽编码 20006，严格编码 200 出码）。
    static func queryEncode(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    /// 源内字符串 id → 稳定负 Int64（FNV-1a 摘要取负，和网易云正数 id 空间错开）。
    /// 汽水 / 酷狗 / QQ 的歌单、榜单没有 Int64 原生 id，卡片 `Identifiable.id` 与封面缓存键都用它。
    static func stableID(_ text: String) -> Int64 {
        var hash: UInt64 = 1469598103934665603
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        let positive = Int64(hash & 0x7fff_ffff_ffff_ffff)
        return -max(positive, 1)
    }

    static func parseCookie(_ raw: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in raw.components(separatedBy: ";") {
            let kv = part.components(separatedBy: "=")
            guard kv.count >= 2 else { continue }
            let key = kv[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = kv.dropFirst().joined(separator: "=").trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { out[key] = value }
        }
        return out
    }

    /// 从多行 / 逗号拼接的 Set-Cookie 原文里精确抠出某个 cookie 值（不依赖它排在第几个）
    static func cookieValue(named name: String, in raw: String) -> String {
        let separators = CharacterSet(charactersIn: ";,\n\r")
        for part in raw.components(separatedBy: separators) {
            let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = name + "="
            if text.hasPrefix(prefix) {
                let value = String(text.dropFirst(prefix.count))
                if !value.isEmpty { return value }
            }
        }
        return ""
    }

    /// 把 `HTTPURLResponse` 里所有 `Set-Cookie` 解析成 `[name: value]`。
    ///
    /// 为什么不用 `allHeaderFields` 直接抠：iOS 会把多条 `Set-Cookie` 用 `, ` 拼成一行，
    /// 而 `Expires=Wed, 21 Oct 2015 …` 里本身就有逗号 —— 简单按逗号切会把 cookie 切碎
    /// （QQ 换票链的 `p_skey` / 汽水的 `sessionid` 都靠这一步）。
    /// 这里按 RFC 6265 的形态「`, 名字=`」切分多条，再每条只取第一个 `;` 之前。
    static func setCookies(from http: HTTPURLResponse?) -> [String: String] {
        guard let http else { return [:] }
        var raw = ""
        for (key, value) in http.allHeaderFields {
            guard let name = key as? String, name.lowercased() == "set-cookie" else { continue }
            raw += (raw.isEmpty ? "" : "\n") + "\(value)"
        }
        guard !raw.isEmpty else { return [:] }
        let split = raw.replacingOccurrences(
            of: ",\\s*(?=[A-Za-z0-9_#.\\-]+=)", with: "\n", options: .regularExpression)
        var out: [String: String] = [:]
        for chunk in split.components(separatedBy: "\n") {
            let first = chunk.components(separatedBy: ";").first ?? chunk
            guard let eq = first.firstIndex(of: "=") else { continue }
            let name = first[..<eq].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = first[first.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, !value.isEmpty { out[name] = value }
        }
        return out
    }

    /// 从响应头取某个 cookie；响应头里没有再去 `HTTPCookieStorage.shared`（`URLSession.shared`
    /// 会把 Set-Cookie 自动收进共享存储，个别系统版本不再在 `allHeaderFields` 里保留它）。
    static func setCookieValue(named name: String, from http: HTTPURLResponse?, url: URL?) -> String {
        let direct = setCookies(from: http)[name] ?? ""
        if !direct.isEmpty { return direct }
        guard let url, let list = HTTPCookieStorage.shared.cookies(for: url) else { return "" }
        return list.first { $0.name == name }?.value ?? ""
    }

    static func track(id: String, name: String, artists: [String], album: String, cover: String,
                      durationMs: Int64, source: MusicSource) -> MusicTrack? {
        guard !id.isEmpty, !name.isEmpty else { return nil }
        let urlText = https(cover)
        return MusicTrack(id: id,
                          name: name,
                          artists: artists.filter { !$0.isEmpty },
                          album: album,
                          cover: urlText.isEmpty ? nil : URL(string: urlText),
                          durationMs: durationMs,
                          source: source)
    }

    /// 生成二维码图片的 data URL（酷狗扫码只要 key，客户端自己画）
    static func qrDataURL(from text: String) -> String? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext(options: nil)
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        let png = UIImage(cgImage: cg).pngData()
        guard let png else { return nil }
        return "data:image/png;base64," + png.base64EncodedString()
    }
}

// MARK: - 路线模型（§6.6 / §6.7）

enum MusicCapability: String, CaseIterable {
    case search, lyric, url, login
    /// 推荐页（推荐歌曲 / 排行榜 / 推荐歌单 / 歌单曲目）：2026-12-17 新增，和搜索 / 播放的路线、熔断互不干扰
    case recommend
}

struct MusicRoute: Codable, Equatable {
    var name: String
    var base: String
    var path: String
    var method: String = "GET"
    var headers: [String: String] = [:]
    var priority: Int = 100
    var enabled: Bool = true
}

struct MusicRouteSettings: Equatable {
    var timeoutMs: Int = 8000
    var maxAttempts: Int = 3
    var cooldownSec: Int = 300
}

/// 路线表 + 熔断 + 热更（hotcfg `musicRoutes.sources.{qishui|kugou|qq}.{search|lyric|url|login}`）
enum MusicRouteStore {
    private struct Breaker {
        var fails: Int = 0
        var cooldownUntil: Date = .distantPast
        var probeUsed: Bool = false
    }

    private static let lock = NSLock()
    private static var breakers: [String: Breaker] = [:]
    private static var hotSources: [String: [String: [MusicRoute]]] = [:]
    private static var settings = MusicRouteSettings()
    private static var lastHotRaw: String = ""

    static func gatewayKey(_ source: MusicSource) -> String {
        switch source {
        case .soda: return "qishui"
        case .kugou: return "kugou"
        case .qq: return "qq"
        case .netease: return "netease"
        }
    }

    private static func clampInt(_ value: Any?, _ low: Int, _ high: Int, _ fallback: Int) -> Int {
        let n: Int
        if let v = value as? Int { n = v }
        else if let v = value as? NSNumber { n = v.intValue }
        else if let v = value as? String, let parsed = Int(v) { n = parsed }
        else { return fallback }
        return min(max(n, low), high)
    }

    private static func validateRoutes(_ list: [[String: Any]]) -> [MusicRoute] {
        var out: [MusicRoute] = []
        for raw in list {
            guard let name = raw["name"] as? String, !name.isEmpty,
                  let base = raw["base"] as? String, base.hasPrefix("https://"),
                  let path = raw["path"] as? String, path.hasPrefix("/"),
                  let method = raw["method"] as? String, !method.isEmpty else { continue }
            let priority: Int
            if let p = raw["priority"] as? Int { priority = p }
            else if let p = raw["priority"] as? NSNumber { priority = p.intValue }
            else { continue }
            guard (0...999).contains(priority) else { continue }
            let enabled = (raw["enabled"] as? Bool) ?? true
            guard enabled else { continue }
            var headers: [String: String] = [:]
            if let dict = raw["headers"] as? [String: Any] {
                for (k, v) in dict { headers[k] = MusicDirectParse.string(v) }
            }
            out.append(MusicRoute(name: name, base: base, path: path, method: method,
                                  headers: headers, priority: priority, enabled: true))
        }
        out.sort { $0.priority < $1.priority }
        return Array(out.prefix(8))
    }

    private static func reloadHotIfNeeded() {
        guard let hotcfg = BootstrapStore.snapshot?.hotcfg,
              let root = hotcfg["musicRoutes"] as? [String: Any] else { return }
        if let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]),
           let raw = String(data: data, encoding: .utf8), raw == lastHotRaw {
            return
        }
        var parsed: [String: [String: [MusicRoute]]] = [:]
        if let sources = root["sources"] as? [String: Any] {
            for (sourceKey, rawCaps) in sources {
                guard ["qishui", "kugou", "qq"].contains(sourceKey),
                      let caps = rawCaps as? [String: Any] else { continue }
                var capMap: [String: [MusicRoute]] = [:]
                for (capKey, rawList) in caps {
                    guard MusicCapability(rawValue: capKey) != nil,
                          let list = rawList as? [[String: Any]] else { continue }
                    let routes = validateRoutes(list)
                    if !routes.isEmpty { capMap[capKey] = routes }
                }
                if !capMap.isEmpty { parsed[sourceKey] = capMap }
            }
        }
        var s = MusicRouteSettings()
        s.timeoutMs = clampInt(root["timeoutMs"], 1000, 30000, 8000)
        s.maxAttempts = clampInt(root["maxAttempts"], 1, 5, 3)
        s.cooldownSec = clampInt(root["cooldownSec"], 0, 86400, 300)
        if let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]) {
            lastHotRaw = String(data: data, encoding: .utf8) ?? ""
        }
        hotSources = parsed
        settings = s
    }

    static func currentSettings() -> MusicRouteSettings {
        lock.lock(); defer { lock.unlock() }
        reloadHotIfNeeded()
        return settings
    }

    static func routes(for source: MusicSource, capability: MusicCapability) -> [MusicRoute] {
        lock.lock(); defer { lock.unlock() }
        reloadHotIfNeeded()
        let key = gatewayKey(source)
        if var hot = hotSources[key]?[capability.rawValue], !hot.isEmpty {
            // 2026-12-29：线上热更把汽水搜索指到 /luna/pc/search/track（LunaPC UA），实测 HTTP 200 但 body 为空
            // （该接口是 App 协议、要签名，web 侧用不了）。命中这条就剔掉、回落本地默认的 /luna/pc/search/all。
            if source == .soda && capability == .search {
                hot = hot.filter { !$0.path.contains("/luna/pc/search/track") }
            }
            if !hot.isEmpty { return hot }
        }
        return defaults[source]?[capability] ?? []
    }

    // MARK: 熔断（按 source + capability + route 维度，不跨能力共用）

    private static func breakerKey(_ source: MusicSource, _ capability: MusicCapability, _ route: MusicRoute) -> String {
        "\(source.rawValue)|\(capability.rawValue)|\(route.name)|\(route.base)\(route.path)"
    }

    /// 冷却中 → 跳过；冷却结束 → 只放 1 个探测请求（probe）
    static func isAvailable(_ source: MusicSource, _ capability: MusicCapability, _ route: MusicRoute) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let key = breakerKey(source, capability, route)
        guard let b = breakers[key] else { return true }
        let now = Date()
        if now < b.cooldownUntil { return false }
        if b.fails >= 2 && !b.probeUsed {
            var next = b
            next.probeUsed = true
            breakers[key] = next
            return true
        }
        return b.fails < 2
    }

    static func markFailure(_ source: MusicSource, _ capability: MusicCapability, _ route: MusicRoute, severe: Bool) {
        let cd = TimeInterval(currentSettings().cooldownSec)
        guard cd > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        let key = breakerKey(source, capability, route)
        var b = breakers[key] ?? Breaker()
        b.fails += 1
        b.probeUsed = false
        if severe || b.fails >= 2 {
            b.fails = 2
            b.cooldownUntil = Date().addingTimeInterval(cd)
        }
        breakers[key] = b
    }

    static func markSuccess(_ source: MusicSource, _ capability: MusicCapability, _ route: MusicRoute) {
        lock.lock(); defer { lock.unlock() }
        breakers.removeValue(forKey: breakerKey(source, capability, route))
    }

    static func serverMessage(_ data: Data) -> String {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return "" }
        for key in ["msg", "message", "error", "errmsg"] {
            let text = MusicDirectParse.string(json[key])
            if !text.isEmpty { return text }
        }
        if let info = json["status_info"] as? [String: Any] {
            let text = MusicDirectParse.string(info["status_msg"])
            if !text.isEmpty { return text }
        }
        return ""
    }

    // MARK: 内置默认路线（§6.6 表）

    private static func r(_ name: String, _ base: String, _ path: String, _ priority: Int,
                          method: String = "GET", headers: [String: String] = [:]) -> MusicRoute {
        MusicRoute(name: name, base: base, path: path, method: method, headers: headers, priority: priority, enabled: true)
    }

    static let defaults: [MusicSource: [MusicCapability: [MusicRoute]]] = [
        .soda: [
            .search: [
                r("pc", "https://api.qishui.com", "/luna/pc/search/all", 10,
                  headers: ["User-Agent": MusicDirectUA.chrome, "Accept": "application/json"])
            ],
            .lyric: [
                r("h5", "https://beta-luna.douyin.com", "/luna/h5/seo_track", 10,
                  headers: ["User-Agent": MusicDirectUA.chrome120])
            ],
            .url: [
                r("h5", "https://beta-luna.douyin.com", "/luna/h5/seo_track", 10,
                  headers: ["User-Agent": MusicDirectUA.chrome120])
            ],
            .login: [
                r("qr", "https://api.qishui.com", "/passport/web/get_qrcode/", 10),
                r("qr-poll", "https://api.qishui.com", "/passport/web/check_qrconnect/", 20, method: "POST"),
                r("me", "https://api.qishui.com", "/luna/pc/me", 30)
            ],
            // 推荐页（匿名可用的 pc_web 接口，2026-12-17 实测）：
            // song-tab 推荐歌曲（cursor 递增翻页）/ discover/mix 推荐歌单 / discover 榜单 / playlist/detail 歌单曲目
            .recommend: [
                r("song-tab", "https://api.qishui.com", "/luna/pc/feed/song-tab", 10, method: "POST",
                  headers: ["User-Agent": MusicDirectUA.chrome, "Accept": "application/json"]),
                r("discover-mix", "https://api.qishui.com", "/luna/pc/discover/mix", 20, method: "POST",
                  headers: ["User-Agent": MusicDirectUA.chrome, "Accept": "application/json"]),
                r("discover", "https://api.qishui.com", "/luna/pc/discover", 30, method: "POST",
                  headers: ["User-Agent": MusicDirectUA.chrome, "Accept": "application/json"]),
                r("playlist-detail", "https://api.qishui.com", "/luna/pc/playlist/detail", 40,
                  headers: ["User-Agent": MusicDirectUA.chrome, "Accept": "application/json"])
            ]
        ],
        .kugou: [
            .search: [
                r("gateway", "https://gateway.kugou.com", "/v2/search/song", 10,
                  headers: ["x-router": "complexsearch.kugou.com"])
            ],
            .lyric: [
                r("lyrics-search", "https://lyrics.kugou.com", "/v1/search", 10),
                r("lyrics-download", "https://lyrics.kugou.com", "/download", 20)
            ],
            .url: [
                r("gateway", "https://gateway.kugou.com", "/v5/url", 10,
                  headers: ["x-router": "trackercdn.kugou.com"])
            ],
            .login: [
                r("qr", "https://login-user.kugou.com", "/v2/qrcode", 10),
                r("qr-poll", "https://login-user.kugou.com", "/v2/get_userinfo_qrcode", 20),
                r("me", "https://gateway.kugou.com", "/v3/get_my_info", 30,
                  headers: ["x-router": "usercenter.kugou.com"]),
                r("vip", "https://kugouvip.kugou.com", "/v1/get_union_vip", 40)
            ],
            // 推荐页（2026-12-17 实测）：
            // 前三条走 gateway（签名参数**去掉 srcappid**，见 `recommendParams`）；
            // 后两条是 mobiles.kugou.com 免签名 web 接口（榜单列表 / 榜单曲目），用 Chrome UA + Referer。
            .recommend: [
                r("special-recommend", "https://gateway.kugou.com", "/v2/special_recommend", 10, method: "POST",
                  headers: ["x-router": "specialrec.service.kugou.com"]),
                r("everyday-recommend", "https://gateway.kugou.com", "/everyday_song_recommend", 20, method: "POST",
                  headers: ["x-router": "everydayrec.service.kugou.com"]),
                r("playlist-songs", "https://gateway.kugou.com", "/pubsongs/v2/get_other_list_file_nofilt", 30),
                r("rank-list", "https://mobiles.kugou.com", "/api/v3/rank/list", 40,
                  headers: ["Referer": "https://m.kugou.com/", "User-Agent": MusicDirectUA.chrome]),
                r("rank-song", "https://mobiles.kugou.com", "/api/v3/rank/song", 50,
                  headers: ["Referer": "https://m.kugou.com/", "User-Agent": MusicDirectUA.chrome])
            ]
        ],
        .qq: [
            .search: [
                r("search", "https://c.y.qq.com", "/soso/fcgi-bin/client_search_cp", 10,
                  headers: ["Referer": "https://c.y.qq.com/", "User-Agent": MusicDirectUA.chrome]),
                r("smartbox", "https://c.y.qq.com", "/smartbox/search_smartbox_web", 20,
                  headers: ["Referer": "https://y.qq.com/", "User-Agent": MusicDirectUA.chrome])
            ],
            .lyric: [
                r("musicu", "https://u.y.qq.com", "/cgi-bin/musicu.fcg", 10,
                  headers: ["Referer": "https://y.qq.com/portal/player.html", "User-Agent": MusicDirectUA.chrome]),
                r("fcg", "https://c.y.qq.com", "/lyric/fcgi-bin/fcg_query_lyric_new.fcg", 20,
                  headers: ["Referer": "https://c.y.qq.com/", "User-Agent": MusicDirectUA.chrome])
            ],
            .url: [
                r("musicu", "https://u.y.qq.com", "/cgi-bin/musicu.fcg", 10,
                  headers: ["Referer": "https://y.qq.com/portal/player.html", "User-Agent": MusicDirectUA.chrome])
            ],
            .login: [
                r("qr", "https://ssl.ptlogin2.qq.com", "/ptqrshow", 10),
                r("qr-poll", "https://ssl.ptlogin2.qq.com", "/ptqrlogin", 20),
                r("graph", "https://graph.qq.com", "/oauth2.0/authorize", 30)
            ],
            // 推荐页（匿名 musicu + 歌单详情 fcg，2026-12-17 实测）：
            // musicu 一条路线承载 GetAll（榜单列表）/ GetDetail（榜单曲目/热歌推荐）/ get_hot_recommend（推荐歌单）
            .recommend: [
                r("musicu", "https://u.y.qq.com", "/cgi-bin/musicu.fcg", 10,
                  headers: ["Referer": "https://y.qq.com/portal/player.html", "User-Agent": MusicDirectUA.chrome]),
                r("playlist-detail", "https://c.y.qq.com", "/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg", 20,
                  headers: ["Referer": "https://y.qq.com/", "User-Agent": MusicDirectUA.chrome])
            ]
        ]
    ]
}

// MARK: - 直连传输（单路线客户端：熔断 + 业务错误不切线路）

/// 业务 / 登录态错误：立即抛给界面，**不切线路、不计熔断**（QQ 需 cookie、酷狗 20028、汽水签名/失效等）
enum MusicDirectError: LocalizedError, Equatable {
    case business(String)

    var errorDescription: String? {
        switch self {
        case .business(let text): return text
        }
    }
}

struct MusicDirectClient {
    let source: MusicSource
    var capability: MusicCapability = .search

    /// 默认请求构造：route.base + 传入的相对 path（含 query），route.headers 作为默认头
    static func request(route: MusicRoute, pathWithQuery: String, method: String = "GET",
                        headers: [String: String] = [:], body: Data? = nil) -> URLRequest? {
        guard let url = URL(string: route.base + pathWithQuery) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = TimeInterval(MusicRouteStore.currentSettings().timeoutMs) / 1000.0
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in route.headers { req.setValue(v, forHTTPHeaderField: k) }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body {
            req.httpBody = body
            if req.value(forHTTPHeaderField: "Content-Type") == nil {
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            }
        }
        return req
    }

    func run<T>(build: (MusicRoute) -> URLRequest?,
                parse: (Data, HTTPURLResponse?) throws -> T) async throws -> T {
        let settings = MusicRouteStore.currentSettings()
        let routes = MusicRouteStore.routes(for: source, capability: capability)
        guard !routes.isEmpty else { throw MusicDirectError.business("\(source.title)暂时没有可用路线") }
        var lastError: Error?
        var attempts = 0
        for route in routes {
            if attempts >= settings.maxAttempts { break }
            guard MusicRouteStore.isAvailable(source, capability, route) else { continue }
            guard var request = build(route) else { continue }
            attempts += 1
            request.timeoutInterval = TimeInterval(settings.timeoutMs) / 1000.0
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? -1
                if status == 401 || status == 403 || status == 429 || (500...599).contains(status) || data.isEmpty {
                    // 网络/封禁/空 body 类 → 该路线冷却并切下一条
                    MusicRouteStore.markFailure(source, capability, route, severe: true)
                    let msg = MusicRouteStore.serverMessage(data)
                    lastError = APIError.http(status, msg)
                    continue
                }
                guard (200..<300).contains(status) else {
                    let msg = MusicRouteStore.serverMessage(data)
                    throw MusicDirectError.business(msg.isEmpty ? "请求失败（\(status)）" : msg)
                }
                do {
                    let value = try parse(data, http)
                    MusicRouteStore.markSuccess(source, capability, route)
                    return value
                } catch let error as MusicDirectError {
                    throw error
                } catch {
                    MusicRouteStore.markFailure(source, capability, route, severe: false)
                    lastError = error
                    continue
                }
            } catch let error as MusicDirectError {
                // 业务 / 登录态失败：立即抛出，不切路线、不计熔断
                throw error
            } catch {
                MusicRouteStore.markFailure(source, capability, route, severe: false)
                lastError = error
            }
        }
        throw lastError ?? APIError.http(0, "\(source.title)暂时不可用，请稍后再试")
    }

    /// 单路线直取（不参与熔断）：扫码轮询等需要响应头的请求用
    func raw(route: MusicRoute, build: (MusicRoute) -> URLRequest?) async throws -> (Data, HTTPURLResponse?) {
        guard MusicRouteStore.isAvailable(source, capability, route) else {
            throw MusicDirectError.business("\(source.title)线路冷却中，请稍后再试")
        }
        guard var request = build(route) else { throw MusicDirectError.business("请求地址无效") }
        request.timeoutInterval = TimeInterval(MusicRouteStore.currentSettings().timeoutMs) / 1000.0
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? -1
        guard (200..<300).contains(status) else {
            throw MusicDirectError.business(MusicRouteStore.serverMessage(data).isEmpty
                                            ? "请求失败（\(status)）" : MusicRouteStore.serverMessage(data))
        }
        return (data, http)
    }
}

// MARK: - 汽水音乐（§6.1）

struct QishuiMusicProvider: MusicSourceProvider {
    let source: MusicSource = .soda
    var isAvailable: Bool { true }

    private static let qrCookieKey = "aevisMusicQishuiQRCookie"
    private static let iidKey = "aevisMusicQishuiIID"

    private static func iid() -> String {
        let d = UserDefaults.standard
        if let saved = d.string(forKey: iidKey), saved.count >= 10 { return saved }
        let value = MusicDirectCrypto.randomDecimal(16)
        d.set(value, forKey: iidKey)
        return value
    }

    private static func cookieHeader() -> String? {
        guard let session = MusicCredentialStore.currentCredential(for: .soda), !session.isEmpty else { return nil }
        return session.contains("sessionid=") ? session : "sessionid=\(session)"
    }

    // MARK: 搜索（/luna/pc/search/all，免签名）

    func search(keyword: String, limit: Int) async throws -> [MusicTrack] {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let client = MusicDirectClient(source: .soda, capability: .search)
        return try await client.run(build: { route in
            let path = route.path + "?q=\(MusicDirectParse.query(q))&cursor=0&count=20&search_id=\(UUID().uuidString.lowercased())&search_method=input&debug_params=&from_search_id=&search_scene=&aid=386088&device_platform=web&channel=pc_web"
            var headers: [String: String] = ["User-Agent": MusicDirectUA.chrome, "Accept": "application/json"]
            if let cookie = Self.cookieHeader() { headers["Cookie"] = cookie }
            return MusicDirectClient.request(route: route, pathWithQuery: path, headers: headers)
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            let code = MusicDirectParse.int(json["status_code"])
            if code != 0 {
                let info = json["status_info"] as? [String: Any]
                let msg = MusicDirectParse.string(info?["status_msg"])
                throw MusicDirectError.business(msg.isEmpty ? "汽水搜索失败（\(code)）" : msg)
            }
            let groups = json["result_groups"] as? [[String: Any]] ?? []
            var out: [MusicTrack] = []
            for group in groups where MusicDirectParse.string(group["id"]) == "tracks" {
                let rows = group["data"] as? [[String: Any]] ?? []
                for row in rows {
                    let entity = row["entity"] as? [String: Any] ?? row
                    let track = entity["track"] as? [String: Any] ?? entity
                    let id = MusicDirectParse.string(track["id"])
                    let name = MusicDirectParse.string(track["name"])
                    var artists: [String] = []
                    if let list = track["artists"] as? [[String: Any]] {
                        artists = list.compactMap { row in
                            let n = MusicDirectParse.string(row["name"])
                            return n.isEmpty ? nil : n
                        }
                    }
                    let album = (track["album"] as? [String: Any]) ?? [:]
                    let albumName = MusicDirectParse.string(album["name"])
                    var cover = ""
                    for key in ["cover", "url_cover", "thumb", "pic", "cover_url"] {
                        let v = MusicDirectParse.string(album[key])
                        if !v.isEmpty { cover = v; break }
                    }
                    // 实测字段可能叫 duration（毫秒）；没有就 0，不猜成秒
                    var duration = Int64(MusicDirectParse.int(track["duration"]))
                    if duration == 0 { duration = Int64(MusicDirectParse.int(track["duration_ms"])) }
                    if let t = MusicDirectParse.track(id: id, name: name, artists: artists, album: albumName,
                                                      cover: cover, durationMs: duration, source: .soda) {
                        out.append(t)
                    }
                }
            }
            return out
        })
    }

    // MARK: 推荐（2026-12-17：song-tab 推荐歌曲 / discover/mix 推荐歌单 / discover 榜单 / playlist/detail 歌单曲目）

    /// pc_web 匿名固定 query（aid / device_platform / channel 三个参数缺一不可）
    private static let recommendQuery = "aid=386088&device_platform=web&channel=pc_web"

    /// 汽水封面对象 `{uri, urls[], template_prefix}` → 可访问的 https 封面地址：
    /// `urls[0] + uri + "~" + template_prefix + "-resize:300:300.image"`（实测能出图）。
    static func coverURL(_ raw: Any?) -> String {
        guard let dict = raw as? [String: Any] else { return "" }
        let uri = MusicDirectParse.string(dict["uri"])
        let urls = dict["urls"] as? [String] ?? []
        let prefix = MusicDirectParse.string(dict["template_prefix"])
        guard let base = urls.first, !base.isEmpty, !uri.isEmpty else { return "" }
        let sep = base.hasSuffix("/") ? "" : "/"
        let joined = base + sep + uri
        guard !prefix.isEmpty else { return MusicDirectParse.https(joined) }
        let template = prefix.hasPrefix("tplv-") ? prefix : "tplv-\(prefix)"
        return MusicDirectParse.https(joined + "~" + template + "-resize:300:300.image")
    }

    private static func parseTrack(_ track: [String: Any]) -> MusicTrack? {
        let id = MusicDirectParse.string(track["id"])
        let name = MusicDirectParse.string(track["name"])
        let artists = (track["artists"] as? [[String: Any]] ?? []).compactMap { row -> String? in
            let n = MusicDirectParse.string(row["name"])
            return n.isEmpty ? nil : n
        }
        let album = track["album"] as? [String: Any] ?? [:]
        var duration = Int64(MusicDirectParse.int(track["duration"]))
        if duration == 0 { duration = Int64(MusicDirectParse.int(track["duration_ms"])) }
        return MusicDirectParse.track(id: id, name: name, artists: artists,
                                      album: MusicDirectParse.string(album["name"]),
                                      cover: coverURL(album["url_cover"]),
                                      durationMs: duration, source: .soda)
    }

    /// 从几种嵌套形态里抠出 track：`entity.track_wrapper.track` / `ranked_track.track` / 直接 track 字典
    private static func track(in wrapper: Any?) -> MusicTrack? {
        guard let dict = wrapper as? [String: Any] else { return nil }
        if let tw = dict["track_wrapper"] as? [String: Any], let t = tw["track"] as? [String: Any] {
            return parseTrack(t)
        }
        if let t = dict["track"] as? [String: Any] { return parseTrack(t) }
        if dict["id"] != nil, dict["name"] != nil { return parseTrack(dict) }
        return nil
    }

    private static func rankedTracks(_ raw: Any?) -> [MusicTrack] {
        let resources = raw as? [[String: Any]] ?? []
        return resources.compactMap { res -> MusicTrack? in
            guard let entity = res["entity"] as? [String: Any],
                  let ranked = entity["ranked_track"] as? [String: Any] else { return nil }
            return track(in: ranked)
        }
    }

    private static func checkStatus(_ json: [String: Any], fallback: String) throws {
        let code = MusicDirectParse.int(json["status_code"])
        if code != 0 {
            let info = json["status_info"] as? [String: Any]
            let msg = MusicDirectParse.string(info?["status_msg"])
            throw MusicDirectError.business(msg.isEmpty ? "\(fallback)（\(code)）" : msg)
        }
    }

    private static func jsonBody(_ object: [String: Any], fallback: String) throws -> Data {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else {
            throw MusicDirectError.business("\(fallback)请求参数编码失败")
        }
        return data
    }

    /// 推荐歌曲：POST /luna/pc/feed/song-tab，body `{"cursor":"1","count":10}`（cursor 递增 = 换一批）
    func recommendSongs(limit: Int, cursor: String?) async throws -> MusicRecommendSongs {
        let client = MusicDirectClient(source: .soda, capability: .recommend)
        let cur = (cursor ?? "").isEmpty ? "1" : (cursor ?? "1")
        let count = max(limit, 1)
        let body = try Self.jsonBody(["cursor": cur, "count": count], fallback: "汽水推荐歌曲")
        return try await client.run(build: { route in
            guard route.path.contains("/feed/song-tab") else { return nil }
            return MusicDirectClient.request(route: route, pathWithQuery: route.path + "?" + Self.recommendQuery,
                                             method: "POST",
                                             headers: ["Content-Type": "application/json; charset=utf-8"],
                                             body: body)
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            try Self.checkStatus(json, fallback: "汽水推荐歌曲失败")
            let items = json["items"] as? [[String: Any]] ?? []
            let tracks = items.compactMap { item -> MusicTrack? in
                Self.track(in: item["entity"])
            }
            // 上游不回 cursor 字段：按实测「cursor 1/2/3/4 各出一批」递增
            let hasMore = json["has_more"] == nil ? true : MusicDirectParse.bool(json["has_more"])
            let next: String? = (hasMore && !tracks.isEmpty) ? String((Int(cur) ?? 1) + 1) : nil
            return MusicRecommendSongs(songs: tracks, nextCursor: next)
        })
    }

    /// 推荐歌单：POST /luna/pc/discover/mix，body `{"count":N}`（每次内容随机 = 换一批）
    func recommendPlaylists(limit: Int) async throws -> [NeteasePlaylist] {
        let client = MusicDirectClient(source: .soda, capability: .recommend)
        let count = min(max(limit, 1), 30)
        let body = try Self.jsonBody(["count": count], fallback: "汽水推荐歌单")
        return try await client.run(build: { route in
            guard route.path.contains("/discover/mix") else { return nil }
            return MusicDirectClient.request(route: route, pathWithQuery: route.path + "?" + Self.recommendQuery,
                                             method: "POST",
                                             headers: ["Content-Type": "application/json; charset=utf-8"],
                                             body: body)
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            try Self.checkStatus(json, fallback: "汽水推荐歌单失败")
            let blocks = json["inner_block"] as? [[String: Any]] ?? []
            var out: [NeteasePlaylist] = []
            for block in blocks {
                let resources = block["resources"] as? [[String: Any]] ?? []
                for res in resources {
                    guard let entity = res["entity"] as? [String: Any],
                          let pl = entity["playlist"] as? [String: Any] else { continue }
                    let sid = MusicDirectParse.string(pl["id"])
                    let name = MusicDirectParse.string(pl["title"])
                    guard !sid.isEmpty, !name.isEmpty else { continue }
                    let cover = Self.coverURL(pl["url_cover"])
                    out.append(NeteasePlaylist(id: MusicDirectParse.stableID("soda|pl|\(sid)"),
                                               name: name,
                                               cover: cover.isEmpty ? nil : URL(string: cover),
                                               trackCount: MusicDirectParse.int(pl["count_tracks"]),
                                               playCount: 0,
                                               source: .soda,
                                               sourceID: sid))
                }
            }
            return Array(out.prefix(count))
        })
    }

    /// 排行榜：POST /luna/pc/discover，只取 `discover_top_song_list` 块（热歌榜 / 新歌榜 / 欧美榜）。
    /// 整包约 1.6MB，但榜单曲目随包带回 → 存进 `MusicRecommendCache`，点开榜单直接看曲目不用重拉。
    func hotCharts() async throws -> [NeteasePlaylist] {
        let client = MusicDirectClient(source: .soda, capability: .recommend)
        let body = Data("{}".utf8)
        return try await client.run(build: { route in
            guard route.path.hasSuffix("/luna/pc/discover") else { return nil }
            return MusicDirectClient.request(route: route, pathWithQuery: route.path + "?" + Self.recommendQuery,
                                             method: "POST",
                                             headers: ["Content-Type": "application/json; charset=utf-8"],
                                             body: body)
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            try Self.checkStatus(json, fallback: "汽水排行榜失败")
            let blocks = json["blocks"] as? [[String: Any]] ?? []
            var out: [NeteasePlaylist] = []
            for block in blocks where MusicDirectParse.string(block["type"]) == "discover_top_song_list" {
                let rows = block["inner_block"] as? [[String: Any]] ?? []
                for row in rows {
                    let title = MusicDirectParse.string(row["title"])
                    guard !title.isEmpty else { continue }
                    let tracks = Self.rankedTracks(row["resources"])
                    let sid = "chart|\(title)"
                    MusicRecommendCache.put("soda|\(sid)", tracks)
                    let cover = tracks.first?.cover
                    out.append(NeteasePlaylist(id: MusicDirectParse.stableID("soda|\(sid)"),
                                               name: title,
                                               cover: cover,
                                               trackCount: tracks.count,
                                               playCount: 0,
                                               source: .soda,
                                               sourceID: sid))
                }
            }
            return out
        })
    }

    /// 歌单 / 榜单曲目：`chart|标题` 走缓存（冷启动直接进榜单时重拉一次 discover 再取）；
    /// 普通歌单 GET /luna/pc/playlist/detail?playlist_id=<id>&aid=386088...
    func playlistTracks(id: String) async throws -> [MusicTrack] {
        if id.hasPrefix("chart|") {
            if let cached = MusicRecommendCache.get("soda|\(id)") { return cached }
            _ = try await hotCharts()
            if let cached = MusicRecommendCache.get("soda|\(id)") { return cached }
            throw MusicDirectError.business("汽水榜单已更新，回推荐页重新点开")
        }
        let client = MusicDirectClient(source: .soda, capability: .recommend)
        return try await client.run(build: { route in
            guard route.path.contains("/playlist/detail") else { return nil }
            let path = route.path + "?playlist_id=\(MusicDirectParse.query(id))&" + Self.recommendQuery
            return MusicDirectClient.request(route: route, pathWithQuery: path)
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            try Self.checkStatus(json, fallback: "汽水歌单曲目失败")
            let rows = json["media_resources"] as? [[String: Any]] ?? []
            return rows.compactMap { row -> MusicTrack? in
                Self.track(in: row["entity"])
            }
        })
    }

    // MARK: h5/seo_track（播放地址 + 歌词，同一接口）

    private func seoTrack(_ trackID: String) async throws -> [String: Any] {
        let client = MusicDirectClient(source: .soda, capability: .url)
        return try await client.run(build: { route in
            let path = route.path + "?track_id=\(MusicDirectParse.query(trackID))&device_platform=web"
            var headers: [String: String] = ["User-Agent": MusicDirectUA.chrome120]
            if let cookie = Self.cookieHeader() { headers["Cookie"] = cookie }
            return MusicDirectClient.request(route: route, pathWithQuery: path, headers: headers)
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            let code = MusicDirectParse.int(json["status_code"])
            if code != 0 {
                let info = json["status_info"] as? [String: Any]
                let msg = MusicDirectParse.string(info?["status_msg"])
                throw MusicDirectError.business(msg.isEmpty ? "汽水没有返回这首歌的信息（\(code)）" : msg)
            }
            return json
        })
    }

    func songURL(id: String, quality: String?) async throws -> URL {
        let json = try await seoTrack(id)
        let player = json["track_player"] as? [String: Any] ?? [:]
        var model: [String: Any] = [:]
        if let dict = player["video_model"] as? [String: Any] {
            model = dict
        } else if let text = player["video_model"] as? String,
                  let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
            model = obj
        }
        let list = model["video_list"] as? [[String: Any]] ?? []
        var raw = ""
        for video in list {
            let main = MusicDirectParse.string(video["main_url"])
            if !main.isEmpty { raw = main; break }
            let backup = MusicDirectParse.string(video["backup_url"])
            if !backup.isEmpty { raw = backup; break }
        }
        guard !raw.isEmpty, let url = URL(string: raw) else {
            throw MusicDirectError.business("汽水没有返回可用的播放地址")
        }
        return url
    }

    func lyric(id: String) async throws -> String {
        guard let trackID = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return "" }
        let client = MusicDirectClient(source: .soda, capability: .lyric)
        let raw = try await client.run(build: { route in
            let path = route.path + "?track_id=\(trackID)&device_platform=web"
            let headers: [String: String] = ["User-Agent": MusicDirectUA.chrome120]
            return MusicDirectClient.request(route: route, pathWithQuery: path, headers: headers)
        }, parse: { data, _ -> String in
            let json = try MusicDirectParse.object(data)
            let code = MusicDirectParse.int(json["status_code"])
            if code != 0 {
                let info = json["status_info"] as? [String: Any]
                throw MusicDirectError.business(MusicDirectParse.string(info?["status_msg"]))
            }
            let lyric = json["lyric"] as? [String: Any] ?? [:]
            return MusicDirectParse.string(lyric["content"])
        })
        return Self.lyricToLRC(raw)
    }

    /// 逐字歌词 → 标准 LRC：`[startMs,dur]<off,dur,type>字...` → `[mm:ss.xx]歌词`
    static func lyricToLRC(_ raw: String) -> String {
        guard raw.contains("<"), raw.contains("[") else { return raw }
        let pattern = "\\[(\\d+),(\\d+)\\](.*)"
        let wordPattern = "<(\\d+),(\\d+),\\d+>([^<]*)"
        guard let lineRegex = try? NSRegularExpression(pattern: pattern),
              let wordRegex = try? NSRegularExpression(pattern: wordPattern) else { return raw }
        var out: [String] = []
        for line in raw.components(separatedBy: .newlines) {
            let ns = line as NSString
            guard let match = lineRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges >= 4 else { continue }
            let startText = ns.substring(with: match.range(at: 1))
            let body = ns.substring(with: match.range(at: 3))
            guard let startMs = Int(startText) else { continue }
            let bodyNS = body as NSString
            var text = ""
            let matches = wordRegex.matches(in: body, range: NSRange(location: 0, length: bodyNS.length))
            if matches.isEmpty {
                text = body
            } else {
                for m in matches where m.numberOfRanges >= 4 {
                    text += bodyNS.substring(with: m.range(at: 3))
                }
            }
            let mm = startMs / 60000
            let ss = (startMs % 60000) / 1000
            let xx = (startMs % 1000) / 10
            out.append(String(format: "[%02d:%02d.%02d]%@", mm, ss, xx, text))
        }
        return out.joined(separator: "\n")
    }

    // MARK: 登录态 / 扫码 / Cookie

    func loginState() async throws -> MusicLoginState {
        guard let session = MusicCredentialStore.currentCredential(for: .soda), !session.isEmpty else { return .loggedOut }
        return try await verifyMe(session)
    }

    private func verifyMe(_ session: String) async throws -> MusicLoginState {
        let client = MusicDirectClient(source: .soda, capability: .login)
        let cookie = session.contains("sessionid=") ? session : "sessionid=\(session)"
        return try await client.run(build: { route in
            guard route.path.contains("/luna/pc/me") else { return nil }
            let path = route.path + "?aid=386088"
            return MusicDirectClient.request(route: route, pathWithQuery: path,
                                             headers: ["Cookie": cookie, "User-Agent": MusicDirectUA.lunaPC])
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            let code = MusicDirectParse.int(json["status_code"])
            if code != 0 {
                let info = json["status_info"] as? [String: Any]
                let msg = MusicDirectParse.string(info?["status_msg"])
                throw MusicDirectError.business(msg.isEmpty ? "汽水登录状态已失效，请重新登录" : msg)
            }
            let dataObj = json["data"] as? [String: Any] ?? [:]
            let profile = (json["profile"] as? [String: Any])
                ?? (dataObj["profile"] as? [String: Any])
                ?? (dataObj["user"] as? [String: Any])
                ?? dataObj
            let uid = MusicDirectParse.string(profile["uid"])
            let nick = MusicDirectParse.string(profile["nickname"])
            return MusicLoginState(loggedIn: !uid.isEmpty || !nick.isEmpty,
                                   nickname: nick,
                                   avatar: MusicDirectParse.string(profile["avatar"]),
                                   uid: uid,
                                   vip: nil)
        })
    }

    // MARK: 我的（2026-12-17）

    /// 汽水资料卡：复用登录态校验同一条 `/luna/pc/me`（真实昵称 / 头像 / uid）。
    /// 「我喜欢的 / 我创建的歌单」汽水没有对 pc_web 开放 → 走协议默认实现（界面如实提示暂不支持，不造假）。
    func mineProfile() async throws -> MusicMineProfile {
        guard let session = MusicCredentialStore.currentCredential(for: .soda), !session.isEmpty else {
            throw MusicDirectError.business("汽水音乐还没登录，请先登录汽水音乐")
        }
        let state = try await verifyMe(session)
        var out = MusicMineProfile()
        out.nickname = state.nickname
        out.avatar = state.avatar
        out.uid = state.uid
        out.vip = state.vip
        return out
    }

    func loginQRStart() async throws -> MusicQR {
        let iid = Self.iid()
        let client = MusicDirectClient(source: .soda, capability: .login)
        let route = MusicRouteStore.routes(for: .soda, capability: .login).first { $0.name == "qr" }
            ?? MusicRoute(name: "qr", base: "https://api.qishui.com", path: "/passport/web/get_qrcode/")
        let query = "?passport_jssdk_version=2.4.13&passport_jssdk_type=normal&is_from_ttaccountsdk=1&aid=386088&next=https://api.qishui.com&need_logo=false&need_short_url=false&is_frontier=true&is_new_login=1&iid=\(iid)"
        let (data, http) = try await client.raw(route: route, build: { r in
            MusicDirectClient.request(route: r, pathWithQuery: "/passport/web/get_qrcode/" + query,
                                      headers: ["User-Agent": MusicDirectUA.chrome, "Accept": "application/json"])
        })
        let json = try MusicDirectParse.object(data)
        let payload = json["data"] as? [String: Any] ?? json
        let token = MusicDirectParse.string(payload["token"])
        guard !token.isEmpty else {
            throw MusicDirectError.business("汽水二维码返回异常（没有 token）")
        }
        // 2026-12-29 修复：上游 get_qrcode 返回的 data.qrcode 就是抖音/汽水登录 SDK 要扫的二维码
        // （data:image/png;base64,...，服务端生成、和 token 一一对应）。之前客户端把它丢掉，
        // 用 token 自己拼 scan_login 再本地画码 —— 实测 scan_login 只是一张「登录汽水音乐」静态
        // 落地页（4069B 图片页、无任何登录逻辑），扫了不会确认，登录自然一直停在「等待扫码」；
        // 官方 qrcode_index_url（sdk-next）打开是 404。所以直接展示上游 qrcode。
        // 另外上游文案写明必须用「已登录账号的抖音 APP」扫码验证（copywriting），汽水 App 扫码可能不确认。
        let upstreamQR = MusicDirectParse.string(payload["qrcode"])
        let dataURL: String = {
            if upstreamQR.hasPrefix("data:image/") { return upstreamQR }
            if upstreamQR.count > 100, let decoded = Data(base64Encoded: upstreamQR) {
                return "data:image/png;base64," + decoded.base64EncodedString()
            }
            // 兜底（上游某天不再给 qrcode 字段时）：保留旧本地画码，至少还能出图
            let indexURL = MusicDirectParse.string(payload["qrcode_index_url"])
            let qrToken: String = {
                if let items = URLComponents(string: indexURL)?.queryItems,
                   let v = items.first(where: { $0.name == "token" })?.value, !v.isEmpty { return v }
                return token
            }()
            let qrContent = "https://bff-pc.qishui.com/light/invoke/scan_login"
                + "?token=\(MusicDirectParse.queryEncode(qrToken))"
                + "&os=\(MusicDirectParse.queryEncode("Windows"))"
                + "&computer_name=\(MusicDirectParse.queryEncode("Aevis"))"
            return MusicDirectParse.qrDataURL(from: qrContent) ?? ""
        }()
        // 实测 expire_time 是**绝对 unix 秒**（now+300），转成剩余秒数
        let expireAt = MusicDirectParse.int(payload["expire_time"])
        let ttl = expireAt > 0 ? max(0, expireAt - Int(Date().timeIntervalSince1970)) : 300
        let qr = MusicQR(qrDataURL: dataURL, pollToken: token, expiresIn: ttl)
        guard qr.qrDataURL.hasPrefix("data:image") else {
            throw MusicDirectError.business("汽水二维码返回异常")
        }
        // 保留第一步 Set-Cookie（passport_csrf_token / _default），轮询必须带上
        let cookies = MusicDirectParse.setCookies(from: http)
        if !cookies.isEmpty {
            let header = cookies.keys.sorted().map { "\($0)=\(cookies[$0] ?? "")" }.joined(separator: "; ")
            UserDefaults.standard.set(header, forKey: Self.qrCookieKey + "." + qr.pollToken)
        }
        return qr
    }

    func loginQRPoll(_ token: String) async throws -> MusicLoginState {
        let iid = Self.iid()
        let client = MusicDirectClient(source: .soda, capability: .login)
        let route = MusicRouteStore.routes(for: .soda, capability: .login).first { $0.name == "qr-poll" }
            ?? MusicRoute(name: "qr-poll", base: "https://api.qishui.com", path: "/passport/web/check_qrconnect/", method: "POST")
        let query = "?passport_jssdk_version=2.4.13&passport_jssdk_type=normal&is_from_ttaccountsdk=1&aid=386088&iid=\(iid)"
        let cookie = UserDefaults.standard.string(forKey: Self.qrCookieKey + "." + token) ?? ""
        let body = "need_logo=false&need_short_url=false&is_frontier=true&token=\(MusicDirectParse.query(token))&is_new_login=1&next=https://api.qishui.com"
        let headers: [String: String] = [
            "User-Agent": MusicDirectUA.chrome,
            "Content-Type": "application/x-www-form-urlencoded",
            "Cookie": cookie
        ]
        let (data, http) = try await client.raw(route: route, build: { r in
            MusicDirectClient.request(route: r, pathWithQuery: "/passport/web/check_qrconnect/" + query,
                                      method: "POST", headers: headers, body: Data(body.utf8))
        })
        let json = try MusicDirectParse.object(data)
        let payload = json["data"] as? [String: Any] ?? [:]
        let setCookie = MusicDirectParse.setCookies(from: http)
        var merged = MusicDirectParse.parseCookie(cookie)
        for (k, v) in setCookie { merged[k] = v }
        // 实测确认后 sessionid 在 Set-Cookie 里；解析用能在多行/逗号拼接里正确切分的 setCookies
        var finalSession = merged["sessionid"] ?? merged["auth.sessionid"] ?? merged["session_id"] ?? ""
        if finalSession.isEmpty {
            finalSession = MusicDirectParse.setCookieValue(
                named: "sessionid", from: http,
                url: URL(string: "https://api.qishui.com/passport/web/check_qrconnect/"))
        }
        // 响应体里也可能直接带 sessionid
        if finalSession.isEmpty { finalSession = MusicDirectParse.string(payload["sessionid"]) }
        if !finalSession.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.qrCookieKey + "." + token)
            // /luna/pc/me 以 status_code==0 判登录态（无/假 sessionid 仍 HTTP 200 + status_code 1000016）。
            // 资料接口偶发失败时 cookie 已经拿到，照样算登录成功（uid 留空 → 账号存储按 cookie 摘要生成 id）。
            let state = try? await verifyMe(finalSession)
            let nick = state?.nickname ?? ""
            var out = MusicLoginState(loggedIn: true,
                                      nickname: nick.isEmpty ? "汽水用户" : nick,
                                      avatar: state?.avatar ?? "",
                                      uid: state?.uid ?? "",
                                      vip: state?.vip)
            out.credential = "sessionid=\(finalSession)"
            return out
        }
        // 实测 data.status 是字符串：new（待扫）/ expired（已过期）/ confirmed（已确认，sessionid 随 Set-Cookie 下发）
        let statusText = MusicDirectParse.string(payload["status"]).lowercased()
        if statusText.contains("expire") || statusText.contains("cancel") || statusText.contains("fail") {
            throw MusicDirectError.business("二维码已过期，点「刷新二维码」重试")
        }
        if statusText.contains("confirmed") {
            throw MusicDirectError.business("汽水登录已确认但没拿到会话，点「刷新二维码」重试")
        }
        if statusText.contains("scan") || statusText.contains("auth") {
            return MusicLoginState(loggedIn: false, nickname: "已扫码，等待确认…", avatar: "", uid: "", vip: nil)
        }
        let status = MusicDirectParse.int(payload["status"])
        if status == 3 || status == 5 {
            throw MusicDirectError.business("二维码已过期，点「刷新二维码」重试")
        }
        if status >= 2 {
            return MusicLoginState(loggedIn: false, nickname: "已扫码，等待确认…", avatar: "", uid: "", vip: nil)
        }
        return .loggedOut
    }

    /// 手动粘贴的 sessionid / cookie → `/luna/pc/me` 校验，拿真实昵称 / uid
    func submitCookie(_ cookie: String) async throws -> MusicLoginState {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MusicDirectError.business("Cookie 不能为空") }
        let parsed = MusicDirectParse.parseCookie(trimmed.contains("=") ? trimmed : "sessionid=\(trimmed)")
        let session = parsed["sessionid"] ?? parsed["auth.sessionid"] ?? trimmed
        let state = try await verifyMe(session)
        guard state.loggedIn else {
            throw MusicDirectError.business("这个 sessionid 没有登录态，请换一个再试")
        }
        return MusicLoginState(loggedIn: true, nickname: state.nickname, avatar: state.avatar,
                               uid: state.uid, vip: state.vip)
    }

    private static func setCookieHeader(from http: HTTPURLResponse) -> String {
        var pairs: [String] = []
        let fields = http.allHeaderFields
        for (key, value) in fields {
            guard let name = key as? String, name.lowercased() == "set-cookie" else { continue }
            let text = "\(value)"
            // 可能多行 Set-Cookie 拼在一起
            for line in text.components(separatedBy: "\n") {
                let first = line.components(separatedBy: ";").first ?? line
                let kv = first.components(separatedBy: "=")
                guard kv.count >= 2 else { continue }
                pairs.append("\(kv[0])=\(kv.dropFirst().joined(separator: "="))")
            }
        }
        return pairs.joined(separator: "; ")
    }
}

// MARK: - 酷狗音乐（§6.2）

struct KugouMusicProvider: MusicSourceProvider {
    let source: MusicSource = .kugou
    var isAvailable: Bool { true }

    private static let guidKey = "aevisKugouGUID"
    private static let midKey = "aevisKugouMID"
    private static let devKey = "aevisKugouDEV"
    private static let dfidKey = "aevisKugouDFID"
    private static let webglKey = "aevisKugouWEBGL"
    private static let androidSalt = "OIlwieks28dk2k092lksi2UIkp"
    private static let appid = "1005"
    private static let clientver = "20489"
    private static let srcappid = "2919"
    private static let baseHeaders: [String: String] = [
        "kg-rc": "1", "kg-thash": "5d816a0", "kg-rec": "1",
        "kg-rf": "B9EDA08A64250DEFFBCADDEE00F8F25F"
    ]

    // MARK: 设备标识（首次生成后本地持久化）

    private static func device() -> (guid: String, md5GUID: String, mid: String, dev: String, dfid: String, webgl: String) {
        let d = UserDefaults.standard
        var guid = d.string(forKey: guidKey) ?? ""
        if guid.isEmpty {
            let new = UUID().uuidString.lowercased()
            d.set(new, forKey: guidKey)
            guid = new
        }
        let md5GUID = MusicDirectCrypto.md5(guid)
        var mid = d.string(forKey: midKey) ?? ""
        if mid.isEmpty {
            mid = MusicDirectCrypto.hexToDecimal(md5GUID)
            d.set(mid, forKey: midKey)
        }
        var dev = d.string(forKey: devKey) ?? ""
        if dev.isEmpty {
            dev = MusicDirectCrypto.randomString(10).uppercased()
            d.set(dev, forKey: devKey)
        }
        var dfid = d.string(forKey: dfidKey) ?? ""
        if dfid.isEmpty {
            dfid = MusicDirectCrypto.randomString(24).uppercased()
            d.set(dfid, forKey: dfidKey)
        }
        var webgl = d.string(forKey: webglKey) ?? ""
        if webgl.isEmpty {
            webgl = MusicDirectCrypto.randomDecimal(64)
            d.set(webgl, forKey: webglKey)
        }
        return (guid, md5GUID, mid, dev, dfid, webgl)
    }

    // MARK: 签名

    /// signatureAndroidParams：按 key 排序拼 k=v，MD5(salt + s + body + salt)
    static func signAndroid(_ params: [String: String], body: String = "", salt: String = androidSalt) -> String {
        let s = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined()
        return MusicDirectCrypto.md5(salt + s + body + salt)
    }

    /// signKey(hash, mid, userid, appid) = MD5(hash + salt + appid + mid + userid)
    static func signKey(hash: String, mid: String, userid: String, appid: String = appid) -> String {
        MusicDirectCrypto.md5(hash + "57ae12eb6890223e355ccfcb74edf70d" + appid + mid + userid)
    }

    /// signParamsKey(data) = MD5(appid + salt + clientver + data)
    static func signParamsKey(_ data: String) -> String {
        MusicDirectCrypto.md5(appid + androidSalt + clientver + data)
    }

    private static func queryString(_ params: [String: String]) -> String {
        // 必须严格编码（见 MusicDirectParse.queryEncode 注释）：签名是按原始值算的，
        // 一旦 query 被 `&` 拆坏服务端就报 20006，表现为「酷狗取码失败」。
        params.keys.sorted().map { k in
            "\(MusicDirectParse.queryEncode(k))=\(MusicDirectParse.queryEncode(params[k] ?? ""))"
        }.joined(separator: "&")
    }

    /// 当前账号 cookie（token/userid/vip_type/vip_token/t1 原样 + 设备标识）
    private func authCookie() -> (cookie: String, userid: String, token: String) {
        let device = Self.device()
        var fields: [String: String] = [:]
        if let stored = MusicCredentialStore.currentCredential(for: .kugou) {
            fields = MusicDirectParse.parseCookie(stored)
        }
        let userid = fields["userid"] ?? ""
        let token = fields["token"] ?? ""
        var cookieFields: [String: String] = [:]
        for key in ["token", "userid", "vip_type", "vip_token", "t1"] {
            if let v = fields[key], !v.isEmpty { cookieFields[key] = v }
        }
        cookieFields["dfid"] = device.dfid
        cookieFields["KUGOU_API_GUID"] = device.md5GUID
        cookieFields["KUGOU_API_MID"] = device.mid
        cookieFields["KUGOU_API_DEV"] = device.dev
        let cookie = cookieFields.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
        return (cookie, userid, token)
    }

    private func headers(route: MusicRoute, signed: Bool, cookie: String, router: String?, userid: String) -> [String: String] {
        let device = Self.device()
        var h: [String: String] = [:]
        for (k, v) in route.headers { h[k] = v }
        h["User-Agent"] = "Android15-20489(Android;15;Pixel 7;zh-CN;)"
        h["dfid"] = device.dfid
        h["clienttime"] = "\(Int(Date().timeIntervalSince1970))"
        h["mid"] = device.mid
        for (k, v) in Self.baseHeaders { h[k] = v }
        if let router { h["x-router"] = router }
        if !cookie.isEmpty { h["Cookie"] = cookie }
        return h
    }

    private func commonParams(userid: String, token: String) -> [String: String] {
        let device = Self.device()
        var p: [String: String] = [
            "dfid": device.dfid, "mid": device.mid, "uuid": "-",
            "appid": Self.appid, "clientver": Self.clientver, "srcappid": Self.srcappid,
            "clienttime": "\(Int(Date().timeIntervalSince1970))"
        ]
        if !token.isEmpty { p["token"] = token }
        if !userid.isEmpty { p["userid"] = userid }
        return p
    }

    // MARK: 搜索

    func search(keyword: String, limit: Int) async throws -> [MusicTrack] {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let client = MusicDirectClient(source: .kugou, capability: .search)
        let auth = authCookie()
        return try await client.run(build: { route in
            var params = self.commonParams(userid: auth.userid, token: auth.token)
            params["keyword"] = q
            params["page"] = "1"
            params["pagesize"] = "\(max(limit, 1))"
            params["platform"] = "AndroidFilter"
            params["iscorrection"] = "1"
            params["privilegefilter"] = "0"
            params["area_code"] = "1"
            params["dopicfull"] = "1"
            params["signature"] = Self.signAndroid(params)
            let path = route.path + "?" + Self.queryString(params)
            return MusicDirectClient.request(route: route, pathWithQuery: path,
                                             headers: self.headers(route: route, signed: true, cookie: auth.cookie,
                                                                   router: "complexsearch.kugou.com", userid: auth.userid))
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            let status = MusicDirectParse.int(json["status"])
            if status != 1 {
                let msg = MusicDirectParse.string(json["error"]).isEmpty ? MusicDirectParse.string(json["errmsg"]) : MusicDirectParse.string(json["error"])
                throw MusicDirectError.business(msg.isEmpty ? "酷狗搜索失败（status \(status)）" : msg)
            }
            let payload = json["data"] as? [String: Any] ?? json
            let rows = payload["lists"] as? [[String: Any]] ?? []
            return rows.compactMap { row in
                let hash = MusicDirectParse.string(row["FileHash"])
                let singer = MusicDirectParse.string(row["SingerName"])
                let duration = Int64((Double(MusicDirectParse.string(row["Duration"])) ?? 0) * 1000)
                let cover = MusicDirectParse.string(row["AlbumImage"]).isEmpty
                    ? MusicDirectParse.string(row["Image"]) : MusicDirectParse.string(row["AlbumImage"])
                return MusicDirectParse.track(id: hash,
                                              name: MusicDirectParse.string(row["SongName"]),
                                              artists: singer.isEmpty ? [] : singer.components(separatedBy: "、"),
                                              album: MusicDirectParse.string(row["AlbumName"]),
                                              cover: cover, durationMs: duration, source: .kugou)
            }
        })
    }

    // MARK: 推荐 / 榜单（2026-12-17）
    //
    // ⚠️ 签名坑：`commonParams` 带了 `srcappid=2919`，但新推荐接口（special_recommend / everyday_song_recommend /
    // pubsongs）签名参数里**绝不能带 srcappid** —— 去掉后签名才过（实测）。所以这里单独用 `recommendParams`，
    // 不动已跑通的搜索 / 播放那套 `commonParams`。

    /// 酷狗图片地址：http→https，`{size}` → 400
    static func kugouImage(_ raw: String, size: Int = 400) -> String {
        guard !raw.isEmpty else { return "" }
        return MusicDirectParse.https(raw).replacingOccurrences(of: "{size}", with: "\(size)")
    }

    /// 推荐接口签名参数：common 去掉 srcappid（clienttime 与 body / key 用同一个秒）
    private func recommendParams(clienttime: Int) -> [String: String] {
        let device = Self.device()
        return [
            "dfid": device.dfid, "mid": device.mid, "uuid": "-",
            "appid": Self.appid, "clientver": Self.clientver, "clienttime": "\(clienttime)"
        ]
    }

    private static func jsonBody(_ object: [String: Any]) throws -> (data: Data, text: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            throw MusicDirectError.business("酷狗请求参数编码失败")
        }
        return (data, text)
    }

    /// 酷狗统一判错：成功 status=1 且 errcode=0；失败把上游原话抛给界面
    private static func checkKugou(_ json: [String: Any], fallback: String) throws {
        let status = MusicDirectParse.int(json["status"])
        let errcode = MusicDirectParse.int(json["errcode"])
        if status != 1 || errcode != 0 {
            let raw = MusicDirectParse.string(json["error"])
            let msg = raw.isEmpty ? MusicDirectParse.string(json["errmsg"]) : raw
            let code = errcode != 0 ? errcode : status
            throw MusicDirectError.business(msg.isEmpty ? "\(fallback)（\(code)）" : msg)
        }
    }

    /// 推荐歌单：POST /v2/special_recommend（x-router: specialrec.service.kugou.com）
    func recommendPlaylists(limit: Int) async throws -> [NeteasePlaylist] {
        let client = MusicDirectClient(source: .kugou, capability: .recommend)
        let device = Self.device()
        let now = Int(Date().timeIntervalSince1970)
        let body: [String: Any] = [
            "appid": Self.appid, "mid": device.mid, "clientver": Self.clientver,
            "platform": "android", "clienttime": "\(now)", "userid": 0, "module_id": 1,
            "page": 1, "pagesize": 30, "key": Self.signParamsKey("\(now)"),
            "special_recommend": ["withtag": 1, "withsong": 1, "sort": 1, "ugc": 1,
                                  "is_selected": 0, "withrecommend": 1, "area_code": 1, "categoryid": 0],
            "req_multi": 1, "retrun_min": 5, "return_special_falg": 1
        ]
        let encoded = try Self.jsonBody(body)
        let count = max(limit, 1)
        return try await client.run(build: { route in
            guard route.path.contains("special_recommend") else { return nil }
            var params = self.recommendParams(clienttime: now)
            params["signature"] = Self.signAndroid(params, body: encoded.text)
            let path = route.path + "?" + Self.queryString(params)
            var h = self.headers(route: route, signed: true, cookie: "", router: nil, userid: "")
            h["Content-Type"] = "application/json;charset=utf-8"
            return MusicDirectClient.request(route: route, pathWithQuery: path, method: "POST",
                                             headers: h, body: encoded.data)
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            try Self.checkKugou(json, fallback: "酷狗推荐歌单失败")
            let rows = (json["data"] as? [String: Any])?["special_list"] as? [[String: Any]] ?? []
            var out: [NeteasePlaylist] = []
            for row in rows {
                let name = MusicDirectParse.string(row["specialname"])
                let gid = MusicDirectParse.string(row["global_collection_id"])
                let sid = gid.isEmpty ? MusicDirectParse.string(row["specialid"]) : gid
                guard !name.isEmpty, !sid.isEmpty else { continue }
                let cover = Self.kugouImage(MusicDirectParse.string(row["imgurl"]))
                out.append(NeteasePlaylist(id: MusicDirectParse.stableID("kugou|pl|\(sid)"),
                                           name: name,
                                           cover: cover.isEmpty ? nil : URL(string: cover),
                                           trackCount: MusicDirectParse.int(row["percount"]),
                                           playCount: MusicDirectParse.int(row["play_count"]),
                                           source: .kugou,
                                           sourceID: sid))
            }
            return Array(out.prefix(count))
        })
    }

    /// 推荐歌曲：POST /everyday_song_recommend（x-router: everydayrec.service.kugou.com），body `{"platform":"android","userid":"0"}`
    func recommendSongs(limit: Int, cursor: String?) async throws -> MusicRecommendSongs {
        let client = MusicDirectClient(source: .kugou, capability: .recommend)
        let now = Int(Date().timeIntervalSince1970)
        let encoded = try Self.jsonBody(["platform": "android", "userid": "0"])
        let count = max(limit, 1)
        let songs = try await client.run(build: { route in
            guard route.path.contains("everyday_song_recommend") else { return nil }
            var params = self.recommendParams(clienttime: now)
            params["signature"] = Self.signAndroid(params, body: encoded.text)
            let path = route.path + "?" + Self.queryString(params)
            var h = self.headers(route: route, signed: true, cookie: "", router: nil, userid: "")
            h["Content-Type"] = "application/json;charset=utf-8"
            return MusicDirectClient.request(route: route, pathWithQuery: path, method: "POST",
                                             headers: h, body: encoded.data)
        }, parse: { data, _ -> [MusicTrack] in
            let json = try MusicDirectParse.object(data)
            try Self.checkKugou(json, fallback: "酷狗推荐歌曲失败")
            let rows = (json["data"] as? [String: Any])?["song_list"] as? [[String: Any]] ?? []
            return rows.compactMap { row -> MusicTrack? in
                let hash = MusicDirectParse.string(row["hash"])
                var artists = (row["singerinfo"] as? [[String: Any]] ?? []).compactMap { s -> String? in
                    let n = MusicDirectParse.string(s["name"])
                    return n.isEmpty ? nil : n
                }
                if artists.isEmpty {
                    let author = MusicDirectParse.string(row["author_name"])
                    if !author.isEmpty { artists = [author] }
                }
                let seconds = Int64(MusicDirectParse.int(row["time_length"]))
                return MusicDirectParse.track(id: hash,
                                              name: MusicDirectParse.string(row["songname"]),
                                              artists: artists,
                                              album: MusicDirectParse.string(row["album_name"]),
                                              cover: Self.kugouImage(MusicDirectParse.string(row["sizable_cover"])),
                                              durationMs: seconds * 1000,
                                              source: .kugou)
            }
        })
        return MusicRecommendSongs(songs: Array(songs.prefix(count)), nextCursor: nil)
    }

    /// 榜单列表：GET https://mobiles.kugou.com/api/v3/rank/list?withsong=0&plat=0&parentid=0（免签名）
    func hotCharts() async throws -> [NeteasePlaylist] {
        let client = MusicDirectClient(source: .kugou, capability: .recommend)
        return try await client.run(build: { route in
            guard route.base.contains("mobiles.kugou.com"), route.path.hasSuffix("/rank/list") else { return nil }
            let path = route.path + "?withsong=0&plat=0&parentid=0"
            return MusicDirectClient.request(route: route, pathWithQuery: path)
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            try Self.checkKugou(json, fallback: "酷狗排行榜失败")
            let rows = (json["data"] as? [String: Any])?["info"] as? [[String: Any]] ?? []
            var out: [NeteasePlaylist] = []
            for row in rows {
                let name = MusicDirectParse.string(row["rankname"])
                let rankid = MusicDirectParse.int(row["rankid"])
                let ranktype = MusicDirectParse.int(row["ranktype"])
                guard !name.isEmpty, rankid > 0 else { continue }
                let sid = "rank|\(rankid)|\(ranktype)"
                let cover = Self.kugouImage(MusicDirectParse.string(row["imgurl"]))
                out.append(NeteasePlaylist(id: MusicDirectParse.stableID("kugou|\(sid)"),
                                           name: name,
                                           cover: cover.isEmpty ? nil : URL(string: cover),
                                           trackCount: 0,
                                           playCount: MusicDirectParse.int(row["play_times"]),
                                           source: .kugou,
                                           sourceID: sid))
            }
            return Array(out.prefix(12))
        })
    }

    /// 歌单 / 榜单曲目：
    /// - `rank|rankid|ranktype` → mobiles rank/song（免签名）
    /// - 其它 = `global_collection_id` → gateway pubsongs（签名不带 srcappid）
    func playlistTracks(id: String) async throws -> [MusicTrack] {
        if id.hasPrefix("rank|") {
            let parts = id.components(separatedBy: "|")
            guard parts.count >= 3, let rankid = Int(parts[1]), let ranktype = Int(parts[2]), rankid > 0 else {
                throw MusicDirectError.business("酷狗榜单 id 无效")
            }
            let client = MusicDirectClient(source: .kugou, capability: .recommend)
            return try await client.run(build: { route in
                guard route.base.contains("mobiles.kugou.com"), route.path.hasSuffix("/rank/song") else { return nil }
                let path = route.path + "?ranktype=\(ranktype)&rankid=\(rankid)&page=1&pagesize=30"
                return MusicDirectClient.request(route: route, pathWithQuery: path)
            }, parse: { data, _ in
                let json = try MusicDirectParse.object(data)
                try Self.checkKugou(json, fallback: "酷狗榜单曲目失败")
                let rows = (json["data"] as? [String: Any])?["info"] as? [[String: Any]] ?? []
                return rows.compactMap { row -> MusicTrack? in
                    let hash = MusicDirectParse.string(row["hash"])
                    let filename = MusicDirectParse.string(row["filename"])
                    var artists = (row["authors"] as? [[String: Any]] ?? []).compactMap { a -> String? in
                        let n = MusicDirectParse.string(a["author_name"])
                        return n.isEmpty ? nil : n
                    }
                    if artists.isEmpty, let dash = filename.range(of: " - ") {
                        let head = String(filename[..<dash.lowerBound]).trimmingCharacters(in: .whitespaces)
                        if !head.isEmpty { artists = [head] }
                    }
                    let trans = row["trans_param"] as? [String: Any] ?? [:]
                    var cover = MusicDirectParse.string(trans["union_cover"])
                    if cover.isEmpty { cover = MusicDirectParse.string(row["album_sizable_cover"]) }
                    let seconds = Int64(MusicDirectParse.int(row["duration"]))
                    return MusicDirectParse.track(id: hash,
                                                  name: MusicDirectParse.string(row["songname"]),
                                                  artists: artists,
                                                  album: "",
                                                  cover: Self.kugouImage(cover),
                                                  durationMs: seconds * 1000,
                                                  source: .kugou)
                }
            })
        }
        let client = MusicDirectClient(source: .kugou, capability: .recommend)
        let now = Int(Date().timeIntervalSince1970)
        return try await client.run(build: { route in
            guard route.path.contains("get_other_list_file_nofilt") else { return nil }
            var params = self.recommendParams(clienttime: now)
            params["area_code"] = "1"
            params["begin_idx"] = "0"
            params["plat"] = "1"
            params["type"] = "1"
            params["mode"] = "1"
            params["personal_switch"] = "1"
            params["extend_fields"] = "abtags,hot_cmt,popularization"
            params["pagesize"] = "30"
            params["global_collection_id"] = id
            params["signature"] = Self.signAndroid(params)
            let path = route.path + "?" + Self.queryString(params)
            return MusicDirectClient.request(route: route, pathWithQuery: path,
                                             headers: self.headers(route: route, signed: true, cookie: "", router: nil, userid: ""))
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            try Self.checkKugou(json, fallback: "酷狗歌单曲目失败")
            let rows = (json["data"] as? [String: Any])?["songs"] as? [[String: Any]] ?? []
            return rows.compactMap { row -> MusicTrack? in
                let hash = MusicDirectParse.string(row["hash"])
                let rawName = MusicDirectParse.string(row["name"])
                var name = rawName
                var artists = (row["singerinfo"] as? [[String: Any]] ?? []).compactMap { s -> String? in
                    let n = MusicDirectParse.string(s["name"])
                    return n.isEmpty ? nil : n
                }
                if artists.isEmpty, let dash = rawName.range(of: " - ") {
                    let head = String(rawName[..<dash.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let tail = String(rawName[dash.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !head.isEmpty { artists = [head] }
                    if !tail.isEmpty { name = tail }
                }
                let album = (row["albuminfo"] as? [String: Any])?["name"]
                let ms = Int64(MusicDirectParse.int(row["timelen"]))
                return MusicDirectParse.track(id: hash,
                                              name: name,
                                              artists: artists,
                                              album: MusicDirectParse.string(album),
                                              cover: Self.kugouImage(MusicDirectParse.string(row["cover"])),
                                              durationMs: ms,
                                              source: .kugou)
            }
        })
    }

    // MARK: 我的（资料 / 我喜欢的音乐 / 我创建的歌单，2026-12-17）
    //
    // 实测（build_user/_mineprobe_kugou2/3/4.py，全部假 token 打上游看签名 / 错误码）：
    //  1) POST https://gateway.kugou.com/v3/get_my_info?plat=1（x-router: usercenter.kugou.com）
    //     参数 = Android 默认参数（dfid/mid/uuid/appid/clientver/clienttime + token/userid）+ plat=1 + signature；
    //     body JSON {visit_time, usertype:1, p, userid}，p = RSA-1024 无填充（明文左补 0 到 128 字节 → m^65537 mod n，
    //     256 位大写 hex，明文 {"token":…,"clienttime":…}）；signature = md5(salt + 排序k=v + body + salt)。
    //     假 token 实测回 `{"error_code":20018,"status":0}`（签名 / RSA 已通过，只是 token 无效）。
    //  2) POST https://gateway.kugou.com/v7/get_all_list（x-router: cloudlist.service.kugou.com）
    //     body {userid, token, total_ver:979, type:2, page, pagesize}；假 token 回 `{"status":0,"error_code":20017}`。
    //     响应 data.info[]（兼容 data.list）：name / count / global_collection_id / pic / listid / type（0=创建 1=收藏）。
    //  3) POST https://gateway.kugou.com/v4/get_list_all_file_v3（x-router: cloudlist.service.kugou.com）
    //     body {listid, userid, type, page, pagesize, area_code, allplatform, show_cover, token} → 云歌单（我喜欢 / 私人）曲目；
    //     失败或为空回落现有公开歌单接口 `/pubsongs/v2/get_other_list_file_nofilt`（已跑通）。
    // ⚠️ 签名参数**不带 srcappid**（与推荐接口同一口径），带了会被判 20006 err signature。

    /// 酷狗 1024 位 RSA 公钥模数（App 内置公开公钥，与公开实现 KuGouMusicApi util/crypto.js 的 publicRasKey 同一把）
    private static let mineRSAModulusHex = "C8006ED03842D2628209BD314984CA5ED6CFE06E30C95F9D4704D9C49791D7A935BA950ECB0BC8EBF5F5994F0BAC927A7EB151B3C1DE343303FA539C83136ECCFD7D7E511E2DBCE18EAA9F784C9B50D443E75865979E0A5E216E46C684066A8D6B998580BBAA22D73F5790286BB14742E83244E44DB6D707FFE162C5C7002D45"

    /// 酷狗无填充 RSA：明文 UTF-8 左补 0 到 128 字节 → 大整数 ^ 65537 mod n → 256 位大写 hex。
    /// 复用本文件现成的大整数（`NeteaseBigUInt`，不引第三方）；1024 位一次 modPow 毫秒级。
    static func mineRSAEncrypt(_ plaintext: String) -> String {
        let bytes = Array(plaintext.utf8)
        var padded = [UInt8](repeating: 0, count: 128)
        if bytes.count <= 128 {
            padded.replaceSubrange((128 - bytes.count)..<128, with: bytes)
        } else {
            padded = Array(bytes.suffix(128))
        }
        let cipher = NeteaseBigUInt.modPow(
            base: NeteaseBigUInt.limbs(from: padded),
            exponent: NeteaseBigUInt.limbs(from: [0x01, 0x00, 0x01]),
            modulus: NeteaseBigUInt.limbs(from: NeteaseBigUInt.hexBytes(mineRSAModulusHex))
        )
        let hex = NeteaseBigUInt.hexString(cipher).uppercased()
        return String(repeating: "0", count: max(0, 256 - hex.count)) + hex
    }

    /// 「我的」接口签名参数：Android 默认参数（**不含 srcappid**）+ token/userid + 额外 query
    private func mineParams(userid: String, token: String, clienttime: Int, extra: [String: String] = [:]) -> [String: String] {
        let device = Self.device()
        var p: [String: String] = [
            "dfid": device.dfid, "mid": device.mid, "uuid": "-",
            "appid": Self.appid, "clientver": Self.clientver, "clienttime": "\(clienttime)"
        ]
        if !token.isEmpty { p["token"] = token }
        if !userid.isEmpty { p["userid"] = userid }
        for (k, v) in extra { p[k] = v }
        return p
    }

    /// 「我的」统一请求：gateway + 指定 x-router 的 POST JSON（Android 签名把 body 原文拼进去）。
    /// 不参与推荐路线的热更 / 熔断，走单路线直取；业务错误按酷狗 `status / error_code` 判。
    private func minePost(router: String, path: String, params: [String: String],
                          bodyObject: [String: Any], cookie: String, clienttime: Int) async throws -> [String: Any] {
        let client = MusicDirectClient(source: .kugou, capability: .recommend)
        let encoded = try Self.jsonBody(bodyObject)
        var p = params
        p["signature"] = Self.signAndroid(p, body: encoded.text)
        let route = MusicRoute(name: "mine-\(router)", base: "https://gateway.kugou.com", path: path,
                               method: "POST", headers: ["x-router": router], priority: 30)
        let device = Self.device()
        var h: [String: String] = [
            "x-router": router,
            "Content-Type": "application/json;charset=utf-8",
            "Cookie": cookie,
            "User-Agent": "Android15-20489(Android;15;Pixel 7;zh-CN;)",
            "clienttime": "\(clienttime)",
            "dfid": device.dfid,
            "mid": device.mid
        ]
        for (k, v) in Self.baseHeaders { h[k] = v }
        let (data, _) = try await client.raw(route: route, build: { r in
            MusicDirectClient.request(route: r, pathWithQuery: path + "?" + Self.queryString(p),
                                      method: "POST", headers: h, body: encoded.data)
        })
        let json = try MusicDirectParse.object(data)
        try Self.mineCheck(json, fallback: "酷狗接口失败")
        return json
    }

    /// 酷狗「我的」类接口统一判错：成功 status=1 且 error_code=0 / errcode=0。
    /// 20017 / 20018 = token 无效或过期（实测假 token 返回码）→ 给用户一句能看懂的重新登录提示。
    private static func mineCheck(_ json: [String: Any], fallback: String) throws {
        let status = MusicDirectParse.int(json["status"])
        let errcode = MusicDirectParse.int(json["errcode"])
        let errorCode = MusicDirectParse.int(json["error_code"])
        // 公开实现（KuGouMusicApi util/request.js）的成功口径：status !== 0 且 error_code / errcode 为 0
        if status != 0 && errcode == 0 && errorCode == 0 { return }
        let code = errorCode != 0 ? errorCode : (errcode != 0 ? errcode : status)
        var msg = MusicDirectParse.string(json["error"])
        if msg.isEmpty { msg = MusicDirectParse.string(json["errmsg"]) }
        if msg.isEmpty { msg = MusicDirectParse.string(json["error_msg"]) }
        if msg.isEmpty { msg = MusicDirectParse.string(json["message"]) }
        if code == 20017 || code == 20018 {
            throw MusicDirectError.business("酷狗登录态已失效（\(code)），请重新登录酷狗音乐")
        }
        throw MusicDirectError.business(msg.isEmpty ? "\(fallback)（\(code)）" : msg)
    }

    private static func mineFirstInt(_ dict: [String: Any], _ keys: [String]) -> Int? {
        for key in keys {
            let v = MusicDirectParse.int(dict[key])
            if v > 0 { return v }
        }
        return nil
    }

    /// 资料卡：POST /v3/get_my_info（真实昵称 / 头像 / uid / vip_type；统计类字段上游给了才带）
    func mineProfile() async throws -> MusicMineProfile {
        let auth = authCookie()
        guard !auth.token.isEmpty, !auth.userid.isEmpty else {
            throw MusicDirectError.business("酷狗还没登录，请先登录酷狗音乐")
        }
        let now = Int(Date().timeIntervalSince1970)
        let plain = (try? Self.jsonBody(["token": auth.token, "clienttime": now]))?.text
            ?? "{\"token\":\"\(auth.token)\",\"clienttime\":\(now)}"
        let body: [String: Any] = [
            "visit_time": now, "usertype": 1, "p": Self.mineRSAEncrypt(plain),
            "userid": Int(auth.userid) ?? 0
        ]
        let params = mineParams(userid: auth.userid, token: auth.token, clienttime: now, extra: ["plat": "1"])
        let json = try await minePost(router: "usercenter.kugou.com", path: "/v3/get_my_info",
                                      params: params, bodyObject: body, cookie: auth.cookie, clienttime: now)
        let data = json["data"] as? [String: Any] ?? [:]
        guard !data.isEmpty else { throw MusicDirectError.business("酷狗没有返回账号资料，稍后再试") }
        var out = MusicMineProfile()
        out.nickname = MusicDirectParse.string(data["nickname"])
        if out.nickname.isEmpty { out.nickname = MusicDirectParse.string(data["nick_name"]) }
        for key in ["pic", "avatar", "big_head", "headimg"] {
            let v = MusicDirectParse.string(data[key])
            if !v.isEmpty { out.avatar = v; break }
        }
        let uid = MusicDirectParse.string(data["userid"])
        out.uid = uid.isEmpty ? auth.userid : uid
        if data["vip_type"] != nil { out.vip = MusicDirectParse.int(data["vip_type"]) > 0 }
        out.following = Self.mineFirstInt(data, ["follow_count", "follows", "follow_num", "following", "follow_count_num"])
        out.followers = Self.mineFirstInt(data, ["fans_count", "fans", "fans_num", "follower_count", "fans_count_num"])
        out.listenCount = Self.mineFirstInt(data, ["listen_song_count", "listen_count", "listen_num", "listen_total", "play_count", "total_listen"])
        return out
    }

    /// 我的歌单：POST /v7/get_all_list（cloudlist）。`data.info[]` → 我喜欢的音乐 / 我创建的歌单 / 我收藏的歌单。
    /// 该接口有时忽略分页、整包重发 → 按 id 去重，翻到短页或没有新条目就停。
    func minePlaylists() async throws -> [MinePlaylist] {
        let auth = authCookie()
        guard !auth.token.isEmpty, !auth.userid.isEmpty else {
            throw MusicDirectError.business("酷狗还没登录，请先登录酷狗音乐")
        }
        let uidNumber = Int(auth.userid) ?? 0
        let pageSize = 50
        var out: [MinePlaylist] = []
        var seen = Set<String>()
        for page in 1...4 {
            let now = Int(Date().timeIntervalSince1970)
            let body: [String: Any] = [
                "userid": uidNumber, "token": auth.token, "total_ver": 979,
                "type": 2, "page": page, "pagesize": pageSize
            ]
            let params = mineParams(userid: auth.userid, token: auth.token, clienttime: now, extra: ["plat": "1"])
            let json = try await minePost(router: "cloudlist.service.kugou.com", path: "/v7/get_all_list",
                                          params: params, bodyObject: body, cookie: auth.cookie, clienttime: now)
            let payload = json["data"] as? [String: Any] ?? [:]
            let rows = (payload["info"] as? [[String: Any]]) ?? (payload["list"] as? [[String: Any]]) ?? []
            var added = 0
            for row in rows {
                var gid = MusicDirectParse.string(row["global_collection_id"])
                if gid.isEmpty { gid = MusicDirectParse.string(row["gid"]) }
                guard !gid.isEmpty else { continue }
                let listid = MusicDirectParse.string(row["listid"])
                let recordID = "mine|\(listid)|\(gid)"
                guard !seen.contains(recordID) else { continue }
                seen.insert(recordID)
                var name = ""
                for key in ["name", "specialname", "list_name", "listname"] {
                    let v = MusicDirectParse.string(row[key])
                    if !v.isEmpty { name = v; break }
                }
                if name.isEmpty { name = "未命名歌单" }
                var count = 0
                for key in ["count", "songcount", "song_count", "total"] {
                    let v = MusicDirectParse.int(row[key])
                    if v > 0 { count = v; break }
                }
                var coverRaw = ""
                for key in ["pic", "imgurl", "flexible_cover", "cover", "img"] {
                    let v = MusicDirectParse.string(row[key])
                    if !v.isEmpty { coverRaw = v; break }
                }
                let cover = Self.kugouImage(coverRaw, size: 400)
                let liked = Self.isKugouLiked(name: name, listid: listid)
                let kind = MusicDirectParse.int(row["type"])
                out.append(MinePlaylist(id: recordID, name: name,
                                        cover: cover.isEmpty ? nil : URL(string: cover),
                                        count: count, isLiked: liked, isCreated: kind != 1))
                added += 1
            }
            if rows.count < pageSize || added == 0 { break }
        }
        return out
    }

    /// 「我喜欢的音乐」：酷狗固定叫我喜欢（实测抓包 listid=2、type=0），名字变体也认
    private static func isKugouLiked(name: String, listid: String) -> Bool {
        if name.contains("我喜欢") || name.contains("喜欢的音乐") || name.contains("我喜欢的") { return true }
        return listid == "2"
    }

    /// 我的歌单曲目：`mine|<listid>|<gid>` → 先试云歌单接口（带 token，私人歌单也能开），
    /// 失败 / 为空回落现有公开歌单接口（`get_other_list_file_nofilt`）。
    func minePlaylistTracks(id: String) async throws -> [MusicTrack] {
        guard id.hasPrefix("mine|") else { return try await playlistTracks(id: id) }
        let parts = id.components(separatedBy: "|")
        let listid = parts.count > 1 ? parts[1] : ""
        let gid = parts.count > 2 ? parts[2] : ""
        let auth = authCookie()
        if !listid.isEmpty, !auth.token.isEmpty, !auth.userid.isEmpty {
            if let rows = try? await mineCloudTracks(listid: listid, auth: auth), !rows.isEmpty {
                return rows
            }
        }
        if !gid.isEmpty { return try await playlistTracks(id: gid) }
        return []
    }

    /// 云歌单曲目：POST /v4/get_list_all_file_v3（cloudlist）
    private func mineCloudTracks(listid: String, auth: (cookie: String, userid: String, token: String)) async throws -> [MusicTrack] {
        let now = Int(Date().timeIntervalSince1970)
        let body: [String: Any] = [
            "listid": listid, "userid": Int(auth.userid) ?? 0, "type": 0, "page": 1, "pagesize": 100,
            "area_code": 1, "allplatform": 1, "show_cover": 1, "token": auth.token
        ]
        let params = mineParams(userid: auth.userid, token: auth.token, clienttime: now)
        let json = try await minePost(router: "cloudlist.service.kugou.com", path: "/v4/get_list_all_file_v3",
                                      params: params, bodyObject: body, cookie: auth.cookie, clienttime: now)
        let payload = json["data"] as? [String: Any] ?? [:]
        var rows: [[String: Any]] = []
        for key in ["info", "songs", "list", "songlist", "audios"] {
            if let arr = payload[key] as? [[String: Any]], !arr.isEmpty { rows = arr; break }
        }
        if rows.isEmpty, let arr = json["info"] as? [[String: Any]] { rows = arr }
        return rows.compactMap { row in Self.mineTrack(row) }
    }

    /// 云歌单行形态兼容：嵌套（audio_info / base / albuminfo）与扁平（hash / name / singerinfo）都认
    private static func mineTrack(_ row: [String: Any]) -> MusicTrack? {
        let audio = row["audio_info"] as? [String: Any] ?? [:]
        let base = row["base"] as? [String: Any] ?? [:]
        let album = (row["albuminfo"] as? [String: Any]) ?? (row["album_info"] as? [String: Any]) ?? [:]
        var hash = MusicDirectParse.string(row["hash"])
        if hash.isEmpty { hash = MusicDirectParse.string(audio["hash"]) }
        if hash.isEmpty { hash = MusicDirectParse.string(row["FileHash"]) }
        guard !hash.isEmpty else { return nil }

        var artists = (row["singerinfo"] as? [[String: Any]] ?? []).compactMap { s -> String? in
            let n = MusicDirectParse.string(s["name"])
            return n.isEmpty ? nil : n
        }
        if artists.isEmpty {
            let candidates = [MusicDirectParse.string(row["author_name"]),
                              MusicDirectParse.string(base["author_name"]),
                              MusicDirectParse.string(audio["author_name"]),
                              MusicDirectParse.string(row["singername"])]
            for candidate in candidates where !candidate.isEmpty {
                artists = candidate.components(separatedBy: "、")
                break
            }
        }

        var name = MusicDirectParse.string(audio["audio_name"])
        if name.isEmpty { name = MusicDirectParse.string(base["audio_name"]) }
        if name.isEmpty { name = MusicDirectParse.string(row["songname"]) }
        if name.isEmpty { name = MusicDirectParse.string(row["name"]) }
        if name.isEmpty { name = MusicDirectParse.string(row["audio_name"]) }
        if artists.isEmpty, let dash = name.range(of: " - ") {
            let head = String(name[..<dash.lowerBound]).trimmingCharacters(in: .whitespaces)
            let tail = String(name[dash.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !head.isEmpty { artists = [head] }
            if !tail.isEmpty { name = tail }
        }

        var albumName = MusicDirectParse.string(album["name"])
        if albumName.isEmpty { albumName = MusicDirectParse.string(row["album_name"]) }
        if albumName.isEmpty { albumName = MusicDirectParse.string(base["album_name"]) }

        var cover = MusicDirectParse.string(row["cover"])
        if cover.isEmpty { cover = MusicDirectParse.string(audio["cover"]) }
        if cover.isEmpty { cover = MusicDirectParse.string(base["cover"]) }
        if cover.isEmpty { cover = MusicDirectParse.string(album["sizable_cover"]) }
        if cover.isEmpty { cover = MusicDirectParse.string((row["trans_param"] as? [String: Any])?["union_cover"]) }

        var ms = Int64(MusicDirectParse.int(row["timelen"]))
        if ms == 0 { ms = Int64(MusicDirectParse.int(audio["timelength"])) }
        if ms == 0 {
            let d = Int64(MusicDirectParse.int(row["duration"]))
            ms = (d > 0 && d < 3600) ? d * 1000 : d
        }
        return MusicDirectParse.track(id: hash, name: name, artists: artists, album: albumName,
                                      cover: Self.kugouImage(cover), durationMs: ms, source: .kugou)
    }

    // MARK: 歌词（lyrics.kugou.com 两步）

    func lyric(id: String) async throws -> String {
        let auth = authCookie()
        let searchClient = MusicDirectClient(source: .kugou, capability: .lyric)
        let groups = try await searchClient.run(build: { route in
            var params: [String: String] = [
                "album_audio_id": "0", "appid": Self.appid, "clientver": Self.clientver,
                "duration": "0", "hash": id.lowercased(), "keyword": "", "lrctxt": "1", "man": "no"
            ]
            let path = route.path + "?" + Self.queryString(params)
            params = [:]
            return MusicDirectClient.request(route: route, pathWithQuery: path,
                                             headers: ["User-Agent": MusicDirectUA.mobile])
        }, parse: { data, _ -> (id: String, accesskey: String) in
            let json = try MusicDirectParse.object(data)
            let status = MusicDirectParse.int(json["status"])
            let candidates = json["candidates"] as? [[String: Any]] ?? []
            if status != 1 || candidates.isEmpty {
                let msg = MusicDirectParse.string(json["error"]).isEmpty ? "酷狗没有找到这首歌的歌词" : MusicDirectParse.string(json["error"])
                throw MusicDirectError.business(msg)
            }
            let first = candidates[0]
            return (MusicDirectParse.string(first["id"]), MusicDirectParse.string(first["accesskey"]))
        })

        let downloadClient = MusicDirectClient(source: .kugou, capability: .lyric)
        let downloadRoute = MusicRouteStore.routes(for: .kugou, capability: .lyric).first { $0.path.contains("/download") }
            ?? MusicRoute(name: "lyrics-download", base: "https://lyrics.kugou.com", path: "/download", priority: 20)
        let encoded = try await downloadClient.run(build: { _ in
            let path = downloadRoute.path + "?ver=1&client=android&id=\(MusicDirectParse.query(groups.id))&accesskey=\(MusicDirectParse.query(groups.accesskey))&fmt=lrc&charset=utf8"
            return MusicDirectClient.request(route: downloadRoute, pathWithQuery: path,
                                             headers: ["User-Agent": MusicDirectUA.mobile])
        }, parse: { data, _ -> String in
            let json = try MusicDirectParse.object(data)
            let status = MusicDirectParse.int(json["status"])
            if status != 200 && status != 1 && status != 0 {
                throw MusicDirectError.business(MusicDirectParse.string(json["error"]).isEmpty ? "酷狗歌词下载失败" : MusicDirectParse.string(json["error"]))
            }
            return MusicDirectParse.string(json["content"])
        })
        guard !encoded.isEmpty else { return "" }
        if let data = Data(base64Encoded: encoded), let text = String(data: data, encoding: .utf8), !text.isEmpty {
            return text
        }
        return encoded
    }

    // MARK: 播放地址（gateway /v5/url；20028 是风控验证，不切线路不删 token）

    func songURL(id: String, quality: String?) async throws -> URL {
        let auth = authCookie()
        let device = Self.device()
        let client = MusicDirectClient(source: .kugou, capability: .url)
        let hash = id.lowercased()
        // 2026-12-29：gateway.kugou.com/v5/url 的签名被上游判 20006 err signature（实测，v5 需要 App 侧加密签名，
        // 我们目前的 MD5 signature 过不了）→ 歌单/榜单里点开就报「酷狗播放地址获取失败」。改用酷狗公开的
        // trackercdn /i/v2（key = md5(hash + "kgcloudv2")）拿真实可播 URL（实测 status=1 返回 url[]，匿名可用）。
        do {
            let url = try await kugouTrackerURL(hash: hash, quality: quality)
            if !url.absoluteString.isEmpty { return url }
        } catch {
            // 回落原 v5 路线（万一 tracker 限流而 v5 在登录态可用）
        }
        return try await client.run(build: { route in
            var params = self.commonParams(userid: auth.userid, token: auth.token)
            params["hash"] = hash
            params["album_id"] = "0"
            params["album_audio_id"] = "0"
            params["quality"] = quality ?? "128"
            params["behavior"] = "play"
            params["cmd"] = "26"
            params["pid"] = "2"
            params["pidversion"] = "3001"
            params["ssa_flag"] = "is_fromtrack"
            params["version"] = "11430"
            params["cdnBackup"] = "1"
            params["encryptKey"] = "true"
            params["key"] = Self.signKey(hash: hash, mid: device.mid, userid: auth.userid)
            params["signature"] = Self.signAndroid(params)
            let path = route.path + "?" + Self.queryString(params)
            return MusicDirectClient.request(route: route, pathWithQuery: path,
                                             headers: self.headers(route: route, signed: true, cookie: auth.cookie,
                                                                   router: "trackercdn.kugou.com", userid: auth.userid))
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            let errcode = MusicDirectParse.int(json["errcode"])
            if errcode != 0 {
                let msg = MusicDirectParse.string(json["error"]).isEmpty ? MusicDirectParse.string(json["errmsg"]) : MusicDirectParse.string(json["error"])
                if errcode == 20028 {
                    // 风控/设备验证：登录态类错误，切线路没用，也不删 token
                    throw MusicDirectError.business("本次请求需要验证（\(msg.isEmpty ? "酷狗风控验证" : msg)），请稍后再试或重新登录酷狗")
                }
                throw MusicDirectError.business(msg.isEmpty ? "酷狗播放地址获取失败（\(errcode)）" : msg)
            }
            let status = MusicDirectParse.int(json["status"])
            if status == 2 {
                throw MusicDirectError.business("本次请求需要验证（酷狗风控验证）")
            }
            let payload = json["data"] as? [String: Any] ?? [:]
            var raw = ""
            for key in ["url", "play_url", "play_backup_url", "backup_url"] {
                let v = MusicDirectParse.string(payload[key])
                if !v.isEmpty { raw = v; break }
            }
            if raw.isEmpty, let list = payload["backup_url"] as? [String], let first = list.first { raw = first }
            if raw.isEmpty, let list = payload["play_urls"] as? [String], let first = list.first { raw = first }
            guard !raw.isEmpty, let url = URL(string: MusicDirectParse.https(raw)) else {
                throw MusicDirectError.business("酷狗没有返回可用的播放地址")
            }
            return url
        })
    }

    /// 酷狗公开 tracker 接口取播放地址（2026-12-29 实测可用）：返回 mp3 直链（多 CDN 备份）。
    private func kugouTrackerURL(hash: String, quality: String?) async throws -> URL {
        let h = hash.lowercased()
        let key = MusicDirectCrypto.md5(h + "kgcloudv2")
        let q = (quality == "flac" || quality == "320") ? (quality == "flac" ? "flac" : "320") : "128"
        var comps = URLComponents(string: "https://trackercdn.kugou.com/i/v2/")!
        comps.queryItems = [
            URLQueryItem(name: "cmd", value: "25"),
            URLQueryItem(name: "hash", value: h),
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "pid", value: "1"),
            URLQueryItem(name: "behavior", value: "play"),
            URLQueryItem(name: "quality", value: q)
        ]
        guard let url = comps.url else { throw MusicDirectError.business("酷狗播放地址拼接失败") }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        req.setValue("https://m.kugou.com/", forHTTPHeaderField: "Referer")
        let (data, _) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = MusicDirectParse.int(json["status"])
        if status != 1 {
            let msg = MusicDirectParse.string(json["errmsg"]).isEmpty ? MusicDirectParse.string(json["error"]) : MusicDirectParse.string(json["errmsg"])
            throw MusicDirectError.business(msg.isEmpty ? "酷狗没有返回可用的播放地址" : msg)
        }
        var raw = ""
        if let arr = json["url"] as? [String] { for u in arr { let v = MusicDirectParse.https(u); if !v.isEmpty { raw = v; break } } }
        if raw.isEmpty { raw = MusicDirectParse.https(MusicDirectParse.string(json["url"])) }
        guard !raw.isEmpty, let out = URL(string: raw) else { throw MusicDirectError.business("酷狗没有返回可用的播放地址") }
        return out
    }

    // MARK: 登录态 / 扫码 / Cookie

    func loginState() async throws -> MusicLoginState {
        guard let stored = MusicCredentialStore.currentCredential(for: .kugou), !stored.isEmpty else { return .loggedOut }
        return MusicCredentialStore.activeState(for: .kugou)
    }

    /// 酷狗 H5 扫码接口走 `encryptType: web`：默认参数 + web 签名（salt NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt）。
    /// 2026-12-17 实测：不带签名 / 默认参数时 `/v2/qrcode` 返回 `{"data":null,"status":0,"error_code":20010}`，
    /// 带齐后返回 `data.qrcode`（key）和 `data.qrcode_img`（data:image/png;base64，可直接展示）。
    static func signWeb(_ params: [String: String]) -> String {
        let s = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined()
        return MusicDirectCrypto.md5("NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt" + s + "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt")
    }

    private func webHeaders(route: MusicRoute) -> [String: String] {
        let device = Self.device()
        var h: [String: String] = [
            "User-Agent": MusicDirectUA.mobile,
            "dfid": device.dfid,
            "clienttime": "\(Int(Date().timeIntervalSince1970))",
            "mid": device.mid
        ]
        for (k, v) in Self.baseHeaders { h[k] = v }
        for (k, v) in route.headers { h[k] = v }
        return h
    }

    func loginQRStart() async throws -> MusicQR {
        let client = MusicDirectClient(source: .kugou, capability: .login)
        let route = MusicRouteStore.routes(for: .kugou, capability: .login).first { $0.name == "qr" }
            ?? MusicRoute(name: "qr", base: "https://login-user.kugou.com", path: "/v2/qrcode")
        let device = Self.device()
        var params: [String: String] = [
            "dfid": device.dfid, "mid": device.mid, "uuid": "-",
            "appid": "1001", "clientver": Self.clientver,
            "clienttime": "\(Int(Date().timeIntervalSince1970))",
            "srcappid": Self.srcappid, "type": "1", "plat": "4",
            "qrcode_txt": "https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=1005&"
        ]
        params["signature"] = Self.signWeb(params)
        let path = "/v2/qrcode?" + Self.queryString(params)
        let (data, _) = try await client.raw(route: route, build: { r in
            MusicDirectClient.request(route: r, pathWithQuery: path, headers: self.webHeaders(route: r))
        })
        let json = try MusicDirectParse.object(data)
        let payload = json["data"] as? [String: Any] ?? [:]
        let key = MusicDirectParse.string(payload["qrcode"])
        guard !key.isEmpty else {
            let errCode = MusicDirectParse.int(json["error_code"])
            let msg = MusicDirectParse.string(json["error"]).isEmpty ? MusicDirectParse.string(json["errmsg"]) : MusicDirectParse.string(json["error"])
            throw MusicDirectError.business(msg.isEmpty ? "酷狗二维码返回异常（错误码 \(errCode)）" : msg)
        }
        // 优先用上游直接给的二维码图；没有再本地画（内容是 h5 扫码页）
        var dataURL = MusicDirectParse.string(payload["qrcode_img"])
        if !dataURL.hasPrefix("data:image") {
            let content = "https://h5.kugou.com/apps/loginQRCode/html/index.html?qrcode=\(key)"
            dataURL = MusicDirectParse.qrDataURL(from: content) ?? ""
        }
        guard dataURL.hasPrefix("data:image") else { throw MusicDirectError.business("酷狗二维码生成失败") }
        return MusicQR(qrDataURL: dataURL, pollToken: key, expiresIn: 180)
    }

    func loginQRPoll(_ token: String) async throws -> MusicLoginState {
        let client = MusicDirectClient(source: .kugou, capability: .login)
        let route = MusicRouteStore.routes(for: .kugou, capability: .login).first { $0.name == "qr-poll" }
            ?? MusicRoute(name: "qr-poll", base: "https://login-user.kugou.com", path: "/v2/get_userinfo_qrcode")
        let device = Self.device()
        var params: [String: String] = [
            "dfid": device.dfid, "mid": device.mid, "uuid": "-",
            "appid": Self.appid, "clientver": Self.clientver,
            "clienttime": "\(Int(Date().timeIntervalSince1970))",
            "plat": "4", "srcappid": Self.srcappid,
            "qrcode": token, "dev": device.dev
        ]
        params["signature"] = Self.signWeb(params)
        let path = "/v2/get_userinfo_qrcode?" + Self.queryString(params)
        let (data, _) = try await client.raw(route: route, build: { r in
            MusicDirectClient.request(route: r, pathWithQuery: path, headers: self.webHeaders(route: r))
        })
        let json = try MusicDirectParse.object(data)
        // 实测（_qrprobe_kugou2/3）：顶层 status 只是「请求成功」；扫码状态在 data.status（number）。
        // 请求失败 / 签名错时 data 是字符串（如 "参数错误,请检查参数:20006"），error_code 20006。
        let payload = json["data"] as? [String: Any] ?? [:]
        if payload.isEmpty {
            let errCode = MusicDirectParse.int(json["error_code"])
            let rawMsg = MusicDirectParse.string(json["data"])
            let msg = !rawMsg.isEmpty ? rawMsg
                : (MusicDirectParse.string(json["errmsg"]).isEmpty
                   ? MusicDirectParse.string(json["error"]) : MusicDirectParse.string(json["errmsg"]))
            throw MusicDirectError.business(msg.isEmpty ? "酷狗登录状态查询失败（错误码 \(errCode)）" : msg)
        }
        let qrStatus = MusicDirectParse.int(payload["status"])
        switch qrStatus {
        case 4:
            let tokenValue = MusicDirectParse.string(payload["token"])
            let userid = MusicDirectParse.string(payload["userid"])
            guard !tokenValue.isEmpty, !userid.isEmpty else {
                throw MusicDirectError.business("酷狗扫码成功但没有返回 token/userid，请重试")
            }
            // 登录态就是 token + userid 两个 Cookie；不再依赖 /v3/get_my_info
            // （该接口只收 POST + 无填充 RSA 的 p 参数，GET 必 404 —— 之前 try? 吞掉后
            //  虽然回了 loggedIn=true，但调用方没把 cookie 写进 Keychain，等于没登录）。
            let cookie = "token=\(tokenValue); userid=\(userid)"
            var state = MusicLoginState(loggedIn: true, nickname: "酷狗用户", avatar: "",
                                        uid: userid, vip: nil)
            state.credential = cookie
            return state
        case 2:
            return MusicLoginState(loggedIn: false, nickname: "已扫码，等待确认…", avatar: "", uid: "", vip: nil)
        case 0:
            throw MusicDirectError.business("二维码已过期，点「刷新二维码」重试")
        default:
            return .loggedOut
        }
    }

    private func verifyProfile(cookie: String, uid: String) async throws -> MusicLoginState {
        let client = MusicDirectClient(source: .kugou, capability: .login)
        let route = MusicRoute(name: "me", base: "https://gateway.kugou.com", path: "/v3/get_my_info",
                               headers: ["x-router": "usercenter.kugou.com"], priority: 30)
        let device = Self.device()
        var params: [String: String] = ["dfid": device.dfid, "mid": device.mid, "uuid": "-",
                                        "appid": Self.appid, "clientver": Self.clientver,
                                        "srcappid": Self.srcappid, "clienttime": "\(Int(Date().timeIntervalSince1970))"]
        let parsed = MusicDirectParse.parseCookie(cookie)
        if let t = parsed["token"] { params["token"] = t }
        if let u = parsed["userid"], !u.isEmpty { params["userid"] = u }
        params["signature"] = Self.signAndroid(params)
        let path = "/v3/get_my_info?" + Self.queryString(params)
        let (data, _) = try await client.raw(route: route, build: { r in
            MusicDirectClient.request(route: r, pathWithQuery: path,
                                      headers: ["x-router": "usercenter.kugou.com", "Cookie": cookie,
                                                "User-Agent": MusicDirectUA.mobile, "mid": device.mid, "dfid": device.dfid])
        })
        let json = try MusicDirectParse.object(data)
        let status = MusicDirectParse.int(json["status"])
        if status != 1 {
            let msg = MusicDirectParse.string(json["error"]).isEmpty ? MusicDirectParse.string(json["errmsg"]) : MusicDirectParse.string(json["error"])
            throw MusicDirectError.business(msg.isEmpty ? "酷狗 Cookie 校验失败" : msg)
        }
        let payload = json["data"] as? [String: Any] ?? [:]
        let vipType = MusicDirectParse.int(payload["vip_type"])
        let finalUID = MusicDirectParse.string(payload["userid"]).isEmpty ? uid : MusicDirectParse.string(payload["userid"])
        return MusicLoginState(loggedIn: !finalUID.isEmpty,
                               nickname: MusicDirectParse.string(payload["nickname"]),
                               avatar: MusicDirectParse.string(payload["pic"]),
                               uid: finalUID,
                               vip: vipType > 0)
    }

    /// 手动贴 Cookie：解析 token/userid/vip_type/vip_token，用 get_my_info 校验，返回真实昵称/vip/uid
    func submitCookie(_ cookie: String) async throws -> MusicLoginState {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MusicDirectError.business("Cookie 不能为空") }
        let parsed = MusicDirectParse.parseCookie(trimmed.contains("=") ? trimmed : "token=\(trimmed)")
        guard let token = parsed["token"], !token.isEmpty else {
            throw MusicDirectError.business("酷狗 Cookie 里缺少 token，请粘贴完整 Cookie")
        }
        let userid = parsed["userid"] ?? ""
        // 归一化成标准 cookie 串（保留关键字段）
        var keep: [String] = []
        for key in ["token", "userid", "vip_type", "vip_token", "t1"] {
            if let v = parsed[key], !v.isEmpty { keep.append("\(key)=\(v)") }
        }
        let state = try await verifyProfile(cookie: keep.joined(separator: "; "), uid: userid)
        guard state.loggedIn else {
            throw MusicDirectError.business("酷狗 Cookie 没有登录态，请重新获取")
        }
        return MusicLoginState(loggedIn: true, nickname: state.nickname, avatar: state.avatar,
                               uid: state.uid, vip: state.vip)
    }
}

// MARK: - QQ音乐（§6.3）

/// QQ 扫码换票链用：禁止 URLSession 自动跟随 3xx —— 每一跳的 Location / Set-Cookie 都要自己收
/// （check_sig 的 p_skey、authorize 的 code 都藏在 3xx 响应里，跟随后就看不到了）。
private final class AESNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct QQMusicProvider: MusicSourceProvider {
    let source: MusicSource = .qq
    var isAvailable: Bool { true }

    private static let qrCookieKey = "aevisMusicQQQRSig"
    private static let referer = "https://c.y.qq.com/"
    private static let altReferer = "https://y.qq.com/"

    // MARK: Cookie / 公共参数

    private func authFields() -> [String: String] {
        guard let stored = MusicCredentialStore.currentCredential(for: .qq), !stored.isEmpty else { return [:] }
        var f = MusicDirectParse.parseCookie(stored)
        // 2026-12-29：兼容旧版/网页登录只给了 qm_keyst 的 Cookie（参考仓库 getMusicPlay 的 authst 就是 qm_keyst），
        // 也把 p_uin（o0123…）归一成纯数字 uin。以前只认 qqmusic_key → 这类 Cookie 搜到歌也永远拿不到播放地址。
        if (f["qqmusic_key"] ?? "").isEmpty, let legacy = f["qm_keyst"], !legacy.isEmpty { f["qqmusic_key"] = legacy }
        if let rawUin = f["uin"], !rawUin.isEmpty {
            let digits = String(rawUin.filter { $0.isNumber })
            if !digits.isEmpty { f["uin"] = digits }
        } else if let rawUin = f["p_uin"], !rawUin.isEmpty {
            let digits = String(rawUin.filter { $0.isNumber })
            if !digits.isEmpty { f["uin"] = digits }
        }
        return f
    }

    private func cookieHeader() -> String {
        let f = authFields()
        var parts: [String] = []
        for key in ["uin", "qqmusic_key", "p_skey", "skey"] {
            if let v = f[key], !v.isEmpty { parts.append("\(key)=\(v)") }
        }
        return parts.joined(separator: "; ")
    }

    private func uin() -> String {
        let raw = authFields()["uin"] ?? ""
        let digits = raw.filter { $0.isNumber }
        return digits.isEmpty ? "0" : digits
    }

    private func authst() -> String { authFields()["qqmusic_key"] ?? "" }

    private func gtK() -> String {
        let pskey = authFields()["p_skey"] ?? ""
        if pskey.isEmpty { return "1124214810" }
        return String(MusicDirectCrypto.hash33(pskey))
    }

    /// 普通查询公共参数（c.y.qq.com）
    private func commonParams() -> [String: String] {
        ["g_tk": gtK(), "loginUin": uin(), "hostUin": "0", "inCharset": "utf8",
         "outCharset": "utf-8", "notice": "0", "platform": "yqq.json", "needNewCode": "0"]
    }

    private static func queryString(_ params: [String: String]) -> String {
        params.keys.sorted().map { k in
            "\(MusicDirectParse.query(k))=\(MusicDirectParse.query(params[k] ?? ""))"
        }.joined(separator: "&")
    }

    private func baseHeaders(cookie: String) -> [String: String] {
        var h: [String: String] = ["User-Agent": MusicDirectUA.chrome, "Referer": Self.referer]
        if !cookie.isEmpty { h["Cookie"] = cookie }
        return h
    }

    // MARK: 搜索（client_search_cp，失败兜底 smartbox）

    func search(keyword: String, limit: Int) async throws -> [MusicTrack] {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let cookie = cookieHeader()
        let client = MusicDirectClient(source: .qq, capability: .search)
        do {
            return try await client.run(build: { route in
                guard route.path.contains("client_search_cp") else { return nil }
                var params = self.commonParams()
                params["ct"] = "24"
                params["qqmusic_ver"] = "1298"
                params["remoteplace"] = "txt.yqq.song"
                params["t"] = "0"
                params["aggr"] = "1"
                params["cr"] = "1"
                params["lossless"] = "0"
                params["flag_qc"] = "0"
                params["format"] = "json"
                params["catZhida"] = "1"
                params["w"] = q
                params["n"] = "\(max(limit, 1))"
                params["p"] = "1"
                let path = route.path + "?" + Self.queryString(params)
                return MusicDirectClient.request(route: route, pathWithQuery: path,
                                                 headers: self.baseHeaders(cookie: cookie))
            }, parse: { data, _ in
                let json = try MusicDirectParse.object(data)
                let code = MusicDirectParse.int(json["code"])
                if code != 0 {
                    throw MusicDirectError.business(MusicDirectParse.string(json["msg"]).isEmpty
                                                    ? "QQ音乐搜索失败（code \(code)）" : MusicDirectParse.string(json["msg"]))
                }
                let dataObj = json["data"] as? [String: Any] ?? [:]
                let song = dataObj["song"] as? [String: Any] ?? [:]
                let rows = song["list"] as? [[String: Any]] ?? []
                return rows.compactMap { row in
                    let mid = MusicDirectParse.string(row["songmid"]).isEmpty ? MusicDirectParse.string(row["mid"]) : MusicDirectParse.string(row["songmid"])
                    let singers = (row["singer"] as? [[String: Any]])?.compactMap { MusicDirectParse.string($0["name"]) } ?? []
                    let album = row["album"] as? [String: Any] ?? [:]
                    let albumName = MusicDirectParse.string(album["name"])
                    let albummid = MusicDirectParse.string(album["mid"])
                    let pic = MusicDirectParse.string(album["pic"])
                    let cover = !pic.isEmpty ? pic : (albummid.isEmpty ? "" : "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(albummid).jpg")
                    let name = MusicDirectParse.string(row["name"]).isEmpty ? MusicDirectParse.string(row["songname"]) : MusicDirectParse.string(row["name"])
                    return MusicDirectParse.track(id: mid, name: name, artists: singers, album: albumName,
                                                  cover: cover,
                                                  durationMs: Int64(MusicDirectParse.int(row["interval"])) * 1000,
                                                  source: .qq)
                }
            })
        } catch let error as MusicDirectError {
            throw error
        } catch {
            // 主搜索 CDN 被墙 / 500 → smartbox 兜底（仅 4 条、无时长封面）
            return try await searchSmartbox(q, limit: limit, cookie: cookie)
        }
    }

    private func searchSmartbox(_ q: String, limit: Int, cookie: String) async throws -> [MusicTrack] {
        let client = MusicDirectClient(source: .qq, capability: .search)
        return try await client.run(build: { route in
            guard route.path.contains("smartbox") else { return nil }
            var params = self.commonParams()
            params["format"] = "json"
            params["key"] = q
            params["p"] = "1"
            params["n"] = "\(max(limit, 1))"
            let path = route.path + "?" + Self.queryString(params)
            return MusicDirectClient.request(route: route, pathWithQuery: path,
                                             headers: ["User-Agent": MusicDirectUA.chrome, "Referer": Self.altReferer, "Cookie": cookie].filter { !$0.value.isEmpty })
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            let response = json["response"] as? [String: Any] ?? json
            let dataObj = response["data"] as? [String: Any] ?? [:]
            let song = dataObj["song"] as? [String: Any] ?? [:]
            let rows = (song["itemlist"] as? [[String: Any]]) ?? (dataObj["itemlist"] as? [[String: Any]]) ?? []
            return rows.compactMap { row in
                let mid = MusicDirectParse.string(row["mid"])
                let singer = MusicDirectParse.string(row["singer"])
                return MusicDirectParse.track(id: mid, name: MusicDirectParse.string(row["name"]),
                                              artists: singer.isEmpty ? [] : singer.components(separatedBy: "、"),
                                              album: "", cover: "", durationMs: 0, source: .qq)
            }
        })
    }

    // MARK: 推荐 / 榜单（2026-12-17，全匿名）
    //
    // musicu（u.y.qq.com，GET ?format=json&data=<紧凑JSON>，Referer y.qq.com/portal/player.html）：
    //   · musicToplist.ToplistInfoServer / GetAll              → 榜单列表（巅峰榜）
    //   · musicToplist.ToplistInfoServer / GetDetail {topId}   → 榜单曲目（匿名没有「猜你喜欢」，热歌榜 26 当推荐歌曲）
    //   · playlist.HotRecommendServer / get_hot_recommend      → 推荐歌单
    // 歌单曲目：c.y.qq.com fcg_ucc_getcdinfo_byids_cp.fcg?disstid=...

    private func recommendMusicuRequest(_ payload: [String: Any], route: MusicRoute) -> URLRequest? {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8),
              let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        let path = route.path + "?format=json&data=\(encoded)"
        var h: [String: String] = ["User-Agent": MusicDirectUA.chrome,
                                   "Referer": "https://y.qq.com/portal/player.html"]
        let cookie = cookieHeader()
        if !cookie.isEmpty { h["Cookie"] = cookie }
        return MusicDirectClient.request(route: route, pathWithQuery: path, headers: h)
    }

    /// musicu 响应统一取 `req_0`：code != 0 把上游原话抛给界面
    private static func musicuPayload(_ json: [String: Any], fallback: String) throws -> [String: Any] {
        let req = json["req_0"] as? [String: Any] ?? [:]
        let code = MusicDirectParse.int(req["code"])
        if code != 0 {
            var msg = MusicDirectParse.string(req["msg"])
            if msg.isEmpty { msg = MusicDirectParse.string(req["tip"]) }
            if msg.isEmpty { msg = MusicDirectParse.string(req["message"]) }
            throw MusicDirectError.business(msg.isEmpty ? "\(fallback)（code \(code)）" : msg)
        }
        return req["data"] as? [String: Any] ?? [:]
    }

    /// 同一套字段同时覆盖 GetDetail 的 songInfoList 与歌单详情的 songlist
    /// （`mid`/`name` vs `songmid`/`songname`），封面统一用 albummid 拼 gtimg。
    private static func qqTrack(_ row: [String: Any]) -> MusicTrack? {
        var mid = MusicDirectParse.string(row["songmid"])
        if mid.isEmpty { mid = MusicDirectParse.string(row["mid"]) }
        var name = MusicDirectParse.string(row["songname"])
        if name.isEmpty { name = MusicDirectParse.string(row["name"]) }
        var artists = (row["singer"] as? [[String: Any]] ?? []).compactMap { s -> String? in
            let n = MusicDirectParse.string(s["name"])
            return n.isEmpty ? nil : n
        }
        if artists.isEmpty {
            let one = MusicDirectParse.string(row["singerName"])
            if !one.isEmpty { artists = [one] }
        }
        let album = row["album"] as? [String: Any] ?? [:]
        var albumName = MusicDirectParse.string(row["albumname"])
        if albumName.isEmpty { albumName = MusicDirectParse.string(album["name"]) }
        var albumMid = MusicDirectParse.string(row["albummid"])
        if albumMid.isEmpty { albumMid = MusicDirectParse.string(album["mid"]) }
        let cover = albumMid.isEmpty ? "" : "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(albumMid).jpg"
        let interval = Int64(MusicDirectParse.int(row["interval"]))
        return MusicDirectParse.track(id: mid, name: name, artists: artists, album: albumName,
                                      cover: cover, durationMs: interval * 1000, source: .qq)
    }

    /// 榜单曲目（GetDetail）；按 topId 短缓存，热歌榜 26 同时供「推荐歌曲」和「排行榜」复用
    private func topDetail(topId: Int, num: Int) async throws -> [MusicTrack] {
        let cacheKey = "qq|top|\(topId)"
        if let cached = MusicRecommendCache.get(cacheKey) { return cached }
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0],
            "req_0": ["module": "musicToplist.ToplistInfoServer", "method": "GetDetail",
                      "param": ["topId": topId, "offset": 0, "num": num]]
        ]
        let client = MusicDirectClient(source: .qq, capability: .recommend)
        let rows = try await client.run(build: { route in
            guard route.base.contains("u.y.qq.com") else { return nil }
            return self.recommendMusicuRequest(payload, route: route)
        }, parse: { data, _ -> [MusicTrack] in
            let json = try MusicDirectParse.object(data)
            let detail = try Self.musicuPayload(json, fallback: "QQ音乐榜单曲目失败")
            let list = detail["songInfoList"] as? [[String: Any]] ?? []
            return list.compactMap { row -> MusicTrack? in Self.qqTrack(row) }
        })
        MusicRecommendCache.put(cacheKey, rows)
        return rows
    }

    /// 推荐歌曲：匿名没有「猜你喜欢」→ 用巅峰榜·热歌榜（topId 26）的真榜单数据
    func recommendSongs(limit: Int, cursor: String?) async throws -> MusicRecommendSongs {
        let count = max(limit, 1)
        let rows = try await topDetail(topId: 26, num: max(count, 30))
        return MusicRecommendSongs(songs: Array(rows.prefix(count)), nextCursor: nil)
    }

    /// 推荐歌单：musicu playlist.HotRecommendServer / get_hot_recommend
    func recommendPlaylists(limit: Int) async throws -> [NeteasePlaylist] {
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0],
            "req_0": ["module": "playlist.HotRecommendServer", "method": "get_hot_recommend",
                      "param": ["async": 1, "cmd": 2]]
        ]
        let client = MusicDirectClient(source: .qq, capability: .recommend)
        let count = max(limit, 1)
        return try await client.run(build: { route in
            guard route.base.contains("u.y.qq.com") else { return nil }
            return self.recommendMusicuRequest(payload, route: route)
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            let payloadData = try Self.musicuPayload(json, fallback: "QQ音乐推荐歌单失败")
            let list = payloadData["v_hot"] as? [[String: Any]] ?? []
            var out: [NeteasePlaylist] = []
            for row in list {
                let sid = MusicDirectParse.string(row["content_id"])
                let name = MusicDirectParse.string(row["title"])
                guard !sid.isEmpty, !name.isEmpty else { continue }
                let cover = MusicDirectParse.https(MusicDirectParse.string(row["cover"]))
                out.append(NeteasePlaylist(id: MusicDirectParse.stableID("qq|pl|\(sid)"),
                                           name: name,
                                           cover: cover.isEmpty ? nil : URL(string: cover),
                                           trackCount: 0,
                                           playCount: MusicDirectParse.int(row["listen_num"]),
                                           source: .qq,
                                           sourceID: sid))
            }
            return Array(out.prefix(count))
        })
    }

    /// 排行榜：musicu musicToplist.ToplistInfoServer / GetAll → 只取「巅峰榜」分组
    func hotCharts() async throws -> [NeteasePlaylist] {
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0],
            "req_0": ["module": "musicToplist.ToplistInfoServer", "method": "GetAll", "param": [:]]
        ]
        let client = MusicDirectClient(source: .qq, capability: .recommend)
        return try await client.run(build: { route in
            guard route.base.contains("u.y.qq.com") else { return nil }
            return self.recommendMusicuRequest(payload, route: route)
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            let payloadData = try Self.musicuPayload(json, fallback: "QQ音乐排行榜失败")
            let groups = payloadData["group"] as? [[String: Any]] ?? []
            var peak: [String: Any] = [:]
            for group in groups where MusicDirectParse.string(group["groupName"]) == "巅峰榜" {
                peak = group
                break
            }
            if peak.isEmpty { peak = groups.first ?? [:] }
            let list = peak["toplist"] as? [[String: Any]] ?? []
            var out: [NeteasePlaylist] = []
            for row in list {
                let topId = MusicDirectParse.int(row["topId"])
                let name = MusicDirectParse.string(row["title"])
                guard topId > 0, !name.isEmpty else { continue }
                let cover = MusicDirectParse.https(MusicDirectParse.string(row["frontPicUrl"]))
                out.append(NeteasePlaylist(id: MusicDirectParse.stableID("qq|top|\(topId)"),
                                           name: name,
                                           cover: cover.isEmpty ? nil : URL(string: cover),
                                           trackCount: MusicDirectParse.int(row["totalNum"]),
                                           playCount: MusicDirectParse.int(row["listenNum"]),
                                           source: .qq,
                                           sourceID: "top|\(topId)"))
            }
            return out
        })
    }

    /// 榜单（`top|topId`）→ topDetail；歌单（disstid）→ fcg_ucc_getcdinfo_byids_cp
    func playlistTracks(id: String) async throws -> [MusicTrack] {
        if id.hasPrefix("top|") {
            let topId = Int(id.dropFirst(4)) ?? 0
            guard topId > 0 else { throw MusicDirectError.business("QQ音乐榜单 id 无效") }
            return try await topDetail(topId: topId, num: 30)
        }
        let client = MusicDirectClient(source: .qq, capability: .recommend)
        let path = "/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlyplaylist=1&disstid=\(MusicDirectParse.query(id))&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
        // 带 Cookie：自己的「我喜欢 / 我的歌单」要登录态才给全量曲目；公开歌单匿名照样能开
        let cookie = cookieHeader()
        let headers = ["User-Agent": MusicDirectUA.chrome, "Referer": "https://y.qq.com/",
                       "Cookie": cookie].filter { !$0.value.isEmpty }
        return try await client.run(build: { route in
            guard route.path.contains("fcg_ucc_getcdinfo_byids_cp") else { return nil }
            return MusicDirectClient.request(route: route, pathWithQuery: path, headers: headers)
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            let code = MusicDirectParse.int(json["code"])
            if code != 0 {
                let msg = MusicDirectParse.string(json["msg"])
                throw MusicDirectError.business(msg.isEmpty ? "QQ音乐歌单曲目失败（code \(code)）" : msg)
            }
            let cd = (json["cdlist"] as? [[String: Any]])?.first ?? [:]
            let list = cd["songlist"] as? [[String: Any]] ?? []
            return list.compactMap { row -> MusicTrack? in Self.qqTrack(row) }
        })
    }

    // MARK: 我的（资料 / 我喜欢的音乐 / 我创建的歌单，2026-12-17）
    //
    // 上游：GET https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg（带 Cookie：uin / qqmusic_key / p_skey）
    //   实测（build_user/_mineprobe_qq*.py）：不带有效 Cookie 时上游回 `{"code":1000,"data":{}}`（301 登录墙）；
    //   带有效 Cookie 时 data 里有 `mymusic[]`（我喜欢的音乐，字段 id / title / num0 / type）与
    //   `mydiss.list[]`（我创建的歌单，字段 dissid / dissname / songnum / logo）、`creator`（昵称 / 头像 / 统计）。
    //   ⚠️ 本机没有 QQ 音乐登录态，带 Cookie 的成功响应**没有端到端实测**：字段按公开实现
    //   （qq-music-api / QQMusicApi 文档）容错解析，缺字段就如实报错 / 留空，不编数据。
    //   歌单曲目复用已验证的 fcg_ucc_getcdinfo_byids_cp（disstid：我喜欢 = uin，自建歌单 = dissid）。

    /// 我的主页响应 `data`（未登录 / 登录态失效抛真实错误）
    private func mineProfilePayload() async throws -> [String: Any] {
        let fields = authFields()
        let uinValue = uin()
        guard !fields.isEmpty, uinValue != "0" else {
            throw MusicDirectError.business("QQ音乐还没登录，请先登录 QQ音乐")
        }
        let cookie = cookieHeader()
        var params = commonParams()
        params["_"] = "\(Int(Date().timeIntervalSince1970 * 1000))"
        params["cv"] = "4747474"
        params["ct"] = "24"
        params["format"] = "json"
        params["inCharset"] = "utf-8"
        params["outCharset"] = "utf-8"
        params["notice"] = "0"
        params["platform"] = "yqq.json"
        params["needNewCode"] = "0"
        params["uin"] = uinValue
        params["userid"] = uinValue
        params["loginUin"] = uinValue
        params["hostUin"] = "0"
        params["g_tk_new_20200303"] = "0"
        params["g_tk"] = "0"
        params["cid"] = "205360838"
        params["reqfrom"] = "1"
        params["reqtype"] = "0"
        let path = "/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?" + Self.queryString(params)
        let route = MusicRoute(name: "mine-profile", base: "https://c.y.qq.com",
                               path: "/rsc/fcgi-bin/fcg_get_profile_homepage.fcg", priority: 30)
        let h: [String: String] = ["User-Agent": MusicDirectUA.chrome,
                                   "Referer": "https://y.qq.com/portal/profile.html?uin=\(uinValue)",
                                   "Cookie": cookie].filter { !$0.value.isEmpty }
        let client = MusicDirectClient(source: .qq, capability: .recommend)
        let (data, _) = try await client.raw(route: route, build: { r in
            MusicDirectClient.request(route: r, pathWithQuery: path, headers: h)
        })
        let json = try MusicDirectParse.object(data)
        let code = MusicDirectParse.int(json["code"])
        if code != 0 {
            let raw = MusicDirectParse.string(json["msg"]).isEmpty ? MusicDirectParse.string(json["message"]) : MusicDirectParse.string(json["msg"])
            if code == 1000 {
                throw MusicDirectError.business("QQ音乐登录态已失效或未授权（1000），请重新登录 QQ音乐")
            }
            throw MusicDirectError.business(raw.isEmpty ? "QQ音乐我的主页失败（code \(code)）" : raw)
        }
        let payload = json["data"] as? [String: Any] ?? [:]
        if payload.isEmpty { throw MusicDirectError.business("QQ音乐没有返回账号资料，请重新登录 QQ音乐后再试") }
        return payload
    }

    private static func qqFirstString(_ dict: [String: Any], _ keys: [String]) -> String {
        for key in keys {
            let v = MusicDirectParse.string(dict[key])
            if !v.isEmpty { return v }
        }
        return ""
    }

    private static func qqFirstPositive(_ dict: [String: Any], _ keys: [String]) -> Int? {
        for key in keys {
            let v = MusicDirectParse.int(dict[key])
            if v > 0 { return v }
        }
        return nil
    }

    private static func qqMineCover(_ row: [String: Any]) -> URL? {
        let raw = qqFirstString(row, ["pic", "logo", "diss_cover", "cover", "imgurl", "diss_pic"])
        guard !raw.isEmpty else { return nil }
        let fixed = MusicDirectParse.https(raw)
        if fixed.hasPrefix("//") { return URL(string: "https:" + fixed) }
        return URL(string: fixed)
    }

    private static func qqMineCount(_ row: [String: Any]) -> Int {
        for key in ["num0", "songnum", "song_cnt", "songcount", "count", "total", "song_num"] {
            let v = MusicDirectParse.int(row[key])
            if v > 0 { return v }
        }
        return 0
    }

    /// 资料卡：主页 `data.creator`（兼容 `data.myinfo`）；拿不到的字段留空
    func mineProfile() async throws -> MusicMineProfile {
        let payload = try await mineProfilePayload()
        let creator = (payload["creator"] as? [String: Any]) ?? (payload["myinfo"] as? [String: Any]) ?? [:]
        var out = MusicMineProfile()
        out.nickname = Self.qqFirstString(creator, ["nick", "nickname", "name"])
        if out.nickname.isEmpty { out.nickname = Self.qqFirstString(payload, ["nickname", "nick"]) }
        for key in ["headpic", "avatar", "logo", "head"] {
            let v = MusicDirectParse.string(creator[key])
            if !v.isEmpty { out.avatar = v; break }
        }
        out.uid = uin()
        out.following = Self.qqFirstPositive(creator, ["follow_num", "follows", "follow_count", "follow"])
        out.followers = Self.qqFirstPositive(creator, ["fans_num", "fans", "fans_count", "fans_total"])
        out.listenCount = Self.qqFirstPositive(creator, ["listen_num", "listen_count", "listen_song_count", "listen_total"])
        if let v = creator["vip"] as? Bool { out.vip = v }
        return out
    }

    /// 我的歌单：`data.mymusic[]`（我喜欢的音乐）+ `data.mydiss.list[]`（我创建的歌单）。
    /// 两个列表一个都拿不到 → 抛真实错误（不显示成「没有歌单」）。
    func minePlaylists() async throws -> [MinePlaylist] {
        let payload = try await mineProfilePayload()
        var out: [MinePlaylist] = []
        var seen = Set<String>()
        let likedRows = payload["mymusic"] as? [[String: Any]] ?? []
        for row in likedRows {
            var rawID = MusicDirectParse.string(row["id"])
            if rawID.isEmpty { rawID = MusicDirectParse.string(row["dissid"]) }
            let recordID = rawID.isEmpty ? uin() : rawID
            guard !recordID.isEmpty, !seen.contains(recordID) else { continue }
            var name = Self.qqFirstString(row, ["title", "name", "diss_name", "dissname"])
            if name.isEmpty { name = "我喜欢的音乐" }
            let liked = name.contains("喜欢") || MusicDirectParse.int(row["type"]) == 1
            // mymusic 里非「喜欢」的条目也可能出现（订阅等）→ 当作收藏 / 其它歌单展示，不冒充我创建的
            seen.insert(recordID)
            out.append(MinePlaylist(id: recordID, name: name, cover: Self.qqMineCover(row),
                                    count: Self.qqMineCount(row), isLiked: liked, isCreated: liked))
        }
        let mydiss = payload["mydiss"] as? [String: Any] ?? [:]
        var createdRows = mydiss["list"] as? [[String: Any]] ?? []
        if createdRows.isEmpty { createdRows = payload["createdDissList"] as? [[String: Any]] ?? [] }
        if createdRows.isEmpty { createdRows = payload["mydiss"] as? [[String: Any]] ?? [] }
        for row in createdRows {
            var rawID = MusicDirectParse.string(row["dissid"])
            if rawID.isEmpty { rawID = MusicDirectParse.string(row["id"]) }
            guard !rawID.isEmpty, !seen.contains(rawID) else { continue }
            let name = Self.qqFirstString(row, ["dissname", "diss_name", "title", "name"])
            guard !name.isEmpty else { continue }
            seen.insert(rawID)
            let liked = name.contains("喜欢")
            out.append(MinePlaylist(id: rawID, name: name, cover: Self.qqMineCover(row),
                                    count: Self.qqMineCount(row), isLiked: liked, isCreated: true))
        }
        if out.isEmpty {
            throw MusicDirectError.business("QQ音乐没有返回我的歌单，可能需要在 QQ音乐 重新登录后再试")
        }
        return out
    }

    /// 我的歌单曲目：复用 fcg_ucc_getcdinfo_byids_cp（已带 Cookie）
    func minePlaylistTracks(id: String) async throws -> [MusicTrack] {
        let key = id.hasPrefix("qq|") ? String(id.dropFirst(3)) : id
        return try await playlistTracks(id: key)
    }

    // MARK: 歌词（musicu GetLyric 主 + fcg_query_lyric_new 备选）

    func lyric(id: String) async throws -> String {
        let cookie = cookieHeader()
        let client = MusicDirectClient(source: .qq, capability: .lyric)
        return try await client.run(build: { route in
            if route.path.contains("musicu") {
                let payload: [String: Any] = [
                    "req_0": ["module": "QQMusic.MusicInfoServer", "method": "GetLyric",
                              "param": ["songmid": id, "isFormat": 1]],
                    "comm": ["ct": 24, "cv": 0, "uin": self.uin()]
                ]
                guard let data = try? JSONSerialization.data(withJSONObject: payload),
                      let text = String(data: data, encoding: .utf8),
                      let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
                let path = "/cgi-bin/musicu.fcg?format=json&data=\(encoded)"
                return MusicDirectClient.request(route: route, pathWithQuery: path,
                                                 headers: ["User-Agent": MusicDirectUA.chrome,
                                                           "Referer": "https://y.qq.com/portal/player.html",
                                                           "Cookie": cookie].filter { !$0.value.isEmpty })
            }
            var params = self.commonParams()
            params["songmid"] = id
            params["format"] = "json"
            params["nobase64"] = "1"
            let path = route.path + "?" + Self.queryString(params)
            return MusicDirectClient.request(route: route, pathWithQuery: path,
                                             headers: self.baseHeaders(cookie: cookie))
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            if let req0 = json["req_0"] as? [String: Any] {
                let code = MusicDirectParse.int(req0["code"])
                let payload = req0["data"] as? [String: Any] ?? [:]
                if code != 0 && payload["lyric"] == nil {
                    throw MusicDirectError.business(MusicDirectParse.string(req0["tip"]).isEmpty ? "QQ音乐歌词获取失败" : MusicDirectParse.string(req0["tip"]))
                }
                let lyric = MusicDirectParse.string(payload["lyric"])
                if !lyric.isEmpty { return Self.decodeMaybeBase64(lyric) }
                let msg = MusicDirectParse.string(req0["tip"])
                throw MusicDirectError.business(msg.isEmpty ? "QQ音乐没有返回歌词" : msg)
            }
            let retcode = MusicDirectParse.int(json["retcode"])
            if retcode < 0 {
                throw MusicDirectError.business(MusicDirectParse.string(json["msg"]).isEmpty ? "QQ音乐歌词接口需要登录参数" : MusicDirectParse.string(json["msg"]))
            }
            return Self.decodeMaybeBase64(MusicDirectParse.string(json["lyric"]))
        })
    }

    private static func decodeMaybeBase64(_ text: String) -> String {
        guard !text.hasPrefix("["), let data = Data(base64Encoded: text), let decoded = String(data: data, encoding: .utf8), !decoded.isEmpty else {
            return text
        }
        return decoded
    }

    // MARK: 播放地址（musicu vkey.GetVkeyServer / CgiGetVkey）

    /// 取播放地址时用的完整 Cookie：原始保存串 + 规范化的 qqmusic_key（旧 Cookie 只有 qm_keyst 时补全）
    private func authCookieForPlayback() -> String {
        let raw = MusicCredentialStore.currentCredential(for: .qq)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return cookieHeader() }
        // 以原始 Cookie 为底（保留 qm_keyst / psrf_* 等上游 vkey 也要的字段），再用规范化后的
        // uin / qqmusic_key / p_skey / skey 覆盖同名项，避免同一个键出现两次。
        var merged = MusicDirectParse.parseCookie(raw)
        let fields = authFields()
        for key in ["uin", "qqmusic_key", "p_skey", "skey"] {
            if let v = fields[key], !v.isEmpty { merged[key] = v }
        }
        merged["qqmusic_key"] = fields["qqmusic_key"] ?? ""
        if merged["qqmusic_key"]?.isEmpty != false { merged.removeValue(forKey: "qqmusic_key") }
        if merged.isEmpty { return cookieHeader() }
        return merged.keys.sorted().map { "\($0)=\(merged[$0] ?? "")" }.joined(separator: "; ")
    }

    func songURL(id: String, quality: String?) async throws -> URL {
        let fields = authFields()
        let uinValue = uin()
        let key = authst()
        if key.isEmpty {
            throw MusicDirectError.business("QQ音乐播放需要登录 Cookie（uin / qqmusic_key / p_skey），请在账号页粘贴 Cookie 后重试")
        }
        let qualityKey = quality ?? "128"
        let prefix: String
        let suffix: String
        switch qualityKey.lowercased() {
        case "m4a", "c400": prefix = "C400"; suffix = ".m4a"
        case "320", "m800": prefix = "M800"; suffix = ".mp3"
        case "ape", "a000": prefix = "A000"; suffix = ".ape"
        case "flac", "f000": prefix = "F000"; suffix = ".flac"
        default: prefix = "M500"; suffix = ".mp3"
        }
        let filename = "\(prefix)\(id)\(id)\(suffix)"
        // guid = (round(2147483647*random) * UTC毫秒) % 1e10
        let randomPart = UInt64(2147483647.0 * Double.random(in: 0..<1))
        let millis = UInt64(Date().timeIntervalSince1970 * 1000)
        let guid = (randomPart &* millis) % 10_000_000_000
        let payload: [String: Any] = [
            "req_0": [
                "module": "vkey.GetVkeyServer", "method": "CgiGetVkey",
                "param": [
                    "filename": [filename], "guid": String(guid), "songmid": [id],
                    "songtype": [0], "uin": uinValue, "loginflag": 1,
                    "platform": "20", "authst": key
                ]
            ],
            "loginUin": uinValue,
            "comm": ["uin": uinValue, "format": "json", "ct": 24, "cv": 0]
        ]
        // 2026-12-29：vkey 请求必须带完整登录 Cookie（之前这里只带 uin/qqmusic_key/p_skey/skey，
        // 漏了 qm_keyst / psrf_qq… 等实测上游也会校验的字段；参考仓库是整串转发）。原样把用户保存的 cookie 带上，
        // 同时保留规范化后的 qqmusic_key（旧版 Cookie 只有 qm_keyst 时补上）。
        let cookie = authCookieForPlayback()
        let client = MusicDirectClient(source: .qq, capability: .url)
        return try await client.run(build: { route in
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let text = String(data: data, encoding: .utf8),
                  let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
            let path = route.path + "?format=json&data=\(encoded)"
            return MusicDirectClient.request(route: route, pathWithQuery: path,
                                             headers: ["User-Agent": MusicDirectUA.chrome,
                                                       "Referer": "https://y.qq.com/portal/player.html",
                                                       "Cookie": cookie].filter { !$0.value.isEmpty })
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            let req0 = json["req_0"] as? [String: Any] ?? [:]
            let code = MusicDirectParse.int(req0["code"])
            let payload = req0["data"] as? [String: Any] ?? [:]
            if code < 0 || payload.isEmpty {
                let msg = MusicDirectParse.string(req0["tip"]).isEmpty ? MusicDirectParse.string(json["msg"]) : MusicDirectParse.string(req0["tip"])
                throw MusicDirectError.business(msg.isEmpty ? "QQ音乐播放地址获取失败，Cookie 可能已失效" : msg)
            }
            let sips = payload["sip"] as? [String] ?? []
            // 2026-12-29 修复「QQ 音乐获取不到音频」：上游 sip 实测返回的是
            // http://aqqmusic.tc.qq.com/ 这类明文本域名，而 App 的 ATS 只放行了少数例外域
            // （NSAllowsArbitraryLoads=false）→ AVPlayer 直接拒播，界面就像「拿不到音频」。
            // 优先挑 https 的 sip；只有 http 时把 *.qq.com 升级成 https（qq 的音频 CDN 同样监听 443），
            // 拼出来的 purl / vkey 地址也统一走 https。
            func secureSip(_ raw: String) -> String {
                var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !s.isEmpty else { return "" }
                if s.hasPrefix("http://") {
                    let host = String(s.dropFirst("http://".count)).split(separator: "/").first.map(String.init) ?? ""
                    if host.lowercased().hasSuffix(".qq.com") || host.lowercased() == "qq.com" {
                        s = "https://" + s.dropFirst("http://".count)
                    }
                } else if !s.hasPrefix("https://") {
                    s = "https://" + s
                }
                return s
            }
            var domain = sips.first { secureSip($0).hasPrefix("https://") && !$0.contains("ws.stream") } ?? ""
            if domain.isEmpty { domain = sips.first { secureSip($0).hasPrefix("https://") } ?? "" }
            if domain.isEmpty { domain = sips.first ?? "" }
            domain = secureSip(domain)
            if domain.isEmpty { domain = "https://ws.stream.qqmusic.qq.com/" }
            let infos = payload["midurlinfo"] as? [[String: Any]] ?? []
            let info = infos.first ?? [:]
            let purl = MusicDirectParse.string(info["purl"])
            if !purl.isEmpty {
                var full = purl.hasPrefix("http") ? purl : domain.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + purl
                if full.hasPrefix("http://") { full = "https://" + full.dropFirst("http://".count) }
                guard let url = URL(string: full) else { throw MusicDirectError.business("QQ音乐返回的播放地址无效") }
                return url
            }
            let vkey = MusicDirectParse.string(info["vkey"])
            if !vkey.isEmpty {
                let base = domain.hasSuffix("/") ? domain : domain + "/"
                let full = "\(base)\(filename)?vkey=\(vkey)&guid=\(guid)&fromtag=66"
                if let url = URL(string: full) { return url }
            }
            // purl 空：需要有效登录态 / 绿钻
            throw MusicDirectError.business("QQ音乐没有返回播放地址：需要有效的登录 Cookie（或该歌曲需要绿钻）")
        })
    }

    // MARK: 登录态 / 扫码 / Cookie

    func loginState() async throws -> MusicLoginState {
        guard let stored = MusicCredentialStore.currentCredential(for: .qq), !stored.isEmpty else { return .loggedOut }
        let f = MusicDirectParse.parseCookie(stored)
        let rawUin = f["uin"] ?? f["p_uin"] ?? ""
        let uid = String(rawUin.filter { $0.isNumber })
        let hasKey = !((f["qqmusic_key"] ?? f["qm_keyst"] ?? "").isEmpty)
        return MusicLoginState(loggedIn: !uid.isEmpty && hasKey,
                               nickname: "", avatar: "", uid: uid, vip: nil)
    }

    func loginQRStart() async throws -> MusicQR {
        let client = MusicDirectClient(source: .qq, capability: .login)
        let route = MusicRouteStore.routes(for: .qq, capability: .login).first { $0.name == "qr" }
            ?? MusicRoute(name: "qr", base: "https://ssl.ptlogin2.qq.com", path: "/ptqrshow")
        let u1 = MusicDirectParse.queryEncode("https://graph.qq.com/oauth2.0/login_jump")
        let path = "/ptqrshow?appid=716027609&e=2&l=M&s=3&d=72&v=4&daid=383&pt_3rd_aid=100497308&u1=\(u1)&t=\(String(format: "%.6f", Date().timeIntervalSince1970))"
        let (data, http) = try await client.raw(route: route, build: { r in
            MusicDirectClient.request(route: r, pathWithQuery: path, headers: ["User-Agent": MusicDirectUA.chrome])
        })
        // qrsig 在 Set-Cookie 里（实测 128 字符）；先解析响应头，再兜底 HTTPCookieStorage
        let qrsig = MusicDirectParse.setCookieValue(
            named: "qrsig", from: http, url: URL(string: "https://ssl.ptlogin2.qq.com/"))
        let imageData = data
        guard !imageData.isEmpty, imageData.count > 100 else {
            throw MusicDirectError.business("QQ音乐二维码返回异常")
        }
        guard !qrsig.isEmpty else {
            throw MusicDirectError.business("QQ音乐扫码没拿到 qrsig，请改用粘贴 Cookie 登录")
        }
        UserDefaults.standard.set(qrsig, forKey: Self.qrCookieKey)
        let dataURL = "data:image/png;base64," + imageData.base64EncodedString()
        return MusicQR(qrDataURL: dataURL, pollToken: qrsig, expiresIn: 120)
    }

    func loginQRPoll(_ token: String) async throws -> MusicLoginState {
        let client = MusicDirectClient(source: .qq, capability: .login)
        let route = MusicRouteStore.routes(for: .qq, capability: .login).first { $0.name == "qr-poll" }
            ?? MusicRoute(name: "qr-poll", base: "https://ssl.ptlogin2.qq.com", path: "/ptqrlogin")
        // ⚠️ ptqrtoken 用初值 0 的 hash33（不是 g_tk 那份 5381）——实测错用 5381 会让 ptqrlogin 返回 403
        let ptqrtoken = MusicDirectCrypto.hash33Token(token)
        let u1 = MusicDirectParse.queryEncode("https://graph.qq.com/oauth2.0/login_jump")
        let path = "/ptqrlogin?u1=\(u1)&ptqrtoken=\(ptqrtoken)&ptredirect=1&h=1&t=1&g=1&from_ui=1&ptlang=2052&action=0-0-\(Int(Date().timeIntervalSince1970 * 1000))&js_type=1&login_sig=&pt_uistyle=40&aid=716027609&daid=383&pt_3rd_aid=100497308&"
        let (data, _) = try await client.raw(route: route, build: { r in
            MusicDirectClient.request(route: r, pathWithQuery: path,
                                      headers: ["User-Agent": MusicDirectUA.chrome, "Cookie": "qrsig=\(token)",
                                                "Referer": "https://xui.ptlogin2.qq.com/"])
        })
        let text = String(data: data, encoding: .utf8) ?? ""
        // ptuiCB 状态码实测口径：65=二维码已失效，66=未失效（等待扫码），67=已扫描待确认，0=登录成功
        if text.contains("ptuiCB('65'") {
            throw MusicDirectError.business("二维码已失效，点「刷新二维码」重试")
        }
        if text.contains("ptuiCB('66'") {
            return .loggedOut
        }
        if text.contains("ptuiCB('67'") {
            return MusicLoginState(loggedIn: false, nickname: "已扫码，等待确认…", avatar: "", uid: "", vip: nil)
        }
        if text.contains("ptuiCB('0'") {
            // ptuiCB('0','0','<check_sig URL>','0','登录成功！','<昵称>') → 走完整换票链拿 QQ 音乐 Cookie
            let redirect = Self.ptuiArg(text, index: 2)
            let base: [String: String] = token.isEmpty ? [:] : ["qrsig": token]
            let res = try await completeQQLogin(checkSigURL: redirect, qrSig: token, fallbackCookies: base)
            var state = MusicLoginState(loggedIn: true,
                                        nickname: res.nick.isEmpty ? "QQ音乐用户" : res.nick,
                                        avatar: res.avatar,
                                        uid: res.uid.isEmpty ? "qq" : res.uid,
                                        vip: nil)
            state.credential = res.cookie
            return state
        }
        return .loggedOut
    }

    /// ptuiCB('code','0','url','0','msg','nick') → 第 index 个单引号参数
    /// （原来 `redirectURL` 取的是第一个引号段 = 状态码 "0"，永远不是跳转地址）。
    private static func ptuiArg(_ text: String, index: Int) -> String {
        let parts = text.components(separatedBy: "'")
        let pos = index * 2 + 1
        return parts.count > pos ? parts[pos] : ""
    }

    /// QQ 扫码确认之后的换票链（对齐 qq-music-api checkQQLoginQr.ts）：
    ///   check_sig（拿 p_skey / skey / uin）→ graph.qq.com/oauth2.0/authorize（拿 code）
    ///   → musicu QQConnectLogin.LoginServer/QQLogin（拿 musickey 当 qqmusic_key）。
    /// 三跳都必须**禁止跟随重定向**，逐跳收 Set-Cookie 并在下一跳整包带回。
    private func completeQQLogin(checkSigURL: String, qrSig: String,
                                 fallbackCookies: [String: String])
        async throws -> (cookie: String, uid: String, nick: String, avatar: String) {
        var jar = fallbackCookies
        if !qrSig.isEmpty { jar["qrsig"] = qrSig }
        func absorb(_ http: HTTPURLResponse?) {
            for (k, v) in MusicDirectParse.setCookies(from: http) where !v.isEmpty { jar[k] = v }
        }
        func cookie() -> String {
            jar.keys.sorted().map { "\($0)=\(jar[$0] ?? "")" }.joined(separator: "; ")
        }
        // ① check_sig（host 是 ptlogin2.qq.com，不是 ssl.ptlogin2.qq.com）
        guard !checkSigURL.isEmpty, URL(string: checkSigURL) != nil else {
            throw MusicDirectError.business("QQ 扫码确认了但没拿到跳转地址，请点「刷新二维码」重试")
        }
        let (d1, h1) = try await rawNoRedirect(checkSigURL, headers: [
            "User-Agent": MusicDirectUA.chrome, "Cookie": cookie(),
            "Referer": "https://xui.ptlogin2.qq.com/"
        ])
        absorb(h1)
        let pskey = jar["p_skey"] ?? ""
        guard !pskey.isEmpty else {
            let preview = String(data: d1, encoding: .utf8)?.prefix(100) ?? ""
            throw MusicDirectError.business("QQ 扫码确认了但没换到登录票据（p_skey）"
                                            + (preview.isEmpty ? "" : "：\(preview)"))
        }
        // ② graph.qq.com/oauth2.0/authorize → 3xx Location 里带 code
        let gtk = String(MusicDirectCrypto.hash33(pskey))   // g_tk 用初值 5381 的 hash33
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone.current
        df.dateFormat = "EEE MMM d HH:mm:ss yyyy"          // 对齐 ctime() 形态
        let authTime = df.string(from: Date())
        let redirectURI = "https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/"
        let form: [(String, String)] = [
            ("response_type", "code"), ("client_id", "100497308"),
            ("redirect_uri", redirectURI), ("scope", "get_user_info,get_app_friends"),
            ("state", "state"), ("switch", ""), ("from_ptlogin", "1"), ("src", "1"),
            ("update_auth", "1"), ("openapi", "1010_1030"), ("g_tk", gtk),
            ("auth_time", authTime), ("ui", UUID().uuidString)
        ]
        let formBody = form.map {
            "\(MusicDirectParse.queryEncode($0.0))=\(MusicDirectParse.queryEncode($0.1))"
        }.joined(separator: "&")
        let (_, h2) = try await rawNoRedirect("https://graph.qq.com/oauth2.0/authorize", method: "POST",
            headers: [
                "User-Agent": MusicDirectUA.chrome, "Cookie": cookie(),
                "Content-Type": "application/x-www-form-urlencoded",
                "Referer": "https://graph.qq.com/oauth2.0/show?which=Login&display=pc&client_id=100497308"
            ],
            body: Data(formBody.utf8))
        absorb(h2)
        let loc = h2?.value(forHTTPHeaderField: "Location") ?? ""
        var code = ""
        if let range = loc.range(of: "code=") {
            let tail = String(loc[range.upperBound...])
            let raw = tail.components(separatedBy: "&").first ?? tail
            code = raw.removingPercentEncoding ?? raw
        }
        guard !code.isEmpty else {
            throw MusicDirectError.business("QQ 授权没有返回 code，请重试或改用粘贴 Cookie 登录")
        }
        // ③ musicu QQLogin：换 QQ 音乐播放密钥（musickey → qqmusic_key）
        let bodyObj: [String: Any] = [
            "comm": ["g_tk": Int(gtk) ?? 0, "platform": "yqq", "ct": 24, "cv": 0],
            "req": ["module": "QQConnectLogin.LoginServer", "method": "QQLogin",
                    "param": ["code": code]]
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: bodyObj, options: [])
        let (d3, h3) = try await rawNoRedirect("https://u.y.qq.com/cgi-bin/musicu.fcg", method: "POST",
            headers: [
                "User-Agent": MusicDirectUA.chrome, "Cookie": cookie(),
                // 参考实现用 x-www-form-urlencoded 头传 JSON 串
                "Content-Type": "application/x-www-form-urlencoded",
                "Referer": "https://y.qq.com/"
            ],
            body: bodyData)
        absorb(h3)
        let json = try MusicDirectParse.object(d3)
        let reqObj = json["req"] as? [String: Any] ?? [:]
        let reqCode = MusicDirectParse.int(reqObj["code"])
        let dataObj = reqObj["data"] as? [String: Any] ?? [:]
        let musicKey = MusicDirectParse.string(dataObj["musickey"])
        guard reqCode == 0, !musicKey.isEmpty else {
            throw MusicDirectError.business("QQ 音乐换取播放密钥失败（\(reqCode)），请重试或改用粘贴 Cookie 登录")
        }
        // 归一化：uin 去非数字（o0123456789 → 123456789）；qqmusic_key 统一用 musickey；
        // 播放/搜索只认 uin / qqmusic_key / p_skey / skey 这几个字段（见 cookieHeader()）。
        let digits = (jar["uin"] ?? jar["p_uin"] ?? "").filter { $0.isNumber }
        let musicID = MusicDirectParse.string(dataObj["str_musicid"])
        let finalUID = !musicID.isEmpty ? musicID : digits
        if !digits.isEmpty { jar["uin"] = digits }
        jar["qqmusic_key"] = musicKey
        jar["qm_keyst"] = musicKey
        let nick = MusicDirectParse.string(dataObj["nick"])
        let logo = MusicDirectParse.string(dataObj["logo"])
        let avatar = !logo.isEmpty ? logo
            : (digits.isEmpty ? "" : "https://q.qlogo.cn/g?b=qq&nk=\(digits)&s=100")
        return (cookie(), finalUID, nick, avatar)
    }

    /// 不跟随重定向的请求（QQ 换票链每一跳都要读 3xx 的 Location 和 Set-Cookie）
    private func rawNoRedirect(_ url: String, method: String = "GET",
                               headers: [String: String] = [:],
                               body: Data? = nil) async throws -> (Data, HTTPURLResponse?) {
        guard let u = URL(string: url) else { throw MusicDirectError.business("QQ 登录地址无效") }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 25
        let session = URLSession(configuration: cfg, delegate: AESNoRedirectDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: u)
        req.httpMethod = method
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body {
            req.httpBody = body
            if req.value(forHTTPHeaderField: "Content-Type") == nil {
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            }
        }
        let (data, resp) = try await session.data(for: req)
        return (data, resp as? HTTPURLResponse)
    }

    /// 手动贴 Cookie：解析 uin/qqmusic_key/p_skey，用 client_search_cp 带 cookie 校验 loginUin 生效
    func submitCookie(_ cookie: String) async throws -> MusicLoginState {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MusicDirectError.business("Cookie 不能为空") }
        let f = MusicDirectParse.parseCookie(trimmed)
        let uid = String((f["uin"] ?? f["p_uin"] ?? "").filter { $0.isNumber })
        let key = f["qqmusic_key"] ?? f["qm_keyst"] ?? ""
        guard !uid.isEmpty, !key.isEmpty else {
            throw MusicDirectError.business("QQ音乐 Cookie 需要包含 uin 和 qqmusic_key，请从登录后的请求里完整复制")
        }
        // 校验：带 cookie 调一次搜索，能正常返回即认为登录态可用（loginUin 生效）
        let client = MusicDirectClient(source: .qq, capability: .search)
        var params = commonParams()
        params["ct"] = "24"
        params["qqmusic_ver"] = "1298"
        params["remoteplace"] = "txt.yqq.song"
        params["t"] = "0"
        params["aggr"] = "1"
        params["cr"] = "1"
        params["lossless"] = "0"
        params["flag_qc"] = "0"
        params["format"] = "json"
        params["catZhida"] = "1"
        params["w"] = "周杰伦"
        params["n"] = "1"
        params["p"] = "1"
        let cookieHeader = "uin=\(uid); qqmusic_key=\(key)" + (f["p_skey"].map { "; p_skey=\($0)" } ?? "")
        _ = try await client.run(build: { route in
            guard route.path.contains("client_search_cp") else { return nil }
            let path = route.path + "?" + Self.queryString(params)
            return MusicDirectClient.request(route: route, pathWithQuery: path,
                                             headers: ["User-Agent": MusicDirectUA.chrome, "Referer": Self.referer, "Cookie": cookieHeader])
        }, parse: { data, _ in
            let json = try MusicDirectParse.object(data)
            let code = MusicDirectParse.int(json["code"])
            if code != 0 {
                throw MusicDirectError.business(MusicDirectParse.string(json["msg"]).isEmpty ? "QQ音乐 Cookie 校验失败" : MusicDirectParse.string(json["msg"]))
            }
            return true
        })
        return MusicLoginState(loggedIn: true, nickname: "", avatar: "https://q.qlogo.cn/g?b=qq&nk=\(uid)&s=100", uid: uid, vip: nil)
    }
}


/// 多音源搜索结果：按音源分组（保持 `MusicSource.allCases` 的固定顺序）。
struct MusicSearchGroup: Identifiable, Equatable {
    let source: MusicSource
    let songs: [NeteaseSong]
    var id: String { source.rawValue }
}

/// 多音源搜索里失败的那一路（只影响它自己，不影响其它音源的结果）。
struct MusicSearchFailure: Identifiable, Equatable {
    let source: MusicSource
    let message: String
    var id: String { source.rawValue }
}

/// 一首歌在某一音源下的一条结果（同一个 `MusicSongCluster` 里每个音源各一条）。
struct MusicSongVersion: Identifiable, Equatable {
    let source: MusicSource
    let song: NeteaseSong
    var id: String { "\(source.rawValue):\(song.id)" }
}

/// 跨音源合并后的「同一首歌」。
///
/// 2026-12-16 追加口径：多音源搜索里同一首歌若多个音源都有，结果要能明显看出
/// 「哪些音源有」，并让用户点选「用哪个音源播放 / 使用该结果」——不能静默取一个。
struct MusicSongCluster: Identifiable, Equatable {
    let id: String
    let name: String
    let artist: String
    let album: String
    let cover: URL?
    let durationText: String
    /// 按 `MusicSource.allCases` 顺序排列（不随各源返回先后抖动）
    var versions: [MusicSongVersion]

    var sources: [MusicSource] { versions.map { $0.source } }
    var isMultiSource: Bool { versions.count > 1 }
    var sourceNote: String {
        isMultiSource ? "\(versions.count) 个音源都有" : "\(sources.first?.title ?? "") 单源"
    }
}

/// 同一首歌的判定（归一化歌名 + 第一位歌手；**不靠 id**，各平台 id 空间完全独立）。
enum MusicSongMatcher {
    /// 小写、去空白 / 标点 / 括号里的后缀（Live、伴奏、Remix 等标注）
    static func normalize(_ raw: String) -> String {
        let lower = raw.lowercased()
        var out = ""
        var depth = 0
        for ch in lower {
            if ch == "(" || ch == "（" || ch == "[" || ch == "【" { depth += 1; continue }
            if ch == ")" || ch == "）" || ch == "]" || ch == "】" { depth = max(0, depth - 1); continue }
            guard depth == 0 else { continue }
            if ch.isLetter || ch.isNumber { out.append(ch) }
        }
        return out
    }

    static func key(_ song: NeteaseSong) -> String {
        let name = normalize(song.name)
        let head = song.artist.components(separatedBy: CharacterSet(charactersIn: "/,，、&;；")).first ?? song.artist
        return "\(name)|\(normalize(head))"
    }

    /// 把按音源分组的结果合成「同歌多源」的簇；簇顺序 = 各音源结果首次出现的顺序。
    static func makeClusters(_ groups: [MusicSearchGroup]) -> [MusicSongCluster] {
        var order: [String] = []
        var byID: [String: MusicSongCluster] = [:]
        for group in groups {
            for song in group.songs {
                let normalized = key(song)
                // 归一化后是空串（纯符号歌名）就按原始 songId 单独成簇，不跟别的歌合并
                let id = normalized.isEmpty ? "raw-\(group.source.rawValue)-\(song.id)" : normalized
                var cluster = byID[id]
                if cluster == nil {
                    cluster = MusicSongCluster(id: id,
                                               name: song.name,
                                               artist: song.artist,
                                               album: song.album,
                                               cover: song.cover,
                                               durationText: song.durationText,
                                               versions: [])
                    order.append(id)
                }
                // 同一音源同一首只留一条（现场版 / 重名版本归一到同一个 key 时）
                if let current = cluster,
                   !current.versions.contains(where: { $0.source == group.source }) {
                    var updated = current
                    updated.versions.append(MusicSongVersion(source: group.source, song: song))
                    byID[id] = updated
                }
            }
        }
        return order.compactMap { id in
            guard var cluster = byID[id] else { return nil }
            cluster.versions.sort { a, b in
                let ai = MusicSource.allCases.firstIndex(of: a.source) ?? 0
                let bi = MusicSource.allCases.firstIndex(of: b.source) ?? 0
                return ai < bi
            }
            return cluster
        }
    }
}

/// 多音源并发搜索的聚合结果。
struct MusicSearchOutcome: Equatable {
    var groups: [MusicSearchGroup] = []
    var failures: [MusicSearchFailure] = []
    /// 合并同歌后的结果（多源命中会成一个簇，供用户点选音源）
    var clusters: [MusicSongCluster] = []
    var hits: [NeteaseSong] { groups.flatMap { $0.songs } }
}

/// 音源路由：所有「按音源取数据」的地方都走这里，UI 不直接碰各家的 API。
enum MusicSourceRouter {
    /// 全部 provider：四家**全部 iOS 端本地直连上游**，不经过我们后端网关。
    static let providers: [MusicSourceProvider] = [
        NeteaseMusicProvider(),
        QQMusicProvider(),
        KugouMusicProvider(),
        QishuiMusicProvider()
    ]

    static func provider(for source: MusicSource) -> MusicSourceProvider {
        if let hit = providers.first(where: { $0.source == source }) { return hit }
        return NeteaseMusicProvider()
    }

    // MARK: 登录（异步：上游读态 / 扫码 / 手动 cookie）

    /// 异步读上游登录态（与 `MusicSourceCenter.loginState(for:)` 的同步缓存口径区分开）
    static func remoteLoginState(for source: MusicSource) async throws -> MusicLoginState {
        try await provider(for: source).loginState()
    }

    static func loginQRStart(for source: MusicSource) async throws -> MusicQR {
        try await provider(for: source).loginQRStart()
    }

    static func loginQRPoll(for source: MusicSource, token: String) async throws -> MusicLoginState {
        try await provider(for: source).loginQRPoll(token)
    }

    static func submitCookie(for source: MusicSource, cookie: String) async throws -> MusicLoginState {
        try await provider(for: source).submitCookie(cookie)
    }

    /// 单音源搜索：统一打上来源标记（provider 漏设也不会串源），再转成界面用的 `NeteaseSong`。
    /// 源内字符串 id 放在 `sourceID`，取播放地址 / 歌词都按它走。
    static func search(keyword: String, source: MusicSource, limit: Int = 30) async throws -> [NeteaseSong] {
        let tracks = try await provider(for: source).search(keyword: keyword, limit: limit)
        return tracks.map { track in
            var song = track.song
            song.source = source
            return song
        }
    }

    // MARK: 推荐（2026-12-17：汽水 / 酷狗 / QQ 各自上游的真推荐数据）

    /// 推荐歌曲：统一打上音源标记再转成播放链路用的 `NeteaseSong`（sourceID 保留源内 id）
    static func recommendSongs(source: MusicSource, limit: Int = 12, cursor: String? = nil) async throws -> (songs: [NeteaseSong], nextCursor: String?) {
        let result = try await provider(for: source).recommendSongs(limit: limit, cursor: cursor)
        let songs = result.songs.map { track in
            var song = track.song
            song.source = source
            return song
        }
        return (songs, result.nextCursor)
    }

    static func recommendPlaylists(source: MusicSource, limit: Int = 12) async throws -> [NeteasePlaylist] {
        let rows = try await provider(for: source).recommendPlaylists(limit: limit)
        return rows.map { row in
            var list = row
            list.source = source
            if list.sourceID.isEmpty { list.sourceID = String(list.id) }
            return list
        }
    }

    static func hotCharts(source: MusicSource) async throws -> [NeteasePlaylist] {
        let rows = try await provider(for: source).hotCharts()
        return rows.map { row in
            var list = row
            list.source = source
            if list.sourceID.isEmpty { list.sourceID = String(list.id) }
            return list
        }
    }

    /// 歌单 / 榜单曲目：网易云走 `NeteaseAPI.playlistSongs`，其它音源按 `list.source` 走各自 provider。
    static func playlistTracks(_ list: NeteasePlaylist) async throws -> [NeteaseSong] {
        if list.source == .netease {
            return try await NeteaseAPI.playlistSongs(id: list.id)
        }
        let key = list.sourceID.isEmpty ? String(list.id) : list.sourceID
        let tracks = try await provider(for: list.source).playlistTracks(id: key)
        return tracks.map { track in
            var song = track.song
            song.source = list.source
            return song
        }
    }

    // MARK: 「我的」（2026-12-17：酷狗 / QQ / 汽水「我的」页走这里，各打各的上游）

    /// 当前账号的资料卡（拿不到的字段留空，不报错由界面回落本机账号信息）
    static func mineProfile(source: MusicSource) async throws -> MusicMineProfile {
        try await provider(for: source).mineProfile()
    }

    /// 我的歌单（我喜欢的 / 我创建 / 我收藏）；不支持的音源抛 `MusicSourceError.unsupported`
    static func minePlaylists(source: MusicSource) async throws -> [MinePlaylist] {
        try await provider(for: source).minePlaylists()
    }

    /// 「我的」歌单曲目 → 播放链路用的 `NeteaseSong`（统一打上来源标记，sourceID 保留源内 id）
    static func minePlaylistTracks(source: MusicSource, id: String) async throws -> [NeteaseSong] {
        let tracks = try await provider(for: source).minePlaylistTracks(id: id)
        return tracks.map { track in
            var song = track.song
            song.source = source
            return song
        }
    }

    /// 多音源同时搜索：每个音源一个并发子任务（TaskGroup），**单源失败只记进 `failures`，
    /// 不影响其它音源的结果**。返回顺序固定按 `MusicSource.allCases`，不随子任务完成先后抖动。
    static func searchAll(keyword: String,
                          sources: [MusicSource] = MusicSource.allCases,
                          limitPerSource: Int = 20) async -> MusicSearchOutcome {
        let wanted = sources.isEmpty ? MusicSource.allCases : sources
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return MusicSearchOutcome() }

        // 每个子任务回 (音源, 结果行, 失败文案?)；失败文案非 nil 即这一路挂了
        let collected: [MusicSource: (rows: [NeteaseSong], error: String?)] = await withTaskGroup(
            of: (MusicSource, [NeteaseSong], String?).self
        ) { group in
            for source in wanted {
                group.addTask {
                    do {
                        let rows = try await MusicSourceRouter.search(keyword: key,
                                                                      source: source,
                                                                      limit: limitPerSource)
                        return (source, rows, nil)
                    } catch {
                        return (source, [], MusicSourceRouter.tip(for: error))
                    }
                }
            }
            var out: [MusicSource: (rows: [NeteaseSong], error: String?)] = [:]
            for await (source, rows, error) in group {
                out[source] = (rows, error)
            }
            return out
        }

        var outcome = MusicSearchOutcome()
        for source in MusicSource.allCases {
            guard let item = collected[source] else { continue }
            if let error = item.error {
                outcome.failures.append(MusicSearchFailure(source: source, message: error))
            } else if !item.rows.isEmpty {
                outcome.groups.append(MusicSearchGroup(source: source, songs: item.rows))
            }
        }
        for source in wanted where collected[source] == nil {
            outcome.failures.append(MusicSearchFailure(source: source,
                                                       message: "\(source.title)没有返回结果"))
        }
        // 同一首歌多源命中 → 合成一个簇，界面把「哪些音源有」全部显示出来让用户挑
        outcome.clusters = MusicSongMatcher.makeClusters(outcome.groups)
        return outcome
    }

    /// 播放地址：按歌曲来源路由。
    /// 网易云用 Int64 id 走客户端直连；直连音源用 `sourceID`（QQ songmid / 酷狗 hash / 汽水 track_id）。
    /// 上游业务失败会原样抛真实 msg，不借别的音源地址、不静默切源。
    static func songURL(for song: NeteaseSong) async throws -> URL {
        let id = song.sourceID.isEmpty ? String(song.id) : song.sourceID
        return try await provider(for: song.source).songURL(id: id, quality: nil)
    }

    /// 取歌词：按歌曲来源路由（QQ/酷狗/汽水 provider 返回上游 LRC）。
    static func lyric(for song: NeteaseSong) async throws -> String {
        let id = song.sourceID.isEmpty ? String(song.id) : song.sourceID
        return try await provider(for: song.source).lyric(id: id)
    }

    /// 错误 → 一句人话：上游业务码走 `APIClient.userFacingMessage`（真实 msg 优先）。
    static func tip(for error: Error) -> String {
        if let e = error as? APIError, let text = e.errorDescription { return text }
        if let e = error as? MusicSourceError, let text = e.errorDescription { return text }
        if let e = error as? NeteaseError, let text = e.errorDescription { return text }
        if let text = (error as? LocalizedError)?.errorDescription, !text.isEmpty { return text }
        return "搜索失败，稍后再试"
    }
}

/// 当前音源 / 多音源搜索开关 —— 全局一份（本机 `UserDefaults`），
/// 音乐页顶栏的「切换音源」、登录态胶囊和搜索栏都读它。
@MainActor
final class MusicSourceCenter: ObservableObject {
    static let shared = MusicSourceCenter()

    private static let currentKey = "aevisMusicSourceCurrent"
    private static let multiKey = "aevisMusicSearchMultiSource"

    /// 当前音源：音乐页默认展示 / 播放 / 登录态都按它来。
    @Published var current: MusicSource {
        didSet {
            guard current != oldValue else { return }
            UserDefaults.standard.set(current.rawValue, forKey: Self.currentKey)
        }
    }

    /// 搜索时是否「多音源同时搜索」（开 = 四个音源并发聚合）。
    @Published var searchAllSources: Bool {
        didSet {
            guard searchAllSources != oldValue else { return }
            UserDefaults.standard.set(searchAllSources, forKey: Self.multiKey)
        }
    }

    /// 直连音源最近一次 `/login/state` 的快照（异步拉取，UI 是同步读）
    @Published private(set) var remoteStates: [MusicSource: MusicLoginState] = [:]

    private init() {
        let d = UserDefaults.standard
        let raw = d.string(forKey: Self.currentKey) ?? ""
        current = MusicSource(rawValue: raw) ?? .netease
        searchAllSources = d.bool(forKey: Self.multiKey)
    }

    /// 某个音源当前的登录态（同步读缓存）。
    /// 优先读 `MusicAccountStore` 当前账号（每个音源可多个账号并存、任选一个当前）；
    /// 网易云再对一次真实 cookie；直连音源退回最近一次 `/login/state` 快照。
    func loginState(for source: MusicSource) -> MusicLoginState {
        if let active = MusicAccountStore.shared.activeAccount(for: source) {
            if source != .netease || NeteaseAPI.isLoggedIn {
                return MusicLoginState(loggedIn: true,
                                       nickname: active.nickname,
                                       avatar: active.avatar,
                                       uid: active.uid,
                                       vip: active.vip)
            }
        }
        if source == .netease {
            return MusicLoginState(loggedIn: NeteaseAPI.isLoggedIn,
                                   nickname: NeteaseAPI.profileNickname,
                                   avatar: NeteaseAPI.profileAvatar,
                                   uid: NeteaseAPI.profileUID)
        }
        return remoteStates[source] ?? .loggedOut
    }

    /// 异步刷新三家直连音源的登录态：从 Keychain + 本机账号读取，失败静默。
    /// 上游 token 失效会在具体请求里抛真实错误并清账号。
    func refreshRemoteLoginStates() async {
        for source in [MusicSource.qq, .kugou, .soda] {
            guard let state = try? await MusicSourceRouter.remoteLoginState(for: source) else { continue }
            remoteStates[source] = state
            MusicAccountStore.shared.applyRemoteState(state, for: source)
        }
    }

    /// 上游返回鉴权失效（401/403/4401 等）时调用：抹掉该音源当前账号的 Keychain 凭据、
    /// 移除账号记录，并返回一句给用户看的提示。
    @discardableResult
    func invalidateActiveAccount(for source: MusicSource) -> String {
        guard let account = MusicAccountStore.shared.activeAccount(for: source) else { return "" }
        let name = account.displayName
        MusicAccountStore.shared.invalidate(account)
        remoteStates[source] = .loggedOut
        return "\(source.title)账号 \(name) 登录已失效，请重新登录"
    }

    /// 搜索要打的音源：开了多音源 = 四个全打；否则只打当前音源
    var searchTargets: [MusicSource] {
        searchAllSources ? MusicSource.allCases : [current]
    }
}
