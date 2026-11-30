import Foundation

/// 轻量 JSON API 层：all requests go to Config.server + path.
final class API {
    static let shared = API()

    enum APIError: LocalizedError {
        case http(Int, String)
        case network(String)
        var errorDescription: String? {
            switch self {
            case .http(let code, let msg): return "[\(code)] \(msg)"
            case .network(let m): return m
            }
        }
    }

    private func request(_ path: String, method: String = "GET",
                         body: [String: Any]? = nil, token: String? = nil) async throws -> [String: Any] {
        guard let url = URL(string: Config.server + path) else {
            throw APIError.network("地址无效")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("LingyanTestPay/1.0", forHTTPHeaderField: "User-Agent")
        if let t = token, !t.isEmpty {
            req.setValue("Bearer " + t, forHTTPHeaderField: "Authorization")
        }
        if let b = body {
            req.httpBody = try? JSONSerialization.data(withJSONObject: b)
        }
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await URLSession.shared.data(for: req)
        } catch {
            throw APIError.network("网络错误：\(error.localizedDescription)")
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if code < 200 || code >= 300 {
            let msg = obj["detail"] as? String ?? String(data: data, encoding: .utf8) ?? "请求失败"
            throw APIError.http(code, msg)
        }
        return obj
    }

    // 账号密码登录
    func login(user: String, pass: String) async throws -> [String: Any] {
        try await request("/api/testpay/login", method: "POST",
                          body: ["username": user, "password": pass])
    }

    // 当前账号（顺带刷新 allowed 状态）
    func me(_ token: String) async throws -> [String: Any] {
        try await request("/api/testpay/my", token: token)
    }

    // 扫码登录：生成票据
    func qrTicket() async throws -> [String: Any] {
        try await request("/api/testpay/qr/ticket")
    }

    // 扫码登录：确认（用当前 token 绑定票据）
    func qrConfirm(ticket: String, token: String) async throws -> [String: Any] {
        try await request("/api/testpay/qr/confirm", method: "POST",
                          body: ["ticket": ticket], token: token)
    }

    // 内测虚拟支付
    func virtualPay(orderNo: String, token: String) async throws -> [String: Any] {
        try await request("/api/testpay/virtual-pay", method: "POST",
                          body: ["order_no": orderNo], token: token)
    }

    // 账号订单数据：后端只回本人做过内测虚拟支付的订单
    func orders(_ token: String) async throws -> [[String: Any]] {
        let d = try await request("/api/testpay/my-orders", token: token)
        return d["orders"] as? [[String: Any]] ?? []
    }

    // 订单详情（聚合码页用）
    func order(_ no: String) async throws -> [String: Any] {
        try await request("/api/order/" + no)
    }
}
