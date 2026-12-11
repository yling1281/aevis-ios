import Foundation

/// 热更新配置的**读取门面**（2026-12-11 第二次改造）。
///
/// 原来的实现是「前台每 8 秒查 `/v1/app/hotcfg/version`，版本变了才拉 `/v1/app/hotcfg` 全量」。
/// 用户改口径了：「一到两秒、两到三秒就去云端拉取一次 JSON，拉取一次就是所有配置」——
/// 所以**轮询已经搬到 `AppBootstrap`（`/v1/app/bootstrap`，2 秒 / 维护期 1 秒）**，
/// 热配置只是那份全量 payload 里的一个字段（`hotcfg` + `hotcfg_ver`）。
///
/// 这里不再有任何定时器、不再发任何请求（**不要**再写回两套轮询），
/// 只负责把 `BootstrapStore` 里的快照读成一个方便调用的形状：
/// - **fail-open**：没有快照 / 没有 `hotcfg` 字段时各模板返回空，UI 走原有接口数据；
/// - 数据源唯一：`AppBootstrap.snapshot.hotcfg`。
///
/// 保留全部对外方法（签名不变），调用方一行都不用改。
enum HotConfig {

    /// 配置变化通知（UI 监听它重绘）。别名到 bootstrap 的通知，语义已经统一。
    static let didChangeNotification = BootstrapStore.didChangeNotification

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

    /// 热配置版本号（服务端 `hotcfg_ver`）。没拿到 = 0。
    static func currentVersion() -> Int {
        BootstrapStore.snapshot?.hotcfgVer ?? 0
    }

    /// 热配置四件套原样（`goods` / `channels` / `payPlan` / `payStyle`）。
    private static func payload() -> [String: Any] {
        BootstrapStore.snapshot?.hotcfg ?? [:]
    }

    // MARK: - 轮询（已并入 AppBootstrap，这里只做转发，保持老调用点可用）

    /// 老调用点：开始轮询。现在等于「启动全量配置轮询」，周期由 `AppBootstrap` 决定
    /// （正常 2 秒 / 维护期 1 秒），`interval` 参数**不再生效**，仅为签名兼容保留。
    static func startPolling(interval: TimeInterval = 2) {
        _ = interval
        Task { @MainActor in AppBootstrap.shared.start() }
    }

    /// 老调用点：停止轮询（进后台必须停）。
    static func stopPolling() {
        Task { @MainActor in AppBootstrap.shared.stop() }
    }

    /// 老调用点：立刻拉一次全量配置。
    static func refreshNow() async {
        await AppBootstrap.shared.refreshNow()
    }
}
