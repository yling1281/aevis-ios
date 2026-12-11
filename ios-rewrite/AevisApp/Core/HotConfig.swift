import Foundation

/// 统一热更新配置中心（2026-12-11）
///
/// 服务端 `/v1/app/hotcfg/version` 是极轻量的版本号端点，客户端前台每 8 秒轮询一次；
/// 版本变了才拉 `/v1/app/hotcfg` 全量（四类支付模板 + 开关），落 HardCache。
///
/// 设计要点：
/// - **fail-open**：拉不到就沿用上次缓存；从没有缓存时各模板返回空，UI 走原有接口数据。
/// - 轮询只在**前台**跑（AppGate 场景切换时启停），后台不耗电。
/// - 版本号相同 = 不发第二个请求（省流量）。
/// - 拉到新配置发 `.hotConfigDidChange` 通知，页面监听即可刷新。
enum HotConfig {

    /// 配置变化通知（UI 监听它重绘）
    static let didChangeNotification = Notification.Name("aevis.hotConfigDidChange")

    private static let versionKey = "aevis.hotcfg.ver"
    private static let lock = NSLock()
    private static var pollTimer: DispatchSourceTimer?
    private static var lastVer: Int = UserDefaults.standard.integer(forKey: versionKey)

    // MARK: - 对外读取（同步，走内存/缓存，永不阻塞）

    /// 商品/价格模板（数组）。空数组 = 沿用服务端商品接口数据。
    static func goods() -> [[String: Any]] {
        (payload()["goods"] as? [[String: Any]]) ?? []
    }

    /// 渠道开关模板（对象：key → {enabled,priority,maxCents,note} 或 bool）。
    static func channels() -> [String: Any] {
        (payload()["channels"] as? [String: Any]) ?? [:]
    }

    /// 支付方案模板（对象：{active, plans:[...]}）。
    static func payPlan() -> [String: Any] {
        (payload()["payPlan"] as? [String: Any]) ?? [:]
    }

    /// 支付页样式/文案模板。
    static func payStyle() -> [String: Any] {
        (payload()["payStyle"] as? [String: Any]) ?? [:]
    }

    /// 某个渠道是否启用。模板没配该渠道 = true（沿用服务端现有渠道）。
    static func channelEnabled(_ key: String) -> Bool {
        let ch = channels()
        guard let v = ch[key] else { return true }
        if let b = v as? Bool { return b }
        if let o = v as? [String: Any], let b = o["enabled"] as? Bool { return b }
        return true
    }

    static func currentVersion() -> Int {
        lock.lock(); defer { lock.unlock() }
        return lastVer
    }

    private static func payload() -> [String: Any] {
        HardCache.cachedJSON(.hotcfg) ?? [:]
    }

    // MARK: - 轮询

    /// App 进入前台时调用：立刻拉一次，然后每 `interval` 秒查版本号。
    static func startPolling(interval: TimeInterval = 8) {
        lock.lock()
        if pollTimer != nil { lock.unlock(); return }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 1, repeating: interval)
        timer.setEventHandler { Task { await tick() } }
        pollTimer = timer
        timer.resume()
        lock.unlock()
    }

    /// App 退后台时调用，停止轮询。
    static func stopPolling() {
        lock.lock()
        let t = pollTimer
        pollTimer = nil
        lock.unlock()
        t?.cancel()
    }

    /// 立即拉一次（冷启动 / 手动刷新用）。
    static func refreshNow() async {
        await tick(force: true)
    }

    private static func tick(force: Bool = false) async {
        // 1) 查版本号（极轻）
        var ver = 0
        for line in APIClient.bootstrapLines {
            guard let r = await APIClient.rawGet("/v1/app/hotcfg/version", line: line, timeout: 3),
                  (200..<400).contains(r.status),
                  let obj = (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any],
                  let data = obj["data"] as? [String: Any],
                  let v = data["ver"] as? Int
            else { continue }
            ver = v
            break
        }
        if ver <= 0 { return }

        lock.lock()
        let same = (ver == lastVer)
        lock.unlock()
        if same && !force { return }

        // 2) 版本变了，拉全量
        for line in APIClient.bootstrapLines {
            guard let r = await APIClient.rawGet("/v1/app/hotcfg?ver=\(lastVer)", line: line, timeout: 4),
                  (200..<400).contains(r.status),
                  let obj = (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any],
                  let data = obj["data"] as? [String: Any]
            else { continue }
            // changed=false 说明服务端认为版本一致，无需更新
            if let changed = data["changed"] as? Bool, changed == false {
                lock.lock(); lastVer = ver; lock.unlock()
                UserDefaults.standard.set(ver, forKey: versionKey)
                return
            }
            // 落缓存（整包 data：含 ver/goods/channels/payPlan/payStyle）
            HardCache.saveJSON(.hotcfg, data)
            lock.lock(); lastVer = ver; lock.unlock()
            UserDefaults.standard.set(ver, forKey: versionKey)
            await MainActor.run {
                NotificationCenter.default.post(name: didChangeNotification, object: nil)
            }
            return
        }
    }
}
