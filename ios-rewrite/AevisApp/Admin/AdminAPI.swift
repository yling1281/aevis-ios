import Foundation

/// 后台接口层：直连 `https://k7m2x9q4.aevis.cn/prod-api`（→ 香港 nginx → 18880 隧道 → 101 主库）。
///
/// 为什么写死域名不走线路回落：后台只有你自己用、只在国内/家宽，
/// 而且 `k7m2x9q4` 是唯一一个**挂到 101 完整后端**的入口（其他入口要么到从库、要么到 4-4）。
enum AdminAPI {
    static let base = "https://k7m2x9q4.aevis.cn/prod-api"

    struct Fail: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func get(_ path: String, query: [String: String] = [:], token: String = "") async throws -> [String: Any] {
        var comps = URLComponents(string: base + path)
        if !query.isEmpty {
            comps?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = comps?.url else { throw Fail(message: "地址无效") }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let tok = token
        if !tok.isEmpty {
            req.setValue(tok, forHTTPHeaderField: "X-Admin-Token")
            req.setValue("Bearer " + tok, forHTTPHeaderField: "Authorization")
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        return try decode(data, resp)
    }

    static func post(_ path: String, body: [String: Any], token: String = "") async throws -> [String: Any] {
        guard let url = URL(string: base + path) else { throw Fail(message: "地址无效") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let tok = token
        if !tok.isEmpty {
            req.setValue(tok, forHTTPHeaderField: "X-Admin-Token")
            req.setValue("Bearer " + tok, forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        return try decode(data, resp)
    }

    private static func decode(_ data: Data, _ resp: URLResponse) throws -> [String: Any] {
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Fail(message: "返回不是 JSON（HTTP \(code)）")
        }
        // 业务码：后台统一 200/0 为成功
        if let c = obj["code"] as? Int, c != 200, c != 0 {
            throw Fail(message: (obj["msg"] as? String) ?? "接口返回 code=\(c)")
        }
        if code == 401 || code == 403 {
            throw Fail(message: "管理员令牌无效或过期")
        }
        return obj
    }

    /// 取 `data` 字段；没有就返回整个对象（不同接口两种形状都有）。
    static func payload(_ obj: [String: Any]) -> [String: Any] {
        (obj["data"] as? [String: Any]) ?? obj
    }
}

// MARK: - 模型

/// 节点心跳
struct AdminNode: Identifiable {
    let id: String
    let label: String
    let role: String
    let ip: String
    let cpu: Double
    let memUsed: Double
    let memTotal: Double
    let diskUsed: Double
    let diskTotal: Double
    let load1: Double
    let conn: Int
    let inflight: Int
    let online: Int
    let hotLag: Int
    let replicaLag: Int
    let uptime: Double

    init?(_ d: [String: Any]) {
        let nid = (d["node_id"] as? String) ?? (d["id"] as? String) ?? ""
        guard !nid.isEmpty else { return nil }
        id = nid
        label = (d["label"] as? String) ?? nid
        role = (d["role"] as? String) ?? ""
        ip = (d["ip"] as? String) ?? ""
        cpu = (d["cpu"] as? Double) ?? Double(d["cpu"] as? Int ?? 0)
        memUsed = (d["mem_used"] as? Double) ?? 0
        memTotal = (d["mem_total"] as? Double) ?? 0
        diskUsed = (d["disk_used"] as? Double) ?? 0
        diskTotal = (d["disk_total"] as? Double) ?? 0
        load1 = (d["load1"] as? Double) ?? 0
        conn = (d["conn"] as? Int) ?? 0
        inflight = (d["inflight"] as? Int) ?? 0
        online = (d["online"] as? Int) ?? 0
        hotLag = (d["hot_lag"] as? Int) ?? -1
        replicaLag = (d["replica_lag"] as? Int) ?? -1
        uptime = (d["uptime"] as? Double) ?? 0
    }
}

struct AdminGroup: Identifiable {
    let id: String
    let name: String
    let count: Int
    let err: Int
}

struct AdminPrice: Identifiable {
    let id: String          // model
    let label: String
    let mode: String        // per_token / per_call
    let priceIn: Double
    let priceOut: Double
    let priceCall: Double
    let active: Bool

    init?(_ d: [String: Any]) {
        guard let m = d["model"] as? String, !m.isEmpty else { return nil }
        id = m
        label = (d["label"] as? String) ?? m
        mode = (d["billing_mode"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "per_call"
        priceIn = (d["price_in"] as? Double) ?? 0
        priceOut = (d["price_out"] as? Double) ?? 0
        priceCall = (d["price_call"] as? Double) ?? 0
        active = ((d["active"] as? Int) ?? 1) != 0
    }
}

struct AdminTier: Identifiable {
    let id: String
    let title: String
    let label: String
    let days: Int
    let priceCents: Int
    let weekTotal: Int
    let percent: Int

    init?(_ d: [String: Any]) {
        guard let i = d["id"] as? String else { return nil }
        id = i
        title = (d["title"] as? String) ?? i
        label = (d["label"] as? String) ?? ""
        days = (d["days"] as? Int) ?? 0
        priceCents = (d["price_cents"] as? Int) ?? 0
        weekTotal = (d["week_total"] as? Int) ?? 0
        percent = (d["percent"] as? Int) ?? 0
    }
}
