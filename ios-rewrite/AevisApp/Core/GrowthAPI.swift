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
            activityRules: (d["activityRules"] as? String) ?? ""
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

    static func bindInvite(code: String) async -> InviteResult {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return InviteResult(message: "请先填写邀请码")
        }
        do {
            let json = try await APIClient.request(
                "/v1/growth/invite/bind", method: "POST", body: ["code": trimmed])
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
