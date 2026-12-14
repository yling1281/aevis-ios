import Foundation

/// 增长 / 创作者 / 对话日志 / 每日签到的调用层（2.8）。
///
/// 后端四个增长接口与签到接口**尚未全部上线**：一律「取不到就显示暂无数据」，
/// 不编造活动、不写死群链接、不伪造邀请奖励。两个读接口走硬缓存
/// （每次进页面强制刷新，失败用上次缓存）；写接口（绑定邀请码、签到）直连，不缓存结果。
enum GrowthAPI {

    // MARK: - 模型

    struct GrowthConfig {
        var groupJoinUrl: String = ""
        var wechatWorkUrl: String = ""
        var wechatWorkQrUrl: String = ""
        var activityUrl: String = ""
        var inviteBaseUrl: String = ""
        /// 2026-12-13：活动页顶部横幅（后台可换图，空串 = 用本地品牌渐变兜底）。
        var activityBannerUrl: String = ""
        /// 活动规则正文（纯文本，按行渲染；空串 = 显示「暂未公布」，不是错误）。
        var activityRules: String = ""
        /// 单笔奖励上限（后端新字段，取不到 = 0 → 调用方按 1000 兜底）。
        var maxRewardPoints: Int = 0
        /// 活动页子入口开关（2026-12-13）：配置里所有**顶层布尔字段**都收进来，
        /// 键名统一小写，供 `ActivityFlags.enabled` 按 `showInvite` / `activityInvite` 这类别名查。
        /// 没有这个键 = 云端没表态（不是 false），调用方会继续往后找 routes / features。
        var switches: [String: Bool] = [:]

        var hasAnyEntry: Bool {
            !groupJoinUrl.isEmpty || !wechatWorkUrl.isEmpty
                || !wechatWorkQrUrl.isEmpty
                || !activityUrl.isEmpty || !inviteBaseUrl.isEmpty
        }
    }

    struct GrowthActivity: Identifiable {
        let id: String
        var title: String = ""
        var summary: String = ""
        var url: String = ""
        var rewardPoints: Int = 0
        var startAt: String = ""
        var endAt: String = ""
    }

    struct ChatLogEntry: Identifiable {
        let id: String
        var role: String = ""
        var content: String = ""
        /// 老接口 rows[] 的字段，保留兼容（新接口 items[] 里等价的是 at）。
        var createdAt: String = ""
        // 以下为 /v1/chat/logs items[] 字段（后端 aevis_growth.py:730）
        var requestId: String = ""
        var persona: String = ""
        var model: String = ""
        var status: String = ""
        var at: String = ""
        var chars: Int = 0
        var tokens: Int = 0
        /// est=1 = 估算 token，**不可信、不计入统计**（后端 stats 只累加 est=0）。
        var est: Int = 0
        var bars: [Int] = []
    }

    /// /v1/chat/logs/stats：顶部看板。字段对齐后端 aevis_growth.py:635。
    struct ChatLogStats {
        struct Amount {
            var total: Int = 0
            var perRound: Int = 0
        }
        struct TopModel {
            var name: String = ""
            var rounds: Int = 0
            var share: Double = 0
        }
        struct SeriesPoint {
            /// d = "YYYY-MM-DD"（UTC），label = "周四"
            var d: String = ""
            var label: String = ""
            /// 只含 est=0 的可信 token
            var tokens: Int = 0
        }
        struct ModelShare {
            var name: String = ""
            var rounds: Int = 0
            var share: Double = 0
            /// "#RRGGBB"，来自后端 LOG_COLORS
            var color: String = ""
        }

        var range: String = "7d"
        var rounds: Int = 0
        var failed: Int = 0
        var topModel: TopModel? = nil
        var tokens: Amount = Amount()
        var points: Amount = Amount()
        var series: [SeriesPoint] = []
        var modelShare: [ModelShare] = []
    }

    /// /v1/usage/logs rows[]：额度（墨点）+ 按次次数流水。
    struct UsageLogEntry: Identifiable {
        let id: String
        var type: String = ""          // points | uses
        var reason: String = ""
        var model: String = ""
        var amount: Int = 0            // 后端已取绝对值
        var createdAt: String = ""
        var balanceAfter: Int? = nil
    }

    struct InviteResult {
        var ok: Bool = false
        var points: Int = 0
        var message: String = ""
    }

    struct CheckInStatus {
        var done: Bool = false
        var monthCount: Int = 0
        var streak: Int = 0
        var totalPoints: Int = 0
        var nextReward: Int = 0
        var multiplier: Int = 1
        var memberBoost: Bool = false
    }

    struct CheckInResult {
        var already: Bool = false
        var points: Int = 0
        var streak: Int = 0
        var multiplier: Int = 1
        var memberBoost: Bool = false
    }

    // MARK: - 小工具

    private static func data(_ json: [String: Any]) -> [String: Any] {
        (json["data"] as? [String: Any]) ?? json
    }

    private static func stringID(_ value: Any?) -> String? {
        if let s = value as? String, !s.isEmpty { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private static func int(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }

    private static func double(_ value: Any?) -> Double {
        (value as? NSNumber)?.doubleValue ?? 0
    }

    /// 查询串编码：不能用 .urlQueryAllowed（它会放过 `&`/`=`，搜索词里带这两个字符会注入参数）。
    private static func queryString(_ pairs: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let enc = { (s: String) in
            s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
        }
        return "?" + pairs.map { "\(enc($0.0))=\(enc($0.1))" }.joined(separator: "&")
    }

    private static func validRange(_ raw: String) -> String {
        ["today", "7d", "30d", "all"].contains(raw) ? raw : "7d"
    }

    // MARK: - GET /v1/growth/config

    /// 每次进页面都调一次（ttl=1 等价于刷新），拿到新链接立刻覆盖硬缓存；
    /// 断网时用上次缓存，链接不会变成空串或写死值。
    static func config(force: Bool = true) async -> GrowthConfig? {
        let json = try? await APIClient.cacheAndFetch(
            .growthConfig, path: "/v1/growth/config", ttl: force ? 1 : 600)
        guard let json else {
            guard let stale = APIClient.cachedJSON(.growthConfig) else { return nil }
            return parseConfig(stale)
        }
        return parseConfig(json)
    }

    static func parseConfig(_ json: [String: Any]) -> GrowthConfig {
        let d = data(json)
        return GrowthConfig(
            groupJoinUrl: (d["groupJoinUrl"] as? String) ?? "",
            wechatWorkUrl: (d["wechatWorkUrl"] as? String) ?? "",
            wechatWorkQrUrl: (d["wechatWorkQrUrl"] as? String) ?? "",
            activityUrl: (d["activityUrl"] as? String) ?? "",
            inviteBaseUrl: (d["inviteBaseUrl"] as? String) ?? "",
            activityBannerUrl: (d["activityBannerUrl"] as? String) ?? "",
            activityRules: (d["activityRules"] as? String) ?? "",
            maxRewardPoints: int(d["maxRewardPoints"] ?? d["maxReward"]),
            switches: boolSwitches(d)
        )
    }

    /// 收「配置里的布尔开关」：只认真正的布尔（`true` / `1` / `"true"`），
    /// 字符串链接、数字金额都不算。嵌套的 `activity: {…}` 展开成 `activity.invite` 这种键。
    ///
    /// 为什么宁可宽一点：活动页的四个（现在五个）子入口要能「运营改配置就关掉」，
    /// 后端字段名可能写成 `showInvite` / `activityInvite` / `activity:{invite:true}` 三种，
    /// 端上统一归一，改后台不用发版，也不用为字段名再吵一次。
    static func boolSwitches(_ d: [String: Any]) -> [String: Bool] {
        var out: [String: Bool] = [:]

        func bool(_ value: Any?) -> Bool? {
            if let b = value as? Bool { return b }
            if let n = value as? NSNumber {
                if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
                return nil
            }
            if let s = value as? String {
                switch s.trimmingCharacters(in: .whitespaces).lowercased() {
                case "true", "1", "on", "yes", "open", "开":  return true
                case "false", "0", "off", "no", "close", "关": return false
                default: return nil
                }
            }
            return nil
        }

        for (k, v) in d {
            let key = k.trimmingCharacters(in: .whitespaces).lowercased()
            if let b = bool(v) { out[key] = b }
            // 一层嵌套就够（`activity: {invite:true, rules:false}`），再深就是结构设计问题了
            if let nested = v as? [String: Any] {
                for (nk, nv) in nested {
                    guard let b = bool(nv) else { continue }
                    let child = nk.trimmingCharacters(in: .whitespaces).lowercased()
                    if out[child] == nil { out[child] = b }
                    out[key + "." + child] = b
                }
            }
        }
        return out
    }

    // MARK: - 推广码格式（2026-12-13）

    /// 展示用：服务端只存**原始码**（一人一码、惰性生成后不变），客户端统一显示成
    /// `AEVIS-XXXXXX`（例：`AEVIS-K7X9M2`）。前缀纯粹是给用户看的品牌标识，
    /// **不改变码本身、也不发给后端**。
    static func displayPromoCode(_ raw: String) -> String {
        let core = normalizedPromoCode(raw)
        return core.isEmpty ? "" : "AEVIS-" + core
    }

    /// 归一邀请码：转大写 → 去掉空格 / `-` / 各类横线 / 零宽字符 → 去掉 `AEVIS` 前缀 → 只留半角字母数字。
    ///
    /// 为什么要有它：用户看到的是 `AEVIS-K7X9M2`，粘贴回来时可能带前缀、带空格、带全角横线、
    /// 甚至从微信复制时带零宽字符。**客户端先把这些剥干净再发给后端**（后端虽然也兼容，但少一层耦合）。
    static func normalizedPromoCode(_ raw: String) -> String {
        let junk: Set<Character> = [
            " ", "-", "_", "\t", "\n", "\r",
            "\u{200B}", "\u{200C}", "\u{200D}", "\u{FEFF}",          // 零宽 / BOM
            "\u{2013}", "\u{2014}", "\u{2212}", "\u{FF0D}"           // – — − －
        ]
        var s = String(raw.uppercased().filter { !junk.contains($0) })
        if s.count > 6 && s.hasPrefix("AEVIS") {
            s.removeFirst("AEVIS".count)
        }
        // 只认半角字母数字：中文 / emoji / 标点一律丢掉（否则会把脏字符发给后端）。
        s = String(s.filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        return s == "AEVIS" ? "" : s
    }

    // MARK: - GET /v1/growth/promo

    /// 我的推广码 / 邀请战绩 / 奖励规则（一个账号一条记录）。
    struct PromoInfo {
        var code: String = ""
        var inviteCount: Int = 0
        var earnedPoints: Int = 0
        var rewardPerInvite: Int = 0
        var newcomerGift: Int = 0
        /// 单笔奖励上限；0 = 后端还没下发（两个页各自有 `maxSubmissionPoints = 1000` 兜底）。
        var maxRewardPoints: Int = 0
    }

    static func promo(token: String?) async -> PromoInfo? {
        guard let token, !token.isEmpty else { return nil }
        guard let json = try? await APIClient.request("/v1/growth/promo", token: token) else {
            return nil
        }
        return parsePromo(json)
    }

    static func parsePromo(_ json: [String: Any]) -> PromoInfo {
        let d = data(json)
        return PromoInfo(
            code: (d["code"] as? String) ?? (d["promoCode"] as? String) ?? "",
            inviteCount: int(d["inviteCount"] ?? d["invited"]),
            earnedPoints: int(d["earnedPoints"] ?? d["earned"]),
            rewardPerInvite: int(d["rewardPerInvite"] ?? d["rewardPoints"]),
            newcomerGift: int(d["newcomerGift"] ?? d["newcomerPoints"]),
            maxRewardPoints: int(d["maxRewardPoints"] ?? d["maxReward"])
        )
    }

    // MARK: - GET /v1/growth/activities

    static func activities() async -> [GrowthActivity] {
        let json = try? await APIClient.cacheAndFetch(
            .growthActivities, path: "/v1/growth/activities", ttl: 300)
        guard let json else {
            guard let stale = APIClient.cachedJSON(.growthActivities) else { return [] }
            return parseActivities(stale)
        }
        return parseActivities(json)
    }

    static func parseActivities(_ json: [String: Any]) -> [GrowthActivity] {
        let d = data(json)
        let rows = (d["rows"] as? [[String: Any]]) ?? []
        return rows.compactMap { r in
            guard let id = stringID(r["id"]) else { return nil }
            return GrowthActivity(
                id: id,
                title: (r["title"] as? String) ?? "",
                summary: (r["summary"] as? String) ?? "",
                url: (r["url"] as? String) ?? "",
                rewardPoints: (r["rewardPoints"] as? NSNumber)?.intValue ?? 0,
                startAt: (r["startAt"] as? String) ?? "",
                endAt: (r["endAt"] as? String) ?? ""
            )
        }
    }

    // MARK: - POST /v1/growth/invite/bind

    static func bindInvite(code: String, token: String? = nil) async -> InviteResult {
        // 用户可能粘贴 `AEVIS-K7X9M2`（带前缀 / 空格 / 零宽字符）：先归一成后端的原始码再提交。
        let trimmed = normalizedPromoCode(code)
        guard !trimmed.isEmpty else {
            return InviteResult(message: "请先填写邀请码")
        }
        // 2026-12-14 修：`/v1/growth/invite/bind` 只认 `Authorization: Bearer`，
        // 以前没传 token → 服务端恒回 401「请先登录」→ 注册填了推广码也绑不上。
        let auth = token ?? Session.shared.token
        do {
            let json = try await APIClient.request(
                "/v1/growth/invite/bind", method: "POST", body: ["code": trimmed],
                token: auth)
            let d = data(json)
            return InviteResult(
                ok: (d["ok"] as? Bool) ?? false,
                points: (d["points"] as? NSNumber)?.intValue ?? 0,
                message: (d["message"] as? String) ?? (json["msg"] as? String) ?? ""
            )
        } catch {
            return InviteResult(message: error.localizedDescription)
        }
    }

    // MARK: - GET /v1/chat/logs/stats?range

    /// 看板统计。Stats 随 range 变化快，不做硬缓存（失败时上层显示占位/重试）。
    /// 走 APIClient.request = Bearer token + 线路自动回落，与 chatLogs 完全同口径。
    static func chatLogStats(range: String, token: String?) async -> ChatLogStats? {
        let r = validRange(range)
        guard let json = try? await APIClient.request(
            "/v1/chat/logs/stats" + queryString([("range", r)]), token: token) else {
            return nil
        }
        return parseChatLogStats(json)
    }

    static func parseChatLogStats(_ json: [String: Any]) -> ChatLogStats {
        let d = data(json)
        let tokens = d["tokens"] as? [String: Any] ?? [:]
        let points = d["points"] as? [String: Any] ?? [:]
        var s = ChatLogStats()
        s.range = (d["range"] as? String) ?? "7d"
        s.rounds = int(d["rounds"])
        s.failed = int(d["failed"])
        if let top = d["top_model"] as? [String: Any] {
            s.topModel = ChatLogStats.TopModel(
                name: (top["name"] as? String) ?? "",
                rounds: int(top["rounds"]),
                share: double(top["share"]))
        }
        s.tokens = ChatLogStats.Amount(
            total: int(tokens["total"]), perRound: int(tokens["per_round"]))
        s.points = ChatLogStats.Amount(
            total: int(points["total"]), perRound: int(points["per_round"]))
        s.series = (d["series"] as? [[String: Any]] ?? []).map { row in
            ChatLogStats.SeriesPoint(
                d: (row["d"] as? String) ?? "",
                label: (row["label"] as? String) ?? "",
                tokens: int(row["tokens"]))
        }
        s.modelShare = (d["model_share"] as? [[String: Any]] ?? []).map { row in
            ChatLogStats.ModelShare(
                name: (row["name"] as? String) ?? "",
                rounds: int(row["rounds"]),
                share: double(row["share"]),
                color: (row["color"] as? String) ?? "")
        }
        return s
    }

    // MARK: - GET /v1/chat/logs?range&q&role&model&status&cursor&limit

    /// 第一页且无筛选走硬缓存，翻页/带筛选不缓存（cursor 与筛选条件是会话状态，缓存会错页/串条件）。
    /// 后端 items[] 为新版字段，rows[]/nextCursor 为老客户端兼容字段；这里优先 items[] 并保留兼容解析。
    static func chatLogs(
        cursor: String? = nil, token: String? = nil, limit: Int = 20,
        range: String = "7d", q: String = "", role: String = "",
        model: String = "", status: String = ""
    ) async -> (rows: [ChatLogEntry], nextCursor: String?) {
        let r = validRange(range)
        var pairs: [(String, String)] = [("limit", String(limit)), ("range", r)]
        if let cursor, !cursor.isEmpty { pairs.append(("cursor", cursor)) }
        if !q.isEmpty { pairs.append(("q", q)) }
        if ["user", "assistant"].contains(role) { pairs.append(("role", role)) }
        if !model.isEmpty { pairs.append(("model", model)) }
        if ["ok", "fail"].contains(status) { pairs.append(("status", status)) }
        let path = "/v1/chat/logs" + queryString(pairs)
        let isPlain = (cursor ?? "").isEmpty && q.isEmpty && role.isEmpty
            && model.isEmpty && status.isEmpty && r == "7d"
        do {
            let json: [String: Any]
            if isPlain {
                json = try await APIClient.cacheAndFetch(
                    .chatLogs, path: path, scope: APIClient.cacheScope, ttl: 60, token: token)
            } else {
                json = try await APIClient.request(path, token: token)
            }
            return parseChatLogs(json)
        } catch {
            guard isPlain, let stale = APIClient.cachedJSON(.chatLogs, scope: APIClient.cacheScope) else {
                return ([], nil)
            }
            return parseChatLogs(stale)
        }
    }

    static func parseChatLogs(_ json: [String: Any]) -> (rows: [ChatLogEntry], nextCursor: String?) {
        let d = data(json)
        let raw = (d["items"] as? [[String: Any]]) ?? (d["rows"] as? [[String: Any]]) ?? []
        let parsed = raw.compactMap { r -> ChatLogEntry? in
            guard let id = stringID(r["id"]) else { return nil }
            let at = (r["at"] as? String) ?? ""
            return ChatLogEntry(
                id: id,
                role: (r["role"] as? String) ?? "",
                content: (r["content"] as? String) ?? "",
                createdAt: (r["createdAt"] as? String ?? at),
                requestId: (r["request_id"] as? String) ?? "",
                persona: (r["persona"] as? String) ?? "",
                model: (r["model"] as? String) ?? "",
                status: (r["status"] as? String) ?? "ok",
                at: at,
                chars: int(r["chars"]),
                tokens: int(r["tokens"]),
                est: int(r["est"]),
                bars: (r["bars"] as? [NSNumber])?.map { $0.intValue } ?? []
            )
        }
        let next = stringID(d["next"]) ?? (d["nextCursor"] as? String) ?? ""
        return (parsed, next.isEmpty ? nil : next)
    }

    // MARK: - GET /v1/usage/logs?cursor&limit

    /// 「额度与墨点明细」入口的数据源：墨点负流水 + 按次次数负流水合并、按时间倒序。
    static func usageLogs(
        cursor: String?, token: String?, limit: Int = 20
    ) async -> (rows: [UsageLogEntry], nextCursor: String?) {
        var pairs: [(String, String)] = [("limit", String(limit))]
        if let cursor, !cursor.isEmpty { pairs.append(("cursor", cursor)) }
        guard let json = try? await APIClient.request(
            "/v1/usage/logs" + queryString(pairs), token: token) else {
            return ([], nil)
        }
        let d = data(json)
        let rows = (d["rows"] as? [[String: Any]] ?? []).compactMap { r -> UsageLogEntry? in
            guard let id = stringID(r["id"]) else { return nil }
            return UsageLogEntry(
                id: id,
                type: (r["type"] as? String) ?? "",
                reason: (r["reason"] as? String) ?? "",
                model: (r["model"] as? String) ?? "",
                amount: int(r["amount"]),
                createdAt: (r["createdAt"] as? String) ?? "",
                balanceAfter: (r["balanceAfter"] as? NSNumber)?.intValue
            )
        }
        let next = stringID(d["nextCursor"]) ?? ""
        return (rows, next.isEmpty ? nil : next)
    }

    // MARK: - 签到（后端已上线，字段照 aevis_checkin.py）

    static func checkinStatus(token: String) async -> CheckInStatus? {
        guard let json = try? await APIClient.request("/v1/checkin/status", token: token) else {
            return nil
        }
        let d = data(json)
        return CheckInStatus(
            done: (d["done"] as? Bool) ?? false,
            monthCount: (d["monthCount"] as? NSNumber)?.intValue ?? 0,
            streak: (d["streak"] as? NSNumber)?.intValue ?? 0,
            totalPoints: (d["totalPoints"] as? NSNumber)?.intValue ?? 0,
            nextReward: (d["nextReward"] as? NSNumber)?.intValue ?? 0,
            multiplier: (d["multiplier"] as? NSNumber)?.intValue ?? 1,
            memberBoost: (d["memberBoost"] as? Bool) ?? false
        )
    }

    static func doCheckin(token: String) async -> CheckInResult? {
        guard let json = try? await APIClient.request(
            "/v1/checkin", method: "POST", body: [:], token: token) else { return nil }
        let d = data(json)
        return CheckInResult(
            already: (d["already"] as? Bool) ?? false,
            points: (d["points"] as? NSNumber)?.intValue ?? 0,
            streak: (d["streak"] as? NSNumber)?.intValue ?? 0,
            multiplier: (d["multiplier"] as? NSNumber)?.intValue ?? 1,
            memberBoost: (d["memberBoost"] as? Bool) ?? false
        )
    }
}
