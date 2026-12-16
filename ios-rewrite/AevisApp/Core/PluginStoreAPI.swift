import Foundation

enum PluginError: LocalizedError {
    case http(Int)
    case tooLarge
    case badZip
    case manifest
    case unsafePath
    case cancelled

    var errorDescription: String? {
        switch self {
        case let .http(code): return "插件服务返回 \(code)"
        case .tooLarge: return "插件包超过 20MB 限制"
        case .badZip: return "插件包格式不正确"
        case .manifest: return "插件缺少有效的 manifest.json"
        case .unsafePath: return "插件包包含不安全的路径"
        case .cancelled: return "已取消"
        }
    }
}

/// `POST /v1/plugin/check-updates` 的一条更新提示（后端正在上线，404 时整表为空）。
struct PluginUpdate {
    var id: String
    var latest: String
    var downloadUrl: String
    var sha256: String
    var size: Int
    var official: Bool
}

/// 插件商店的网络层。全部走 `APIClient`：base URL / 线路回落 / 证书 pinning 与全 App 一致。
enum PluginStoreAPI {
    /// zip 硬上限 20MB（解压后还有 50MB / 2000 文件两道闸，见 PluginRegistry）。
    static let maxZipBytes = 20 * 1024 * 1024

    /// `GET /v1/plugin/store`（公开）。
    static func store() async throws -> [PluginStoreItem] {
        let json = try await APIClient.request("/v1/plugin/store")
        return PluginStoreItem.parseList(json)
    }

    /// `GET /v1/plugin/<id>/detail`（公开）。
    static func detail(_ pluginID: String) async throws -> PluginStoreItem {
        let enc = safeID(pluginID)
        guard !enc.isEmpty, enc == pluginID else { throw PluginError.unsafePath }
        let json = try await APIClient.request("/v1/plugin/\(enc)/detail")
        let d = (json["data"] as? [String: Any]) ?? json
        guard var item = PluginStoreItem.parse(d) else { throw APIError.decode("插件详情为空") }
        if item.manifest == nil { item.manifest = PluginManifest.fromDetail(json) }
        if item.sha256.isEmpty { item.sha256 = (d["sha256"] as? String) ?? "" }
        if item.downloadUrl.isEmpty {
            item.downloadUrl = (d["downloadUrl"] as? String) ?? ""
        }
        return item
    }

    /// `GET /v1/plugin/<id>/download?v=<ver>`：直接返回 zip。
    ///
    /// 后端给的 downloadUrl 可能是绝对地址，也可能是相对路径；两种都认。
    /// 相对路径按 `APIClient.orderedLines` 逐条回落，但**不用 JSON 信封解析**（zip 不是 JSON）。
    static func download(_ item: PluginStoreItem, version: String) async throws -> Data {
        let raw = item.downloadUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw APIError.decode("后端没给下载地址") }
        let ver = version.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? version
        if raw.hasPrefix("https://") || raw.hasPrefix("http://") {
            guard let u = URL(string: raw) else { throw APIError.decode("下载地址无效") }
            return try await fetchAbsolute(u)
        }
        var path = raw.hasPrefix("/") ? raw : "/" + raw
        if !path.contains("?") {
            path += "?v=\(ver)"
        }
        var lastError: Error?
        for line in APIClient.orderedLines where !line.base.isEmpty {
            guard let u = URL(string: line.base + path) else { continue }
            do {
                return try await fetchAbsolute(u)
            } catch {
                lastError = error
                continue
            }
        }
        throw lastError ?? PluginError.http(0)
    }

    private static func fetchAbsolute(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 30
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/zip", forHTTPHeaderField: "Accept")
        // 自签主线路必须走带 PinDelegate 的 session（mediaSession 按 host 推导）。
        let (data, resp) = try await APIClient.mediaSession(for: url).data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else { throw PluginError.http(code) }
        guard data.count <= maxZipBytes else { throw PluginError.tooLarge }
        return data
    }

    /// `POST /v1/plugin/check-updates`。
    ///
    /// 后端接口还没上线（404 / 5xx / 断网）时**返回空数组**：界面只显示本机已装版本，不崩、不弹错。
    static func checkUpdates(_ installed: [PluginInstalled]) async -> [PluginUpdate] {
        guard !installed.isEmpty else { return [] }
        let items: [[String: String]] = installed.map { ["id": $0.id, "version": $0.version] }
        do {
            let json = try await APIClient.request(
                "/v1/plugin/check-updates", method: "POST", body: ["items": items])
            let d = (json["data"] as? [String: Any]) ?? json
            let rows = (d["updates"] as? [[String: Any]])
                ?? (json["updates"] as? [[String: Any]]) ?? []
            return rows.compactMap { r in
                guard let id = r["id"] as? String, !id.isEmpty else { return nil }
                return PluginUpdate(
                    id: id,
                    latest: (r["latest"] as? String) ?? (r["version"] as? String) ?? "",
                    downloadUrl: (r["downloadUrl"] as? String) ?? "",
                    sha256: (r["sha256"] as? String) ?? "",
                    size: (r["size"] as? NSNumber)?.intValue ?? 0,
                    official: (r["official"] as? Bool)
                        ?? ((r["official"] as? NSNumber)?.boolValue ?? false)
                )
            }
        } catch {
            // 404 = 后端还没部署；其它错误同样降级，绝不把商店页打空。
            NSLog("[Plugin] check-updates 不可用，降级为本地版本：\(error.localizedDescription)")
            return []
        }
    }

    /// 版本比较：`1.2.0` > `1.1.9`。非数字段按字典序；缺段按 0。
    static func version(_ a: String, isNewerThan b: String) -> Bool {
        let ax = a.split(separator: ".").map(String.init)
        let bx = b.split(separator: ".").map(String.init)
        let n = max(ax.count, bx.count)
        for i in 0..<n {
            let av = i < ax.count ? ax[i] : "0"
            let bv = i < bx.count ? bx[i] : "0"
            if let ai = Int(av), let bi = Int(bv) {
                if ai != bi { return ai > bi }
            } else if av != bv {
                return av > bv
            }
        }
        return false
    }

    /// 只保留文件名安全的 id，挡掉 path traversal（`/v1/plugin/<id>/...` 的 id 也是）。
    private static func safeID(_ raw: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return String(raw.filter { allowed.contains($0) })
    }
}
