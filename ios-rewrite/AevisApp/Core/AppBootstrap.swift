import Foundation
import Combine

// MARK: - 全量配置快照

/// `/v1/app/bootstrap` 的一份**全量**配置快照（2026-12-11）。
///
/// 用户原话：「差不多一到两秒，两到三秒就去云端拉取一次 JSON，拉取一次就是所有配置，
/// 什么这些开关啊，更新啊，服务器是否维修啊」。所以客户端只认这一份数据：
/// **功能开关 / 更新 / 维护 / 热配置（商品·渠道·支付方案·支付样式）全在里头**，
/// 不再分别轮询 `/v1/app/hotcfg/version`（8 秒）、`/v1/app/config`、`/v1/app/update`。
///
/// 字段缺省一律落到「安全的默认值」，这里不抛错、不拦截：
/// - `features == nil` = 后台**从来没配过**开关 → 全部按开（不是全关，见 `AevisHosts.featureEnabled`）；
/// - `features` 存在但没列某个 key = 那个模块关掉（后台配过，就是不下这条命令）。
struct AppBootstrapSnapshot {
    /// 服务端配置指纹。下一次请求带 `?v=` 给它，没变化时服务端只回 `{v, changed:false}`。
    var v: String = ""
    /// 本次是不是一次真正的内容变化（`changed:false` = 只刷新了指纹）。
    var changed: Bool = true
    /// 服务端时间（展示用，不参与任何判定）。
    var serverTime: String = ""
    /// 门禁放行标记。缺省按放行 —— 真正的拦截由维护 / 门禁接口负责。
    var allow: Bool = true

    var maintenance: Bool = false
    var maintenanceTitle: String = ""
    var maintenanceText: String = ""
    var maintenanceEndsAt: String = ""

    var update: Bool = false
    var force: Bool = false
    var latest: String = ""
    var minVersion: String = ""
    var notes: String = ""
    var url: String = ""
    var size: Int = 0
    var md5: String = ""

    var noticeTitle: String = ""
    var noticeBody: String = ""
    var noticeID: String = ""

    /// `nil` = 服务端整个没下发 `features` 这个键（后台没配过 → 全部按开）。
    var features: [String: Bool]?
    /// 云端线路的**地址串**（`line_urls` 优先，否则从对象数组 `lines` 里取 `base`）。
    /// 不参与排序，排序永远由本地实测决定。
    var lines: [String] = []
    /// `/v1/app/config` 时代的公告文案（兼容保留）。
    var announcement: String = ""

    /// 热配置四件套：`goods` / `channels` / `payPlan` / `payStyle`。
    var hotcfg: [String: Any] = [:]
    var hotcfgVer: Int = 0

    /// 落盘时刻（Unix 秒）。冷启动读盘时用来判断这份快照有多旧。
    var savedAt: Double = 0
}

// MARK: - 跨线程读取入口

/// 快照的**唯一**存放点（带锁，任何线程都能同步读）。
///
/// 为什么不放在 `AppBootstrap` 里：`AevisHosts.featureEnabled` / `HotConfig.goods()` 都是
/// **非 MainActor 的 static 函数**（视图、后台线程都会直接读），而 `AppBootstrap` 是
/// `@MainActor` 的 `ObservableObject` —— 那边的 static 成员带 actor 隔离，读一次就得
/// `await`，等于为了读一个 Bool 跳一次 actor。所以数据放这个普通 enum 里，
/// `AppBootstrap` 只负责「拉、存、通知 UI 重绘」。
enum BootstrapStore {
    /// 配置变化通知（UI 监听它重绘）。
    static let didChangeNotification = Notification.Name("aevis.bootstrapDidChange")

    private static let lock = NSLock()
    private static var storage: AppBootstrapSnapshot?

    static var snapshot: AppBootstrapSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    static func set(_ value: AppBootstrapSnapshot?) {
        lock.lock()
        storage = value
        lock.unlock()
    }
}

// MARK: - 轮询器

/// 前台每 2 秒拉一次**全量** `/v1/app/bootstrap`（维护期 1 秒，失败 2→4→6→8 秒退避）。
///
/// 三条硬约束：
/// 1. **只在前后台切换处启停**（`AevisApp` 的 `scenePhase`）：进后台必须 `stop()`，
///    2 秒一次的全量 JSON 绝不能在后台跑。
/// 2. **整份 payload 落 `HardCache.cachedJSON(.bootstrap)`**：冷启动先读磁盘快照顶上第一帧，
///    再去请求；任何字段读不到就用缓存里的旧值，不白屏、不回退成「全关」。
/// 3. **失败不覆盖快照**：半截响应（缺字段）会被 `parse` 直接丢掉，宁可等下一轮。
///
/// 请求走 `APIClient.rawGet(path, line:timeout:)` —— 与 `HotConfig` 一致，逐条 bootstrap 线路
/// 裸发，不走「线路表回落」（线路表本身还没定型时用 `request` 会成环）。
@MainActor
final class AppBootstrap: ObservableObject {
    static let shared = AppBootstrap()

    /// 正常节奏（用户要求「一到两秒」）。
    static let activeInterval: TimeInterval = 2
    /// 维护期间的节奏：维护页要尽快感知「结束了」，所以加密到 1 秒。
    static let maintenanceInterval: TimeInterval = 1
    /// 失败退避的封顶值（2 → 4 → 6 → 8，成功立刻回 2）。
    static let maxBackoff: TimeInterval = 8
    /// 单次请求超时。2 秒一次节奏下，超时不能再比间隔长太多。
    static let requestTimeout: TimeInterval = 3
    /// 磁盘快照「强阻断字段」的可信窗口：超过这个岁数就别再用它顶维护 / 更新。
    static let staleBlockWindow: TimeInterval = 600

    /// 每次成功应用新快照 +1，驱动 SwiftUI 重绘。
    @Published private(set) var revision: Int = 0
    /// 用户在本轮维护里点了「我知道了」。维护恢复后自动清零（下次维护会重新弹）。
    @Published private(set) var maintenanceDismissed: Bool = false

    private var loop: Task<Void, Never>?
    private var running = false
    private var diskLoaded = false
    private var changeHandlers: [(AppBootstrapSnapshot) -> Void] = []
    /// 更新信息是不是**本类**写进 `AppUpdateCenter` 的（是才允许由本类收掉）。
    private var updateApplied = false
    /// 上次落盘时刻。2 秒一次的全量 payload 不能每轮都写盘（闪存寿命 / 耗电），
    /// 只有内容真变了才立刻写，没变化时最多每 5 分钟刷一次时间戳。
    private var lastPersistAt: Double = 0

    private init() {}

    // MARK: - 读（主线程；视图直接用）

    var snapshot: AppBootstrapSnapshot? { BootstrapStore.snapshot }

    var features: [String: Bool]? { snapshot?.features }

    /// 维护中。为 true 时根视图整页覆盖（见 `AevisApp.bootstrapMaintenanceLayer`）。
    var maintenance: Bool { snapshot?.maintenance ?? false }
    /// 维护标题（可能为空，UI 用「服务器正在维修」兜底）。
    var maintenanceTitle: String { snapshot?.maintenanceTitle ?? "" }
    var maintenanceText: String { snapshot?.maintenanceText ?? "" }
    /// 预计恢复时间（空则不显示该行）。
    var maintenanceEndsAt: String { snapshot?.maintenanceEndsAt ?? "" }
    /// 维护层是否该显示：维护中 **且** 用户没在本轮手动关掉。
    var maintenanceVisible: Bool { maintenance && !maintenanceDismissed }

    var update: Bool { snapshot?.update ?? false }
    var force: Bool { snapshot?.force ?? false }
    var latest: String { snapshot?.latest ?? "" }
    var url: String { snapshot?.url ?? "" }
    var notes: String { snapshot?.notes ?? "" }
    var lines: [String] { snapshot?.lines ?? [] }
    var noticeTitle: String { snapshot?.noticeTitle ?? "" }
    var noticeBody: String { snapshot?.noticeBody ?? "" }
    var noticeID: String { snapshot?.noticeID ?? "" }
    /// 公告三件套（标题 / 正文 / id）。空串 = 没有公告。
    var notice: (title: String, body: String, id: String) {
        (noticeTitle, noticeBody, noticeID)
    }
    var hotcfg: [String: Any] { snapshot?.hotcfg ?? [:] }
    var hotcfgVer: Int { snapshot?.hotcfgVer ?? 0 }

    /// 某个功能开关是否开。与 `AevisHosts.featureEnabled` 同一口径。
    func featureEnabled(_ name: String) -> Bool {
        Self.featureEnabled(in: snapshot, name: name)
    }

    /// 统一的开关语义（静态版给非 MainActor 的调用方复用）。
    static func featureEnabled(in snap: AppBootstrapSnapshot?, name: String) -> Bool {
        guard let snap else { return true }        // 没快照 → 不拦（原逻辑兜底在 AevisHosts）
        guard let f = snap.features else { return true }   // 后台没配过 → 全部按开
        return f[name] ?? false                    // 配过但没这一项 → 关
    }

    /// 注册「配置变了」回调（回调在主线程执行）。
    func onChange(_ handler: @escaping (AppBootstrapSnapshot) -> Void) {
        changeHandlers.append(handler)
    }

    /// 用户点「我知道了」：本轮维护不再弹。
    func dismissMaintenance() {
        maintenanceDismissed = true
    }

    // MARK: - 启停

    /// 进前台：先拿磁盘快照顶上第一帧，再起 2 秒循环（重复调用幂等）。
    func start() {
        guard !running else { return }
        running = true
        loadDiskSnapshotIfNeeded()
        loop?.cancel()
        loop = Task { [weak self] in
            // 显式 `return`：保证闭包是 Void，`Task<Void, Never>` 才对得上
            guard let self else { return }
            await self.runLoop()
        }
    }

    /// 进后台：必须停。
    func stop() {
        running = false
        loop?.cancel()
        loop = nil
    }

    /// 立刻拉一次（回前台 / 冷启动 / 门禁刷新后补一刀）。
    func refreshNow() async {
        loadDiskSnapshotIfNeeded()
        _ = await fetchOnce()
    }

    // MARK: - 循环

    private func runLoop() async {
        var failures = 0
        while !Task.isCancelled {
            let ok = await fetchOnce()
            if Task.isCancelled { return }
            let wait: TimeInterval
            if ok {
                failures = 0
                // 成功立刻回到正常节奏；维护期 1 秒（要尽快看到「维护结束」）
                wait = maintenance ? Self.maintenanceInterval : Self.activeInterval
            } else {
                failures += 1
                // 2 → 4 → 6 → 8，封顶 8 秒
                wait = min(Self.maxBackoff,
                           Self.activeInterval * Double(failures))
            }
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
    }

    /// 拉一次。返回 true = 拿到了可信响应（含「没变化」）。
    @discardableResult
    private func fetchOnce() async -> Bool {
        let version = AppGate.appVersion
        let build = AppGate.appBuild
        let ver = version.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? version
        var path = "/v1/app/bootstrap?platform=ios&version=\(ver)&build=\(build)&channel=beta"
        if let last = snapshot?.v, !last.isEmpty { path += "&v=\(last)" }

        // 2026-12-14：带上登录态（匿名也能拉，只是服务端不会附带 proactive 指令）
        let bearer = Session.shared.token ?? ""
        for line in APIClient.bootstrapLines {
            guard let r = await APIClient.rawGet(path, line: line, timeout: Self.requestTimeout,
                                                 bearer: bearer),
                  (200..<400).contains(r.status),
                  let obj = (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any]
            else { continue }
            // 业务码：`code:200` 才是成功（0 也放行，兼容老接口）
            if let code = Self.intValue(obj["code"]), code != 200, code != 0 {
                NSLog("[Bootstrap] 业务码 \(code)，换下一条线路")
                continue
            }
            let data = AppJSON.unwrap(obj)

            // 2026-12-14：服务端「有主动消息未读」指令 —— 每次 bootstrap（含 changed:false）
            // 都可能带 `proactive:{unread, latest, items}`；不进快照/指纹，只用来触发
            // ProactiveCenter 立刻去拉 /v1/proactive/pending（不用等 60 秒轮询）。
            Self.consumeProactiveHint(data["proactive"])

            // 没变化：服务端只回 {v, changed:false}。**不要**拿它覆盖快照，
            // 否则维护 / 开关会被这份「只有两个字段」的响应打回默认值。
            if Self.boolValue(data["changed"]) == false {
                // 手上没有快照时无从「保留」，直接当成功、等服务端下次给全量。
                guard var s = snapshot else { return true }
                let nv = Self.text(data["v"])
                if !nv.isEmpty { s.v = nv }
                let st = Self.text(data["server_time"])
                if !st.isEmpty { s.serverTime = st }
                s.changed = false
                s.savedAt = Date().timeIntervalSince1970
                // 内容没变：只有距上次落盘超过 5 分钟才刷新一次磁盘时间戳，
                // 避免「一切正常」时每 2 秒写一次盘。
                apply(s, persist: shouldTouchDisk(), notify: false)
                return true
            }

            guard let parsed = parse(data) else {
                NSLog("[Bootstrap] 响应里没有可识别的字段，按失败处理（不覆盖快照）")
                continue
            }
            apply(parsed, persist: true, notify: true)
            return true
        }
        return false
    }

    // MARK: - 解析 / 落盘

    /// 消费 `/v1/app/bootstrap` 里的 `proactive` 指令（只在内存里转发，不落盘不参与指纹）。
    private static func consumeProactiveHint(_ any: Any?) {
        guard let d = any as? [String: Any] else { return }
        let unread = intValue(d["unread"]) ?? 0
        let latest = intValue(d["latest"]) ?? 0
        ProactiveCenter.shared.onHint(unread: unread, latest: latest)
    }

    /// 把一份 payload 解成快照。返回 nil = 不像 `/v1/app/bootstrap` 的响应（宁可当失败）。
    ///
    /// 校验只看**内容字段**（`v` / `changed` 不算）：只有 `{v, changed:true}` 这种半截响应
    /// 绝不能当成「全量」，否则维护 / 开关会被默认值（全关、非维护）静默打回去。
    private func parse(_ d: [String: Any]) -> AppBootstrapSnapshot? {
        let known = ["maintenance", "maintenance_text", "features", "update",
                     "allow", "lines", "line_urls", "hotcfg", "notice_title"]
        guard known.contains(where: { d[$0] != nil }) else { return nil }

        var s = AppBootstrapSnapshot()
        s.v = Self.text(d["v"])
        s.changed = true
        s.serverTime = Self.text(d["server_time"])
        // 缺省放行：真正拦截只认 maintenance / 门禁接口
        s.allow = Self.boolValue(d["allow"]) ?? true

        s.maintenance = Self.boolValue(d["maintenance"]) ?? false
        s.maintenanceTitle = Self.text(d["maintenance_title"])
        s.maintenanceText = Self.text(d["maintenance_text"])
        s.maintenanceEndsAt = Self.text(d["maintenance_ends_at"])

        s.update = Self.boolValue(d["update"]) ?? false
        s.force = Self.boolValue(d["force"]) ?? false
        s.latest = Self.text(d["latest"])
        s.minVersion = Self.text(d["minVersion"])
        if s.minVersion.isEmpty { s.minVersion = Self.text(d["min_version"]) }
        s.notes = Self.text(d["notes"])
        s.url = Self.text(d["url"])
        // `size` / `md5`：服务端不现算包大小，线上**恒为 0 / ""**。
        // 只做原样透传，绝不能拿它们判断「要不要更新」或显示体积。
        s.size = Self.intValue(d["size"]) ?? 0
        s.md5 = Self.text(d["md5"])

        s.noticeTitle = Self.text(d["notice_title"])
        s.noticeBody = Self.text(d["notice_body"])
        s.noticeID = Self.text(d["notice_id"])

        s.features = Self.parseFeatures(d["features"])
        s.lines = Self.parseLines(urls: d["line_urls"], rows: d["lines"])
        s.announcement = Self.text(d["announcement"])

        s.hotcfg = (d["hotcfg"] as? [String: Any]) ?? [:]
        s.hotcfgVer = Self.intValue(d["hotcfg_ver"]) ?? 0
        s.savedAt = Date().timeIntervalSince1970
        return s
    }

    /// `features` 解析。返回 nil = 后台没配过（全部按开）；空对象也按「没配过」处理，
    /// 否则一次误下发 `{}` 会把所有模块一起关掉。
    private static func parseFeatures(_ any: Any?) -> [String: Bool]? {
        guard let raw = any as? [String: Any], !raw.isEmpty else { return nil }
        var out: [String: Bool] = [:]
        for (k, v) in raw {
            if let b = boolValue(v) { out[k] = b }
        }
        return out.isEmpty ? nil : out
    }

    /// 云端线路解析（2026-12-11 按后端实测契约修正）。
    ///
    /// 线上 `lines` 下发的是**对象数组**（与 `/v1/app/config` 一致）：
    /// ```json
    /// "lines":[{"name":"主线路","base":"https://api.lingyan.cyou"}],
    /// "line_urls":["https://api.lingyan.cyou"]
    /// ```
    /// 取值顺序：
    /// 1. `line_urls` 是**非空**字符串数组 → 直接用；
    /// 2. 否则读 `lines`：元素是字符串取本身，是对象取 `base`（空则跳过该条）；
    /// 3. 两者都没有 / 全被过滤 → 空列表（**不覆盖** `AevisHosts` 的线路真源）。
    ///
    /// 注意：这里只做「取地址串」，排序仍由本地实测（`/v1/ping`）决定，
    /// 云端的数组顺序一律忽略 —— 见 `AevisHosts` 的三条硬约束。
    private static func parseLines(urls: Any?, rows: Any?) -> [String] {
        if let list = urls as? [Any] {
            var out: [String] = []
            for row in list {
                guard let s = row as? String else { continue }
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { out.append(t) }
            }
            if !out.isEmpty { return out }
        }
        guard let list = rows as? [Any] else { return [] }
        var out: [String] = []
        for row in list {
            if let s = row as? String {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { out.append(t) }
            } else if let o = row as? [String: Any] {
                let base = text(o["base"])
                let t = base.isEmpty ? text(o["url"]) : base
                if !t.isEmpty { out.append(t) }
            }
        }
        return out
    }

    /// 应用一份快照：存内存 → 落盘 → 通知 UI。
    private func apply(_ snap: AppBootstrapSnapshot, persist: Bool, notify: Bool) {
        BootstrapStore.set(snap)
        if persist {
            // 注意：`saveJSON` 在离线时自己会跳过写，这里不用判断
            HardCache.saveJSON(.bootstrap, Self.dictionary(from: snap))
            lastPersistAt = snap.savedAt
        }
        // 不在维护里就清掉「本轮已关闭」：恢复后再次进入维护要**重新弹**。
        if !snap.maintenance && maintenanceDismissed { maintenanceDismissed = false }
        revision &+= 1
        syncUpdateCenter(snap)
        if notify {
            NotificationCenter.default.post(name: BootstrapStore.didChangeNotification, object: nil)
            for handler in changeHandlers { handler(snap) }
        }
    }

    /// 把更新信息同步给 `AppUpdateCenter`（强制更新弹窗仍由它渲染，不重写一套）。
    ///
    /// 只「加」不「抢」：只有本类写进去的那条，才允许本类撤掉；
    /// `/v1/app/update` 自己查到的结果不会被这里误清。
    private func syncUpdateCenter(_ snap: AppBootstrapSnapshot) {
        let center = AppUpdateCenter.shared
        guard snap.update, !snap.latest.isEmpty || !snap.url.isEmpty else {
            if updateApplied {
                center.latest = nil
                updateApplied = false
            }
            return
        }
        let info = AppUpdateCenter.UpdateInfo(
            current: AppGate.appVersion,
            latest: snap.latest.isEmpty ? AppGate.appVersion : snap.latest,
            force: snap.force,
            notes: snap.notes,
            ipaURL: snap.url,
            otaURL: snap.url,
            installHint: "ipa_manual"
        )
        updateApplied = true
        guard center.latest != info else { return }
        center.dismissed = false
        center.latest = info
    }

    /// 内容没变化的轮次该不该落盘：距上次写入超过 5 分钟才刷一次。
    private func shouldTouchDisk() -> Bool {
        Date().timeIntervalSince1970 - lastPersistAt > 300
    }

    /// 冷启动：磁盘快照先顶上（只做一次）。
    private func loadDiskSnapshotIfNeeded() {
        guard !diskLoaded else { return }
        diskLoaded = true
        guard snapshot == nil, let json = HardCache.cachedJSON(.bootstrap) else { return }
        guard var s = parse(json) else { return }
        if let at = Self.doubleValue(json["savedAt"]), at > 0 { s.savedAt = at }
        // 维护 / 更新是「强阻断」字段：太旧的快照只用来撑开关与热配置，
        // 不用来挡人 —— 免得用户开着 App 过夜，第二天被一份过期维护页拦住。
        if Date().timeIntervalSince1970 - s.savedAt > Self.staleBlockWindow {
            s.maintenance = false
            s.maintenanceTitle = ""
            s.maintenanceText = ""
            s.maintenanceEndsAt = ""
            s.update = false
            s.force = false
        }
        BootstrapStore.set(s)
        revision &+= 1
        syncUpdateCenter(s)
    }

    /// 快照 → 落盘用的字典（`features` 为 nil 时**不写这个键**，保住「没配过 = 全开」的语义）。
    private static func dictionary(from s: AppBootstrapSnapshot) -> [String: Any] {
        var out: [String: Any] = [
            "v": s.v,
            "changed": s.changed,
            "server_time": s.serverTime,
            "allow": s.allow,
            "maintenance": s.maintenance,
            "maintenance_title": s.maintenanceTitle,
            "maintenance_text": s.maintenanceText,
            "maintenance_ends_at": s.maintenanceEndsAt,
            "update": s.update,
            "force": s.force,
            "latest": s.latest,
            "minVersion": s.minVersion,
            "notes": s.notes,
            "url": s.url,
            "size": s.size,
            "md5": s.md5,
            "notice_title": s.noticeTitle,
            "notice_body": s.noticeBody,
            "notice_id": s.noticeID,
            "lines": s.lines,
            "announcement": s.announcement,
            "hotcfg": s.hotcfg,
            "hotcfg_ver": s.hotcfgVer,
            "savedAt": s.savedAt
        ]
        if let f = s.features {
            var any: [String: Any] = [:]
            for (k, v) in f { any[k] = v }
            out["features"] = any
        }
        return out
    }

    // MARK: - 宽松取值

    /// 宽松布尔：真 bool / 1-0 / "true"-"false" 都认；**读不到返回 nil**（这点与 `AppJSON.bool` 不同，
    /// 因为这里要区分「字段不存在」和「字段是 false」）。
    static func boolValue(_ any: Any?) -> Bool? {
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber { return n.boolValue }
        if let s = any as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if t == "true" || t == "1" || t == "yes" { return true }
            if t == "false" || t == "0" || t == "no" { return false }
        }
        return nil
    }

    static func intValue(_ any: Any?) -> Int? {
        if let n = any as? NSNumber { return n.intValue }
        if let i = any as? Int { return i }
        if let s = any as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    static func doubleValue(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let d = any as? Double { return d }
        if let s = any as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    /// 字符串字段：`nil` / `NSNull` / 数字 都尽量转成串，读不到给空串。
    static func text(_ any: Any?) -> String {
        if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = any as? NSNumber { return n.stringValue }
        return ""
    }
}
