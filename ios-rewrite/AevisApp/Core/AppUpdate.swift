import Foundation
import SwiftUI
import UIKit

/// App 更新检查（2026-11-22 新版重写工程，从旧工程 `Core/AppUpdate.swift` 搬来并精简）
///
/// 只做「配置与文案」层面的热更：最新版本号、强制标记、更新文案、IPA/OTA 地址。
/// iOS 禁止动态下发可执行代码，Swift 代码不可热更（App Store 审核指南 3.3.2）。
/// 服务端 `force=1` 时弹窗不可关闭，用户必须更新后才能继续使用 App。
///
/// 安装的现实边界：沙盒内 App 无法自我安装 IPA。
/// - `installHint=ota`：走 `itms-services://` 跳系统安装页；
/// - `installHint=ipa_manual`：只能下载到「文件」再交由签名工具安装，
///   界面文案必须如实说明，不能让用户以为点一下就能装好。
@MainActor
final class AppUpdateCenter: ObservableObject {
    static let shared = AppUpdateCenter()

    /// 更新检查走 **APIClient 的线路回落**，不再写死域名。
    ///
    /// 2026-11-28 实测：国内（福建机、真机同网段）访问 `aevis.cn` 20 秒超时、直接 000，
    /// 而这里原来写死 `https://aevis.cn/prod-api/aevis` —— 结果国内用户**永远收不到更新**，
    /// 服务端 force 改成什么都不会弹。港区那台在两端（101 与港区）的自测都是好的，
    /// 所以这个 bug 在服务器侧怎么测都测不出来。
    ///
    /// 现在统一交给 `APIClient.request(_:)`：按线路表逐条回落（直连/北京/港区），
    /// 每条线路自己的 pinning 也由它处理，谁通就用谁。
    private let updatePath = "/v1/app/update"

    @Published var latest: UpdateInfo?
    @Published var dismissed = false
    @Published var checking = false

    private var lastCheck: Date = .distantPast
    /// 节流窗口（2026-11-24 从 6 小时改为 30 分钟）。
    /// 原来 6 小时会让「强制更新」在用户 6 小时内查过的场景下**根本不查 → 不弹**，
    /// 这正是「强更不弹」的根因。`/v1/app/update` 只是个 GET，30 分钟足够省，又不耽误强更。
    /// 注意 `lastCheck` 是**内存态**（不持久化），每次冷启动都是 `.distantPast`，
    /// 所以冷启动必然通过节流、每次都查。
    private let checkInterval: TimeInterval = 30 * 60   // 30 分钟

    private init() {}

    // MARK: - 模型

    struct UpdateInfo: Equatable {
        let current: String
        let latest: String
        let force: Bool
        let notes: String
        let ipaURL: String
        let otaURL: String
        let installHint: String

        var hasOTA: Bool { installHint == "ota" && !otaURL.isEmpty }
    }

    // MARK: - 检测

    /// 是否该弹窗：低于 latest 或强制更新，且用户本次未忽略。
    var shouldPrompt: Bool {
        guard let info = latest else { return false }
        if info.force { return true }          // 强制更新无视「稍后」
        return !dismissed
    }

    /// 启动 / 回前台时调用。带 30 分钟短节流，避免频繁请求；`force=true` 可无视节流（冷启动用）。
    func checkIfNeeded(force: Bool = false) async {
        if !force, Date().timeIntervalSince(lastCheck) < checkInterval { return }
        await check()
    }

    func check() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }

        let ver = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.0.0"
        let path = updatePath + "?platform=ios&version=" + (ver.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed) ?? ver)

        do {
            // APIClient.request 内部已有「逐条线路回落 + 每线 pinning + 业务码解包」，
            // data 的键也会补到顶层，所以下面两种读法都成立。
            let json = try await APIClient.request(path)
            let payload = (json["data"] as? [String: Any]) ?? json
            lastCheck = Date()

            // 服务端布尔兼容（2026-11-25）：`update` / `force` 不能只按 `as? Bool` 读。
            // 线上实测这两个字段是真 bool，但 RuoYi 侧其他接口有把布尔序列化成 1/0 的先例，
            // 强更标记一旦被读成 false，用户就直接绕过门禁了 —— 这里一律走宽松解析。
            guard Self.boolValue(payload["update"]) else {
                latest = nil
                return
            }
            latest = UpdateInfo(
                current: (payload["current"] as? String) ?? ver,
                latest: (payload["latest"] as? String) ?? "",
                force: Self.boolValue(payload["force"]),
                notes: (payload["notes"] as? String) ?? "",
                ipaURL: (payload["ipaUrl"] as? String) ?? "",
                otaURL: (payload["otaUrl"] as? String) ?? "",
                installHint: (payload["installHint"] as? String) ?? "ipa_manual"
            )
            dismissed = false
        } catch {
            // 网络失败静默：更新检测不该阻塞使用
        }
    }

    // MARK: - 动作

    /// 宽松布尔解析：真 bool / `1`-`0` / `"true"`-`"false"` 都认。
    ///
    /// 只用于 `update` / `force` 这两个**门禁**字段。它们读错的后果不对称：
    /// 读成 false = 用户绕过强制更新门禁继续用旧版；读成 true 最多多弹一次窗。
    /// 所以这里宁可宽，不可严。
    static func boolValue(_ any: Any?) -> Bool {
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber { return n.boolValue }
        if let s = any as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return t == "true" || t == "1" || t == "yes"
        }
        return false
    }

    /// 打开安装入口。**2026-12-13 按服务端新契约改成三级链路**（服务端 `/v1/app/update`
    /// 现在同时下发 `ipaUrl` 与 `otaUrl`，`installHint` 变为 `ota`）：
    ///
    /// ① `nsk-sign://web?url=<ipa 直链>` —— 已装全能签：下载 + 签名 + 安装一步到位。
    ///    这是线上（未签名 IPA）唯一顺滑的路径，所以永远排第一；
    /// ② `itms-services://?action=download-manifest&url=<otaUrl>` —— ①唤起失败（没装全能签）才试；
    /// ③ 系统浏览器打开 ipa 直链 —— 落到「文件」，再由用户拿签名工具安装。
    func openInstall() {
        guard let info = latest else {
            QualifiedSignLauncher.openChain(ipa: QualifiedSignLauncher.fallbackIPAURL, manifest: "")
            return
        }
        let ipa = info.ipaURL.isEmpty ? QualifiedSignLauncher.fallbackIPAURL : info.ipaURL
        QualifiedSignLauncher.openChain(ipa: ipa, manifest: Self.manifestURL(from: info.otaURL))
    }

    /// 只有**真的像 OTA 清单**才允许进 `itms-services`。
    ///
    /// `AppBootstrap.syncUpdateCenter` 把服务端的 `url` 同时塞进了 `ipaURL` 和 `otaURL`，
    /// 那条 `url` 可能是 ipa 直链 —— 拿它去 `itms-services` 必然失败（还会打断链路）。
    /// `UpdateManifest` 文件头写了：清单必须是公网 https 的 plist。
    static func manifestURL(from raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard t.hasPrefix("https://"), t.hasSuffix(".plist") else { return "" }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func dismiss() { dismissed = true }
}

// MARK: - 全能签唤起

/// 「点更新 → 直接在全能签里下载并安装」。
///
/// 依据全能签官方 API 页（`https://signall-api.nuosike.com/url/api.php`，2026-12 实测）：
/// - `nsk-sign://web?url=<网址>`：唤起全能签打开网址；**url 是 IPA 直链时会下载并导入**；
/// - scheme 是 `nsk-sign`，不是网上教程常写的 `sign://`。
///
/// 为什么不用 `canOpenURL` 做前置判断：iOS 9 起对未写进 `LSApplicationQueriesSchemes`
/// 的 scheme 一律返回 `false`（假阴性），判断不可靠还要改 Info.plist；
/// `open(_:options:completionHandler:)` 的 completion 会如实给出「没装 → false」，
/// 拿它做回落既准确又零配置。
enum QualifiedSignLauncher {
    static let scheme = "nsk-sign"

    /// 兜底 IPA 直链（`/v1/app/update` 还没拿到数据时用），与线上分发包一致。
    /// 2026-12-13：从境外节点换成西安国内节点 —— 境外下行在手机上经常中途断。
    static let fallbackIPAURL = "https://api2.lingyan.cyou/dl/Aevis-2.85-build92-unsigned.ipa"

    /// query value 编码：`.urlQueryAllowed` **不**转义 `?` `&` `=` `+` `#` `%`，
    /// 直接用它拼参数，IPA 地址一旦带查询串就会把 `url` 参数拦腰截断。
    private static var queryValueAllowed: CharacterSet {
        var cs = CharacterSet.urlQueryAllowed
        cs.remove(charactersIn: "?&=+#%")
        return cs
    }

    static func encoded(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? raw
    }

    /// `nsk-sign://web?url=<percent-encoded>`
    static func webURL(_ target: String) -> URL? {
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return URL(string: "\(scheme)://web?url=\(encoded(t))")
    }

    /// 先唤起全能签；设备上没装（completion 为 `false`）→ 回落原浏览器打开 IPA 直链。
    static func open(_ target: String) {
        guard let nsk = webURL(target) else { return }
        UIApplication.shared.open(nsk, options: [:]) { opened in
            guard !opened else { return }
            // completion 不保证在主线程回调，跳回主线程再开浏览器。
            DispatchQueue.main.async {
                if let direct = URL(string: target) {
                    UIApplication.shared.open(direct)
                }
            }
        }
    }

    /// 三级安装链路（2026-12-13）：①全能签 → ②`itms-services` 拉 OTA 清单 → ③浏览器下载。
    ///
    /// - `ipa`：IPA 直链，①③用它；
    /// - `manifest`：OTA 清单地址，**必须是公网 https 的 .plist**，空串=没有清单，直接跳过②。
    ///
    /// 为什么 `itms-services` 只能吃公网清单：那个 URL 是 **iOS 系统安装服务进程**去下载的，
    /// 它读不到 App 沙盒，喂 `file://` 或本地 `Documents` 路径一定失败
    /// （详见 `UpdateManifest` 文件头）。
    ///
    /// 为什么先全能签再 itms：线上发的是未签名 IPA，`itms-services` 装不了未签名包；
    /// 全能签能直接吃掉 IPA 链接自己签名安装，所以它永远排第一。
    static func openChain(ipa: String, manifest: String) {
        let target = ipa.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, let nsk = webURL(target) else { return }
        UIApplication.shared.open(nsk, options: [:]) { opened in
            guard !opened else { return }
            // completion 不保证在主线程，统一跳回主线程再走下一级
            DispatchQueue.main.async {
                guard !manifest.isEmpty,
                      let itms = UpdateManifest.itmsServicesURL(manifestURL: manifest) else {
                    openInBrowser(target)
                    return
                }
                UIApplication.shared.open(itms, options: [:]) { ok in
                    guard !ok else { return }
                    DispatchQueue.main.async { openInBrowser(target) }
                }
            }
        }
    }

    private static func openInBrowser(_ raw: String) {
        guard let url = URL(string: raw) else { return }
        UIApplication.shared.open(url)
    }
}
