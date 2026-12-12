import Foundation

/// App 的**静默预拉**（2026-12-11）。
///
/// 用户原话：「APP 端始终就是个空壳，数据还是从服务器上下发进行一个缓存，然后实时读取是否有更新，
/// 有更新的话就后台静默更新，不是必须到打开这个功能才开始更新」。
///
/// 所以「内容缓存」不再由「用户点开某个页面」驱动，改由**配置指纹变化**驱动：
/// - `AppBootstrap` 每 2 秒拉一次全量 `/v1/app/bootstrap`，指纹（`v`）变了 → `onChange` → 这里立刻重拉；
/// - 冷启动 / 回前台再补一次（5 分钟节流 —— 锁屏、下拉通知中心都会触发 `.active`，不节流等于轮询）；
/// - 登录成功后补「我的上传 / 我的表情包」（这两条要 token）。
///
/// 四条硬约束（都来自实际风险）：
/// 1. **quiet**：不弹窗、不 toast、不跳页、不 reLaunch。新鲜数据就落在 `PlazaCacheStore` 与
///    `HardCache` 里，页面下次读盘自然是新的 —— 绝不打断用户当下正在看的界面。
/// 2. **single-flight**：同一时刻只跑一轮；跑的时候又来了「配置变了」，只补跑一轮，不排队堆请求。
/// 3. **失败保留旧缓存**：每个接口独立 8 秒预算，失败的段**一个字节都不写** ——
///    「广场一片空白」比「显示几分钟前的旧数据」糟得多。
/// 4. **全程不抛**：所有错误在这里咽掉，只 NSLog。
enum SilentPrefetch {

    /// 冷启动 / 回前台的节流窗口（用户要求 5 分钟）。
    static let throttle: TimeInterval = 300
    /// 单个接口的预算。超过就当这次失败（取消请求），绝不拖住整轮。
    static let itemTimeout: TimeInterval = 8
    /// 广场人设一页的条数（`sort=hot` / `sort=new` 各一页）。
    static let personaLimit = 24
    /// 表情包一页的条数。
    static let packLimit = 30
    /// 合并后最多保留多少条（防止旧缓存无限膨胀）。
    static let personaCap = 200
    static let packCap = 200
    /// 写 `HardCache` 的存储期（秒）。与 `APIClient.cacheAndFetch` 的 3 倍新鲜窗口对齐。
    static let hardCacheTTL: TimeInterval = 10800

    private static let lock = NSLock()
    private static var running = false
    private static var lastStartedAt: Double = 0
    /// 跑的过程中又收到「强制重拉」（配置变了 / 刚登录）→ 结束后补跑一轮。
    private static var pendingForced = false
    /// `install()` 只挂一次回调。
    private static var installed = false

    // MARK: - 触发点

    /// 冷启动 / 回前台：**5 分钟节流**。
    static func onForeground() {
        Task { await run(reason: "前台", force: false) }
    }

    /// 配置指纹变了：立刻重拉，不吃 5 分钟节流。
    static func onConfigChanged() {
        Task { await run(reason: "配置变更", force: true) }
    }

    /// 登录成功：带 token 补「我的上传 / 我的表情包」。
    static func afterLogin() {
        Task { await run(reason: "登录", force: true) }
    }

    /// 把 `AppBootstrap` 的变更回调接上（幂等，只能在主线程调）。
    ///
    /// 为什么挂这里而不是直接调：三处触发点要共用同一套 single-flight / 节流 / 维护期判断，
    /// 各写一份必然出现「同一个接口两套节奏」。
    @MainActor
    static func install() {
        guard !installed else { return }
        installed = true
        AppBootstrap.shared.onChange { _ in
            onConfigChanged()
        }
        NSLog("[SilentPrefetch] 已挂上 AppBootstrap.onChange")
    }

    // MARK: - 调度

    /// 跑一轮（最多两轮：本轮 + 期间攒下的那次强制请求）。
    static func run(reason: String, force: Bool) async {
        let again = await runOnce(reason: reason, force: force)
        if again { _ = await runOnce(reason: reason + "·补", force: true) }
    }

    /// 返回 true = 跑的过程中又来了强制请求，需要再补一轮。
    @discardableResult
    private static func runOnce(reason: String, force: Bool) async -> Bool {
        // 维护期间整轮跳过：维护页外的一切后台动静都该停。
        if BootstrapStore.snapshot?.maintenance == true {
            NSLog("[SilentPrefetch] \(reason)：维护中，整轮跳过")
            return false
        }

        lock.lock()
        if running {
            if force && !pendingForced { pendingForced = true }
            lock.unlock()
            NSLog("[SilentPrefetch] \(reason)：上一轮还没结束，跳过")
            return false
        }
        if !force, Date().timeIntervalSince1970 - lastStartedAt < throttle {
            lock.unlock()
            return false
        }
        running = true
        lastStartedAt = Date().timeIntervalSince1970
        lock.unlock()

        await perform(reason: reason)

        lock.lock()
        let again = pendingForced
        pendingForced = false
        running = false
        lock.unlock()
        return again
    }

    // MARK: - 干活

    private static func perform(reason: String) async {
        // 两个功能都关掉就别偷偷下流量（与 `PlazaCacheStore.warmUp` 原口径一致）。
        let plazaOn = AevisHosts.featureEnabled("plaza")
        let stickersOn = AevisHosts.featureEnabled("stickers")
        guard plazaOn || stickersOn else {
            NSLog("[SilentPrefetch] \(reason)：plaza / stickers 都关着，跳过")
            return
        }

        let token = Session.shared.token
        let hasToken = !(token ?? "").isEmpty

        // 1) 广场人设：热榜 + 最新各一页（游客可看，不带 token）
        var pHot: [[String: Any]]?
        var pNew: [[String: Any]]?
        if plazaOn {
            async let hotTask = fetchRows("/v1/psquare/list?sort=hot&limit=\(personaLimit)",
                                          token: token)
            async let newTask = fetchRows("/v1/psquare/list?sort=new&limit=\(personaLimit)",
                                          token: token)
            pHot = await hotTask
            pNew = await newTask
        }

        // 2) 表情包：最新 + 热门各一页
        var eNew: [[String: Any]]?
        var eHot: [[String: Any]]?
        if stickersOn {
            async let newPacksTask = fetchRows("/v1/emoji/list?sort=new&limit=\(packLimit)", token: token)
            async let hotPacksTask = fetchRows("/v1/emoji/list?sort=hot&limit=\(packLimit)", token: token)
            eNew = await newPacksTask
            eHot = await hotPacksTask
        }

        // 3) 已登录再补「我的上传 / 我的表情包」（要 token + X-Account）
        var minePersonas: [[String: Any]]?
        var minePacks: [[String: Any]]?
        if hasToken {
            minePersonas = await fetchRows("/v1/psquare/mine", token: token)
            minePacks = await fetchRows("/v1/emoji/mine", token: token)
        }

        // ---- 落盘 1：统一硬缓存（`PlazaView` 首帧优先读它）----
        // 只用「这次真拉到的 rows」写；公开列表一段都没拉到时**整段不写**，
        // 让 HardCache 保持上一份内容，绝不写空。
        if let publicRows = mergeRows([pHot, pNew]) {
            let rows = mergeRows([publicRows, minePersonas]) ?? publicRows
            HardCache.saveJSON(.squarePersonas, ["rows": rows], ttl: hardCacheTTL)
        }
        if let publicRows = mergeRows([eNew, eHot]) {
            let rows = mergeRows([publicRows, minePacks]) ?? publicRows
            HardCache.saveJSON(.emojiPacks, ["rows": rows], ttl: hardCacheTTL)
        }

        // ---- 落盘 2：`PlazaCacheStore`（广场自己的整包缓存）----
        // 全失败时 fresh 为空 → 合并后等于旧值 → 签名不变 → 直接不写盘。
        let old = PlazaCacheStore.load()
        let freshPersonas = APIClient.parseSquarePersonas(
            ["rows": mergeRows([pHot, pNew, minePersonas]) ?? []])
        let freshPacks = APIClient.parseEmojiPacks(["rows": mergeRows([eNew, eHot, minePacks]) ?? []])

        let newPersonas = mergeModels(freshPersonas, old.personas, cap: personaCap, id: { $0.id })
        let newPacks = mergeModels(freshPacks, old.packs, cap: packCap, id: { $0.id })
        guard !newPersonas.isEmpty || !newPacks.isEmpty else { return }

        let sig = PlazaCacheStore.signature(personas: newPersonas, packs: newPacks)
        guard sig != old.signature else {
            NSLog("[SilentPrefetch] \(reason)：内容没变，不写盘")
            return
        }
        PlazaCacheStore.save(PlazaCacheStore.Payload(
            personas: newPersonas,
            packs: newPacks,
            signature: sig,
            checkedAt: Date().timeIntervalSince1970
        ))
        NSLog("[SilentPrefetch] \(reason) 完成 personas=\(newPersonas.count) packs=\(newPacks.count)")
    }

    // MARK: - 单接口

    /// 拉一页原始 rows。返回 nil = 失败 / 超时 / 空（调用方一律当「这段没拉到」）。
    private static func fetchRows(_ path: String, token: String?) async -> [[String: Any]]? {
        let json = await budgeted(itemTimeout) {
            try? await APIClient.request(path, token: token)
        }
        guard let json else {
            NSLog("[SilentPrefetch] \(path) 失败或超时，跳过")
            return nil
        }
        let d = (json["data"] as? [String: Any]) ?? json
        let rows = (d["rows"] as? [[String: Any]]) ?? (d["items"] as? [[String: Any]]) ?? []
        return rows.isEmpty ? nil : rows
    }

    /// 给单个接口套 `seconds` 秒预算：到点取消，返回 nil。
    /// 取消能让 URLSession 那侧一起断（`URLError.cancelled`），不会继续占带宽。
    private static func budgeted<T>(_ seconds: TimeInterval,
                                    _ work: @escaping () async -> T?) async -> T? {
        let job = Task<T?, Never> { await work() }
        let deadline = Task<Void, Never> {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            job.cancel()
        }
        let value = await job.value
        deadline.cancel()
        return value
    }

    // MARK: - 合并

    /// 合并多组 rows（按 `id` 去重，先到先留）。全 nil → nil = 一条都没拉到。
    private static func mergeRows(_ groups: [[[String: Any]]?]) -> [[String: Any]]? {
        var out: [[String: Any]] = []
        var seen = Set<String>()
        var got = false
        for group in groups {
            guard let group else { continue }
            got = true
            for row in group {
                let id = rowID(row)
                if id.isEmpty {
                    out.append(row)                 // 没 id 的没法去重，原样保留
                } else if seen.insert(id).inserted {
                    out.append(row)
                }
            }
        }
        return got ? out : nil
    }

    private static func rowID(_ row: [String: Any]) -> String {
        if let s = row["id"] as? String { return s }
        if let n = row["id"] as? NSNumber { return n.stringValue }
        return ""
    }

    /// 新数据在前、旧数据补在后面去重：**失败的段靠这一步保住原有内容**（含用户自己那份），
    /// 上限 `cap` 防止旧条目无限累积。
    private static func mergeModels<T>(_ fresh: [T], _ old: [T],
                                       cap: Int, id: (T) -> String) -> [T] {
        var out: [T] = []
        var seen = Set<String>()
        for item in fresh {
            let key = id(item)
            if key.isEmpty || seen.insert(key).inserted { out.append(item) }
        }
        for item in old {
            if out.count >= cap { break }
            let key = id(item)
            if key.isEmpty || seen.insert(key).inserted { out.append(item) }
        }
        return out
    }
}
