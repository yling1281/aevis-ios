import Foundation
import UIKit

/// 用户协议和隐私政策的内容存储 —— 本地硬缓存 + 云端热更新。
///
/// ## 设计要点
/// - **本地硬缓存**：Documents/agreements/<name>.html，冷启动立刻能读
/// - **云端版本检查**：启动时请求 `/v1/app/legal/<kind>?v=<本地版本>`，服务端只回版本号
/// - **增量更新**：版本一致（`notModified`）就不下载正文，否则整篇替换
/// - **降级兜底**：接口失败退回静态 `terms.html` / `privacy.html` / `sdk.html`；
///   再失败就保留旧缓存，绝不空白
///
/// ## 内容来源（2026-12-13 改：以运营后台为准）
/// 用户：「用户隐私保护协议 SDK 这些都是可以向云端拉取的……它在我的后台做一个 JSON
/// 或者 HTML 编辑器编辑我们这堆文本」。运营改的是 `aevis_app_doc` 表，客户端这条链路
/// 必须是 `GET /v1/app/legal/<kind>`（`kind ∈ privacy / terms / sdk`）——
/// 以前 `remoteURL` 写死静态 `https://aevis.lingyan.cyou/terms.html`，后台改了 App 永远看不到。
///
/// ## 两份内容并存
/// - `contents`：**纯文本**（`htmlToPlainText` 转过），老调用点（关于页/登录页分块）继续读
/// - `htmls`：**原始 HTML**，交给 `RichAgreementView` 做结构化排版（标题/段落/项目符号）
///
/// ## 2026-12-11：对外一律是**纯文本**
/// 用户：「它的这个用户协议它属于一个 HTML 知道吗？它没有去拉取纯文本，我们是要搞纯文本的呀」。
/// 服务端下发的确实是 HTML；以前直接把 HTML 塞进 WKWebView 渲染，字体、行高、配色全归
/// 网页自己管，和 App 正文完全两张皮。现在入口统一走 `plainText(_:)`：
/// 云端/磁盘缓存仍以原始 HTML 落盘（版本比对、增量更新都按原文），**读出来先转纯文本**，
/// 界面用 SwiftUI `Text` 排版。转换见 `htmlToPlainText(_:)`（Foundation attrs 优先、
/// 正则兜底），不引第三方库。
///
/// ## 版本号格式
/// 云端返回 `version: "2026-11-25"` 这种日期字符串，本地存 `version_<name>` 键对比。
/// 版本号更高（字符串比较）就更新，否则用缓存。
final class AgreementContentStore: ObservableObject {
    static let shared = AgreementContentStore()

    /// 协议类型
    enum Name: String, CaseIterable, Identifiable {
        case terms = "terms"
        case privacy = "privacy"
        /// 第三方 SDK 清单（2026-12-13 新增）：与另外两份同一条链路，运营后台可编辑
        case sdk = "sdk"

        /// 给 `.sheet(item:)` 用（关于页里点哪条开哪条）
        var id: String { rawValue }
        
        /// 显示名称
        var displayName: String {
            switch self {
            case .terms: return "用户协议"
            case .privacy: return "隐私政策"
            case .sdk: return "第三方 SDK 清单"
            }
        }
        
        /// 服务端接口用的 kind（`GET /v1/app/legal/<kind>`）
        var kind: String { rawValue }
        
        /// 静态文件兜底 URL（接口失败才用；不删，防止接口整段挂掉时白屏）
        var remoteURL: URL {
            switch self {
            case .terms: return URL(string: "https://aevis.lingyan.cyou/terms.html")!
            case .privacy: return URL(string: "https://aevis.lingyan.cyou/privacy.html")!
            case .sdk: return URL(string: "https://aevis.lingyan.cyou/sdk.html")!
            }
        }
        
        /// Bundle 内置文件名
        var bundleResource: String {
            switch self {
            case .terms: return "terms-fallback"
            case .privacy: return "privacy-fallback"
            case .sdk: return "sdk-fallback"
            }
        }
    }
    
    // MARK: - 状态
    
    /// 各协议的当前内容（**纯文本**，已从 HTML 转过；磁盘缓存里仍是原始 HTML）
    @Published private(set) var contents: [Name: String] = [:]
    
    /// 各协议的**原始 HTML**（结构化排版用，见 `RichAgreementView`）。
    /// 与 `contents` 同源：读盘 / 下载时两份一起填，绝不只填一份。
    @Published private(set) var htmls: [Name: String] = [:]
    
    /// 各协议的当前版本（日期字符串）
    @Published private(set) var versions: [Name: String] = [:]
    
    /// 是否正在加载
    @Published private(set) var isLoading = false
    
    /// 加载错误信息（用于调试）
    @Published private(set) var lastError: String?
    
    // MARK: - 存储路径
    
    private let cacheDirectory: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("agreements", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }()
    
    private func cacheFileURL(_ name: Name) -> URL {
        cacheDirectory.appendingPathComponent("\(name.rawValue).html")
    }
    
    private func versionKey(_ name: Name) -> String {
        "aevis.agreement.version.\(name.rawValue)"
    }
    
    // MARK: - 初始化
    
    private init() {
        // 先读本地缓存（同步，立刻能显示）
        for name in Name.allCases {
            loadFromCache(name)
        }
    }
    
    // MARK: - 读取
    
    /// 获取协议**纯文本**（优先返回缓存，无缓存返回空字符串）。
    /// 界面只用这个（`ScrollView + Text`），不要再拿原始 HTML 去开 WebView。
    func plainText(_ name: Name) -> String {
        contents[name] ?? ""
    }
    
    /// 获取协议**原始 HTML**（服务端下发的原文，给 `RichAgreementView` 分块排版）。
    /// 为空表示还没拉到内容，调用方应退回纯文本或占位。
    func html(_ name: Name) -> String {
        htmls[name] ?? ""
    }
    
    /// 获取协议版本号
    func version(_ name: Name) -> String {
        versions[name] ?? ""
    }
    
    // MARK: - 本地缓存
    
    /// 从磁盘缓存加载（同步）
    private func loadFromCache(_ name: Name) {
        let fileURL = cacheFileURL(name)
        
        // 1. 尝试读取磁盘缓存（文件里是 HTML，读出来转纯文本）
        if let data = try? Data(contentsOf: fileURL),
           let html = String(data: data, encoding: .utf8), !html.isEmpty {
            htmls[name] = html
            contents[name] = Self.htmlToPlainText(html)
            // 读取版本号
            versions[name] = UserDefaults.standard.string(forKey: versionKey(name)) ?? ""
            return
        }
        
        // 2. 无磁盘缓存，用 Bundle 内置兜底
        if let url = Bundle.main.url(forResource: name.bundleResource, withExtension: "html"),
           let data = try? Data(contentsOf: url),
           let html = String(data: data, encoding: .utf8) {
            htmls[name] = html
            contents[name] = Self.htmlToPlainText(html)
            // 内置版本号
            versions[name] = "builtin"
            return
        }
        
        // 3. 连内置都没有，返回空（后续云端更新会填上）
        htmls[name] = ""
        contents[name] = ""
        versions[name] = ""
    }
    
    /// 保存到磁盘缓存（`html` 是云端原文，落盘存原文；内存里的 `contents` 存纯文本）
    private func saveToCache(_ name: Name, html: String, version: String) {
        let fileURL = cacheFileURL(name)
        do {
            try html.write(to: fileURL, atomically: true, encoding: .utf8)
            UserDefaults.standard.set(version, forKey: versionKey(name))
            htmls[name] = html
            contents[name] = Self.htmlToPlainText(html)
            versions[name] = version
        } catch {
            NSLog("AgreementContentStore: 保存缓存失败 \(name.rawValue): \(error)")
        }
    }

    // MARK: - HTML → 纯文本（2026-12-11）

    /// 把服务端下发的 HTML 转成可以放心丢给 `Text` 的纯文本。
    ///
    /// 两层：
    /// 1. **Foundation**：`NSAttributedString(documentType: .html)` 让系统解析，语义最准；
    /// 2. **正则兜底**：Foundation 偶发解析失败（缺 charset、标签畸形），就自己剥
    ///    `<script>/<style>`、块级标签换行、去余标签、解实体、压空行。
    ///
    /// 只用 Foundation，不引第三方库。
    static func htmlToPlainText(_ html: String) -> String {
        let raw = html.replacingOccurrences(of: "\r\n", with: "\n")
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }

        // 1. 系统解析
        if let data = raw.data(using: .utf8),
           let attr = try? NSAttributedString(
                data: data,
                options: [
                    .documentType: NSAttributedString.DocumentType.html,
                    .characterEncoding: String.Encoding.utf8.rawValue
                ],
                documentAttributes: nil) {
            let s = tidy(attr.string)
            // 解析出来只剩空白（例如整页都被 CSS 藏了）也走兜底
            if !s.isEmpty { return s }
        }

        // 2. 正则兜底
        return tidy(stripTags(raw))
    }

    /// 正则兜底：剥标签 + 解实体。
    private static func stripTags(_ html: String) -> String {
        var s = html
        // `<script>` / `<style>` 连同内容一起扔掉（旧实现漏了这步，CSS 被当正文打出来）
        for tag in ["script", "style"] {
            let pattern = "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)\\s*>"
            if let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                s = re.stringByReplacingMatches(
                    in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            }
        }
        // 块级标签 → 换行（先于「去掉其余标签」，否则段落会粘成一行）
        let blocks = "(?i)<\\s*(br|/p|/div|/h[1-6]|/li|/tr|/section|/article)\\s*/?>"
        if let re = try? NSRegularExpression(pattern: blocks) {
            s = re.stringByReplacingMatches(
                in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n")
        }
        // 其余标签
        if let re = try? NSRegularExpression(pattern: "<[^>]+>") {
            s = re.stringByReplacingMatches(
                in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }
        // 实体：常用几个直接换（`&nbsp;` 换成空格，不要换行）
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&emsp;", " "), ("&ensp;", " "),
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&ldquo;", "“"), ("&rdquo;", "”"), ("&mdash;", "—"), ("&hellip;", "…")
        ]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        return s
    }

    /// 收尾：逐行去首尾空白、连续空行压成一个、整体去首尾空行。
    private static func tidy(_ text: String) -> String {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var out: [String] = []
        for line in lines {
            if line.isEmpty && (out.isEmpty || out.last?.isEmpty == true) { continue }
            out.append(line)
        }
        while out.last?.isEmpty == true { out.removeLast() }
        return out.joined(separator: "\n")
    }
    
    // MARK: - 云端更新
    
    /// 检查并更新所有协议（启动时调用）
    @MainActor
    func checkAndUpdateAll() async {
        guard !isLoading else { return }
        isLoading = true
        lastError = nil
        
        defer { isLoading = false }
        
        for name in Name.allCases {
            await checkAndUpdate(name)
        }
    }
    
    /// 检查并更新单个协议：**先走运营后台的接口**，失败才退回静态文件。
    ///
    /// 顺序不能反 —— 静态 `terms.html` 是官网那份，后台改的是 `aevis_app_doc` 表，
    /// 先拉静态等于把后台的编辑永久覆盖掉（这正是修之前的老 bug）。
    @MainActor
    private func checkAndUpdate(_ name: Name) async {
        if await fetchFromServer(name) { return }
        await fetchFromStaticFallback(name)
    }

    // MARK: - 服务端接口（运营后台 → App）

    /// `GET /v1/app/legal/<kind>?v=<本地版本>`。
    ///
    /// 走 `APIClient.request`（换线 / 回落 / 信封解包全在那一层），不自己拼 base，
    /// 否则用户切了线路这里就 404。返回 `true` 表示「服务端给出了结论，不用再退兜底」。
    ///
    /// - `notModified == true`：服务端与本地版本一致（或服务端压根没这份文档），
    ///   沿用内存/磁盘缓存，**一个字都不改**；
    /// - 否则把 `html` **原文**落盘 + 存版本号。
    @MainActor
    private func fetchFromServer(_ name: Name) async -> Bool {
        var path = "/v1/app/legal/\(name.kind)"
        let localVersion = versions[name] ?? ""
        if !localVersion.isEmpty && localVersion != "builtin" {
            let encoded = localVersion.addingPercentEncoding(
                withAllowedCharacters: .urlQueryAllowed) ?? localVersion
            path += "?v=\(encoded)"
        }

        do {
            let json = try await APIClient.request(path)

            let notModified = (json["notModified"] as? Bool) ?? false
            let version = (json["version"] as? String) ?? ""

            if notModified {
                // 本地有货 → 什么都不做；本地没货（服务端也没有这份文档）→ 交给静态兜底
                let hasLocal = !(htmls[name] ?? "").isEmpty
                if !hasLocal && version.isEmpty { return false }
                if !version.isEmpty { versions[name] = version }
                NSLog("AgreementContentStore: \(name.rawValue) 未更新（notModified）")
                return true
            }

            let html = (json["html"] as? String) ?? ""
            guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                // 服务端返回空正文：不要拿空串覆盖掉本地好内容
                NSLog("AgreementContentStore: \(name.rawValue) 服务端正文为空，保留缓存")
                return false
            }

            let serverVersion = version.isEmpty
                ? ISO8601DateFormatter().string(from: Date())
                : version
            saveToCache(name, html: html, version: serverVersion)
            NSLog("AgreementContentStore: \(name.rawValue) 已更新至 \(serverVersion)（接口）")
            return true

        } catch {
            // 失败不上抛：保留旧缓存，界面照旧能看
            NSLog("AgreementContentStore: 拉取 \(name.rawValue) 失败: \(error)")
            if (contents[name] ?? "").isEmpty {
                lastError = "加载 \(name.displayName) 失败: \(error.localizedDescription)"
            }
            return false
        }
    }

    // MARK: - 静态文件兜底（接口整段挂掉时才走到这里）

    /// 老的静态拉取逻辑，原样保留作兜底。
    @MainActor
    private func fetchFromStaticFallback(_ name: Name) async {
        // 简化方案：直接请求内容，用 ETag / Last-Modified 做版本号
        var request = URLRequest(url: name.remoteURL)
        request.httpMethod = "GET"
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        
        // 如果有本地版本，带上 If-Modified-Since（让服务器返回 304）
        let localVersion = versions[name] ?? ""
        if !localVersion.isEmpty && localVersion != "builtin" {
            // 假设版本号是日期字符串，转成 HTTP 日期格式
            request.setValue(localVersion, forHTTPHeaderField: "If-Modified-Since")
        }
        
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            
            guard let httpResponse = response as? HTTPURLResponse else {
                throw NSError(domain: "AgreementContentStore", code: -1,
                              userInfo: [NSLocalizedDescriptionKey: "无效响应"])
            }
            
            // 304 Not Modified：云端没变，用本地缓存
            if httpResponse.statusCode == 304 {
                NSLog("AgreementContentStore: \(name.rawValue) 未更新（304）")
                return
            }
            
            guard httpResponse.statusCode == 200 else {
                throw NSError(domain: "AgreementContentStore", code: httpResponse.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: "HTTP \(httpResponse.statusCode)"])
            }
            
            // 解析内容
            guard let html = String(data: data, encoding: .utf8), !html.isEmpty else {
                throw NSError(domain: "AgreementContentStore", code: -1,
                              userInfo: [NSLocalizedDescriptionKey: "内容为空"])
            }
            
            // 用 Last-Modified 或当前日期作为版本号
            let serverVersion = httpResponse.value(forHTTPHeaderField: "Last-Modified")
                ?? ISO8601DateFormatter().string(from: Date())
            
            // 保存到缓存
            saveToCache(name, html: html, version: serverVersion)
            NSLog("AgreementContentStore: \(name.rawValue) 已更新至 \(serverVersion)")
            
        } catch {
            // 更新失败，保留本地缓存，不上报错（让用户正常看旧版本）
            NSLog("AgreementContentStore: 更新 \(name.rawValue) 失败: \(error)")
            // 如果本地无缓存，记录错误（调试用）
            if contents[name]?.isEmpty ?? true {
                lastError = "加载 \(name.displayName) 失败: \(error.localizedDescription)"
            }
        }
    }
    
    /// 强制刷新单个协议（用户手动下拉刷新时调用）
    @MainActor
    func refresh(_ name: Name) async {
        await checkAndUpdate(name)
    }
}
