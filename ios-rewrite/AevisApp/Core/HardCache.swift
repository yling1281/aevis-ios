import Foundation
import UIKit

/// 统一磁盘硬缓存层（2.8，用户诉求：「所有东西都要硬缓存，不点开也要有」）。
///
/// 与旧的 `PlazaCacheStore` 只服务广场不同，这里是**全 App 唯一入口**：
/// - JSON：`HardCache.saveJSON / cachedJSON`，key → Documents/aevis-hardcache-vN/<hash>.json；
/// - 图片：`HardCache.image(url:scope:) / refreshImage(url:scope:)`，转给 `ImageCache`（ETag 条件请求）；
/// - 版本签名：`schemaVersion` 参与目录名与文件名，改结构时加一，旧缓存整批自动失效；
/// - 作用域 `scope`：`uid` / `persona.id` / `pack.id`，保证头像、用户态数据不串人；
/// - 过期清理：`cleanup(maxAge:)` 只删"很久没碰过"的文件，不碰新鲜的缓存。
///
/// 读永远同步、永远不抛；写失败只 NSLog。缓存是加速与离线兜底，**不是数据来源**，
/// 所以任何写入失败都不能让界面白屏。
///
/// ## 2026-12-01「空壳化」后的三条硬约束
///
/// 1. **缓存只做骨架**：门禁没放行就没界面，缓存不再承担「离线也能用」的职责，
///    只负责「放行之后的第一帧不要空着」。所以 **离线时一律禁写**（`saveJSON` 直接返回）——
///    离线期间产生的本地状态是脏数据，等服务端回来时会被它自己的真值覆盖，
///    而中间那段时间用户看到的是一份「既不是本地也不是服务端」的东西。
/// 2. **防篡改**：条目存 `{version, payload, sig, sigAt, ttl}`，读取时用内置 key 复算
///    HMAC-SHA256。不匹配 / TTL 过期 → **整条丢弃并删文件**，绝不"凑合显示"。
///    防的是「改文件改出一个免费会员」这类本地篡改（越狱设备 / 文件 App / 备份还原）。
/// 3. **`schemaVersion` +1 就是一次全量作废**：结构改了就加一，不需要迁移脚本。
enum HardCache {
    /// 缓存结构版本。字段语义变了就 +1：旧目录不再被读，也不需要迁移脚本。
    ///
    /// v3（2026-12-01）：`Envelope` 加 `sig` / `sigAt` / `ttl`，并把 `savedAt` 拆成
    /// 「写入时刻」与「签名时刻」。v2 的旧文件没有签名，一律按篡改处理 —— 直接淘汰。
    static let schemaVersion = 3

    /// 本地缓存完整性密钥（HMAC-SHA256）。
    ///
    /// **不是加密**：文件里仍是明文 JSON，肉眼能看；改一个字节之后 HMAC 对不上，整条丢弃。
    /// 攻击者反编译就能拿到它 —— 这是纯客户端校验的固有上限，不在这里浪费时间。
    /// 真要更强只能把校验搬到服务端，而缓存存在的意义恰恰就是「不联网也有骨架」。
    private static let integrityKey = "aevis.hardcache.v3.9f3a1c7d5b2e4680a5c7e1b4"

    /// 稳定 key。每一类接口一个，避免各处手写字符串拼错。
    enum Key: String {
        case appConfig
        case lineConfig
        case growthConfig
        case growthActivities
        case squarePersonas
        case emojiPacks
        case pointPackages
        case shopProducts
        case quotaState
        case pointsHome
        case memberState
        case usesBalance
        case payMethods
        case payOrder
        case chatLogs
        /// 更新日志（2026-12-01 改成接口驱动，不再写死版本条目）
        case appChangelog
        /// 热更新配置中心（2026-12-11）：四类支付模板 + 版本号
        case hotcfg
        /// 全量配置快照（2026-12-11）：`/v1/app/bootstrap` 的整份 payload
        /// —— 功能开关 / 维护 / 更新 / 热配置 / 线路全在里面。
        ///
        /// **必须加在枚举末尾**：`stem()` 用 `key.rawValue` 参与散列，
        /// 插在中间会让后面所有 key 的 rawValue 位移，老用户的缓存整批读错。
        case bootstrap
        /// 深链路由表（2026-12-13）：`GET /v1/app/routes` 整份 `{ver, routes}`。
        /// 邮件 / 短链 / 推送的 `aevis://…` 可能在冷启动第一帧就到，来不及等网络，
        /// 所以必须落盘。**同样只能加在末尾**（理由同 `bootstrap`）。
        case appRoutes
    }

    // MARK: - 任意 JSON 的 Codable 容器

    /// 服务端返回的是 `[String: Any]`，不是强类型模型。这里做一层无损中转，
    /// 使现有 APIClient 的解析函数可以原样吃缓存数据，不用给每个 DTO 补 Codable。
    enum AnyJSON: Codable {
        case null
        case bool(Bool)
        case number(Double)
        case string(String)
        case array([AnyJSON])
        case object([String: AnyJSON])

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() {
                self = .null
            } else if let b = try? c.decode(Bool.self) {
                self = .bool(b)
            } else if let n = try? c.decode(Double.self) {
                self = .number(n)
            } else if let s = try? c.decode(String.self) {
                self = .string(s)
            } else if let a = try? c.decode([AnyJSON].self) {
                self = .array(a)
            } else if let o = try? c.decode([String: AnyJSON].self) {
                self = .object(o)
            } else {
                self = .null
            }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .null: try c.encodeNil()
            case .bool(let b): try c.encode(b)
            case .number(let n): try c.encode(n)
            case .string(let s): try c.encode(s)
            case .array(let a): try c.encode(a)
            case .object(let o): try c.encode(o)
            }
        }

        /// 还原成 Foundation 对象。`NSNumber` 会被 `as? NSNumber` 接住，
        /// 所以 APIClient 里既有的整数解析一行都不用改。
        var any: Any {
            switch self {
            case .null: return NSNull()
            case .bool(let b): return b
            case .number(let n): return NSNumber(value: n)
            case .string(let s): return s
            case .array(let a): return a.map { $0.any }
            case .object(let o):
                var out: [String: Any] = [:]
                for (k, v) in o { out[k] = v.any }
                return out
            }
        }

        /// JSONSerialization 的结果 → AnyJSON。布尔必须用 CFBoolean 判定，
        /// 直接 `as? Bool` 会把 NSNumber(1) 也当成 true。
        static func from(_ value: Any) -> AnyJSON {
            if value is NSNull { return .null }
            if let n = value as? NSNumber {
                if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
                return .number(n.doubleValue)
            }
            if let b = value as? Bool { return .bool(b) }
            if let s = value as? String { return .string(s) }
            if let a = value as? [Any] { return .array(a.map { from($0) }) }
            if let o = value as? [String: Any] {
                var out: [String: AnyJSON] = [:]
                for (k, v) in o { out[k] = from(v) }
                return .object(out)
            }
            return .null
        }
    }

    /// 落盘格式：版本 + 写入时刻 + 签名三元组 + 原始内容。
    ///
    /// `savedAt` 给界面显示「更新于 X」用；`sigAt` 是签名覆盖的时刻（与 `ttl` 一起算过期）。
    /// 两个分开是因为 `savedAt` 只是展示字段，而 `sigAt` 参与签名 —— 合成一个字段的话，
    /// 以后想改展示口径就必须连带改签名协议。
    private struct Envelope: Codable {
        var version: Int = HardCache.schemaVersion
        var savedAt: Double = 0
        var sigAt: Double = 0
        var ttl: Double = 0
        var sig: String = ""
        var payload: AnyJSON = .null
    }

    /// 一条缓存的签名。签名内容 = `v<schemaVersion>|<sigAt>|<canonical payload>`。
    ///
    /// `canonical` 与 `/v1/app/gate`、`/v1/app/config` 的验签**共用同一个序列化器**
    /// （`AppSignature.canonical`）：同一份数据在端上只有一种字节表示，否则
    /// 「服务端签的」和「本地签的」会各算各的，永远对不上。
    private static func signature(savedAt: Double, payload: AnyJSON) -> String {
        let message = "v\(schemaVersion)|\(savedAt)|" + AppSignature.canonical(payload.any)
        return AppSignature.hex(message, key: integrityKey)
    }

    // MARK: - 路径

    private static let dir: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("aevis-hardcache-v\(schemaVersion)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static func stem(_ key: Key, scope: String) -> String {
        let raw = "\(schemaVersion)|\(scope)|\(key.rawValue)"
        var h: UInt64 = 0x811c9dc5
        for b in raw.utf8 {
            h ^= UInt64(b)
            h = h &* 0x01000193
        }
        return String(format: "%016llx", h)
    }

    private static func fileURL(_ key: Key, scope: String) -> URL {
        dir.appendingPathComponent(stem(key, scope: scope) + ".json", isDirectory: false)
    }

    // MARK: - JSON 读写

    /// 读一条并**验签**。任何一项不过都返回 nil（并且删掉坏文件）。
    ///
    /// 失败即删是刻意的：留着它每次冷启动都要重算一遍 HMAC 再丢掉，
    /// 而且「文件存在但读不出来」会让上层误以为缓存坏了又没法自愈。
    private static func verified(_ key: Key, scope: String) -> Envelope? {
        let url = fileURL(key, scope: scope)
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let box = try? JSONDecoder().decode(Envelope.self, from: data) else {
            NSLog("[HardCache] \(key.rawValue) 反序列化失败（文件损坏），删除")
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        guard box.version == schemaVersion else {
            try? FileManager.default.removeItem(at: url)   // 旧结构：直接淘汰，不迁移
            return nil
        }
        // ① 防篡改：签名对不上 = 文件被改过 / 换过 / 从别的版本拷过来的
        guard !box.sig.isEmpty,
              AppSignature.constantTimeEquals(signature(savedAt: box.sigAt, payload: box.payload), box.sig)
        else {
            NSLog("[HardCache] \(key.rawValue) 完整性校验失败（疑似被篡改），删除")
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        // ② TTL：过期即丢弃。空壳化之后「过期还凑合显示」这套语义下线了 ——
        //    服务器是唯一真源，显示一份不知道多久以前的数据比显示骨架更误导人。
        if box.ttl > 0, Date().timeIntervalSince1970 - box.sigAt > box.ttl {
            NSLog("[HardCache] \(key.rawValue) 已过期（ttl=\(Int(box.ttl))s），删除")
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return box
    }

    /// 同步读。缺失 / 损坏 / 版本不符 / 验签失败 / 过期 都返回 nil，永不抛。
    static func cachedJSON(_ key: Key, scope: String = "") -> [String: Any]? {
        guard let box = verified(key, scope: scope),
              let obj = box.payload.any as? [String: Any] else { return nil }
        return obj
    }

    /// 原子写：临时文件 + replace，写一半崩了也不会留下半个 JSON。
    ///
    /// - `ttl` = 存储存活期（秒）。`0` = 不过期。**不是**「新鲜度窗口」——
    ///   新鲜度由 `isFresh(_:ttl:)` 在读取侧按业务需要各算各的。
    /// - 离线时**直接不写**：见类型注释第 1 条（离线期间产生的都是脏数据）。
    static func saveJSON(_ key: Key, _ value: [String: Any], scope: String = "",
                         ttl: TimeInterval = 0) {
        guard NetState.isOnline else {
            NSLog("[HardCache] 离线状态，跳过写入 \(key.rawValue)")
            return
        }
        let now = Date().timeIntervalSince1970
        let payload = AnyJSON.from(value)
        let box = Envelope(version: schemaVersion,
                           savedAt: now,
                           sigAt: now,
                           ttl: max(0, ttl),
                           sig: signature(savedAt: now, payload: payload),
                           payload: payload)
        do {
            let data = try JSONEncoder().encode(box)
            try data.write(to: fileURL(key, scope: scope), options: .atomic)
        } catch {
            NSLog("[HardCache] save \(key.rawValue) failed: \(error.localizedDescription)")
        }
    }

    /// 缓存是否还在「新鲜窗口」内。用于「新鲜就别打网」；过期不等于删除
    /// （存储存活期由 `saveJSON(ttl:)` 决定，两者是不同的事）。
    ///
    /// 注意：旧版这里能读到「未验签的 savedAt」，现在必须走 `verified` ——
    /// 否则改一下 savedAt 就能让一份过期缓存永远"新鲜"。
    static func isFresh(_ key: Key, scope: String = "", ttl: TimeInterval) -> Bool {
        guard let box = verified(key, scope: scope) else { return false }
        return Date().timeIntervalSince1970 - box.savedAt < ttl
    }

    /// 缓存最后写入时刻（没有缓存返回 0），给界面显示「更新于 X」用。
    static func savedAt(_ key: Key, scope: String = "") -> Double {
        verified(key, scope: scope)?.savedAt ?? 0
    }

    static func remove(_ key: Key, scope: String = "") {
        try? FileManager.default.removeItem(at: fileURL(key, scope: scope))
    }

    /// 清掉久未使用的文件。默认 30 天；只按 mtime 判断，不按业务字段。
    /// 建议在登录预加载后调用一次，不在界面渲染路径上跑。
    static func cleanup(maxAge: TimeInterval = 30 * 24 * 3600) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        let cutoff = Date().timeIntervalSince1970 - maxAge
        for name in names {
            let url = dir.appendingPathComponent(name, isDirectory: false)
            guard let attr = try? fm.attributesOfItem(atPath: url.path),
                  let mtime = (attr[.modificationDate] as? Date)?.timeIntervalSince1970 else { continue }
            if mtime < cutoff { try? fm.removeItem(at: url) }
        }
    }

    // MARK: - 图片（统一入口，实际带 ETag 的实现在 ImageCache）

    /// 同步读图：有就立刻出图，没有返回 nil（调用方显示占位，不转圈）。
    static func image(url: URL, scope: String = "") -> UIImage? {
        ImageCache.shared.cached(url, scope: scope)
    }

    /// 后台条件校验：304 / 未到间隔 / 断网都返回 nil，保留磁盘旧图。
    static func refreshImage(url: URL, scope: String = "") async -> UIImage? {
        await ImageCache.shared.revalidate(url, scope: scope)
    }
}
