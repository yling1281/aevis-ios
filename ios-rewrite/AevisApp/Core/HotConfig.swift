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

    // MARK: - 商城 UI 模板（2026-12-11 用户要求：商城 tab 名称也要热更新）

    /// 一个商城 tab。`key` 是业务标识（`points`/`reset`/`peruse`/`quota`），`label` 是显示名，`icon` 可空。
    /// 三个字段都做了容错解码：后台只写了一半时也不会让整段 `shopUi` 解析失败。
    struct ShopUITab: Decodable {
        let key: String
        let label: String
        let icon: String

        private enum CodingKeys: String, CodingKey { case key, label, icon }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = (try? c.decode(String.self, forKey: .key)) ?? ""
            label = (try? c.decode(String.self, forKey: .label)) ?? ""
            icon = (try? c.decode(String.self, forKey: .icon)) ?? ""
        }
    }

    /// 商城 UI 模板：`hotcfg.shopUi:{ tabs, currency, banners, sort }`。
    /// 契约里 `currency` 是一个对象（`{name, rateText, icon}`）；平铺写 `currencyName` 之类的也认，
    /// 两种形状都解码到同一组属性上，调用方不用关心后台怎么写的。
    struct ShopUI: Decodable {
        let tabs: [ShopUITab]
        /// 货币名（「墨点」）
        let currencyName: String
        /// 换算说明（「1 元 = 100 墨点」）
        let currencyRateText: String
        /// 货币图标名（`inkdot` = 墨点图；空串 = 用 SF Symbol 兜底）
        let currencyIcon: String

        private enum CodingKeys: String, CodingKey {
            case tabs, currency, banners, sort
            case currencyName, currencyRateText, currencyIcon
        }

        private struct Currency: Decodable {
            let name: String?
            let rateText: String?
            let icon: String?
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            tabs = (try? c.decode([ShopUITab].self, forKey: .tabs)) ?? []
            let cur = try? c.decode(Currency.self, forKey: .currency)
            let flatName = (try? c.decode(String.self, forKey: .currencyName)) ?? ""
            let flatRate = (try? c.decode(String.self, forKey: .currencyRateText)) ?? ""
            let flatIcon = (try? c.decode(String.self, forKey: .currencyIcon)) ?? ""
            currencyName = flatName.isEmpty ? (cur?.name ?? "") : flatName
            currencyRateText = flatRate.isEmpty ? (cur?.rateText ?? "") : flatRate
            currencyIcon = flatIcon.isEmpty ? (cur?.icon ?? "") : flatIcon
        }
    }

    /// 商城 UI 模板。读不到 / 解析失败 → `nil`，调用方走本地兜底文案（不崩、不显示空白）。
    ///
    /// 数据源顺序：① bootstrap 全量快照的 `hotcfg`（2 秒一次，后台改完 2 秒生效）；
    /// ② `/v1/app/hotcfg` 落盘的硬缓存（冷启动第一帧快照还没到，但上次的值还在）。
    static func shopUi() -> ShopUI? {
        let section: [String: Any]? = {
            if let live = payload()["shopUi"] as? [String: Any] { return live }
            guard let cached = HardCache.cachedJSON(.hotcfg) else { return nil }
            let data = (cached["data"] as? [String: Any]) ?? cached
            if let hot = data["hotcfg"] as? [String: Any],
               let s = hot["shopUi"] as? [String: Any] { return s }
            return data["shopUi"] as? [String: Any]
        }()
        guard let section,
              JSONSerialization.isValidJSONObject(section),
              let raw = try? JSONSerialization.data(withJSONObject: section),
              let ui = try? JSONDecoder().decode(ShopUI.self, from: raw) else { return nil }
        // 全空（后台只发了个 `{}`）等于没配：返回 nil 让 UI 用兜底，而不是显示 0 个 tab。
        if ui.tabs.isEmpty && ui.currencyName.isEmpty && ui.currencyRateText.isEmpty { return nil }
        return ui
    }

    /// 商城 tab 文案（热更新）。读不到 = 空数组，由调用方回落本地四项。
    static func shopUiTabs() -> [String] {
        (shopUi()?.tabs ?? []).map { $0.label }.filter { !$0.isEmpty }
    }

    /// 墨点换算说明（「1 元 = 100 墨点」）。读不到回落这句**本地口径**，绝不显示空白。
    static func shopCurrencyRateText() -> String {
        let t = shopUi()?.currencyRateText ?? ""
        return t.isEmpty ? "1 元 = 100 墨点" : t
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
