import Foundation

// MARK: - 插件能力名（manifest.permissions 里声明的字符串）
//
// 只有这里列出的能力会被 bridge 前置校验；未声明的 API 一律返回 permission_denied。
// 支持三种写法：精确名（`chat.send`）、整组通配（`chat.*`）、全开（`*` / `all`）。
enum PluginPermission {
    static let all = "*"
    static let charactersRead = "characters.read"
    static let chatRead = "chat.read"
    static let chatSend = "chat.send"
    static let userProfile = "user.profile"
    static let storage = "storage"
    static let ui = "ui"
    static let net = "net"
    /// 官方插件专用：原生代理调用后端白名单接口（appId/appSecret 永不进 H5 包）。
    static let backend = "backend"

    /// 一个 bridge 方法需要的能力；nil = 基础能力，任何插件都能调。
    static func required(for method: String) -> String? {
        switch method {
        case "characters.list", "characters.get", "characters.getSetting":
            return charactersRead
        case "chat.getMessages", "chat.search", "chat.count":
            return chatRead
        case "chat.send":
            return chatSend
        case "user.getProfile":
            return userProfile
        case "storage.get", "storage.set", "storage.remove":
            return storage
        case "ui.toast", "ui.confirm", "ui.pickCharacter", "ui.openChat":
            return ui
        case "net.fetch":
            return net
        case "net.apiCall":
            return backend
        default:
            // info / ready / app.getInfo / app.setTitle / app.close / permissions.list
            return nil
        }
    }
}

/// `GET /v1/plugin/store` / `.../detail` 的一条。
/// 后端会补 sha256 与 official；老后端没有就留空 / false，绝不编造。
struct PluginStoreItem: Identifiable, Codable {
    var id: String
    var name: String = ""
    var icon: String = ""
    var description: String = ""
    var author: String = ""
    var version: String = ""
    var downloads: Int = 0
    var downloadUrl: String = ""
    var detailUrl: String = ""
    var sha256: String = ""
    var official: Bool = false
    /// detail 接口下发的 manifest（列表接口一般没有）。
    var manifest: PluginManifest?

    static func parse(_ raw: [String: Any]) -> PluginStoreItem? {
        guard let id = raw["id"] as? String, !id.isEmpty else { return nil }
        var item = PluginStoreItem(id: id)
        item.name = (raw["name"] as? String) ?? id
        item.icon = (raw["icon"] as? String) ?? ""
        item.description = (raw["description"] as? String) ?? (raw["desc"] as? String) ?? ""
        item.author = (raw["author"] as? String) ?? ""
        item.version = (raw["version"] as? String) ?? ""
        item.downloads = (raw["downloads"] as? NSNumber)?.intValue
            ?? (raw["downloads"] as? Int) ?? 0
        item.downloadUrl = (raw["downloadUrl"] as? String) ?? (raw["download_url"] as? String) ?? ""
        item.detailUrl = (raw["detailUrl"] as? String) ?? ""
        item.sha256 = (raw["sha256"] as? String) ?? ""
        item.official = (raw["official"] as? Bool)
            ?? ((raw["official"] as? NSNumber)?.boolValue ?? false)
        if let m = raw["manifest"] as? [String: Any] {
            item.manifest = PluginManifest.parse(m)
        }
        return item
    }

    /// 从 `data` / 顶层信封里解析一组条目。
    static func parseList(_ json: [String: Any]) -> [PluginStoreItem] {
        let d = (json["data"] as? [String: Any]) ?? json
        let rows = (d["items"] as? [[String: Any]])
            ?? (d["rows"] as? [[String: Any]])
            ?? (d["plugins"] as? [[String: Any]])
            ?? (json["items"] as? [[String: Any]])
            ?? []
        return rows.compactMap { parse($0) }
    }
}

/// 插件包内 `manifest.json`。所有字段都有默认值：缺字段不把整个包判为不可用。
struct PluginManifest: Codable {
    var id: String = ""
    var name: String = ""
    var version: String = ""
    var entry: String = "index.html"
    var display: String = "page"          // page / full
    var summary: String = ""
    var author: String = ""
    var permissions: [String] = []
    var domains: [String] = []

    /// 声明了某项能力？精确名 / 组通配 / 全开都算。
    func hasPermission(_ name: String) -> Bool {
        if permissions.contains("*") || permissions.contains("all") { return true }
        if permissions.contains(name) { return true }
        let group = name.components(separatedBy: ".").first ?? name
        return permissions.contains(group + ".*")
    }

    static func parse(_ raw: [String: Any]) -> PluginManifest {
        var m = PluginManifest()
        m.id = (raw["id"] as? String) ?? ""
        m.name = (raw["name"] as? String) ?? ""
        m.version = (raw["version"] as? String) ?? ""
        let entry = (raw["entry"] as? String) ?? "index.html"
        m.entry = entry.isEmpty ? "index.html" : entry
        let display = (raw["display"] as? String) ?? "page"
        m.display = (display == "full") ? "full" : "page"
        m.summary = (raw["description"] as? String) ?? (raw["summary"] as? String) ?? ""
        m.author = (raw["author"] as? String) ?? ""
        m.permissions = (raw["permissions"] as? [String]) ?? []
        m.domains = (raw["domains"] as? [String]) ?? []
        return m
    }

    /// detail 接口有时把 manifest 平铺在 data 里（没有 manifest 子对象）。
    static func fromDetail(_ json: [String: Any]) -> PluginManifest? {
        let d = (json["data"] as? [String: Any]) ?? json
        if let nested = d["manifest"] as? [String: Any] { return parse(nested) }
        // 只有看起来确实像 manifest（有 entry / permissions / domains 任一）才认，
        // 否则把一个纯商店条目误当 manifest，entry 会是空的。
        guard d["entry"] != nil || d["permissions"] != nil || d["domains"] != nil else { return nil }
        return parse(d)
    }
}

/// 本机已装插件的注册表条目。注册表文件放 `Documents/Plugins/registry.json`（设备级）。
struct PluginInstalled: Identifiable, Codable {
    var id: String
    var version: String
    var manifest: PluginManifest
    var permissions: [String]
    /// 安装时间（秒级时间戳）。
    var installedAt: Double

    var idValue: String { id }
}
