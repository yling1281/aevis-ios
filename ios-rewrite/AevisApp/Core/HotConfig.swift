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

    // MARK: - 主页服务宫格模板（2026-12-12 后台新增 `hotcfg.homeUi`）

    /// 主页「服务」宫格的一项。
    ///
    /// `key` 是业务路由（`shop`/`member`/`plaza`/`emojiPack`/`tools`/`invite`/`promo`/
    /// `deepseekImport`/`qq`/`group`），`label` 只管显示名，`icon` 允许空串。
    /// 字段全部容错：后台只写一半也照样能解析出这一项，不会整段失败。
    struct HomeService: Decodable, Identifiable {
        let key: String
        let label: String
        let icon: String
        let enabled: Bool
        let sort: Int

        /// 用 key 当稳定 id（key 空就退化成 label）；用 UUID 会让每次重绘重建格子。
        var id: String { key.isEmpty ? label : key }

        private enum CodingKeys: String, CodingKey { case key, label, icon, enabled, sort }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = ((try? c.decode(String.self, forKey: .key)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            label = ((try? c.decode(String.self, forKey: .label)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            icon = (try? c.decode(String.self, forKey: .icon)) ?? ""
            enabled = Self.flexBool(c, .enabled)
            sort = Self.flexInt(c, .sort)
        }

        /// `enabled` 后台可能写 `true` / `1` / `"false"`；缺省 = 显示（不因为没写就整项消失）。
        private static func flexBool(_ c: KeyedDecodingContainer<CodingKeys>, _ k: CodingKeys) -> Bool {
            if let b = try? c.decode(Bool.self, forKey: k) { return b }
            if let i = try? c.decode(Int.self, forKey: k) { return i != 0 }
            if let d = try? c.decode(Double.self, forKey: k) { return d != 0 }
            if let s = try? c.decode(String.self, forKey: k) {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return !(t == "false" || t == "0" || t == "no" || t == "off" || t.isEmpty)
            }
            return true
        }

        /// `sort` 后台可能写数字或字符串数字；缺省 0。
        private static func flexInt(_ c: KeyedDecodingContainer<CodingKeys>, _ k: CodingKeys) -> Int {
            if let i = try? c.decode(Int.self, forKey: k) { return i }
            if let d = try? c.decode(Double.self, forKey: k) { return Int(d) }
            if let s = try? c.decode(String.self, forKey: k), let i = Int(s) { return i }
            return 0
        }
    }

    /// 主页 UI 模板：`hotcfg.homeUi:{ services, notice, welcome }`。
    struct HomeUI: Decodable {
        let services: [HomeService]
        /// 服务宫格上方的一行公告（空串 = 不显示）
        let notice: String
        /// 问候语（本轮只解析，主页问候区口径未改，先留着给后台配）
        let welcome: String

        private enum CodingKeys: String, CodingKey { case services, notice, welcome }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            services = (try? c.decode([HomeService].self, forKey: .services)) ?? []
            notice = ((try? c.decode(String.self, forKey: .notice)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            welcome = ((try? c.decode(String.self, forKey: .welcome)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// 货币文案模板：`hotcfg.texts:{ pointsName, pointsRate, pointsRateText, coinIcon }`。
    ///
    /// 只影响**展示文案**：接口字段名（`points`）和数据库字段一律不动。
    struct AppTexts: Decodable {
        /// 货币名（「墨点」）
        let pointsName: String
        /// 换算比例（1 元 = 100 点）
        let pointsRate: Int
        /// 换算说明整句（「1 元 = 100 墨点」）
        let pointsRateText: String
        /// 货币图标名（空串 = 用内置 `InkIcon` 兜底）
        let coinIcon: String

        /// 兜底口径：后台没下发 / 解析失败一律用这套，绝不显示空白。
        static let fallback = AppTexts(
            pointsName: "墨点", pointsRate: 100, pointsRateText: "1 元 = 100 墨点", coinIcon: ""
        )

        init(pointsName: String, pointsRate: Int, pointsRateText: String, coinIcon: String) {
            self.pointsName = pointsName
            self.pointsRate = pointsRate
            self.pointsRateText = pointsRateText
            self.coinIcon = coinIcon
        }

        private enum CodingKeys: String, CodingKey { case pointsName, pointsRate, pointsRateText, coinIcon }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pointsName = ((try? c.decode(String.self, forKey: .pointsName)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            pointsRateText = ((try? c.decode(String.self, forKey: .pointsRateText)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            coinIcon = (try? c.decode(String.self, forKey: .coinIcon)) ?? ""
            if let i = try? c.decode(Int.self, forKey: .pointsRate) {
                pointsRate = i
            } else if let d = try? c.decode(Double.self, forKey: .pointsRate) {
                pointsRate = Int(d)
            } else if let s = try? c.decode(String.self, forKey: .pointsRate), let i = Int(s) {
                pointsRate = i
            } else {
                pointsRate = 0
            }
        }
    }

    /// 主页 UI 模板。读不到 / 全空 → `nil`，调用方（`HomeView`）完全回落本地默认宫格。
    static func homeUi() -> HomeUI? {
        guard let ui = decodeSection(rawSection("homeUi"), as: HomeUI.self) else { return nil }
        if ui.services.isEmpty && ui.notice.isEmpty && ui.welcome.isEmpty { return nil }
        return ui
    }

    /// 货币文案。任何字段缺失都逐项兜底成「墨点 / 100 / 1 元 = 100 墨点」，
    /// 所以调用方可以**直接用**，不必再判空、不会崩、不会白屏。
    static func texts() -> AppTexts {
        let raw = decodeSection(rawSection("texts"), as: AppTexts.self)
        // 名字：texts 优先 → 老商城模板的 currency.name → 本地兜底
        var name = raw?.pointsName ?? ""
        if name.isEmpty { name = shopUi()?.currencyName ?? "" }
        if name.isEmpty { name = AppTexts.fallback.pointsName }

        var rate = raw?.pointsRate ?? 0
        if rate <= 0 { rate = AppTexts.fallback.pointsRate }

        // 整句：texts 优先 → 老商城模板 → 按 rate + name 现拼
        var rateText = raw?.pointsRateText ?? ""
        if rateText.isEmpty { rateText = shopUi()?.currencyRateText ?? "" }
        if rateText.isEmpty { rateText = "1 元 = \(rate) \(name)" }
        if rateText.isEmpty { rateText = AppTexts.fallback.pointsRateText }

        return AppTexts(
            pointsName: name,
            pointsRate: rate,
            pointsRateText: rateText,
            coinIcon: raw?.coinIcon ?? ""
        )
    }

    /// 货币名（「墨点」）。UI 里凡是露出的单位名都走它，不要再写死。
    static func pointsName() -> String { texts().pointsName }

    /// 换算说明整句（「1 元 = 100 墨点」）。读不到也返回可用文案，绝不空白。
    static func pointsRateText() -> String { texts().pointsRateText }

    /// 商城 UI 模板。读不到 / 解析失败 → `nil`，调用方走本地兜底文案（不崩、不显示空白）。
    ///
    /// 数据源顺序：① bootstrap 全量快照的 `hotcfg`（2 秒一次，后台改完 2 秒生效）；
    /// ② `/v1/app/hotcfg` 落盘的硬缓存（冷启动第一帧快照还没到，但上次的值还在）。
    static func shopUi() -> ShopUI? {
        guard let ui = decodeSection(rawSection("shopUi"), as: ShopUI.self) else { return nil }
        // 全空（后台只发了个 `{}`）等于没配：返回 nil 让 UI 用兜底，而不是显示 0 个 tab。
        if ui.tabs.isEmpty && ui.currencyName.isEmpty && ui.currencyRateText.isEmpty { return nil }
        return ui
    }

    /// 商城 tab 文案（热更新）。读不到 = 空数组，由调用方回落本地四项。
    static func shopUiTabs() -> [String] {
        (shopUi()?.tabs ?? []).map { $0.label }.filter { !$0.isEmpty }
    }

    /// 墨点换算说明（「1 元 = 100 墨点」）。读不到回落这句**本地口径**，绝不显示空白。
    /// 2026-12-12：改成跟 `texts().pointsRateText` 同源，商城 / 充值页不会再各说一套。
    static func shopCurrencyRateText() -> String { pointsRateText() }

    // MARK: - 广场 UI 模板（2026-12-12 后台新增 `hotcfg.plazaUi` + `hotcfg.plazaVersion`）

    /// 广场胶囊的一项。`key` 是业务标识（`persona`/`emoji`、`hot`/`new`/`mine`），`label` 只管显示名。
    /// 两个字段都容错解码：后台只写了一半也不会让整段 `plazaUi` 解析失败。
    struct PlazaSortItem: Decodable, Identifiable {
        let key: String
        let label: String

        var id: String { key.isEmpty ? label : key }

        private enum CodingKeys: String, CodingKey { case key, label }

        init(key: String, label: String) {
            self.key = key
            self.label = label
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = ((try? c.decode(String.self, forKey: .key)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            label = ((try? c.decode(String.self, forKey: .label)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// 广场 UI 模板：`hotcfg.plazaUi:{ tabs, personaSorts, emojiSorts, searchPlaceholder, emptyText }`。
    ///
    /// 所有字段**逐项兜底**成 `PlazaView` 改造前的硬编码文案：后台没配 / 只配一半 / 解析失败，
    /// 拿到的都是同一套字。所以调用方可以直接用，不会白字、不会崩、不会因为没配置就换文案。
    struct PlazaUI: Decodable {
        /// 顶部胶囊（`persona` / `emoji`）
        let tabs: [PlazaSortItem]
        /// 人设二级胶囊（`hot` / `new` / `mine`）
        let personaSorts: [PlazaSortItem]
        /// 表情包二级胶囊（`new` / `hot` / `mine`）
        let emojiSorts: [PlazaSortItem]
        let personaSearchPlaceholder: String
        let emojiSearchPlaceholder: String
        /// 空态文案（广场无内容时）
        let personaEmptyText: String
        let emojiEmptyText: String

        /// 兜底口径 = `PlazaView` 改造前的硬编码文案（后端那份就是照着客户端抄的）。
        static let fallback = PlazaUI(
            tabs: [PlazaSortItem(key: "persona", label: "人设"),
                   PlazaSortItem(key: "emoji", label: "表情包")],
            personaSorts: [PlazaSortItem(key: "hot", label: "热门"),
                           PlazaSortItem(key: "new", label: "最新"),
                           PlazaSortItem(key: "mine", label: "我的上传")],
            emojiSorts: [PlazaSortItem(key: "new", label: "最新"),
                         PlazaSortItem(key: "hot", label: "热门"),
                         PlazaSortItem(key: "mine", label: "我的分享")],
            personaSearchPlaceholder: "搜索人设名称或关键词",
            emojiSearchPlaceholder: "搜索上传人、分组名称或表情标签",
            personaEmptyText: "广场还没有已上架的人设",
            emojiEmptyText: "广场还没有已上架的表情包"
        )

        init(tabs: [PlazaSortItem],
             personaSorts: [PlazaSortItem],
             emojiSorts: [PlazaSortItem],
             personaSearchPlaceholder: String,
             emojiSearchPlaceholder: String,
             personaEmptyText: String,
             emojiEmptyText: String) {
            self.tabs = tabs
            self.personaSorts = personaSorts
            self.emojiSorts = emojiSorts
            self.personaSearchPlaceholder = personaSearchPlaceholder
            self.emojiSearchPlaceholder = emojiSearchPlaceholder
            self.personaEmptyText = personaEmptyText
            self.emojiEmptyText = emojiEmptyText
        }

        private enum CodingKeys: String, CodingKey {
            case tabs, personaSorts, emojiSorts, searchPlaceholder, emptyText
        }

        private struct TextPair: Decodable {
            let persona: String?
            let emoji: String?
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let f = PlazaUI.fallback
            // 数组：按**本地固定 key 顺序**合并，后台改顺序不会挪动胶囊位置（索引语义必须稳定）。
            tabs = Self.merged((try? c.decode([PlazaSortItem].self, forKey: .tabs)) ?? [], f.tabs)
            personaSorts = Self.merged(
                (try? c.decode([PlazaSortItem].self, forKey: .personaSorts)) ?? [], f.personaSorts)
            emojiSorts = Self.merged(
                (try? c.decode([PlazaSortItem].self, forKey: .emojiSorts)) ?? [], f.emojiSorts)

            let ph = try? c.decode(TextPair.self, forKey: .searchPlaceholder)
            personaSearchPlaceholder = Self.pick(ph?.persona, f.personaSearchPlaceholder)
            emojiSearchPlaceholder = Self.pick(ph?.emoji, f.emojiSearchPlaceholder)

            let empty = try? c.decode(TextPair.self, forKey: .emptyText)
            personaEmptyText = Self.pick(empty?.persona, f.personaEmptyText)
            emojiEmptyText = Self.pick(empty?.emoji, f.emojiEmptyText)
        }

        /// 以本地顺序为骨架，同 key 的远端 label 覆盖显示名（空 label 视为没配）。
        private static func merged(_ remote: [PlazaSortItem], _ base: [PlazaSortItem]) -> [PlazaSortItem] {
            base.map { b in
                if let hit = remote.first(where: { $0.key == b.key }), !hit.label.isEmpty {
                    return PlazaSortItem(key: b.key, label: hit.label)
                }
                return b
            }
        }

        /// 文案：远端非空就用远端，否则用本地兜底。
        private static func pick(_ remote: String?, _ fallback: String) -> String {
            let t = (remote ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? fallback : t
        }

        /// 按业务 key 取显示名。数组已合并过兜底，这里再兜一层，保证永不返回空串。
        func label(for key: String, in items: [PlazaSortItem], fallback fallbackText: String) -> String {
            if let hit = items.first(where: { $0.key == key }), !hit.label.isEmpty { return hit.label }
            return fallbackText
        }
    }

    /// 广场 UI 模板。**永不返回 nil**：读不到 / 解析失败 → `PlazaUI.fallback`
    /// （= `PlazaView` 改造前的硬编码文案），所以「没配置」等于「跟以前一模一样」。
    static func plazaUi() -> PlazaUI {
        decodeSection(rawSection("plazaUi"), as: PlazaUI.self) ?? PlazaUI.fallback
    }

    /// 广场版本号（服务端 `hotcfg.plazaVersion`）。后台上架/下架/改广场文案时会变。
    ///
    /// 没拿到 = 空串 —— 调用方据此判定「不做版本闸门」（退回老行为），
    /// 绝不能把空串当成「和缓存不一致」，否则离线时缓存会被全部判死。
    static func plazaVersion() -> String {
        if let v = versionString(payload()["plazaVersion"]) { return v }
        // 冷启动第一帧 bootstrap 还没回来（或老后端 bootstrap 的 hotcfg 里没这个字段）：
        // 退回 `/v1/app/hotcfg` 落盘的硬缓存。
        guard let cached = HardCache.cachedJSON(.hotcfg) else { return "" }
        let data = (cached["data"] as? [String: Any]) ?? cached
        if let v = versionString(data["plazaVersion"]) { return v }
        if let hot = data["hotcfg"] as? [String: Any],
           let v = versionString(hot["plazaVersion"]) { return v }
        return ""
    }

    /// 版本号可能是字符串（`"1797070066"`）也可能是数字，统一成字符串比较。
    private static func versionString(_ any: Any?) -> String? {
        guard let any else { return nil }
        if let s = any as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        if let i = any as? Int { return String(i) }
        if let d = any as? Double { return String(Int64(d)) }
        if let n = any as? NSNumber { return n.stringValue }
        return nil
    }

    /// 热配置四件套原样（`goods` / `channels` / `payPlan` / `payStyle`）。
    private static func payload() -> [String: Any] {
        BootstrapStore.snapshot?.hotcfg ?? [:]
    }

    /// 取一个热更新子段（对象），数据源顺序与 `shopUi()` 一致：
    /// ① bootstrap 全量快照的 `hotcfg[key]`；② `/v1/app/hotcfg` 落盘的硬缓存里的同名段。
    private static func rawSection(_ key: String) -> [String: Any]? {
        if let live = payload()[key] as? [String: Any] { return live }
        guard let cached = HardCache.cachedJSON(.hotcfg) else { return nil }
        let data = (cached["data"] as? [String: Any]) ?? cached
        if let hot = data["hotcfg"] as? [String: Any],
           let s = hot[key] as? [String: Any] { return s }
        return data[key] as? [String: Any]
    }

    /// 把 JSON 字典解成 `Decodable`。形状不对 / 不是合法 JSON 一律 `nil`（调用方兜底）。
    private static func decodeSection<T: Decodable>(_ section: [String: Any]?, as type: T.Type) -> T? {
        guard let section,
              JSONSerialization.isValidJSONObject(section),
              let raw = try? JSONSerialization.data(withJSONObject: section) else { return nil }
        return try? JSONDecoder().decode(type, from: raw)
    }

    // MARK: - 热更新图标资源（2026-12-13，后台 `hotcfg.assets.models`）

    /// 一个模型的远端品牌图：`{url, ver}`。
    /// `ver` 是缓存闸门：只在该数字变化时重新下载 / 重栅格化，图片 URL 不变也照样刷新。
    struct ModelLogoAsset: Decodable {
        let url: String
        let ver: Int

        private enum CodingKeys: String, CodingKey { case url, ver }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url = ((try? c.decode(String.self, forKey: .url)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let i = try? c.decode(Int.self, forKey: .ver) {
                ver = i
            } else if let d = try? c.decode(Double.self, forKey: .ver) {
                ver = Int(d)
            } else if let s = try? c.decode(String.self, forKey: .ver), let i = Int(s) {
                ver = i
            } else {
                ver = 0
            }
        }
    }

    /// `hotcfg.assets.models`：`[modelId: {url, ver}]`。
    ///
    /// 数据源与 `shopUi()` 完全一致（bootstrap 快照 → hotcfg 硬缓存）；
    /// 后台还没下发 / 只下发一半 / JSON 坏掉都返回空字典，调用方直接回落本地自绘。
    static func modelAssets() -> [String: ModelLogoAsset] {
        guard let assets = rawSection("assets"),
              let models = assets["models"] as? [String: Any],
              !models.isEmpty,
              JSONSerialization.isValidJSONObject(models),
              let raw = try? JSONSerialization.data(withJSONObject: models) else { return [:] }
        return (try? JSONDecoder().decode([String: ModelLogoAsset].self, from: raw)) ?? [:]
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
