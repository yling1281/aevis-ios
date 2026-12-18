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
        // 2026-12-17：必须带 build。对外版本号统一成 1.0 后，服务端只有拿到 build 才按
        // 整数 build 判定更新（latestBuild=134 vs 133）；不带 build 会退回 version 比较
        // （1.0 < 1.0 = false）→ 133 永远查不到更新，还会把 bootstrap 写进来的 latest 清掉。
        let build = AppGate.appBuild
        let path = updatePath + "?platform=ios&version=" + (ver.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed) ?? ver) + "&build=" +
            (build.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? build) +
            "&channel=beta"

        do {
            // APIClient.request 内部已有「逐条线路回落 + 每线 pinning + 业务码解包」，
            // data 的键也会补到顶层，所以下面两种读法都成立。
            let json = try await APIClient.request(path, token: Session.shared.token)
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

    /// 打开安装入口。
    ///
    /// **2026-12-13 用户实测后拍板：不再绕链路，点更新就直接下载 IPA。**
    /// 原话：「你那个更新的不行，要不你就直接还是下载 IPA 吧」。
    /// 之前的三级链路（全能签 → itms-services → 浏览器）在真机上没一次走通：
    /// 全能签的 `nsk-sign://web?url=` 对未签名包不稳定，`itms-services` 又装不了未签名包，
    /// 最后全都落到浏览器 —— 那不如一开始就打开直链，少两层失败提示。
    ///
    /// 现在的行为：系统浏览器打开 IPA 直链（西安国内节点），文件下完后用户丢进
    /// 全能签 / 爱思 自己签。一个字都不多问。
    func openInstall() {
        // 2026-12-17：TestFlight 安装的包 → 直接跳 TestFlight 更新，不再下 IPA
        if TestFlightUpdate.isTestFlightBuild {
            TestFlightUpdate.open()
            return
        }
        let ipa = (latest?.ipaURL.isEmpty == false) ? (latest?.ipaURL ?? "") : QualifiedSignLauncher.fallbackIPAURL
        QualifiedSignLauncher.download(ipa)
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
    static let fallbackIPAURL = "https://api2.lingyan.cyou/dl/Aevis-2.87-build94-unsigned.ipa"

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
    ///
    /// 2026-12-13 起**不再使用**（用户实测走不通），保留只为兼容旧调用；新代码走 `download(_:)`。
    static func webURL(_ target: String) -> URL? {
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return URL(string: "\(scheme)://web?url=\(encoded(t))")
    }

    /// **直接下载 IPA**（2026-12-13 定稿）。
    ///
    /// 用户原话：「你那个更新的不行，要不你就直接还是下载 IPA 吧」——
    /// 真机上 `nsk-sign://web?url=` 与 `itms-services` 两条路都没走通（未签名包 + 系统安装服务限制），
    /// 每次失败还要多弹一层提示，体验比直接下载更糟。所以现在只有一条路：
    /// 浏览器打开 IPA 直链（西安国内节点），下完用户自己丢进全能签。
    ///
    /// 旧的三级链路实现已按用户口径撤掉，不要再往回加。
    ///
    /// - Parameter ipa: IPA 直链（必须是 https，且最好是国内节点）
    static func download(_ ipa: String) {
        let target = ipa.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        openInBrowser(target)
    }

    private static func openInBrowser(_ raw: String) {
        guard let url = URL(string: raw) else { return }
        UIApplication.shared.open(url)
    }
}
