import Foundation

// MARK: - 云端兜底公告 / 停服（2027-01-01）

/// 自家 API 全挂时的**兜底信息源**：从 WorkBuddy 云服务域名读「服务器维护中」公告。
///
/// 用途（与现有公告系统的分工）：
/// - 现有 `/v1/app/gate` / `/v1/app/maintenance` 是**主通道**，一切照旧；
/// - 这里是**兜底**：只有当主通道网络级失败（连不上 / 超时 / TLS 挂，不是业务错误）时
///   才由 `AppGate.refresh` 的 catch 分支调一次，能读到 `kind == "maintenance"`
///   且 `enabled` 的行就把它的 title / body 交给现有维护拦截页展示；
/// - 读不到（域名也挂 / 没配公告 / 非维护行）→ 返回 nil，保持现状静默。
///
/// 契约（实测通过，2027-01-01）：
/// ```
/// GET https://aevis-gate.app.workbuddy.host/.cloud/database/rest/gate_notice
///     ?select=*&enabled=eq.true&order=created_at.desc
/// 头：x-wb-webapp-access-key: <publishable access key>
/// 返回：JSON 数组 [{kind: "notice"|"maintenance", title, body, …}]
/// ```
/// 这条 URL + 头可以硬编码进客户端：publishableKey 无敏感权限，允许进客户端代码。
enum GateStatus {

    /// 云服务 REST 基地址（WorkBuddy 域名，与 `APIClient.gateLoginURL` 同一台）。
    static let baseURL = "https://aevis-gate.app.workbuddy.host"

    /// gate_notice 表的访问头（publishable key，无写权限，允许进客户端）。
    static let accessKey = "wbpk_ATMUOvfD4wLDAUK671CzCW_u0hUfTh3goTPCx40GBlfp2qW2U6vFXay"

    /// 兜底请求超时。自家 API 已经挂了，兜底也别让用户再等太久。
    static let timeout: TimeInterval = 10

    /// 读到的一条兜底公告。`body` 可能空（表里没填），调用方自行兜底标题。
    struct Notice {
        let title: String
        let body: String
    }

    /// 拉兜底公告，返回**最新一条** `kind == "maintenance"` 且 enabled 的行。
    ///
    /// 任何失败（网络 / 非 2xx / 解析不了 / 只有 notice 没有 maintenance）一律返回 nil，
    /// 调用方保持现状静默 —— 兜底信息源自己挂了不该再造一个新故障。
    static func fetchMaintenanceNotice() async -> Notice? {
        guard let url = URL(string:
            "\(baseURL)/.cloud/database/rest/gate_notice?select=*&enabled=eq.true&order=created_at.desc"
        ) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.httpMethod = "GET"
        req.setValue(accessKey, forHTTPHeaderField: "x-wb-webapp-access-key")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                NSLog("[GateStatus] 兜底公告请求失败 status=\((resp as? HTTPURLResponse)?.statusCode ?? -1)")
                return nil
            }
            let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
            NSLog("[GateStatus] 兜底公告 rows=\(rows.count)")
            // order=created_at.desc：数组首条就是最新的 maintenance 行
            for row in rows {
                let kind = ((row["kind"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard kind == "maintenance" else { continue }
                // enabled 已由查询过滤（enabled=eq.true），这里再防一手布尔串
                let enabled = AppJSON.bool(row["enabled"])
                guard enabled else { continue }
                let n = Notice(
                    title: ((row["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    body: ((row["body"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                )
                NSLog("[GateStatus] 命中 maintenance 兜底公告 title=\(n.title.isEmpty ? "<空>" : n.title)")
                return n
            }
            return nil
        } catch {
            NSLog("[GateStatus] 兜底公告拉取失败：\(error.localizedDescription)")
            return nil
        }
    }
}
