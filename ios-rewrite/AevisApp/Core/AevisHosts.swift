import Foundation
import UIKit

/// 动态下发线路（2026-11-25，集群方案 T02）。
///
/// 背景：原来的线路表是**编进 App 的常量**（`APIClient.bootstrapLines`），加一台机器就得
/// 发一次新版；线上 `app_account_lines` 早就能配了，只是端上从来没读。这里把云端那张表接上。
///
/// 2026-12-01「空壳化」：内置表彻底降级为 **bootstrap 兜底**，只在「云端一条都没拉到」
/// 时用于**发出第一个请求**，不再作为业务展示的数据源（见 `APIClient.lines` 注释）。
///
/// 三条硬约束（架构方案 §12 第 22 条，写死的，别改）：
/// 1. **云端只定「有哪些」，顺序不参与优先级** —— 服务端返回的数组顺序一律忽略。
///    `order` / `priority` 这类字段即使出现也不读，绝不能变成第二个排序真源。
/// 2. **`enabled == false` / `weight <= 0` 直接剔除**。字段缺省视为启用
///    （线上现在只下发 `base` + `name`，没有这两个字段）。
/// 3. **最终顺序由本地实测决定**，不是云端说的。实测用 `/v1/ping`
///    （零 DB、零鉴权的探针），**429/503 算可达并计入 RTT** —— 被限流不等于线路挂了；
///    只有超时和连接失败才判不可达。
///
/// 为什么不可达的云端线路要**从列表里去掉**而不是排到最后：
/// 连不通的地址会让每次回落白等一个 `timeoutInterval`，症状是「偶发慢」而不是报错，
/// 是最难查的那类故障。宁可它压根不在候选里。
///
/// 缓存：合并结果存 `UserDefaults`，冷启动不联网也能用上一轮的结论；
/// 云端返回空/解析失败时**保留旧缓存**，绝不把用户打回"只有内置两条"然后再也回不来。
///
/// 2026-11-25 第二期（调度契约）：
/// - `/v1/app/config` 的 `data.features` 一起解析落缓存，客户端统一用 `featureEnabled(_:)` 读，
///   **键不存在 = false**（服务端不下命令即默认关闭）；
/// - **每次进程启动都拉一次**，不再有 6 小时 TTL 拦截（失败/空配置仍留旧缓存）；
/// - `/v1/ping` 同时读 `data.busy`，排序时把繁忙线路**排到后面但不删除**，
///   自动换线也复用这份实测结果。
/// - 2026-12-14：`busy` = 服务端判定「这台已过 60%」。**全线都 busy 时按账号轮转首选**
///   （见 `rankByLatency`），否则所有账号都会挤在最快那台上，两边负载永远拉不平。
enum AevisHosts {

    // MARK: - 存储键

    private static let cacheKey = "aevisCloudLines"        // JSON 数组：[{id,name,base}]
    private static let featureCacheKey = "aevisFeatureFlags" // JSON 字典：{featureName: Bool}
    /// 服务端**是否真的下发过** features 对象。
    /// `false` = 后端还没部署开关接口 → 走「兼容旧版全开」，绝不因为拿不到配置把模块全藏了。
    /// `true`  = 服务端已接管，未出现的键一律按 false（用户口径：不下命令就是关）。
    private static let featureSyncKey = "aevisFeatureSynced"
    private static var memoFeatureSynced: Bool?

    /// 内存缓存：避免每次读 `APIClient.lines` 都去解一次 JSON。
    /// `nil` = 还没初始化过；空数组 = 确实没有云端线路。
    private static var memo: [APIClient.Line]?
    /// 功能开关的内存镜像（`nil` = 还没从磁盘读过）。
    private static var memoFeatures: [String: Bool]?
    /// 最近一次 `/v1/ping`：线路 id → (RTT 毫秒, busy)。排序 / 状态页 / 自动换线共用。
    private static var pingState: [String: (rtt: Int, busy: Bool, load5: Double, cpus: Int)] = [:]
    /// 服务端下发的握手耗时（毫秒）：线路 id → 建连成本。仅用于状态页展示，不参与排序。
    private static var handshakeState: [String: Int] = [:]
    /// 服务端公告 / 维护文案（空串 = 没有）。
    private static var maintenanceStorage = ""

    private static let lock = NSLock()

    /// 公告文案。门禁页与本机主界面顶部共用。
    ///
    /// 2026-12-11：以 `/v1/app/bootstrap` 全量快照的 `maintenance_text` 为准（2 秒刷新，
    /// 后台改完 2 秒内就能看到），快照里没有才退回 `/v1/app/config` 时期的旧存储。
    static var maintenanceText: String {
        if let t = BootstrapStore.snapshot?.maintenanceText, !t.isEmpty { return t }
        lock.lock()
        defer { lock.unlock() }
        return maintenanceStorage
    }

    // MARK: - 对外：云端线路表

    /// 云端下发的原始线路（已过滤 `enabled=false` / `weight<=0`、已按实测 RTT 排序）。
    ///
    /// 2026-12-01 起这是**唯一**的数据源（`APIClient.lines` 直接用它）；
    /// `bootstrapLines` 只在它为空时兜底，且只用于「发出第一个请求」。
    static var cloudLines: [APIClient.Line] {
        lock.lock()
        defer { lock.unlock() }
        if let memo { return memo }
        let cached = loadCache()
        memo = cached
        return cached
    }

    // MARK: - 功能开关（App 内模块门禁）

    /// 统一读取口：**键不存在 = false**（服务端未配置 / 读不到 = 不下命令 = 默认关闭）。
    /// SwiftUI 视图直接调它决定入口显示与否；已打开页面下次启动按新值生效。
    ///
    /// 2026-12-11：**以 `/v1/app/bootstrap` 全量快照为准**（前台 2 秒一次，后台改完 2 秒内生效）。
    /// 语义逐条对齐后端契约，别自己发挥：
    /// - 有快照、`features` 键**整个不存在** → 后台没配过 → **全部按开**（不是全关！）；
    /// - 有快照、`features` 存在但没这个 name → 关；
    /// - 没有快照（首启还没拉到 / 后端没部署）→ 退回下面 `/v1/app/config` 的老逻辑兜底。
    static func featureEnabled(_ name: String) -> Bool {
        if let snap = BootstrapStore.snapshot {
            guard let flags = snap.features else { return true }
            return flags[name] ?? false
        }
        lock.lock()
        defer { lock.unlock() }
        // 服务端从没下发过 features（后端未部署 / 新装用户还没拉到配置）：
        // 保持老版本行为，模块全部可见。否则发版当天用户会看到一个被掏空的 App。
        if !featureSyncedLocked() { return true }
        if let memoFeatures { return memoFeatures[name] ?? false }
        let cached = loadFeatures()
        memoFeatures = cached
        return cached[name] ?? false
    }

    /// 「新功能」专用读法：服务端 features 里**根本没有这个键**时按**开**，
    /// 只有显式下发 `false` 才隐藏。
    ///
    /// 为什么需要它：`featureEnabled` 对「配过但没这一项」返回 false，
    /// 这是给「下架/白名单」用的正确语义；但活动页这 5 个开关是
    /// 2026-12-13 客户端的页面开关，后端若还没升级到带这几个键的版本，
    /// 用 featureEnabled 读会全部返回 false → 整页空白（发版事故）。
    /// 这里按「没配过 = 放行」处理（与后端 aevis_feature_def.py 的
    /// 「没配过的 key = 放行 / 视为开」同一条铁律）。
    static func featureEnabledOrTrue(_ name: String) -> Bool {
        if let snap = BootstrapStore.snapshot {
            guard let flags = snap.features else { return true }
            return flags[name] ?? true
        }
        lock.lock()
        defer { lock.unlock() }
        if !featureSyncedLocked() { return true }
        if let memoFeatures { return memoFeatures[name] ?? true }
        let cached = loadFeatures()
        memoFeatures = cached
        return cached[name] ?? true
    }

    /// 开关是否已由服务端接管（读内存 → 读磁盘）。调用方需已持锁。
    private static func featureSyncedLocked() -> Bool {
        if let memoFeatureSynced { return memoFeatureSynced }
        let synced = UserDefaults.standard.bool(forKey: featureSyncKey)
        memoFeatureSynced = synced
        return synced
    }

    /// 从 `/v1/app/config` 解析 `data.features`。
    /// 返回 nil = 服务端没下这个对象 / 下发了空对象 → 调用方保留旧缓存，不把用户打回全关。
    static func parseFeatures(_ json: [String: Any]) -> [String: Bool]? {
        let data = (json["data"] as? [String: Any]) ?? json
        let raw = (data["features"] as? [String: Any]) ?? (json["features"] as? [String: Any])
        guard let raw, !raw.isEmpty else { return nil }
        var out: [String: Bool] = [:]
        for (k, v) in raw {
            if let b = boolValue(v) { out[k] = b }
        }
        return out.isEmpty ? nil : out
    }

    /// 先读 UserDefaults；被清掉（重装 / 手动重置）时从 `.lineConfig` 硬缓存救回来。
    private static func loadFeatures() -> [String: Bool] {
        if let data = UserDefaults.standard.data(forKey: featureCacheKey),
           let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            var out: [String: Bool] = [:]
            for (k, v) in raw { if let b = boolValue(v) { out[k] = b } }
            return out
        }
        guard let json = HardCache.cachedJSON(.lineConfig) else { return [:] }
        let data = (json["data"] as? [String: Any]) ?? json
        guard let raw = data["features"] as? [String: Any] else { return [:] }
        var out: [String: Bool] = [:]
        for (k, v) in raw { if let b = boolValue(v) { out[k] = b } }
        return out
    }

    // MARK: - 解析

    /// 从 `/v1/app/config` 的响应里取 `data.lines` 并转成 `Line`。
    ///
    /// 容错到「宁可少一条，不能崩一次」：
    /// - 外层信封可能已被摊平（`request` 会摊），所以 `data` / 顶层两处都找；
    /// - `base` 兼容 `base` / `url` / `host` 三种写法，缺一个就跳过这条；
    /// - 只收 `http(s)://` 开头的地址，别的协议（`itms-services` 之类）不可能是 API 线路；
    /// - 地址末尾的 `/` 统一去掉，否则 `/v1/ping` 会拼成 `//v1/ping`。
    static func parse(json: [String: Any]) -> [APIClient.Line] {
        let data = (json["data"] as? [String: Any]) ?? json
        let raw = (data["lines"] as? [[String: Any]])
            ?? (json["lines"] as? [[String: Any]])
            ?? []
        var out: [APIClient.Line] = []
        for (idx, row) in raw.enumerated() {
            guard let base = normalizeBase(
                (row["base"] as? String) ?? (row["url"] as? String) ?? (row["host"] as? String)
            ) else { continue }

            // 硬约束 2：显式关闭 / 权重归零的直接剔除。字段缺省 = 启用（线上现在就没有这两个字段）。
            if let enabled = boolValue(row["enabled"]), !enabled { continue }
            if let weight = doubleValue(row["weight"]), weight <= 0 { continue }

            let name = ((row["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // id 必须是**由 base 派生的稳定值**：
            // - 不能用云端给的 id（服务端改一次 id，用户的 `apiLineId` 就指向不存在的线路）；
            // - 不能用数组下标（服务端调顺序 → id 全变 → 用户选过的线路失效）；
            // - 不能用 `abs(hashValue)`（`Int.min` 取绝对值会 trap，是真实的崩溃点）。
            // 这里用 31 进制的确定性散列，同一 base 永远得到同一个 id。
            out.append(APIClient.Line(
                id: "cloud-" + stableKey(base),
                name: name.isEmpty ? "线路 \(idx + 1)" : name,
                base: base,
                // 2026-12-01：`pinning` 不再由「是不是内置那条」决定，改成**按 host 白名单推导**。
                // 线路表现在全部由接口下发，内置表只剩 bootstrap 兜底；如果 pinning 仍跟着内置表走，
                // 云端下发的 `api.lingyan.cyou`（自签 CA 那张证书）会因为 pinning=false 而 SSL 失败，
                // 主线路直接被判不通。信任锚必须留在端上（这是 pinning 的意义），
                // 但「哪条线路要 pin」由地址决定，不由线路表决定。
                pinning: APIClient.requiresPinning(base: base),
                note: "",
                // 2026-12-05：服务端可给每条线下发 `ip`，用于「按各自 IP 区分/展示」。
                ip: ((row["ip"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            ))
        }
        return out
    }

    // MARK: - 刷新（启动时调一次）

    /// 拉云端配置 → 解析线路与开关 → 实测排序 → 落缓存。
    ///
    /// **每次 App 进程启动都拉一次**，不再用 6 小时 TTL 拦截（热更新靠服务端开关，
    /// 拦截会让用户永远吃旧值）。失败 / 空配置分支保留旧缓存，下次启动仍会再拉。
    ///
    /// 用 `APIClient.rawGet` 而不是 `request`：后者会读 `lines` → 线路表还没定 →
    /// 可能回到这里，是环。`rawGet` 在**指定线路**上裸发一次请求。
    ///
    /// 2026-12-01：调度源改为**按 bootstrap 线路逐条回落**（独立IP → 北京），
    /// 港区已从 bootstrap 和云端表同时摘除（900–1900ms 且偶发 502，留着只会白等一个 2s 超时）。
    /// 取值仍是「逐条试、谁通用谁」，不固定某一条 —— 因为电信 WiFi 下福建 20ms、
    /// 移动流量下福建 80ms 而北京 30ms，固定任何一条都会在另一种网络下变慢。
    /// 首启拿到配置之后就完全听云端的（`APIClient.lines` 只读 `cloudLines`）。
    /// 数据真源始终只有一个（各入口都反代回同一主库），只是入口不同，不是两套真源。
    static func refresh() async {
        // 2026-12-31：先向入口节点刷新主服务器 API 入口（可更新），再去拉配置
        await APIClient.fetchEntry()
        var configJSON: [String: Any]?
        for line in APIClient.bootstrapLines {
            guard let r = await APIClient.rawGet("/v1/app/config", line: line, timeout: 3),
                  (200..<400).contains(r.status),
                  let parsed = (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any]
            else { continue }
            configJSON = parsed
            break
        }
        guard let json = configJSON else {
            // 2026-12-11：配置拉取失败也要把周期测速拉起来 ——
            // 原来 `startAutoProbe()` 只在成功分支调用，用户断网重连 / 服务端临时 5xx 后，
            // 自动选线就一直停着，表现正是「自动切换不会弄」。
            // 有旧缓存线路就先用旧缓存跑自动选线，等下次 refresh 成功再换成云端表。
            if !cloudLines.isEmpty { startAutoProbe() }
            return
        }

        // 签名校验（key 未配置时恒 true；后端上线后自动强校验）。
        // 不过就整包丢弃 —— 不能拿一份被改过的配置去改线路和开关。
        guard AppSignature.verify(payload: AppJSON.unwrap(json)) else {
            NSLog("[AevisHosts] config 签名校验失败，丢弃本次下发")
            return
        }

        let parsed = parse(json: json)
        if parsed.isEmpty {
            // 云端确实没配 / 全被过滤掉：**不要**用空结果覆盖旧缓存。
            // 服务端一次配置失误不该把用户的线路表 / 开关表清空。
            return
        }
        // features 空对象 = 保留旧开关；lines 有值才继续。
        let parsedFeatures = parseFeatures(json)
        // 2026-12-18：违禁词云控（发消息前本地先查；服务端还会再查一次；云控可关）
        if let cw = json["censorWords"] as? [String] { UserDefaults.standard.set(cw, forKey: "aevisCensorWords") }
        if let ce = json["censorEnabled"] as? Bool { UserDefaults.standard.set(ce, forKey: "aevisCensorEnabled") }
        let features = parsedFeatures ?? loadFeatures()
        // 内置 ∪ 云端一起探：排序要 RTT，自动换线要 busy，共用一份实测结果。
        await probeAndRecord(merge(builtIn: APIClient.bootstrapLines, cloud: parsed))
        let ranked = rankByLatency(parsed)
        // 2026-12-05 修：`rankByLatency` 只返回**探测成功**的线路。原来直接把它的结果存下来，
        // 于是某次刷新时福建/北京只要有一条探测超时，它就会从本地线路表里被永久删掉，
        // 用户之后只剩一条线（线上现象：App 里只能用西安）。
        // 正确做法：**排序可以按延迟，但绝不能丢线路** —— 没探测到的排在后面，下次刷新还会再试。
        let reachable = Set(ranked.map { $0.id })
        let unreachable = parsed.filter { !reachable.contains($0.id) }
        let finalLines = ranked + unreachable
        startAutoProbe()   // 2026-12-05：每 30 秒各测一次，最快的自动生效
        store(finalLines, features: features, synced: parsedFeatures != nil,
              announcement: parseAnnouncement(json))
    }

    /// `/v1/app/config` 的 `data.announcement`（维护 / 公告文案）。空串 = 没有公告。
    ///
    /// 可能下发成字符串，也可能下发成 `{text: "..."}` 对象；两种都认。读不到就当没有 ——
    /// 公告是「锦上添花」的字段，不能因为它缺字段就把整份配置丢掉。
    static func parseAnnouncement(_ json: [String: Any]) -> String {
        let data = AppJSON.unwrap(json)
        for key in ["announcement", "notice", "notice_text"] {
            if let s = data[key] as? String {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
            }
            if let o = data[key] as? [String: Any],
               let s = (o["text"] as? String) ?? (o["content"] as? String) {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
            }
        }
        return ""
    }

    // MARK: - 实测排序 / ping 状态

    /// 并发探一组线路，结果记入 `pingState`（供排序、状态页、自动换线共用）。
    /// 并发上限就是线路条数，本 App 在这个量级；单条超时只有 2 秒。
    static func probeAndRecord(_ lines: [APIClient.Line]) async {
        await withTaskGroup(of: Void.self) { group in
            for line in lines where !line.base.isEmpty {
                group.addTask {
                    if let info = await APIClient.pingInfo(line) {
                        recordPing(line.id, rtt: info.rtt, busy: info.busy, handshake: info.handshake,
                                   load5: info.load5, cpus: info.cpus)
                    }
                }
            }
            for await _ in group { }
        }
    }

    /// 记入单次实测结果（状态页探测后也调它，保证自动换线吃到的 busy 不是过期的）。
    ///
    /// `handshake` = 建连（DNS + TCP + TLS）耗时，**只用于展示**。
    /// 2026-12-01 用户反馈「显示 80 多 ms 好慢」：那 80ms 里 60ms 是握手，
    /// 复用连接之后真实往返只有 20ms 出头，两个数字必须分开给用户看。
    static func recordPing(_ id: String, rtt: Int, busy: Bool, handshake: Int = 0,
                           load5: Double = 0, cpus: Int = 1) {
        lock.lock()
        pingState[id] = (rtt, busy, load5, cpus)
        handshakeState[id] = handshake
        lock.unlock()
    }

    /// 最近一次测到的建连耗时（毫秒）。复用连接时为 0。
    static func handshake(_ lineID: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return handshakeState[lineID] ?? 0
    }

    /// 最近一次 ping 的 busy 标记。没测过 = false（探针读不到负载时也是 false）。
    static func isBusy(_ lineID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pingState[lineID]?.busy ?? false
    }

    /// 最近一次 ping 的 RTT（毫秒）。没测过 = nil。
    static func latency(_ lineID: String) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return pingState[lineID]?.rtt
    }

    /// 最佳候选：可达、非 busy、RTT 最小；排除当前线路。自动换线专用。
    ///
    /// 2026-12-14：**全线都 busy 时不再返回 nil**。原来 `busy` 是硬门槛，
    /// 两台都过 60% 就没有候选 → 自动换线静默放弃。可实际上一台 61%、另一台 95%，
    /// 留在 95% 那台上才是真的慢。「都过 60%」不等于「都一样糟」，
    /// 这种时候应该退一步挑**负载率最低**的那条，而不是原地不动。
    static func bestCandidate(excluding id: String) -> (line: APIClient.Line, rtt: Int)? {
        // 先取线路表：`APIClient.lines` → `cloudLines` 内部也会拿 lock，
        // 所以必须在 `lock.lock()` **之前**取完，否则死锁。
        let pool = APIClient.lines.filter { !$0.base.isEmpty && $0.id != id }
        lock.lock()
        defer { lock.unlock() }
        var best: (line: APIClient.Line, rtt: Int)?
        for line in pool {
            guard let s = pingState[line.id], !s.busy else { continue }
            if let cur = best {
                if s.rtt < cur.rtt { best = (line, s.rtt) }
            } else {
                best = (line, s.rtt)
            }
        }
        if let best { return best }

        // 走到这里 = 每条候选都 busy（都过了 60%）。挑 `load5/cpus` 最小的一条；
        // 负载率相同再比 RTT（同城两台机器负载一样时，快的仍然是更好的选择）。
        // 没测到的线（`pingState` 无记录）不参与：没有 RTT 就没法判断它是不是更好。
        var leastLoaded: (line: APIClient.Line, rtt: Int, rate: Double)?
        for line in pool {
            guard let s = pingState[line.id] else { continue }
            let rate = max(0.0, s.load5) / Double(max(1, s.cpus))
            if let cur = leastLoaded {
                if rate < cur.rate || (rate == cur.rate && s.rtt < cur.rtt) {
                    leastLoaded = (line, s.rtt, rate)
                }
            } else {
                leastLoaded = (line, s.rtt, rate)
            }
        }
        if let f = leastLoaded { return (f.line, f.rtt) }
        return nil
    }

    // MARK: - 周期测速（自动分流）

    /// 每 30 秒对**每台服务器各测一次**（各自 IP 各自 RTT），
    /// 谁最快 `orderedLines` 就排谁第一 —— 用户要求「哪台最快自动分配到哪台」。
    /// 只在自动模式下真正切；手动模式下测速结果只用于状态页展示。
    private static var autoProbeTimer: DispatchSourceTimer?
    private static let autoProbeInterval: TimeInterval = 30

    static func startAutoProbe(interval: TimeInterval = autoProbeInterval) {
        lock.lock()
        if autoProbeTimer != nil { lock.unlock(); return }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(2))
        timer.setEventHandler {
            Task { await autoProbeTick() }
        }
        timer.resume()
        autoProbeTimer = timer
        lock.unlock()

        // 退到后台就停（省电、省流量）；回前台**立刻重启**。
        // 原实现只在退后台时停，注释说「回前台由下次 refresh() 重新拉起」，
        // 但 refresh() 并不是每次回前台都跑 —— 用户从后台回来后自动选线一直停着，
        // 这就是「自动切换不会弄」的第二个根因。
        if !autoProbeObserversInstalled {
            autoProbeObserversInstalled = true
            NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
            ) { _ in stopAutoProbe() }
            NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
            ) { _ in
                // 回前台再补一次即时重评：30 秒的周期还没到，但网络路径可能已经换了。
                Task {
                    await APIClient.reevaluateLinesIfStale(reason: "回前台(周期测速)")
                    startAutoProbe()
                }
            }
        }
    }

    /// 前后台观察者只装一次；每次 start 都装会让 stop 通知重复堆积。
    private static var autoProbeObserversInstalled = false

    static func stopAutoProbe() {
        lock.lock()
        let timer = autoProbeTimer
        autoProbeTimer = nil
        lock.unlock()
        timer?.cancel()
    }

    private static func autoProbeTick() async {
        let cloud = cloudLines
        guard !cloud.isEmpty else { return }
        // 内置 + 云端一起测：bootstrap 那两条也要有实时 RTT，冷启动才不会挑错。
        await probeAndRecord(merge(builtIn: APIClient.bootstrapLines, cloud: cloud))
        // 自动模式：把最快的一条落到首选（不覆盖用户手动选择，只在该模式下生效）。
        if APIClient.autoLineEnabled, let fastest = rankByLatency(cloud).first, !fastest.base.isEmpty {
            APIClient.promoteAutoLine(fastest.id)
        }
    }

    /// 综合评分：`延迟 × (1 + 负载率)`。
    /// 用户要求「还要根据服务器负载去搞」——只看延迟会把请求堆到一台快但已经跑满的机器上。
    /// 负载率 = load5 / cpus（≥1 视为满载，最多按 2 倍延迟算，不让它彻底出局）。
    static func score(_ s: (rtt: Int, busy: Bool, load5: Double, cpus: Int)) -> Double {
        let cores = max(1, s.cpus)
        let rate = min(1.0, max(0.0, s.load5 / Double(cores)))
        return Double(max(1, s.rtt)) * (1.0 + rate)
    }

    // MARK: - 负载均衡分流（2026-12-14）

    /// 匿名（未登录）设备的分流键。**只生成一次**并落盘。
    /// 每次现生成 `UUID()` 等于「每次冷启动换一台机器」，比分流本身更让人困惑。
    private static let anonBalanceKeyDefaultsKey = "aevisAnonBalanceKey"

    /// 「两边都过 60% 就平衡分流」用的分流键。
    ///
    /// 用户口径（2026-12-14 拍板）：A 过 60% 就把 A 的人分到 B，B 过 60% 就分到 A，
    /// 两边都过 60% 就「两边平衡分流」。要做到这一点，同一账号必须**永远**落同一条线 ——
    /// 分流键因此取**账号维度**，而不是随机数。
    ///
    /// 为什么直接读 `UserDefaults["email"]` 而不读 `Session.shared.email`：
    /// 本函数会在周期测速的后台队列（`autoProbeTick` → `rankByLatency`）里被调用，
    /// 没必要为拿一个字符串去碰 `Session` 这个 `ObservableObject` 的 `@Published` 属性。
    /// 键名与 `Session.init` / `Session.save` 写的是同一个（"email"），值等价。
    /// 邮箱归一化交给 `AccountScope.shortKey`（与本机数据分目录用的是同一套算法）。
    private static var balanceKey: String {
        let email = (UserDefaults.standard.string(forKey: "email") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if !email.isEmpty { return "u:" + AccountScope.shortKey(forEmail: email) }

        let d = UserDefaults.standard
        if let saved = d.string(forKey: anonBalanceKeyDefaultsKey), !saved.isEmpty {
            return "d:" + saved
        }
        let fresh = UUID().uuidString
        d.set(fresh, forKey: anonBalanceKeyDefaultsKey)
        return "d:" + fresh
    }

    /// 两边都过 60% 时的均衡分流键（FNV-1a 64）。
    ///
    /// ⚠️ **不能用 `String.hashValue`**：Swift 的哈希种子每个进程随机，
    /// 同一账号冷启动会算出不同的值、换一台机器，用户看到的就是「服务器老在跳」。
    /// 这里用纯函数散列，跨进程、跨版本、跨设备都稳定。
    static func balanceHash(_ key: String) -> Int {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return Int(h & 0x7fff_ffff_ffff_ffff)
    }

    /// 按 `/v1/ping` 实测结果排序：**非 busy 的按 RTT 升序在前，busy 的排到后面（不删除）**；
    /// 不可达的仍从候选里剔除（连不通的地址只会让回落白等一个超时，比误报更糟）。
    /// 同 RTT / 同 busy 按原序，稳定不跳。
    /// 例外：**全线都 busy 时按账号轮转首选**（见下方 2026-12-14 注释），否则所有人都挤最快那台。
    static func rankByLatency(_ lines: [APIClient.Line]) -> [APIClient.Line] {
        guard !lines.isEmpty else { return [] }
        // 分流键在拿锁**之前**算：它要读 UserDefaults（可能落一次盘），
        // 不该占着 `lock` 让测速 / 换线排队等。
        let key = balanceKey
        lock.lock()
        defer { lock.unlock() }
        let sorted = lines.enumerated()
            .filter { pingState[$0.element.id] != nil }
            .sorted { a, b in
                let sa = pingState[a.element.id]!
                let sb = pingState[b.element.id]!
                if sa.busy != sb.busy { return !sa.busy }
                let qa = score(sa), qb = score(sb)
                if qa != qb { return qa < qb }
                if sa.rtt != sb.rtt { return sa.rtt < sb.rtt }
                return a.offset < b.offset
            }
            .map { $0.element }

        // 2026-12-14 用户拍板：「如果两个都 60 负载率那么就两边平衡分流」。
        //
        // 全线都 busy（每台都过了 60%）时，「谁快」已经不该决定首选：
        // 再按 RTT 排，结果会是**所有**账号都首选最快那台，把已经过载的机器推到更满，
        // 另一台反而空着 —— 这正是用户看到的「一边挤爆一边闲着」。
        // 改成按账号轮转：约一半账号首选 A、另一半首选 B，两边各扛一半。
        //
        // 只改**首选顺序**，不删线、不动 `busy` 语义：被转到后面的线仍是失败回落的候选，
        // 首选那条挂了照样往下走。`count == 1` 时不轮转（取模只可能得 0，白拷一次数组）。
        guard sorted.count > 1,
              sorted.allSatisfy({ pingState[$0.id]?.busy == true }) else {
            return sorted
        }
        let shift = balanceHash(key) % sorted.count
        guard shift > 0 else { return sorted }
        return Array(sorted[shift...]) + Array(sorted[..<shift])
    }

    // MARK: - 缓存

    private static func store(_ lines: [APIClient.Line], features: [String: Bool], synced: Bool = false,
                              announcement: String = "") {
        let rows: [[String: String]] = lines.map {
            ["id": $0.id, "name": $0.name, "base": $0.base]
        }
        if let data = try? JSONSerialization.data(withJSONObject: rows) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
        var featureAny: [String: Any] = [:]
        for (k, v) in features { featureAny[k] = v }
        if let data = try? JSONSerialization.data(withJSONObject: featureAny) {
            UserDefaults.standard.set(data, forKey: featureCacheKey)
        }
        // 2.8：线路配置也进统一硬缓存。UserDefaults 是轻量备份，
        // 换机 / 重装后 Documents 还在时能从这里恢复，不必等网络。
        // features 和 lines 放同一个 .lineConfig，避免为开关新增 HardCache 枚举值。
        // 2026-12-01：公告一起存（服务端下发的文案不需要客户端发版）。
        HardCache.saveJSON(.lineConfig, ["lines": rows, "features": featureAny,
                                        "announcement": announcement])
        // 只有服务端真的下发了 features，才把开关交给它管；否则维持「全开」兼容态。
        if synced { UserDefaults.standard.set(true, forKey: featureSyncKey) }
        lock.lock()
        memo = lines
        memoFeatures = features
        if synced { memoFeatureSynced = true }
        maintenanceStorage = announcement
        lock.unlock()
    }

    private static func loadCache() -> [APIClient.Line] {
        guard let data = UserDefaults.standard.data(forKey: cacheKey),
              let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: String]]
        else {
            // 2.8：UserDefaults 被清掉（重装 / 手动重置）时，从统一硬缓存救回来。
            guard let json = HardCache.cachedJSON(.lineConfig) else { return [] }
            let restored = parse(json: json)
            // 公告只在冷启动读盘时恢复一次（它不影响线路，失败也无所谓）
            lock.lock()
            maintenanceStorage = parseAnnouncement(json)
            lock.unlock()
            return restored
        }
        var out: [APIClient.Line] = []
        for row in rows {
            guard let base = normalizeBase(row["base"]), let id = row["id"], !id.isEmpty else { continue }
            out.append(APIClient.Line(
                id: id,
                name: row["name"].flatMap { $0.isEmpty ? nil : $0 } ?? "线路",
                base: base,
                // 与 `parse(json:)` 同口径：按 host 白名单推导，不从缓存里读（缓存可能被改）
                pinning: APIClient.requiresPinning(base: base),
                note: ""
            ))
        }
        return out
    }

    /// 清空云端缓存（状态页「重置线路」用；也让下次启动必然重新拉一遍）。
    static func clear() {
        UserDefaults.standard.removeObject(forKey: cacheKey)
        UserDefaults.standard.removeObject(forKey: featureCacheKey)
        UserDefaults.standard.removeObject(forKey: featureSyncKey)   // 回到「全开」兼容态，下次启动重新拉
        HardCache.remove(.lineConfig)   // 2.8：两个缓存一起清，否则重置后又被硬缓存救回来
        lock.lock()
        memo = []
        memoFeatures = [:]
        memoFeatureSynced = nil
        pingState = [:]
        handshakeState = [:]
        maintenanceStorage = ""
        lock.unlock()
    }

    // MARK: - 合并 / 规整

    /// 内置在前、云端在后，按 `base` 去重（内置优先，保住 `pinning` 等本地语义）。
    static func merge(builtIn: [APIClient.Line], cloud: [APIClient.Line]) -> [APIClient.Line] {
        var seen = Set<String>()
        var out: [APIClient.Line] = []
        for l in builtIn {
            let key = normalizeBase(l.base) ?? l.id
            if seen.contains(key) { continue }
            seen.insert(key)
            out.append(l)
        }
        for l in cloud {
            guard let key = normalizeBase(l.base) else { continue }
            if seen.contains(key) { continue }     // 云端重复下发了内置的那两条 → 忽略
            seen.insert(key)
            out.append(l)
        }
        return out
    }

    /// 由 base 派生一个**确定性**的短 key（同一地址永远得到同一个值）。
    ///
    /// 为什么不用 `hashValue`：Swift 的 `hashValue` 每次进程启动都会变（加了随机种子），
    /// 拿它当持久化 id 会让用户选过的线路每次冷启动都"失效"。
    /// 这里用 31 进制滚动散列，纯函数、跨进程稳定。
    static func stableKey(_ s: String) -> String {
        var h: UInt32 = 5381
        for b in s.utf8 {
            h = (h &* 31) &+ UInt32(b)
        }
        return String(h, radix: 36)
    }

    /// 地址规整：去空白、去末尾 `/`、必须 http(s)。不合法返回 nil。
    static func normalizeBase(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return nil
        }
        while s.hasSuffix("/") { s.removeLast() }
        let lower = s.lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://") else { return nil }
        // 只剩协议头（"https://"）也算无效
        guard s.count > 8 else { return nil }
        return s
    }

    /// 宽松布尔：真 bool / 1-0 / "true"-"false" 都认。
    private static func boolValue(_ any: Any?) -> Bool? {
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber { return n.boolValue }
        if let s = any as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if t == "true" || t == "1" || t == "yes" { return true }
            if t == "false" || t == "0" || t == "no" { return false }
        }
        return nil
    }

    /// 宽松数值：NSNumber / 数字字符串都认。
    private static func doubleValue(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
}

/// 模型列表 / 模型状态的轻量本地缓存（2026-12-11）。
///
/// 背景：用户反馈「模型列表啥的比较卡」。根因是每次进角色设置 / 服务器状态页都要
/// 同步等两轮网络（`/v1/llm/models` + `/v1/models/status`），状态接口在慢线路上要等
/// 8 秒；滚动时每行还会重复解析状态。这两个接口都是**公开只读**数据，
/// 没有账号资产语义，不需要走 `HardCache` 的签名 / 门禁那套重机制。
///
/// 设计：
/// - `UserDefaults` 存 JSON + 时间戳，读永远同步、不抛错；
/// - 缓存只负责「第一帧立刻有内容」，网络回来后覆盖；失败时保留旧值，不白屏；
/// - TTL 只用于判定「能不能跳过网络」：模型清单 5 分钟（很少变）、状态 60 秒（监控 60s 一探）。
///   过期缓存依然可以拿来先渲染（stale-while-revalidate），只是不能复用它当最终结论。
enum ModelStatusCache {

    private static let modelsKey = "aevisModelListCacheV1"
    private static let modelsAtKey = "aevisModelListCacheAtV1"
    private static let statusKey = "aevisModelStatusCacheV1"
    private static let statusAtKey = "aevisModelStatusCacheAtV1"

    static let modelsTTL: TimeInterval = 300
    static let statusTTL: TimeInterval = 60

    // MARK: - 模型清单

    /// 只返回 TTL 内的清单；过期一律 nil（调用方仍可以先读 `staleModels()`）。
    static func cachedModels() -> APIClient.LLMModelList? {
        guard fresh(modelsAtKey, ttl: modelsTTL),
              let json = readJSON(modelsKey) else { return nil }
        return decodeModels(json)
    }

    /// 不看时间的旧清单：只用于「先画出来，网络后台再刷」，绝不作为最终结论。
    static func staleModels() -> APIClient.LLMModelList? {
        guard let json = readJSON(modelsKey) else { return nil }
        return decodeModels(json)
    }

    static func saveModels(_ list: APIClient.LLMModelList) {
        let rows: [[String: Any]] = list.models.map {
            ["id": $0.id, "label": $0.label, "note": $0.note, "billing": $0.billing,
             "isDefault": $0.isDefault, "estPointsPerMsg": $0.estPointsPerMsg]
        }
        saveJSON(["defaultID": list.defaultID, "models": rows], key: modelsKey, at: modelsAtKey)
    }

    // MARK: - 模型状态（/v1/models/status 原始 JSON）

    static func cachedStatusJSON(maxAge: TimeInterval = statusTTL) -> [String: Any]? {
        guard fresh(statusAtKey, ttl: maxAge) else { return nil }
        return readJSON(statusKey)
    }

    /// 过期也读：用于第一帧渲染，网络回来后立刻覆盖。
    static func staleStatusJSON() -> [String: Any]? { readJSON(statusKey) }

    static func saveStatusJSON(_ json: [String: Any]) {
        saveJSON(json, key: statusKey, at: statusAtKey)
    }

    static func clear() {
        let d = UserDefaults.standard
        d.removeObject(forKey: modelsKey); d.removeObject(forKey: modelsAtKey)
        d.removeObject(forKey: statusKey); d.removeObject(forKey: statusAtKey)
    }

    // MARK: - 内部

    private static func fresh(_ atKey: String, ttl: TimeInterval) -> Bool {
        let at = UserDefaults.standard.double(forKey: atKey)
        guard at > 0 else { return false }
        return Date().timeIntervalSince1970 - at <= ttl
    }

    private static func readJSON(_ key: String) -> [String: Any]? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        return json
    }

    private static func saveJSON(_ json: [String: Any], key: String, at atKey: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return }
        let d = UserDefaults.standard
        d.set(data, forKey: key)
        d.set(Date().timeIntervalSince1970, forKey: atKey)
    }

    private static func decodeModels(_ json: [String: Any]) -> APIClient.LLMModelList? {
        let rows = json["models"] as? [[String: Any]]
        guard let rows else { return nil }
        let models: [APIClient.LLMModel] = rows.compactMap { r in
            guard let id = r["id"] as? String, !id.isEmpty else { return nil }
            return APIClient.LLMModel(
                id: id,
                label: (r["label"] as? String) ?? id,
                note: (r["note"] as? String) ?? "",
                billing: (r["billing"] as? String) ?? "",
                isDefault: (r["isDefault"] as? Bool) ?? false,
                estPointsPerMsg: (r["estPointsPerMsg"] as? NSNumber)?.doubleValue ?? 0
            )
        }
        guard !models.isEmpty else { return nil }
        let declared = (json["defaultID"] as? String) ?? ""
        let defaultID = declared.isEmpty
            ? (models.first(where: { $0.isDefault })?.id ?? models[0].id)
            : declared
        return APIClient.LLMModelList(defaultID: defaultID, models: models)
    }
}
