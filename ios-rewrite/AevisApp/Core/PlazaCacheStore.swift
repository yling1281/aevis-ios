import Foundation

/// 广场数据**磁盘硬缓存**（2026-11-24）：冷启动先读本地立刻显示，云端有更新才覆盖。
///
/// 与 ImageCache 同一个思路，只是存 JSON：
/// - 同步 `load()`：Documents/aevis-plaza-cache.json，损坏/缺失返回空，不抛异常；
/// - 异步 `save()`：写临时文件再原子替换，写失败只 NSLog，绝不影响 UI；
/// - `signature` 用规范化拼接 + 简单 FNV-1a 哈希：后端 psquare/list 与 emoji/list
///   **没有 ETag / 304 支持**，所以按内容签名判断是否真变了，没变就不重绘、不写盘；
/// - 云端拉取失败时**保留旧缓存**，由 PlazaView 显示「连不上服务器，显示本地缓存」。
/// - `ver`（2026-12-12）：这份缓存对应服务端哪个 `hotcfg.plazaVersion`。后台上下架后
///   版本号会变，`PlazaView` 据此把整份缓存判过期（下架即时生效）。老文件没有这个字段，
///   解码成空串照常使用 —— **不能因为多了一个 key 就把整份缓存丢掉**。
enum PlazaCacheStore {
    struct Payload: Codable {
        var personas: [APIClient.SquarePersona] = []
        var packs: [APIClient.EmojiPack] = []
        var signature: String = ""
        var checkedAt: Double = 0
        /// 广场版本号（服务端 `hotcfg.plazaVersion`）。空串 = 不知道（老缓存 / 后端没配）。
        var ver: String = ""

        init(personas: [APIClient.SquarePersona] = [],
             packs: [APIClient.EmojiPack] = [],
             signature: String = "",
             checkedAt: Double = 0,
             ver: String = "") {
            self.personas = personas
            self.packs = packs
            self.signature = signature
            self.checkedAt = checkedAt
            self.ver = ver
        }

        private enum CodingKeys: String, CodingKey {
            case personas, packs, signature, checkedAt, ver
        }

        /// 手写解码 = 逐字段容错：某个字段缺失/类型不对只让**那一项**回落默认值，
        /// 不像合成解码那样整份抛错（老缓存文件里根本没有 `ver`）。
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            personas = (try? c.decode([APIClient.SquarePersona].self, forKey: .personas)) ?? []
            packs = (try? c.decode([APIClient.EmojiPack].self, forKey: .packs)) ?? []
            signature = (try? c.decode(String.self, forKey: .signature)) ?? ""
            checkedAt = (try? c.decode(Double.self, forKey: .checkedAt)) ?? 0
            ver = (try? c.decode(String.self, forKey: .ver)) ?? ""
            // 后台要是把版本号写成数字，也认。
            if ver.isEmpty, let n = try? c.decode(Int64.self, forKey: .ver) { ver = String(n) }
        }
    }

    private static let file: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("aevis-plaza-cache.json", isDirectory: false)
    }()

    static func load() -> Payload {
        guard let data = try? Data(contentsOf: file),
              let obj = try? JSONDecoder().decode(Payload.self, from: data)
        else { return Payload() }
        return obj
    }

    static func save(_ payload: Payload) {
        var p = payload
        // 调用方（广场页 / SilentPrefetch）不一定知道当前版本号：写盘时统一补上，
        // 保证任何一次写入都带着「这份缓存对应哪个广场版本」，否则版本闸门会一直判过期。
        if p.ver.isEmpty { p.ver = HotConfig.plazaVersion() }
        do {
            let data = try JSONEncoder().encode(p)
            try data.write(to: file, options: .atomic)
        } catch {
            NSLog("[PlazaCacheStore] save failed: \(error.localizedDescription)")
        }
    }

    /// 内容签名：只覆盖会影响 UI 的字段，顺序固定；哈希只为省空间，不用于安全。
    static func signature(personas: [APIClient.SquarePersona], packs: [APIClient.EmojiPack]) -> String {
        var raw = ""
        for p in personas {
            raw += "p|\(p.id)|\(p.name)|\(p.tagline)|\(p.avatar)|\(p.cover)|\(p.adoptCount)|\(p.isOfficial)\n"
        }
        for p in packs {
            raw += "e|\(p.id)|\(p.name)|\(p.intro)|\(p.cover)|\(p.useCount)|\(p.items.joined(separator: ","))\n"
        }
        var h: UInt64 = 0x811c9dc5
        for b in raw.utf8 {
            h ^= UInt64(b)
            h = h &* 0x01000193
        }
        return String(format: "%016llx", h)
    }
}

// MARK: - 预热（2026-12-06，2026-12-11 并入静默预拉）

extension PlazaCacheStore {

    /// 启动 / 回前台时在后台把广场数据拉一遍写进磁盘缓存。
    /// 用户要求：**不打开广场也要自动下载**，这样点进去就是现成的，不用等转圈。
    ///
    /// 2026-12-11 改口径：「不是必须到打开这个功能才开始更新」——
    /// 真正的调度统一交给 `SilentPrefetch`（配置指纹变了也拉、登录后补「我的」、
    /// single-flight、维护期跳过、每项 8 秒预算、失败保留旧缓存）。
    /// 这里保留原入口只为不改调用点，**不再自己起请求**（否则就是两套并发预拉）。
    static func warmUp() {
        SilentPrefetch.onForeground()
    }
}
