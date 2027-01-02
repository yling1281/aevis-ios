import Foundation
import Security
import UIKit

/// 所有网络请求。
///
/// 默认走直连 `https://103.236.72.107:54319`（2026-11-24 用户拍板恢复）：NAT 端口映射，
/// 实测 ~0.13s，比北京隧道（~0.15s）快一个数量级。
/// 直连自签证书，靠 `PinDelegate` 放行该 host:port 的 serverTrust + Info.plist ATS 例外；
/// 万一某台设备证书就是过不了，`request` 会自动回落到北京（见下方 orderedLines），
/// 不会卡死。线路地址一律不上屏，用户只见城市名。
///
/// 2026-11 用户决定**关闭原来的第三条境外备用线路**（延迟 0.5~1.4s 且长期不稳），
/// 线路收敛为 直连 → 北京 两条。删掉 `lines` 里的对应条目即可：`orderedLines`、
/// 失败降权、自动选择全部按数组长度自适应，无需改动任何逻辑。
///
/// 契约与安卓完全一致；错误一律抛 `APIError`，由 View 决定怎么显示。
enum APIError: LocalizedError {
    case http(Int, String)
    case decode(String)
    /// 离线只读骨架：所有线路都连不上，写操作被网络层拦下（见 `performRequest`）。
    /// 单独一个 case 是为了让界面能识别并提示「需要联网」，而不是弹一句网络异常。
    case offline

    var errorDescription: String? {
        switch self {
        case let .http(code, msg):
            // 全部文案收口到 `userFacingMessage(code:serverMessage:)`，这里不再写死。
            return Self.userFacingMessage(code: code, serverMessage: msg)
        case let .decode(m): return "数据解析失败：\(m)"
        case .offline: return "当前处于离线状态，该操作需要联网后才能完成。"
        }
    }

    // MARK: - 业务码 → 用户文案（全工程唯一真源）

    /// 业务码分层（2026-12-09 建立，2026-12-12 改掉「一刀切网络不稳」）。
    ///
    /// 用户报「账号被封了却只提示登录已过期」：以前 `401` 一刀切成「登录已过期」，
    /// 封禁/冻结/注销（4113/4114/4115）落进通用错误，用户看不到真实原因。
    ///
    /// 用户又报「什么叫网络不太稳定啊」：以前 `code >= 500` 一律糊成
    /// 「网络不太稳定，点重试」，把服务端 500、402 墨点不足、409 聊天太少全盖掉了，
    /// 用户按「网络」去排查，永远查不到真原因。
    ///
    /// 现在按码分开，**所有界面一律调这个函数**，不许再在 View 里写死中文。
    /// 原则：**服务端给了人话就用服务端的人话，客户端只在完全没有信息时才兜底**：
    ///
    ///     4114           → 该账号已被封禁
    ///     4115           → 该账号已被冻结，请联系客服解冻
    ///     4113           → 账号已注销
    ///     4401 / 401     → 登录已过期，请重新登录（token 无效 / 过期 / 被 revoke）
    ///     402            → 服务端 msg（如「墨点不足，整理需要 N 墨点，当前 M」）；没有兜底「墨点不足，先去充一点」
    ///     409            → 服务端 msg（如「聊天还太少」）；没有兜底「聊天还太少，攒一点再来」
    ///     503            → 服务端 msg；没有兜底「服务暂时不可用，稍后再试」
    ///     其它 5xx        → 服务端 msg；**真的没有 msg 时**才兜底「网络不太稳定，点重试」
    ///     其它 4xx        → 服务端 msg；没有才兜底「网络不太稳定，点重试」
    ///
    /// - Parameters:
    ///   - code: HTTP 状态码或业务码（服务端 `err()` 的 code，HTTP 可能是 200）。
    ///   - serverMessage: 服务端 msg；有人话就优先用它，只在为空时才用客户端兜底文案。
    static func userFacingMessage(code: Int, serverMessage msg: String = "") -> String {
        let text = humanServerMessage(msg)
        switch code {
        case 4114:
            return "该账号已被封禁"
        case 4115:
            return "该账号已被冻结，请联系客服解冻"
        case 4113:
            return "账号已注销"
        case 4401, 401:
            return "登录已过期，请重新登录"
        case 402:
            // 记忆中心整理 / 其它扣墨点的动作：后端会带「需要 N 墨点，当前 M」。
            return text.isEmpty ? "墨点不足，先去充一点" : text
        case 409:
            // 剧情需要先有聊天：只说「聊天太少」，别让用户以为是网络问题。
            return text.isEmpty ? "聊天还太少，攒一点再来" : text
        case 503:
            // 服务端明确说不可用（维护 / 依赖挂了），这时说「网络不稳」是骗用户。
            return text.isEmpty ? "服务暂时不可用，稍后再试" : text
        default:
            // 2026-12-04 用户报：界面弹「请求失败(502)」——技术话术不该给用户看。
            return text.isEmpty ? "网络不太稳定，点重试" : text
        }
    }

    /// 服务端 msg 里剔掉「技术占位」，留下的才算能给人看的话。
    ///
    /// `attemptRequest` 在业务信封没有 msg 时会自己塞一句「请求失败（4111）」，
    /// 这种句子既不是人话、又会挡住上面的兜底文案，所以按「没有 msg」处理。
    private static func humanServerMessage(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("（", "）"), ("(", ")")] {
            let head = "请求失败\(open)"
            if t.hasPrefix(head), t.hasSuffix(close) {
                let inner = String(t.dropFirst(head.count).dropLast(close.count))
                if Int(inner) != nil { return "" }
            }
        }
        return t
    }

    /// 账号**状态**类（不是 token 过期）：封禁 / 冻结 / 注销。
    /// 收到这三个码必须清本地登录态、回登录页，且文案要按真实原因显示。
    static func isAccountStatusCode(_ code: Int) -> Bool {
        code == 4113 || code == 4114 || code == 4115
    }

    /// 「要重新登录」类：401/403 掉签、4401 token 失效、4113/4114/4115 账号状态。
    /// 统一进同一条 relogin 流程，只是文案由 `userFacingMessage` 分开。
    static func isReloginCode(_ code: Int) -> Bool {
        code == 401 || code == 403 || code == 4401 || isAccountStatusCode(code)
    }

    /// 账号状态类文案的第二行说明（登录页横幅用）。非账号状态码返回 nil。
    static func accountStatusHint(code: Int) -> String? {
        switch code {
        case 4114: return "如需申诉，请联系 Aevis 客服。"
        case 4115: return "解冻需要人工处理，请联系 Aevis 客服。"
        case 4113: return "该账号已注销，如需继续使用请重新注册。"
        default: return nil
        }
    }

    /// 密码相关业务码 → 中文（找回 / 修改密码共用，别在 View 里各写一套）。
    ///
    /// 后端这两个接口把业务码放在 **data 里**（HTTP 恒 200、顶层 code 也是 200），
    /// `attemptRequest` 只按顶层 code 抛错，所以 APIClient 里会显式
    /// `throw APIError.http(业务码, msg)`，这里再翻译成用户话术。
    ///
    ///     4103 邮箱格式不对 / 4122 验证码不是 6 位 / 4104 密码太短（至少 8 位）
    ///     4106 邮箱未注册   / 4123 验证码不对或已过期 / 4107 原密码不对
    ///     4114 封禁         / 4115 冻结
    static func passwordMessage(_ error: Error) -> String {
        guard let api = error as? APIError, case let .http(code, msg) = api else {
            let m = error.localizedDescription
            return m.isEmpty ? "操作失败，请稍后再试" : m
        }
        switch code {
        case 4103: return "邮箱格式不对"
        case 4122: return "验证码必须是 6 位数字"
        case 4104: return "密码太短，至少 8 位"
        case 4106: return "这个邮箱还没注册，去注册一个"
        case 4123: return "验证码不对或已过期"
        case 4107: return "原密码不对"
        default:   return userFacingMessage(code: code, serverMessage: msg)
        }
    }

    /// 是否「需要联网」类的错误。界面据此显示「重试」而不是「换线路」。
    var isOffline: Bool {
        if case .offline = self { return true }
        return false
    }
}

extension Notification.Name {
    /// 账号状态异常（封禁 4114 / 冻结 4115 / 注销 4113）。由 `APIClient` 在抛错前广播，
    /// `Session` 订阅后统一清登录态并把用户送回登录页（附真实原因）。
    /// 走通知而不是直接调 `Session`：网络层不依赖会话层，谁先初始化都不会踩空。
    static let aevisAccountStatusBlocked = Notification.Name("aevis.accountStatusBlocked")
    /// 2026-12-14：某个角色的「聊天模式」（普通 / 内心 OS）变了。
    /// 由 `APIClient.setOutputStyle` 在写 UserDefaults 后广播（object = personaID）；
    /// 聊天页订阅后立刻刷新 `chatStyle`，不用退出重进才生效。
    static let aevisChatStyleChanged = Notification.Name("aevis.chatStyleChanged")
}

struct APIClient {
    /// 线路（2026-11-17，147/148）：UI 只显示名字，**地址一律不上屏**。
    struct Line: Identifiable, Equatable {
        let id: String        // 内部 key，也用作持久化
        let name: String      // 北京 / 直连（现存两条线路）
        let base: String      // 真实地址；留空 = 暂不可用
        let pinning: Bool     // 仅「直连」为 true（自签证书）
        var note: String = "" // 半窗里的用户向短注（最快/默认/备用）
        /// 这台服务器自己的公网 IP（服务端下发，用来区分线路 / 展示 / 排查）。空 = 未下发。
        var ip: String = ""
    }

    /// **bootstrap 引导线路**（2026-12-01「空壳化」后的定位，别再看错）。
    ///
    /// 它**只**用于「云端线路表还没拉下来时，把第一个请求发出去」：
    /// 冷启动拉 `/v1/app/config`、拉 `/v1/app/gate`、以及 `APIClient.lines` 在云端为空时的兜底。
    ///
    /// 它**不再**是业务展示的数据源：服务器状态页、登录页选线、自动换线排序全部走
    /// `AevisHosts.cloudLines`（接口驱动）。加机器仍然不用发版 —— 服务端配 `app_account_lines` 即可，
    /// 这里的条目只是「第一次开机时不知道服务器在哪」的那几个已知入口。
    ///
    /// 用户要求原文：「模型/模型状态/线路全部接口驱动（删本地硬编码），
    /// 允许保留『首次启动拉配置前的 bootstrap 兜底』，但只能用于发第一个请求、不能用于业务展示。」
    ///
    /// 顺序 = 兜底时的尝试顺序。2026-11-27 用户拍板三地分工：
    /// **4-4（101.251.167.55，域名 api.lingyan.cyou）是主服务器，北京是备用，
    /// 加速节点只做媒体缓存、不进线路表**。
    ///
    /// 主线路走自签 CA（`Aevis Direct CA`，10 年），靠 `PinDelegate` 按 host 放行。
    /// 注意：`pinning` 字段在这里已经**不参与**任何判定（判定改由 `requiresPinning(base:)` 按 host
    /// 推导），保留它只是为了兼容 `Line` 结构体的既有形态与 UI 显示。
    /// 2026-12-31：动态 API 入口（App 启动先问北京入口节点拉 `/v1/app/entry`，可更新）。
    /// 之后所有请求只打这个入口；不再按 `/v1/ping` 的负载自己选线（负载均衡放服务端）。
    private static let entryBaseKey = "aevisEntryBase"
    static let entryDefault = "https://api.lingyan.cyou"
    static let entryHosts = ["https://q7m3ax.lingyan.cyou", "https://aevis.cn"]
    static var entryBase: String {
        get {
            let v = (UserDefaults.standard.string(forKey: entryBaseKey) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return v.hasPrefix("http") ? v : entryDefault
        }
        set { UserDefaults.standard.set(newValue, forKey: entryBaseKey) }
    }

    /// 从入口节点拉主服务器 API 入口；都失败就沿用上次缓存 / 默认。
    static func fetchEntry() async {
        for h in entryHosts {
            let probe = Line(id: "entry-probe", name: "入口", base: h, pinning: false)
            guard let r = await rawGet("/v1/app/entry", line: probe, timeout: 3),
                  (200..<400).contains(r.status),
                  let obj = (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any],
                  let d = obj["data"] as? [String: Any],
                  let e = (d["entry"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  e.hasPrefix("http")
            else { continue }
            if e != entryBase { entryBase = e }
            return
        }
    }

    static var bootstrapLines: [Line] {
        let base = entryBase
        return [Line(id: "entry", name: "主服务器", base: base,
                     pinning: requiresPinning(base: base), note: "")]
    }

    /// 这条地址是否需要自签证书 pinning。
    ///
    /// 判定依据只有 **host 白名单**（`PinDelegate.hosts`，编进 App 的常量）。
    /// 这样「线路由接口下发」和「信任锚必须留在端上」两件事不打架：
    /// 服务端可以增删线路，但**永远无法**让客户端去信任一张新证书。
    static func requiresPinning(base: String) -> Bool {
        guard let host = URL(string: base)?.host else { return false }
        return PinDelegate.hosts.contains(host)
    }

    /// 生效中的线路表 —— **接口驱动**（`AevisHosts.cloudLines`，每次 `/v1/app/config` 刷新）。
    ///
    /// 只有云端一条都没有（新装、或首次启动还没拉到配置）时才回落到 `bootstrapLines`，
    /// 那是「为了发出第一个请求」的兜底，不是业务数据。界面要区分这两种状态时读
    /// `hasServerLines`。
    ///
    /// 顺序语义不变：数组顺序 = 回落顺序，`orderedLines` 仍在其上做「首选 / 失败降权」。
    /// 云端的数组顺序**不参与**优先级 —— 见 `AevisHosts` 里的三条硬约束。
    static var lines: [Line] {
        // 2026-12-31：只认动态入口（入口节点下发的主服务器入口），不再混入云端多线路
        return bootstrapLines
    }

    /// 线路表是不是真的来自服务器。false = 还在用 bootstrap 兜底（界面应提示「配置未下发」）。
    static var hasServerLines: Bool { !AevisHosts.cloudLines.isEmpty }

    private static let activeKey = "apiLineId"
    /// 已知失败线路的 id 集合（持久化）：失败后降权，下次启动不优先撞它。
    private static let failedKey = "apiFailedLines"

    // MARK: - 自动换线（2026-11-25 调度契约）
    //
    // 只在自动模式下生效；用户手动选线会把 apiAutoLine 置 false，这里**绝不**改那个键，
    // 否则会把用户的手动选择悄悄覆盖掉。用户点「自动选择」才会恢复。
    private static let slowThresholdMs = 3000
    private static let autoSwitchCooldown: TimeInterval = 60
    /// 候选 RTT 至少快 20% 才换（<= 当前 × 0.8），避免来回跳。
    private static let minRTTImprovement: Double = 0.8
    /// 连续慢请求计数；任何一次低于阈值的请求都清零。
    private static var slowStreak = 0
    private static var lastAutoSwitchAt: Date?
    /// 防止并发 preload 时多个请求同时判定换线。
    private static var autoSwitching = false

    /// 自动模式是否开启。键不存在 = 默认自动（与 ServerStatusView 的 @AppStorage 默认 true 一致）。
    /// 用 `object(forKey:)` 而不是 `bool(forKey:)`：后者在键不存在时也返回 false，会把默认自动误判成手动。
    static var autoLineEnabled: Bool {
        guard let raw = UserDefaults.standard.object(forKey: "apiAutoLine") else { return true }
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.boolValue }
        return true
    }

    /// 用户明确选择的线路（不经失败降权）。默认 `direct`（2026-11-24 恢复直连）。
    /// 注意老用户本地可能存着 "bj"，那沿用其选择；只有从未选过的用户才默认直连。
    static var preferredLineID: String {
        UserDefaults.standard.string(forKey: activeKey) ?? "direct"
    }

    /// 已知失败的线路 id（逗号分隔持久化）。用于降权排序，不永久删除。
    static var failedLineIDs: Set<String> {
        let raw = UserDefaults.standard.string(forKey: failedKey) ?? ""
        return Set(raw.split(separator: ",").map(String.init).filter { !$0.isEmpty })
    }

    /// 标记某线路失败（降权）。下次 `activeLine` 会跳过它（除非全失败）。
    static func markLineFailed(_ id: String) {
        var s = failedLineIDs
        s.insert(id)
        UserDefaults.standard.set(s.joined(separator: ","), forKey: failedKey)
    }

    /// 清除某线路的失败标记（探测成功 / 用户手动切换时调用）。
    static func clearLineFailed(_ id: String) {
        var s = failedLineIDs
        if s.contains(id) {
            s.remove(id)
            UserDefaults.standard.set(s.joined(separator: ","), forKey: failedKey)
        }
    }

    /// 一次性迁移（2026-11-24 恢复直连）：老用户本地 `apiLineId` 存着 "bj"，
    /// 失败集里可能还留着 "direct"（上次删线前的 SSL 失败标记）——不处理就永远走不到
    /// 刚恢复的直连。这里重置为直连并清掉其失败标记；只做一次，之后用户在服务器状态页
    /// 手动选过就尊重其选择。
    private static let directRestoreKey = "apiDirectRestored20261124"

    /// 2026-11-27 三地分工上线：4-4（独立 IP）重新做主线，北京降为备用。
    /// 老用户本地可能还钉在 "bj"，不迁移的话永远走不到新的主线路 —— 只改一次，
    /// 之后用户在服务器状态页的手动选择照旧被尊重。
    private static let mainLineKey = "apiMainLine20261127"
    static func migrateToMainLineIfNeeded() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: mainLineKey) else { return }
        d.set(true, forKey: mainLineKey)
        d.set("direct", forKey: activeKey)
        clearLineFailed("direct")
        clearLineFailed("bj")
        // 2026-12-01：session 改成常驻单例后不再需要重新赋值（`session` 是按当前线路推导的计算属性）
    }

    /// 2026-11-27（用户第三次报「直连还是不行」）：清掉**所有**线路失败标记。
    ///
    /// 为什么必须再加一次：`migrateToMainLineIfNeeded` 只在第一次启动跑一次，之后
    /// 只要独立 IP 失败过（哪怕当时是因为 103 的 54319 端口已经关了、或者证书链缺失），
    /// `apiFailedLines` 就把 "direct" 钉死，主线永远排在最后 → 用户看到的就是「直连不行」。
    /// 老版本里那条 "direct" 还可能指向 `103.236.72.107:54319`（现在压根没监听）。
    /// 所以这次直接整表清空 + 强制首选 direct，只做一次。
    private static let mainLineResetKey = "apiMainLine20261127b"

    static func resetLineFailuresOnce() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: mainLineResetKey) else { return }
        d.set(true, forKey: mainLineResetKey)
        d.removeObject(forKey: failedKey)
        d.set("direct", forKey: activeKey)
        // 2026-12-01：session 常驻单例，无需重新赋值
    }

    static func migrateToDirectIfNeeded() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: directRestoreKey) else { return }
        d.set(true, forKey: directRestoreKey)
        d.set("direct", forKey: activeKey)
        clearLineFailed("direct")
        // 2026-12-01：session 改为常驻计算属性，不需要也不允许再赋值
    }

    /// 有效回落顺序：首选（用户选择）优先，其次按 `lines` 数组顺序，跳过已知失败线路；
    /// 若所有线路都失败过，则回退到完整数组顺序（不能没有线路）。
    static var orderedLines: [Line] {
        let failed = failedLineIDs
        let usable = lines.filter { !$0.base.isEmpty }

        // 2026-12-05（用户要求）：**自动模式 = 按每台服务器自己的实测速度切换**。
        // 之前自动模式其实还是「用户选的排第一 + 数组顺序」，压根没看延迟。
        // 现在：用最近一次 /v1/ping 的 RTT 升序（同一台机器、各自 IP 各测各的）；
        // 没测到的排后面，标记过失败的排最后（只降权、不删除）。
        if autoLineEnabled {
            let ranked = AevisHosts.rankByLatency(usable)
            let rankedIDs = Set(ranked.map { $0.id })
            let rest = usable.filter { !rankedIDs.contains($0.id) }
            let restOK = rest.filter { !failed.contains($0.id) }
            let restBad = rest.filter { failed.contains($0.id) }
            var result = ranked + restOK + restBad
            // 周期测速刚算出的「最快」提到第一位（同一份 RTT，两者一致时无副作用）。
            if let fastID = autoFastestLineID,
               let idx = result.firstIndex(where: { $0.id == fastID }), idx > 0 {
                let fast = result.remove(at: idx)
                result.insert(fast, at: 0)
            }
            if !result.isEmpty { return result }
        }

        // 手动模式：尊重用户选择，其余按数组顺序，跳过已知失败线。
        let preferred = preferredLineID
        var ordered: [Line] = []
        if let first = usable.first(where: { $0.id == preferred }) { ordered.append(first) }
        for l in usable where l.id != preferred { ordered.append(l) }
        let healthy = ordered.filter { !failed.contains($0.id) }
        return healthy.isEmpty ? ordered : healthy
    }

    /// 当前生效线路（重启沿用）。按回落顺序取第一条「地址非空且未标记失败」的线路。
    /// 若持久化的是真正失效线路（base 空），自动回到顺序第一条。
    static var activeLine: Line {
        // orderedLines 已把首选排到第一、过滤掉空地址与已知失败线（全失败时回退完整非空列表）
        orderedLines.first ?? lines[0]
    }

    /// 自动模式专用：把「当前实测最快」记下来，但**不覆盖**用户手动选择的键。
    /// 手动模式下这个值被忽略（`orderedLines` 走 preferred 分支）。
    private static let autoFastestKey = "apiAutoFastestLine"
    static func promoteAutoLine(_ id: String) {
        guard autoLineEnabled else { return }
        let d = UserDefaults.standard
        if d.string(forKey: autoFastestKey) != id {
            d.set(id, forKey: autoFastestKey)
            notifyLineChanged()
        }
    }

    static var autoFastestLineID: String? {
        UserDefaults.standard.string(forKey: autoFastestKey)
    }

    /// 清掉上次自动选线记下的「最快线路」。用户点「自动选择」时调用，
    /// 让本次测速从零开始，而不是沿用上一次的结果。
    static func clearAutoFastestLine() {
        UserDefaults.standard.removeObject(forKey: autoFastestKey)
    }

    /// 线路变化通知。`ServerStatusView` / `LoginView` 的顶部胶囊靠它刷新，
    /// 因为 `apiLineId` 存在 UserDefaults，本身不会触发 SwiftUI 重绘。
    static let lineDidChange = Notification.Name("aevisLineDidChange")

    private static func notifyLineChanged() {
        NotificationCenter.default.post(name: lineDidChange, object: nil)
    }

    /// 用户手动选线：**必须同时关掉自动模式**。
    ///
    /// 2026-12-11 用户报「不能切换路线」的真实根因：登录页线路半窗调
    /// `setActiveLine(id)` 只写了 `apiLineId`，而 `apiAutoLine` 默认 true，
    /// `orderedLines` 在自动模式下完全忽略 `apiLineId`（按实测 RTT 排序），
    /// 于是用户点了线路却毫无变化 —— 看起来就是「切换不了」。
    static func setActiveLine(_ id: String) {
        let d = UserDefaults.standard
        d.set(false, forKey: "apiAutoLine")
        d.removeObject(forKey: autoFastestKey)
        d.set(id, forKey: activeKey)
        // 用户主动选择 = 信任它，清掉失败标记
        clearLineFailed(id)
        trialLineID = nil            // 真实切换，取消回落试用态
        notifyLineChanged()
    }

    /// 用户点「自动选择」：开自动模式并清掉旧的实测最快值。
    /// 真正的最快线由紧接着的 `reevaluateLines` 测出来。
    static func setAutoLineEnabled(_ enabled: Bool) {
        let d = UserDefaults.standard
        d.set(enabled, forKey: "apiAutoLine")
        if enabled { d.removeObject(forKey: autoFastestKey) }
        notifyLineChanged()
    }

    /// 自动逻辑内部改线：只写生效线路，**不碰 `apiAutoLine`**（否则自动切一次就把自动模式关了）。
    private static func applyAutoLine(_ id: String) {
        UserDefaults.standard.set(id, forKey: activeKey)
        clearLineFailed(id)
        trialLineID = nil
        notifyLineChanged()
    }

    /// 请求真正使用的线路：回落试用中（trialLineID）优先，否则用 activeLine。
    /// `request`/`sendChatStream`/`base` 都必须用它，保证 host 与 session 对应同一条线路。
    static var currentLine: Line {
        if let tid = trialLineID, let t = lines.first(where: { $0.id == tid }) {
            return t
        }
        return activeLine
    }

    /// 兼容旧代码（头像相对路径拼接等）：默认线路的地址。
    static var base: String { currentLine.base.isEmpty ? lines[0].base : currentLine.base }

    // MARK: - 自签证书 pinning（仅 host:port 一处）

    /// 主服务器用**自签 CA**（`Aevis Direct CA`）签的证书：101 的 80/443 对海外不可达，
    /// Let's Encrypt 的 HTTP-01 走不通，签不出公网证书。所以这里按 host 白名单放行
    /// serverTrust，host 之外的请求一律走系统默认校验（不允许服务端下发开关，写死）。
    ///
    /// 2026-11-27：白名单从「只有 103 的 54319」扩到「4-4 的 api.lingyan.cyou:443」，
    /// 端口不再写死，只认 host —— 换端口不用再发版。
    /// 2026-11-27 修（用户报「独立IP 线路不通」）：老实现是拿到 `serverTrust` 后原样
    /// `URLCredential(trust:)` 丢回去，iOS 12 之后系统仍会自己验一遍 —— 自签证书验不过，
    /// 直接 `-1202`，于是主线路被判定不通、只剩备用线路能连。
    ///
    /// 现在改成**真钉**：把 `Aevis Direct CA` 作为附加信任锚塞进 trust 再求值，
    /// 求值通过才放行，不通过直接 cancel（不回退默认流程，避免二次鉴权把请求挂住）。
    ///
    /// `SecTrustSetAnchorCertificatesOnly(false)`：系统根证书依然有效。
    /// 这样以后 4-4 换成公网证书（Let's Encrypt 等）时**老客户端不用发版**也不会被打死。
    final class PinDelegate: NSObject, URLSessionDelegate {
        static let hosts: Set<String> = ["api.lingyan.cyou", "103.236.72.107"]

        /// `Aevis Direct CA` 的 PEM（与安卓 `res/raw/aevis_direct_ca.crt` 同一张，10 年）。
        /// 写死在源码里而不是走 bundle 资源：省掉 pbxproj 资源引用，CI 少一个坏点。
        private static let caPEM = """
        -----BEGIN CERTIFICATE-----
        MIIFXzCCA0egAwIBAgIUTczsyo4dCq3UD/P52u30AaZ79WUwDQYJKoZIhvcNAQEL
        BQAwNzELMAkGA1UEBhMCQ04xDjAMBgNVBAoMBUFldmlzMRgwFgYDVQQDDA9BZXZp
        cyBEaXJlY3QgQ0EwHhcNMjYxMTI3MDczODMzWhcNMzYxMTI0MDczODMzWjA3MQsw
        CQYDVQQGEwJDTjEOMAwGA1UECgwFQWV2aXMxGDAWBgNVBAMMD0FldmlzIERpcmVj
        dCBDQTCCAiIwDQYJKoZIhvcNAQEBBQADggIPADCCAgoCggIBANjsynmLJKUx59Kl
        kAoj2/16eExwZKPQYgIBXFwBpGPxpaWYuG7CfHGabvv4YGDUdnuF5rWuj92q0N/s
        1pumjzhMfCjk5PqDFQ20TjHCCmysxBu+8oNKc4+WA3KExH1OAJw/V/NGUH5UnvpZ
        4ut+H7GYVi9bSOD+HykZ5yXbdZCRkGCpOoOpCLo7V4FcKgvZlD1gYdxGBAb+qZfx
        I7rj3Wjix54DRkZnPuTBpvqTd85JnGoK1yFqSujXpOQFGpgTRXQqbyLLUtdNTme7
        o3vBL3NJliVbtnmbLim8cpMBY1CUem80EevPEVZwr+Lpj9E/B/BAX8vVfiWN+wjL
        xOgY3DwKWi6emY5cA5u1rnI1TxipHuUoyz1d6LdrY2sIdwMCzNLcQxD2jf90dq+w
        XUDDP2NTj0A3QcLrAqnNz3XaasCG4WGSRGZK7TYDkYVBQBFCAw2+7P+Lz7H/LFz5
        wmEGDkga4AP4XitrHWEZhWx81ELrexaTL6JAIt3jo1pv9FnJYeY6IxAWx4OZVAG9
        o227RWUZa1JqN9CQK0tFoPk5ULVHVjHA2VnW3CxjiBLAI2Ku9iHAUbJdjitXvExe
        kAgqg1RxGhqZCZbtjMjc55ayMBjY4c3S9f9BXoGBxpszpKaaTVkJF5IJgf22q3iv
        LKXIIXK40d1prhBfPzXKnP0ZvVgNAgMBAAGjYzBhMA8GA1UdEwEB/wQFMAMBAf8w
        DgYDVR0PAQH/BAQDAgEGMB0GA1UdDgQWBBS4xJq1ZWowt07FkdGF6xZLz7KUFTAf
        BgNVHSMEGDAWgBS4xJq1ZWowt07FkdGF6xZLz7KUFTANBgkqhkiG9w0BAQsFAAOC
        AgEARh6m8xWIUBdbEli/K/O0eqSsVxA3n9Dh42T/JkR+yGU9M6NkU9PWgXJFWil2
        T6x8i/+1Ww3ni4/uacdVAmZEOAwN8cHwX5j5RqPm5Y6pt3h+TN/gopwEBGlP7lg6
        +Cm27y2vIQpnxcGwoQZ4SVXEyC3Usr1AlgrlYYGXwjDLUrmjdkGbQ8NICbnQ2LyK
        HktWVlzQpjgSMZPR6PWhko1KxCSO4qp2427CW+EhRcJCjsPuz1UqdE6F1v8YzO/y
        m2+iUd9TuLDM4OE6IsofCm933v+FRiwexdJz+QHRRD1VSk36RXth+ZWFGSPilAC6
        9zyD225uRfofjz5E5RkcdlLaEQerpN+1VNUaISoM7iZ7gaXnYuxMXHCr77+GRdCh
        LcAVyZlTadyw3hpMoYl/DAuM+kBaOP5dCINYqAbfE6dm38RM5zor1yjzykbMF9YS
        kUawOpT2rCPDkoJukFr5NwH8I9bA7Emj0hHaVdkTx/15EaU0pgbyzeJc8Kmxr9mL
        dJHujNeuKSl1168EDDjXAzy3adkl5xywIJBBMP6TacWiwSfzXSMjncUcDdTDQ+6y
        mqMpkXM0g7Lmpi26ZmE+5wDAvUc39OGgDjZ2tlUxQKf4/jV1/898YBtlSmQw3c0l
        q7Ecvh9kYC4GNwd+QweHXg2Gqzbzd3oALpK663vZpHU9+3k=
        -----END CERTIFICATE-----
        """

        /// PEM → SecCertificate（解析失败 = 空数组，调用方退回默认校验，不至于整条线路瘫掉）
        static let anchors: [SecCertificate] = {
            let body = caPEM
                .replacingOccurrences(of: "-----BEGIN CERTIFICATE-----", with: "")
                .replacingOccurrences(of: "-----END CERTIFICATE-----", with: "")
                .components(separatedBy: .whitespacesAndNewlines)
                .joined()
            guard let der = Data(base64Encoded: body),
                  let cert = SecCertificateCreateWithData(nil, der as CFData) else { return [] }
            return [cert]
        }()

        func urlSession(
            _ session: URLSession,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  Self.hosts.contains(challenge.protectionSpace.host),
                  let trust = challenge.protectionSpace.serverTrust,
                  !Self.anchors.isEmpty else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            SecTrustSetAnchorCertificates(trust, Self.anchors as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, false)
            var error: CFError?
            if SecTrustEvaluateWithError(trust, &error) {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        }
    }

    // MARK: - URLSession（keep-alive，全 App 复用）

    /// 2026-12-01 用户实测：4-4 直连**冷连接 TTFB 70ms、复用连接 25ms**。
    /// 之前每次 `URLSession(configuration:)` 都新建一个 session，等于每个请求都付
    /// DNS + TCP + TLS 三个 RTT —— 用户看到「服务器好慢」，一半是握手成本。
    ///
    /// 现在收敛成**两个常驻 session**（普通 / 自签 pinning），进程生命周期内不再重建：
    /// - `httpMaximumConnectionsPerHost = 6`：够并发预加载 10 类接口，又不至于把移动网络打满；
    /// - `waitsForConnectivity = true`：地铁里短暂断网时请求排队而不是立刻失败；
    ///   代价是「真离线」不会立刻报错，所以必须配 `timeoutIntervalForResource`（默认 7 天，
    ///   不设的话断网时请求会一直挂着 —— 门禁页会永远转圈）。
    /// - `requestCachePolicy = .reloadIgnoringLocalCacheData`：业务接口**不吃** URL 缓存，
    ///   缓存统一由 `HardCache` 管（带 TTL + HMAC，能校验真伪；URL 缓存放不住也不可信）。
    ///
    /// HTTP/2 由系统自动协商（`URLSessionConfiguration` 默认开启），前置条件在服务端：
    /// nginx 必须 `listen 443 ssl http2`。这条不是客户端能改的，写在这里备查。
    private static func makeConfiguration() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.default
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 30
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.httpAdditionalHeaders = ["Accept": "application/json"]
        return cfg
    }

    /// 普通线路（LE 正式证书）共用这一个。`static let` = 懒加载 + 进程内唯一。
    static let sharedSession: URLSession = URLSession(configuration: makeConfiguration())

    /// 自签线路（只有 `api.lingyan.cyou` / 103 那台）共用这一个，挂 `PinDelegate`。
    /// pinning 逻辑一个字没动 —— 只是从「每次新建」改成「建一次复用」。
    static let pinnedSession: URLSession = URLSession(
        configuration: makeConfiguration(), delegate: PinDelegate(), delegateQueue: nil)

    /// 当前线路用的 session：pin 只影响自签那一条。
    static func makeSession(for line: Line) -> URLSession {
        line.pinning ? pinnedSession : sharedSession
    }

    /// 兼容旧调用点：有些代码还在读 `APIClient.session`。
    /// 因为 session 现在只有两个且常驻，这里改成**按当前线路推导**，不再需要重新赋值。
    static var session: URLSession { makeSession(for: currentLine) }

    /// 线路是否可用（地址为空 = 暂不可用）
    static var activeAvailable: Bool { !activeLine.base.isEmpty }

    // MARK: - 底层

    /// 所有请求的唯一入口。记录本次耗时，满足「连续慢 / 线路繁忙」时按最佳候选自动换线。
    /// 换线逻辑在 `noteRequestDuration` 里，仅在自动模式下生效，且不动 `apiAutoLine`。
    static func request(
        _ path: String,
        method: String = "GET",
        body: [String: Any]? = nil,
        token: String? = nil,
        account: String? = nil
    ) async throws -> [String: Any] {
        let started = Date()
        do {
            let json = try await performRequest(
                path, method: method, body: body, token: token, account: account)
            await noteRequestDuration(Date().timeIntervalSince(started))
            return json
        } catch {
            await noteRequestDuration(Date().timeIntervalSince(started))
            throw error
        }
    }

    /// 真正的请求体（回落循环）。从原 `request` 原样拆出，便于外层统一计时。
    private static func performRequest(
        _ path: String,
        method: String,
        body: [String: Any]?,
        token: String?,
        account: String?
    ) async throws -> [String: Any] {
        // 离线只读骨架（2026-12-01）：客户端已确认「所有线路都不通」时，**写操作直接拒绝**。
        // 这是全 App 唯一的写闸门 —— 发消息、下单、签到、改资料、绑邀请码全部走 `request`，
        // 所以在网络层拦一次，等于所有写路径一起被禁，不用逐个页面去堵（那必然漏）。
        // GET 放行：让界面还能尝试刷新，真刷新成功会立刻把 `online` 翻回 true。
        if method.uppercased() != "GET", !NetState.isOnline {
            throw APIError.offline
        }

        // 默认走「自动回落」：按 orderedLines 逐条试，
        // 只有线路级错误（SSL/连不上/超时/5xx）才换线；业务错误（401/402/4xx）立即抛。
        // 成功后确立该线路为首选并持久化 —— 真机直连 SSL 失败一次后，下次启动直接走北京，
        // 不再每次先撞直连卡几秒。所有调用方无需改动即获得回落能力。
        let ordered = orderedLines
        guard !ordered.isEmpty else { throw APIError.http(0, "线路暂不可用") }
        var lastError: Error?
        for (idx, line) in ordered.enumerated() {
            do {
                let json = try await attemptRequest(
                    path, method: method, body: body, token: token, account: account, line: line)
                clearLineFailed(line.id)
                if preferredLineID != line.id {
                    // 记住更优线路（例如直连失败后落到北京），下次启动直接用
                    UserDefaults.standard.set(line.id, forKey: activeKey)
                }
                if trialLineID != nil { trialLineID = nil }
                // session 常驻单例：切换线路只是换 host，连接池照旧复用
                NetState.setOnline(true)
                if idx > 0 { lastSwitchNote = "已切换到 \(line.name)" }
                return json
            } catch {
                lastError = error
                if Self.isLineError(error) {
                    markLineFailed(line.id)     // 降权，下次不再优先撞
                    continue
                }
                // 业务错误（401/402/4xx/5xx 信封）：说明**网络是通的**，服务器明确回了话
                NetState.setOnline(true)
                throw error
            }
        }
        trialLineID = nil
        // 走到这里 = 每条线路都是线路级失败（连不上 / 超时 / TLS 挂）→ 判定离线，
        // 后续所有写操作被上面那道闸门挡掉，界面降级成只读骨架。
        NetState.setOnline(false)
        throw lastError ?? APIError.http(0, "所有线路不可用")
    }

    /// 记录一次请求耗时并按需触发自动换线检查。
    /// 触发条件（任一，且仅自动模式）：连续 2 次 > 3000ms，或当前线路最近一次 busy=true。
    private static func noteRequestDuration(_ seconds: TimeInterval) async {
        if Int(seconds * 1000) > slowThresholdMs {
            slowStreak += 1
        } else {
            slowStreak = 0
        }
        guard slowStreak >= 2 || AevisHosts.isBusy(currentLine.id) else { return }
        await autoSwitchIfNeeded()
    }

    /// 自动换线：实时探当前线路与候选，满足条件时切到 RTT 至少快 20% 的非繁忙线路。
    /// 60 秒冷却；内部换线绝不把 `apiAutoLine` 关掉（只有用户手动选线/自动选择才会改它）。
    private static func autoSwitchIfNeeded() async {
        guard autoLineEnabled, !autoSwitching else { return }
        if let last = lastAutoSwitchAt,
           Date().timeIntervalSince(last) < autoSwitchCooldown { return }
        autoSwitching = true
        defer { autoSwitching = false }

        let current = currentLine
        guard !current.base.isEmpty else { return }
        let candidates = lines.filter { !$0.base.isEmpty && $0.id != current.id }
        guard !candidates.isEmpty else { return }

        // 当前 + 候选一起探：结果写进 AevisHosts.pingState，排序 / 状态页 / 换线共用
        await AevisHosts.probeAndRecord([current] + candidates)
        let currentBusy = AevisHosts.isBusy(current.id)
        guard currentBusy || slowStreak >= 2 else { return }
        guard let currentRTT = AevisHosts.latency(current.id), currentRTT > 0 else { return }
        guard let best = AevisHosts.bestCandidate(excluding: current.id) else { return }
        guard Double(best.rtt) <= Double(currentRTT) * minRTTImprovement else { return }

        applyAutoLine(best.line.id)
        promoteAutoLine(best.line.id)
        lastAutoSwitchAt = Date()
        slowStreak = 0
        lastSwitchNote = "已自动切换到 \(best.line.name)"
        NSLog("[AutoLine] 换线：\(currentRTT)ms -> \(best.line.name) \(best.rtt)ms")
    }

    // MARK: - 重新评估线路（2026-12-01 网络路径变化 / 回前台）

    /// 上一次 `reevaluateLines` 的时刻。**非原子**，只由主线程/串行调用点写 ——
    /// 它只服务于「回前台别每次切来切去都重测」这一个节流目的，精度要求极低。
    private static var lastReevaluateAt: Date?

    /// 网络路径变化 / 回到前台时的**重新评估**。
    ///
    /// 与 `autoSwitchIfNeeded` 的分工（别合并，两者触发条件完全不同）：
    /// - `autoSwitchIfNeeded`：**事后补救**。请求已经慢到 3 秒、连续 2 次，或线路报 busy 才动。
    /// - `reevaluateLines`：**事前纠偏**。网络换了（电信 WiFi → 移动流量）就立刻重测，
    ///   只看**相对差距**，不看绝对阈值。
    ///
    /// 用户实测的典型场景：电信下福建 21ms、移动下福建 80ms 而北京 30ms。
    /// 80ms 一辈子碰不到 3000ms 的阈值，只能靠这一条把用户从福建挪到北京。
    ///
    /// 切换条件：最优线路比当前**快 ≥25% 且至少快 15ms**。
    /// - 80ms → 30ms：快 62%、差 50ms → 切；
    /// - 45ms → 40ms：只快 11% → 不切（避免在两台同城机器之间来回跳）；
    /// - 30ms → 26ms：差 4ms → 不切（这点差异在移动网络里就是噪声）。
    static func reevaluateLines(reason: String) async {
        // 用户手动选过线（`apiAutoLine = false`）：**尊重用户**，一次都不切。
        // 这是硬约束 —— 自动逻辑偷偷改掉手动选择，用户会觉得"设置不生效"。
        guard autoLineEnabled else { return }
        guard !autoSwitching else { return }
        autoSwitching = true
        defer { autoSwitching = false }
        lastReevaluateAt = Date()

        let pool = lines.filter { !$0.base.isEmpty }
        guard !pool.isEmpty else { return }
        // 全部重测一遍（并发，单条 2s 超时）：结果写入 `AevisHosts.pingState`，
        // 排序 / 状态页 / 自动换线共用同一份实测，不会出现两个页面两个数字。
        await AevisHosts.probeAndRecord(pool)

        // 注意用 `currentLine`（回落试用中优先）而不是 `activeLine`：
        // 真正在发请求的是前者，按后者算"当前多快"会得出错误的相对差距。
        let current = currentLine
        guard let curRTT = AevisHosts.latency(current.id), curRTT > 0 else { return }
        guard let best = AevisHosts.bestCandidate(excluding: current.id) else { return }
        guard Double(best.rtt) <= Double(curRTT) * 0.75, curRTT - best.rtt >= 15 else { return }

        applyAutoLine(best.line.id)
        promoteAutoLine(best.line.id)
        lastAutoSwitchAt = Date()
        slowStreak = 0
        lastSwitchNote = "已自动切换到 \(best.line.name)"
        NSLog("[AutoLine] \(reason)：\(curRTT)ms -> \(best.line.name) \(best.rtt)ms")
    }

    /// 带节流的版本（回前台用）。默认 180 秒内不重复测 ——
    /// 锁屏、下拉通知中心、切一下计算器都会触发 `.active`，不节流会把 ping 打成轮询。
    static func reevaluateLinesIfStale(minInterval: TimeInterval = 180, reason: String) async {
        if let last = lastReevaluateAt, Date().timeIntervalSince(last) < minInterval { return }
        await reevaluateLines(reason: reason)
    }

    /// 单次请求（指定线路，不改全局状态）。`request` 的回落循环用它。
    private static func attemptRequest(
        _ path: String,
        method: String,
        body: [String: Any]?,
        token: String?,
        account: String?,
        line: Line
    ) async throws -> [String: Any] {
        let host = line.base
        guard !host.isEmpty else { throw APIError.http(0, "线路暂不可用") }
        guard let url = URL(string: host + path) else {
            throw APIError.decode("bad url: \(path)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        // 2026-12-03 用户报「换头像提示缺少 X-Account」：
        // 以前只有调用方**显式传** `account:` 才会带这个头，上传图 / 改资料 / 社交那几处忘传了。
        // 现在统一兜底：没传就用登录时存下的真实邮箱（`Session` 写入 UserDefaults "email"）。
        // 注意用的是**登录返回的真实 email**，不是 `/v1/me` 里被 mask 成 `a***@qq.com` 的那个。
        // 2026-12-11 修「广场 → 我上传显示未登录」：`session.email` 在部分账号上是被
        // `/v1/me` 打码过的（`a***@qq.com`），拿它当 X-Account 后端按 account 查不到人，
        // 回 404「账号不存在」，前端就当未登录。这里统一剔除带 `*` 的值，让它回落成
        // 「只带 Bearer」，后端用 token 反查真实账号（服务端也加了同样兜底）。
        let accountHeader: String? = {
            let raw = account ?? Self.storedAccountEmail
            guard let v = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !v.isEmpty, !v.contains("*") else { return nil }
            return v
        }()
        if let accountHeader {
            req.setValue(accountHeader, forHTTPHeaderField: "X-Account")
        }
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }

        let sess = makeSession(for: line)       // 直连带 PinDelegate，其它用 shared
        let (data, resp) = try await sess.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(code) else {
            let msg = (raw["msg"] as? String) ?? ""
            Self.notifyIfAccountStatusBlocked(code)
            throw APIError.http(code, msg)
        }

        // 业务信封（2026-11-22 修）：服务端 ok()={code:200,data:{...},msg}、
        // err()={code:4111,data:null,msg}，且 **HTTP 恒 200**。以前只看 HTTP 状态、
        // 又从顶层读 json["token"]（实际在 data 里）→ 所有账号操作都报「数据解析失败」。
        // 这里统一：① 业务 code 非 200/0 就按 msg 抛；② 把 data 的键补到顶层（不覆盖），
        // 于是 json["token"] 和 json["data"]["token"] 两种写法都能取到，全线兼容。
        var json = raw
        if let biz = (raw["code"] as? NSNumber)?.intValue {
            if biz != 200 && biz != 0 {
                let msg = (raw["msg"] as? String) ?? "请求失败（\(biz)）"
                // 封禁/冻结/注销常以 HTTP 200 + 业务码信封返回，这里也要广播。
                Self.notifyIfAccountStatusBlocked(biz)
                throw APIError.http(biz, msg)
            }
        }
        if let envelope = raw["data"] as? [String: Any] {
            for (k, v) in envelope where json[k] == nil { json[k] = v }
        }
        return json
    }

    // MARK: - 统一硬缓存（2.8）
    //
    // 用户诉求：「所有东西都要硬缓存，就算不点开也要用硬缓存抵上，服务器太拉了」。
    // 原则：**先读盘渲染 → 后台刷新 → 失败留旧值**。缓存不产生数据，只保存服务端给过的东西；
    // 任何解析函数都吃 `[String: Any]`，所以缓存命中与网络命中走的是同一段解析代码。

    /// 用户态缓存作用域：与 `Session.applyLogin` 写的 email 键一致。
    /// 不用 token —— token 会轮换，一换就读不到上次缓存；email 在设备上是稳定的。
    static var cacheScope: String {
        UserDefaults.standard.string(forKey: "email") ?? ""
    }

    /// 登录时存下的**真实**账号邮箱（`Session.applyLogin` 写入）。
    ///
    /// 为什么要单独一个名字：`/v1/me` 返回的 email 是**被 mask 过的**（`a***@qq.com`），
    /// 拿它当 `X-Account` 后端按 account 分组就找不到人 —— 这正是「换头像提示缺少 X-Account」
    /// （或改了没生效）的根因。空串表示未登录，调用方不要发这个头。
    static var storedAccountEmail: String? {
        let v = UserDefaults.standard.string(forKey: "email") ?? ""
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// 同步读缓存，给 View 在 `.onAppear` 里立刻种 state，不等网络。
    static func cachedJSON(_ key: HardCache.Key, scope: String = "") -> [String: Any]? {
        HardCache.cachedJSON(key, scope: scope)
    }

    /// stale-while-revalidate：TTL 内直接返回；过期先打网，打不通就退回旧缓存。
    /// 注意这个函数仍然 `async`——它用于「后台刷新」那一步；界面首帧请用 `cachedJSON`。
    static func cacheAndFetch(
        _ key: HardCache.Key,
        path: String,
        scope: String = "",
        ttl: TimeInterval = 300,
        token: String? = nil,
        account: String? = nil
    ) async throws -> [String: Any] {
        if HardCache.isFresh(key, scope: scope, ttl: ttl),
           let hit = HardCache.cachedJSON(key, scope: scope) {
            return hit
        }
        do {
            let json = try await request(path, token: token, account: account)
            // 存储存活期 = 新鲜窗口的 6 倍（至少 1 小时）。
            // `ttl` 决定「要不要打网」，存储期决定「断网时这份骨架还能撑多久」；
            // 混成一个值会导致「刚过新鲜期 + 网络抖一下」直接空屏。
            HardCache.saveJSON(key, json, scope: scope, ttl: max(ttl * 6, 3600))
            return json
        } catch {
            if let stale = HardCache.cachedJSON(key, scope: scope) {
                NSLog("[HardCache] \(key.rawValue) 刷新失败，用旧缓存：\(error.localizedDescription)")
                return stale
            }
            throw error
        }
    }

    /// 媒体资源 session：自签「直连」必须带 PinDelegate。
    /// 头像 / 广场封面之前用 `URLSession.shared` 或 `AsyncImage`，在这个 host 上必定 SSL 失败，
    /// 这就是用户说的「头像加载不出来、广场东西下不了」。非直连线走 shared。
    static func mediaSession(for url: URL) -> URLSession {
        guard let host = url.host else { return .shared }
        for line in lines where line.pinning && !line.base.isEmpty {
            guard let base = URL(string: line.base), let baseHost = base.host else { continue }
            if host == baseHost && url.port == base.port { return makeSession(for: line) }
        }
        return .shared
    }

    /// 把相对媒体路径拼成当前线路绝对地址（广场 / 头像共用一个入口，避免各写各的漏斜杠）。
    static func mediaURL(_ raw: String) -> URL? {
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return URL(string: raw) }
        let base = self.base
        return URL(string: raw.hasPrefix("/") ? base + raw : base + "/" + raw)
    }

    /// 登录后空闲预热：不等用户点开，把常用数据一次性拉回落盘。
    /// 每项独立吞错 —— 一个接口 4xx 不能让其它缓存全空。优先 `.utility`，不抢 UI 线程。
    static func preloadHardCache(token: String, email: String) async {
        let scope = email
        let jobs: [(HardCache.Key, String, String, TimeInterval, String?, String?)] = [
            (.appConfig, "/v1/app/config", "", 1800, nil, nil),
            (.squarePersonas, "/v1/psquare/list", "", 1800, nil, nil),
            (.emojiPacks, "/v1/emoji/list", "", 1800, token, nil),
            // 余额 / 次数 / 会员状态 = 钱相关，TTL 0 → isFresh 恒 false，每次都打网；
            // cacheAndFetch 里 saveJSON 存储期仍有 max(0*6, 3600) 做断网兜底。
            (.pointPackages, "/v1/points/recharge/packages", "", 0, nil, nil),
            (.shopProducts, "/v1/shop/products", "", 1800, nil, nil),
            (.quotaState, "/v1/quota/state", scope, 0, token, nil),
            (.pointsHome, "/v1/points", scope, 0, token, nil),
            (.usesBalance, "/v1/shop/ds-uses", scope, 0, token, nil),
            (.memberState, "/v1/me", scope, 0, token, nil),
            (.payMethods, "/v1/pay/methods", scope, 1800, token, nil),
        ]
        await withTaskGroup(of: Void.self) { group in
            for job in jobs {
                group.addTask {
                    _ = try? await cacheAndFetch(
                        job.0, path: job.1, scope: job.2,
                        ttl: job.3, token: job.4, account: job.5)
                }
            }
            for await _ in group { }
        }
        HardCache.cleanup()
        NSLog("[HardCache] preload done, scope=\(scope)")
    }

    // MARK: - 账号

    struct LoginResult {
        let token: String
        let uid: String
        /// 注册时带的推广码结果（2026-12-14）：
        /// `promoApplied == nil` = 服务端没返回该字段（旧版后端）；false = 未生效，原因见 promoMessage。
        var promoApplied: Bool? = nil
        var promoMessage: String = ""
        var promoPoints: Int = 0
        var newcomerGift: Int = 0
    }

    static func login(email: String, password: String) async throws -> LoginResult {
        let json = try await request(
            "/v1/auth/login/email", method: "POST",
            body: ["email": email, "password": password]
        )
        guard let token = json["token"] as? String, !token.isEmpty else {
            throw APIError.decode("没有 token")
        }
        return LoginResult(token: token, uid: json["uid"] as? String ?? "")
    }

    static func me(token: String) async throws -> [String: Any] {
        try await request("/v1/me", token: token)
    }

    /// 更新资料（昵称 / 头像）。后端 `POST /v1/me/profile`，body 字段 `nickname` / `avatar`。
    ///
    /// `avatar` 传的是**服务端相对路径**（`/static/upload/xxx.jpg`），不是本地文件路径 ——
    /// 先走 `uploadImage(token:data:filename:)` 拿到路径，再调这里写回用户资料。
    /// 两个参数都是可选：只改头像时 nickname 传 nil，服务端保持原值。
    @discardableResult
    static func updateProfile(
        token: String,
        nickname: String? = nil,
        avatar: String? = nil
    ) async throws -> [String: Any] {
        var body: [String: Any] = [:]
        if let nickname { body["nickname"] = nickname }
        if let avatar { body["avatar"] = avatar }
        guard !body.isEmpty else { throw APIError.decode("没有要更新的字段") }
        return try await request("/v1/me/profile", method: "POST", body: body, token: token)
    }

    // MARK: - 云端广场（只做可下载目录；自家角色卡不再投稿/拉取）
    //
    // 2.70：保留 `squarePersonas` / `parseSquarePersonas` / `adoptPersona`（广场 = 资源市场，
    // 游客也能逛、也能下载）。仅删除「自家角色投稿到云端」与「从云端拉自家角色」两条，
    // 下载导入后的落本地由 PlazaView 调 PersonaStore.upsert 完成。

    /// 人设广场条目（对齐 `GET /v1/psquare/list` 的 data.rows[]）。
    /// 该接口公开，返回 published/listing 的人设，最多 200 条；不上报 X-Account 也能看。
    struct SquarePersona: Identifiable, Codable {
        let id: String
        let name: String
        let tagline: String
        let avatar: String
        let cover: String
        let adoptCount: Int
        let isOfficial: Bool
        /// 2026-12-11 广场重做：作者显示名（后端下发 `author`，老后端没有就留空，
        /// 界面上退回 `@官方` / `@匿名`，不编造名字）。
        var author: String = ""
        /// 人设正文全文（personality / appearance / worldview 拼起来），详情页「人设」卡用。
        var body: String = ""
        /// 形象图（cover + avatar，去重），详情页顶部「形象图 1/N」轮播用。
        var images: [String] = []
        /// 上架时间（`created_at` 原样字符串），「最新」排序用。
        var createdAt: String = ""
    }

    static func squarePersonas() async throws -> [SquarePersona] {
        let json = try await cacheAndFetch(.squarePersonas, path: "/v1/psquare/list", ttl: 1800)
        return parseSquarePersonas(json)
    }

    /// 解析函数单独暴露：View 首帧可以用 `cachedJSON(.squarePersonas)` 同步种 state。
    static func parseSquarePersonas(_ json: [String: Any]) -> [SquarePersona] {
        let d = (json["data"] as? [String: Any]) ?? json
        let rows = (d["rows"] as? [[String: Any]]) ?? []
        return rows.compactMap { r in
            guard let id = r["id"] as? String, !id.isEmpty else { return nil }
            let avatar = (r["avatar_url"] as? String) ?? (r["avatar"] as? String) ?? ""
            let cover = (r["cover_url"] as? String) ?? (r["cover"] as? String) ?? ""
            // 正文：后端把人设拆成 personality / appearance / worldview 三段，
            // 详情页要的是一段连续文字，这里按顺序拼，空段落直接跳过。
            let bodyParts: [String] = [
                (r["personality"] as? String) ?? "",
                (r["appearance"] as? String) ?? "",
                (r["worldview"] as? String) ?? ""
            ].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            var images: [String] = []
            for s in [cover, avatar] where !s.isEmpty && !images.contains(s) { images.append(s) }
            return SquarePersona(
                id: id,
                name: (r["name"] as? String) ?? "未命名人设",
                tagline: (r["tagline"] as? String) ?? (r["personality"] as? String) ?? "",
                avatar: avatar,
                cover: cover,
                adoptCount: (r["adopt_count"] as? NSNumber)?.intValue ?? 0,
                isOfficial: (r["is_official"] as? NSNumber)?.intValue == 1,
                author: (r["author"] as? String) ?? "",
                body: bodyParts.joined(separator: "\n"),
                images: images,
                createdAt: (r["created_at"] as? String) ?? ""
            )
        }
    }

    /// 「我的上传」：`GET /v1/psquare/mine`（需要 X-Account，未登录会 401）。
    /// 只在用户主动切到这个二级 tab 时才调，不参与首屏加载。
    static func squareMine(account: String?, token: String?) async throws -> [SquarePersona] {
        let json = try await request("/v1/psquare/mine", token: token, account: account)
        return parseSquarePersonas(json)
    }

    /// 采用（下载）时服务端带回来的人设正文段（2026-12-14）。
    /// 广场列表为了响应体积只下发 `personality`，真正的整段设定在 `long_text`，
    /// 只有 `/v1/psquare/adopt` 会把它带回来。全部可空：老后端没有这个段就是 nil。
    struct PersonaPatch {
        var name: String?
        var relation: String?
        var personality: String?
        var appearance: String?
        var worldview: String?
        var longText: String?

        /// `personality + appearance + worldview` 顺序拼接（老后端没 longText 时用）。
        var joinedBody: String {
            [personality, appearance, worldview]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        }

        /// 正文优先级：`longText`（整段设定）→ P+A+W 拼接 → 空串。
        /// 返回空串表示服务端确实没有正文，由调用方决定是否退 tagline。
        var body: String {
            let lt = (longText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return lt.isEmpty ? joinedBody : lt
        }
    }

    /// `/v1/psquare/adopt` 的返回：采用后的计数 + 可选的正文段。
    struct AdoptResult {
        let count: Int
        let persona: PersonaPatch?

        /// 兼容老写法：把结果当 `Int` 用的地方可以 `AdoptResult.legacyCount(res)`。
        static func legacyCount(_ r: AdoptResult) -> Int { r.count }
    }

    /// 下载导入广场人设（后端仍叫 adopt）。返回最新 adoptCount + 人设正文。
    /// token 可选：游客也能下载；调用方在成功后把条目写进 PersonaStore 本地库。
    @discardableResult
    static func adoptPersona(id: String, token: String? = nil) async throws -> AdoptResult {
        let json = try await request(
            "/v1/psquare/adopt", method: "POST", body: ["id": id], token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        let count = (d["adoptCount"] as? NSNumber)?.intValue ?? 0
        var patch: PersonaPatch? = nil
        if let p = d["persona"] as? [String: Any] {
            func s(_ k: String) -> String? {
                guard let v = p[k] as? String else { return nil }
                return v.isEmpty ? nil : v
            }
            patch = PersonaPatch(
                name: s("name"), relation: s("relation"), personality: s("personality"),
                appearance: s("appearance"), worldview: s("worldview"),
                longText: s("longText"))
        }
        return AdoptResult(count: count, persona: patch)
    }

    // MARK: - 人设（本地化）

    /// 把环境说明 + 人设（+ 本轮附加语境）拼进 messages 的最前面（已有 system 就不重复插）。
    ///
    /// 2.70：`env` 非空时追加一段固定的中文环境说明，**跟在人设后面空一行**，
    /// 不覆盖人设。两段都没有时原样返回，绝不凭空造 system。
    ///
    /// 2026-12-14：新增 `extra`（本轮临时语境，如「一起听」状态）。
    /// - 非空时作为 `parts` 的**最后一段**（人设 → 环境 → extra），仍是**一条** system；
    /// - 调用方自带 system 时**不新插第二条**（后端只对第一条 system 追加表演规则），
    ///   而是把 `extra` 追加到那条 system 的末尾（`原文 + "\n\n" + extra`）；
    /// - `extra` 为空 = 老行为，逐字节不变（自带 system 就直接 return，不硬塞）。
    ///
    /// 为什么不再塞进 user 消息：线上实测每条 user 消息 340+ 字里只有 2~6 字是用户说的，
    /// 其余是指令式注入 —— 模型注意力被这段指令吃掉，开始旁白 / 答非所问。
    static func messagesWithPersona(
        _ messages: [[String: String]],
        persona: ChatPersona?,
        env: EnvSnapshot? = nil,
        extra: String? = nil
    ) -> [[String: String]] {
        let tail = (extra ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // 已经有人自己带了 system：有 extra 就并进那条的末尾，没有就原样返回
        // （两段 system 会互相稀释，后端也只认第一条）。
        if messages.first?["role"] == "system" {
            guard !tail.isEmpty else { return messages }
            var out = messages
            let base = out[0]["content"] ?? ""
            out[0]["content"] = base.isEmpty ? tail : base + "\n\n" + tail
            return out
        }
        var parts: [String] = []
        if let persona, persona.isUsable { parts.append(persona.systemPrompt) }
        if let env, !env.desc.isEmpty { parts.append(env.systemNote) }
        if !tail.isEmpty { parts.append(tail) }
        guard !parts.isEmpty else { return messages }
        return [["role": "system", "content": parts.joined(separator: "\n\n")]] + messages
    }

    // MARK: - 聊天

    static func backupMeta(token: String) async throws -> (count: Int, bytes: Int, at: String) {
        let json = try await request("/v1/chat/backup", token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        return (d["count"] as? Int ?? 0, d["bytes"] as? Int ?? 0, d["at"] as? String ?? "")
    }

    /// 恢复码 → 备份 JSON 原文（结构是 `{convs:{pid:[msg]}}` 或扁平 map，两种都要认）。
    static func recover(code: String) async throws -> String {
        let json = try await request(
            "/v1/chat/recover", method: "POST", body: ["code": code]
        )
        let d = (json["data"] as? [String: Any]) ?? json
        guard let backup = d["backup"] as? String, !backup.isEmpty else {
            throw APIError.decode((json["msg"] as? String) ?? "这个恢复码还没有备份")
        }
        return backup
    }

    static func recoverCode(token: String) async throws -> String {
        let json = try await request("/v1/chat/recover/code", method: "POST", body: [:], token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        return (d["code"] as? String) ?? (json["code"] as? String) ?? ""
    }

    // MARK: - 人设（2026-12-03 用户：「聊天不带人设」）

    /// 一轮对话要带给服务端的人设。
    ///
    /// ## 为什么客户端也要拼一份 system 文本
    /// 后端有**两条**聊天路由，行为不一样：
    /// - `POST /v1/ai/chat`（`srv_edit/aevis_ai.py`）会读请求体里的 `persona` 对象，
    ///   用 `_persona_prompt()` 拼成 system；不传就是一份空人设 —— 等于裸模型。
    /// - `POST /v1/llm/chat`（`srv_edit/aevis_llm.py`，**iOS 实际走的就是这条**）
    ///   **完全不读 `persona`**，只把 `messages` 原样（+ 一段保密声明）送上游。
    ///
    /// 所以只加 `persona` 字段对 iOS 这条链路是无效的。这里两头都做：
    /// 1. body 里带 `persona`（字段名与 `_persona_prompt()` 读的 key 一模一样，
    ///    `/v1/ai/chat` 一旦接管这条请求就能直接用）；
    /// 2. 同时自己拼一条 system 消息放进 `messages`，让 `/v1/llm/chat` 也真的有人设。
    ///
    /// 两条路由都不会因为多出来的东西报错：`/v1/ai/chat` 忽略我们这条 system（它只认
    /// `system` 字段做覆盖，我们没传），`/v1/llm/chat` 忽略 body 里的 `persona`。
    struct ChatPersona {
        /// 角色 id（用于按人设存偏好，如回复风格）。空 = 未知，走全局默认。
        var id: String = ""
        var name: String = ""
        /// lover / friend / mentor / family / rival / colleague（与 `_persona_prompt` 同词表）
        var relation: String = "lover"
        var personality: String = ""
        var appearance: String = ""
        var worldview: String = ""

        /// 有名字或性格才算可用；空人设宁可不发，让后端走自己的默认提示。
        var isUsable: Bool {
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !personality.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        /// `_persona_prompt(p)` 实际 `p.get(...)` 的 key，一个不多一个不少：
        /// `name` / `relation` / `personality` / `appearance` / `worldview`。
        /// （没有 `tagline`、没有 `speechStyle` —— 别自己起名，后端读不到就等于没传。）
        var json: [String: Any] {
            var d: [String: Any] = [:]
            // 2026-12-14：把角色 id 带上。服务端 `_persona_meta()` 读 `persona.id` 作为
            // 「当前状态」`chat_status` 表的落库 key（persona_id）——不带就会落在空 key 上，
            // 下次进页拿 `GET /v1/chat/status?persona_id=…` 取不到。`_persona_prompt` 只认
            // name/relation/personality/appearance/worldview，多这个键不会进提示词。
            let pid = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pid.isEmpty { d["id"] = pid }
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !n.isEmpty { d["name"] = n }
            let rel = relation.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rel.isEmpty { d["relation"] = rel }
            for (k, v) in [("personality", personality),
                           ("appearance", appearance),
                           ("worldview", worldview)] {
                let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { d[k] = t }
            }
            return d
        }

        /// 与 `aevis_ai._persona_prompt()` **逐句同格式**，保证两条路由下模型看到的人设一致。
        var systemPrompt: String {
            let relCN: [String: String] = [
                "lover": "恋人", "friend": "朋友", "mentor": "师长",
                "family": "家人", "rival": "对手", "colleague": "同事",
            ]
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let rel = relCN[relation.trimmingCharacters(in: .whitespacesAndNewlines)] ?? "恋人"
            let per = personality.trimmingCharacters(in: .whitespacesAndNewlines)
            let app = appearance.trimmingCharacters(in: .whitespacesAndNewlines)
            let world = worldview.trimmingCharacters(in: .whitespacesAndNewlines)
            // 2026-12-14：`personality` 现在可能是人设整段正文（采纳广场人设时塞的是 long_text，
            // 最多 2000 字）。超过 240 字就不再挂「性格：」这个标签 —— 一整篇设定不该被当成一行性格。
            let perLabel = per.count > 240 ? "人设正文" : "性格"
            return [
                "你是\(n.isEmpty ? "TA" : String(n.prefix(24)))，与用户的关系是\(rel)。",
                "\(perLabel)：\(per.isEmpty ? "温和、有分寸" : per)",
                "外貌：\(app.isEmpty ? "未设定" : app)",
                "世界观：\(world.isEmpty ? "当下这座城市" : world)",
                // 2.71：格式规则完全交给后端 output_style（chat / narrative）决定。
                // 这里以前写死了与格式相关的硬规则，和后端按模式追加的
                // 「最高优先级覆盖上文格式要求」冲突，导致切换模式时提示词切不干净。
                "不自称 AI；不知道的事就说不知道。",
            ].joined(separator: "\n")
        }
    }

    /// 发一轮对话（骨架阶段用非流式；流式留给下一版接 SSE）。
    /// 输出风格（2026-12-05）：**按人设存**，键 `aevisStyle_<persona.id>`；
    /// 没设过就回落到全局默认 `chatOutputStyle`，再回落 `chat`。
    /// chat = 普通（微信短句，整条气泡逐条弹出），narrative = 内心 OS（括号叙事，逐字显示）。
    static func outputStyle(for persona: ChatPersona?) -> String {
        outputStyle(forPersonaID: persona?.id)
    }

    /// 同一个口径的字符串入口（角色设置页只知道 `persona.id`，不拼整个 ChatPersona）。
    static func outputStyle(forPersonaID personaID: String?) -> String {
        let d = UserDefaults.standard
        if let pid = personaID, !pid.isEmpty,
           let v = d.string(forKey: "aevisStyle_\(pid)"), !v.isEmpty {
            return v == "narrative" ? "narrative" : "chat"
        }
        let v = d.string(forKey: "chatOutputStyle") ?? "chat"
        return (v == "narrative") ? "narrative" : "chat"
    }

    /// 写某个角色的聊天模式（唯一写入口）：规整取值 → 落 UserDefaults → 广播通知。
    /// 聊天页收到 `aevisChatStyleChanged` 立刻刷新，切回普通后气泡拆行 / 非逐字马上生效。
    static func setOutputStyle(_ value: String, forPersonaID personaID: String) {
        let v = (value == "narrative") ? "narrative" : "chat"
        UserDefaults.standard.set(v, forKey: "aevisStyle_\(personaID)")
        NotificationCenter.default.post(name: .aevisChatStyleChanged,
                                        object: personaID,
                                        userInfo: ["style": v])
    }

    /// 某个角色当前是否为「内心 OS」模式（= 逐字打字机；普通对话不逐字）。
    static func isNarrativeStyle(for persona: ChatPersona?) -> Bool {
        outputStyle(for: persona) == "narrative"
    }

    /// 一轮非流式回复的解析结果（2026-12-14）。
    /// `reply` = 正文（服务端已剥离 `<status>` 标记）；`status` = 本轮「当前状态」串（可能为空）。
    struct ChatTurn {
        let reply: String
        let status: String
    }

    /// 读某角色最近一次的「当前状态」（聊天页顶栏名字下面那行）。
    /// 服务端：`GET /v1/chat/status?persona_id=…` → `{data:{personaId,status,updatedAt}}`。
    static func chatStatus(token: String, personaID: String) async throws -> String {
        let enc = personaID.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed) ?? personaID
        let json = try await request(
            "/v1/chat/status?persona_id=\(enc)", method: "GET", token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        return (d["status"] as? String) ?? ""
    }

    static func sendChat(
        token: String,
        model: String,
        messages: [[String: String]],
        temperature: Double? = nil,
        persona: ChatPersona? = nil,
        env: EnvSnapshot? = nil,
        extra: [String: Any]? = nil,
        // 本轮 system 附加段（「一起听」状态等）。只进 system，不进任何 user 消息。
        systemExtra: String? = nil
    ) async throws -> String {
        try await sendChatTurn(
            token: token, model: model, messages: messages, temperature: temperature,
            persona: persona, env: env, extra: extra, systemExtra: systemExtra).reply
    }

    /// 非流式发一轮对话（`stream:false`），返回**正文 + 当前状态**。
    ///
    /// 2026-12-14 起聊天页走这里：用户口径「不是流式的，整条发到手机端再在手机端一个一个发出来」——
    /// ① 服务端一次给全，本地逐字显示；② 格式/标记不会半截漏进正文；
    /// ③ 只传一次包，省流量 / 省电。
    /// 解析顺序：新契约 `data.reply` → 老 `data.content` → OpenAI `choices[0].message.content`。
    /// 状态取 `data.status`（新契约顶层也有一份），老服务端没有 → 空串，不报错。
    static func sendChatTurn(
        token: String,
        model: String,
        messages: [[String: String]],
        temperature: Double? = nil,
        persona: ChatPersona? = nil,
        env: EnvSnapshot? = nil,
        extra: [String: Any]? = nil,
        systemExtra: String? = nil
    ) async throws -> ChatTurn {
        var body: [String: Any] = [
            "model": model,
            "messages": messagesWithPersona(messages, persona: persona, env: env,
                                           extra: systemExtra),
            "stream": false,
            "output_style": outputStyle(for: persona),
        ]
        if let persona, persona.isUsable { body["persona"] = persona.json }
        // 2026-12-14：顶层再带一份 persona_id（服务端 `_persona_meta()` 优先读它）——
        // 「当前状态」按 (账号, persona_id) 落库，客户端 GET 时用的是同一个 persona.id。
        if let persona, !persona.id.isEmpty { body["persona_id"] = persona.id }
        if let temperature { body["temperature"] = temperature }
        // 附带字段（语音等本轮标记）：只加在**请求体顶层**。
        // ⚠️ 不塞进 `messages[i]` —— `/v1/llm/chat` 会把 messages 原样转发给上游，
        // 多出来的键在部分 OpenAI 兼容实现上会直接 400。
        if let extra { for (k, v) in extra { body[k] = v } }
        let json = try await request(
            "/v1/llm/chat", method: "POST",
            body: body,
            token: token
        )
        let d = (json["data"] as? [String: Any]) ?? json
        let status = (d["status"] as? String) ?? (json["status"] as? String) ?? ""
        // `reply` 键存在就认它（哪怕为空串）—— 新契约的正文在 `choices` 里仍带着 <status> 原文，
        // 绝不能因为 reply 为空就掉回去读到那份带标记的。
        if let text = d["reply"] as? String { return ChatTurn(reply: text, status: status) }
        if let text = d["content"] as? String { return ChatTurn(reply: text, status: status) }
        if let choices = json["choices"] as? [[String: Any]],
           let msg = choices.first?["message"] as? [String: Any],
           let text = msg["content"] as? String { return ChatTurn(reply: text, status: status) }
        if let choices = d["choices"] as? [[String: Any]],
           let msg = choices.first?["message"] as? [String: Any],
           let text = msg["content"] as? String { return ChatTurn(reply: text, status: status) }
        // 纯状态没有正文也算成功（极少见），别把它当解析失败
        if !status.isEmpty { return ChatTurn(reply: "", status: status) }
        throw APIError.decode("没有回复正文")
    }

    /// 流式发一轮对话（SSE）：逐段把增量文本回调给 `onDelta`，返回拼好的完整文本。
    ///
    /// SSE 格式容错点（服务端实现不统一，逐个兜）：
    /// - 只认 `data:` 开头的行，`event:` / `:` 注释 / 空行等非 data 行一律忽略；
    /// - `data: [DONE]` 视为结束；
    /// - 每段 JSON 先剥一层信封 `data`，再按优先级找
    ///   `choices[0].delta.content` / `choices[0].message.content` / 顶层 `content`（另兼容 `text`）；
    /// - 最后一帧 `choices: []` 只带 usage、没有 content，必须跳过，不当成回复正文；
    /// - 某段解析失败（非 JSON、字段缺失）只 `continue`，不让整轮对话挂掉；
    /// - **兜底**：整条流没吐出任何增量（服务端忽略 `stream:true` 或只回非 SSE）时，
    ///   回退到非流式 `sendChat` 拿整段并补一次 `onDelta`，保证界面不会空白卡死。
    static func sendChatStream(
        token: String,
        model: String,
        messages: [[String: String]],
        temperature: Double? = nil,
        persona: ChatPersona? = nil,
        env: EnvSnapshot? = nil,
        extra: [String: Any]? = nil,
        // 本轮 system 附加段（「一起听」状态等）。只进 system，不进任何 user 消息。
        systemExtra: String? = nil,
        onDelta: @escaping (String) -> Void
    ) async throws -> String {
        // 人设 + 环境 + 本轮附加语境在这里一次性拼好，回落循环里每条线路都用同一份（不要在循环里重复拼，
        // 否则换线重试时 system 会越插越多）。
        let outgoing = messagesWithPersona(messages, persona: persona, env: env,
                                          extra: systemExtra)
        let personaJSON: [String: Any]? =
            (persona?.isUsable == true) ? persona?.json : nil
        // 线路回落：按 orderedLines（直连→北京）逐条试，线路级错误才换线。
        // 注意流式一旦开始吐字就不能中途换线，否则会出现半截回复 —— 故回落只在
        // 「连接阶段失败（一个增量都没出）」时进行；已出字后失败由上层原地提示重发。
        let ordered = orderedLines
        guard !ordered.isEmpty else { throw APIError.http(0, "线路暂不可用") }
        var lastError: Error?
        for (idx, line) in ordered.enumerated() {
            // emitted 记录本条线路是否已经吐过字 —— 已出字后绝不换线重来（会重复内容）
            var emitted = false
            do {
                let (full, gotAny) = try await attemptChatStream(
                    line: line, token: token, model: model, messages: outgoing,
                    temperature: temperature, personaJSON: personaJSON,
                    outputStyle: outputStyle(for: persona), extra: extra,
                    onDelta: { d in emitted = true; onDelta(d) })
                clearLineFailed(line.id)
                if preferredLineID != line.id {
                    UserDefaults.standard.set(line.id, forKey: activeKey)
                }
                trialLineID = nil
                NetState.setOnline(true)
                if idx > 0 { lastSwitchNote = "已切换到 \(line.name)" }
                // 没吐出任何增量（服务端没流式）：回退非流式补一次，避免空白
                if !gotAny {
                    let whole = try await sendChat(
                        token: token, model: model, messages: messages,
                        temperature: temperature, persona: persona, env: env, extra: extra,
                        systemExtra: systemExtra)
                    if !whole.isEmpty { onDelta(whole) }
                    return whole
                }
                return full
            } catch {
                lastError = error
                // 已经吐过字：不换线（否则新线路的内容会重复拼到同一气泡），直接抛给上层
                if emitted { throw error }
                if Self.isLineError(error) {
                    markLineFailed(line.id)
                    continue
                }
                throw error
            }
        }
        trialLineID = nil
        throw lastError ?? APIError.http(0, "所有线路不可用")
    }

    /// 单次 SSE 流式请求（指定线路）。返回 (完整文本, 是否收到过增量)。
    private static func attemptChatStream(
        line: Line, token: String, model: String,
        messages: [[String: String]], temperature: Double?,
        personaJSON: [String: Any]?,
        outputStyle style: String,
        extra: [String: Any]? = nil,
        onDelta: @escaping (String) -> Void
    ) async throws -> (String, Bool) {
        let host = line.base
        guard !host.isEmpty else { throw APIError.http(0, "线路暂不可用") }
        guard let url = URL(string: host + "/v1/llm/chat") else {
            throw APIError.decode("bad url: /v1/llm/chat")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        // 首字节可能较慢，给足超时；只要持续有数据就不会触发
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        var body: [String: Any] = ["model": model, "messages": messages, "stream": true,
                                   "output_style": style]
        if let temperature { body["temperature"] = temperature }
        // 人设对象：`/v1/ai/chat` 认它，`/v1/llm/chat` 忽略它（那条靠上面的 system 消息）。
        if let personaJSON { body["persona"] = personaJSON }
        // 本轮附加标记（语音）：顶层字段，绝不塞进 messages（见 sendChat 里的说明）。
        if let extra { for (k, v) in extra { body[k] = v } }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        // 该线路独立 session（直连走自签 pinning）
        let sess = makeSession(for: line)
        let (bytes, resp) = try await sess.bytes(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            Self.notifyIfAccountStatusBlocked(code)
            throw APIError.http(code, "")
        }

        var full = ""
        var gotAny = false
        for try await raw in bytes.lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data:") else { continue }
            let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            if payload == "[DONE]" { break }
            guard !payload.isEmpty,
                  let data = payload.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let delta = Self.streamDelta(from: obj),
                  !delta.isEmpty else { continue }
            gotAny = true
            full += delta
            onDelta(delta)
        }
        return (full, gotAny)
    }

    /// 从一段 SSE JSON 里挖出文本增量；挖不到返回 nil（调用方 `continue`）。
    /// 优先级对齐生产契约（aevis_llm.py:2573-2637）：先 `choices[0].delta.content`，
    /// 兼容 `choices[0].message.content` 与顶层 `content`；`choices: []` 的 usage 帧会落到最后返回 nil。
    private static func streamDelta(from obj: [String: Any]) -> String? {
        let d = (obj["data"] as? [String: Any]) ?? obj
        let choices = (d["choices"] as? [[String: Any]]) ?? (obj["choices"] as? [[String: Any]])
        if let first = choices?.first {
            if let delta = first["delta"] as? [String: Any],
               let s = delta["content"] as? String, !s.isEmpty { return s }
            if let msg = first["message"] as? [String: Any],
               let s = msg["content"] as? String, !s.isEmpty { return s }
            if let s = first["text"] as? String, !s.isEmpty { return s }
        }
        // 兼容非标准实现：顶层 content/text。usage 帧（choices 为空）走到这里也取不到，返回 nil。
        for key in ["content", "text"] {
            if let s = d[key] as? String, !s.isEmpty { return s }
            if let s = obj[key] as? String, !s.isEmpty { return s }
        }
        return nil
    }

    // MARK: - P0 其余（139 E-1）
    //
    // 只补第一版真正会用到的：配置 / 更新日志 / 邮箱验证码登录 / 模型列表 / 余额 /
    // 表情列表 / 媒体上传 / 备份推送。P2（QQ、微信、支付、账号卡、会话管理、web auth）
    // **故意不实现** —— 界面上也不放入口，避免"点了没反应"。

    static func appConfig() async throws -> [String: Any] {
        try await cacheAndFetch(.appConfig, path: "/v1/app/config", ttl: 1800)
    }

    // MARK: - 更新日志（接口驱动）

    /// 一条更新日志。字段从服务端来，客户端**不写死任何版本条目**。
    struct ChangelogItem: Identifiable {
        let id: String
        let version: String
        let date: String
        let title: String
        let notes: [String]
    }

    static func changelog() async throws -> [ChangelogItem] {
        let json = try await cacheAndFetch(.appChangelog, path: "/v1/app/changelog", ttl: 1800)
        return parseChangelog(json)
    }

    /// 首帧同步读：更新日志页在 `.onAppear` 里先用它把内容铺上，再等网络刷新。
    static func cachedChangelog() -> [ChangelogItem] {
        guard let json = HardCache.cachedJSON(.appChangelog) else { return [] }
        return parseChangelog(json)
    }

    /// 解析 `/v1/app/changelog`。**三种形态都认**（后端实现换过两轮，别赌）：
    /// 1. `{code:200, data:{items:[…]}}` —— 新接口；
    /// 2. `{code:200, data:[…]}` —— `data` 直接是数组；
    /// 3. `[… ]` —— `request` 拿裸数组会得到 `{"data": [...]}` 或空字典，这里也兜一下 `items`。
    ///
    /// 单条也做容错：`version` 缺失就用 `date`，`notes` 允许是字符串（按换行切）或数组。
    static func parseChangelog(_ json: [String: Any]) -> [ChangelogItem] {
        let rows: [[String: Any]]
        if let items = (json["data"] as? [String: Any])?["items"] as? [[String: Any]] {
            rows = items
        } else if let items = json["items"] as? [[String: Any]] {
            rows = items
        } else if let direct = json["data"] as? [[String: Any]] {
            rows = direct
        } else {
            rows = []
        }

        var out: [ChangelogItem] = []
        out.reserveCapacity(rows.count)
        for (idx, r) in rows.enumerated() {
            let version = ((r["version"] as? String) ?? (r["ver"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let date = ((r["date"] as? String) ?? (r["time"] as? String)
                ?? (r["publishedAt"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let title = ((r["title"] as? String) ?? (r["name"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            var notes: [String] = []
            if let arr = r["notes"] as? [String] {
                notes = arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            } else if let arr = r["items"] as? [String] {
                notes = arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            } else if let s = (r["notes"] as? String) ?? (r["content"] as? String)
                        ?? (r["changes"] as? String) {
                notes = s.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .map { line in
                        // 允许服务端写成 "- xxx" / "• xxx" / "1. xxx"，统一去掉前缀符号
                        var t = line
                        for p in ["- ", "* ", "• ", "· "] where t.hasPrefix(p) {
                            t = String(t.dropFirst(p.count))
                        }
                        return t
                    }
                    .filter { !$0.isEmpty }
            }

            // 全空的条目直接丢：宁可少一条，也不要在页面上留一块空白
            if version.isEmpty && date.isEmpty && title.isEmpty && notes.isEmpty { continue }
            let key = !version.isEmpty ? version : (!date.isEmpty ? date : "row-\(idx)")
            out.append(ChangelogItem(
                id: "\(key)#\(idx)", version: version, date: date, title: title, notes: notes))
        }
        return out
    }

    // MARK: - 商城（墨点 / 会员套餐）
    //
    // 字段严格对齐服务端源码：
    //   aevis_points_shop.py:494 packages() → code/name/amountCents/amountYuan/points/pointsText
    //   aevis_points_shop.py:769 points_home() → points/yuan/rate/items
    //   aevis_shop.py:646 shop_products() → id/title/days/price_cents

    /// 墨点充值档位。字段对齐 /v1/points/recharge/packages 的 items[]。
    struct PointPackage: Identifiable {
        let code: String
        let name: String
        let amountCents: Int
        let amountYuan: String
        let points: Int
        let pointsText: String
        var listPriceCents: Int = 0
        var listPriceYuan: String = ""
        var originalPriceCents: Int = 0
        var discountPercent: Int = 100
        var id: String { code }
    }

    /// 充值档位列表（公开接口，不需登录即可展示价格）。顶层 `items`。
    static func pointPackages() async throws -> [PointPackage] {
        let json = try await cacheAndFetch(
            .pointPackages, path: "/v1/points/recharge/packages", ttl: 0)
        return parsePointPackages(json)
    }

    static func parsePointPackages(_ json: [String: Any]) -> [PointPackage] {
        let d = (json["data"] as? [String: Any]) ?? json
        let rows = (d["items"] as? [[String: Any]]) ?? (json["items"] as? [[String: Any]]) ?? []
        return rows.compactMap { r in
            guard let code = r["code"] as? String else { return nil }
            let cents = (r["amountCents"] as? NSNumber)?.intValue ?? 0
            return PointPackage(
                code: code,
                name: (r["name"] as? String) ?? "",
                amountCents: cents,
                amountYuan: (r["amountYuan"] as? String) ?? String(format: "%.2f", Double(cents) / 100),
                points: (r["points"] as? NSNumber)?.intValue ?? 0,
                pointsText: (r["pointsText"] as? String) ?? "",
                listPriceCents: (r["listPriceCents"] as? NSNumber)?.intValue ?? cents,
                listPriceYuan: (r["listPriceYuan"] as? String) ?? String(format: "¥%.2f", Double(cents) / 100),
                originalPriceCents: (r["originalPriceCents"] as? NSNumber)?.intValue ?? cents,
                discountPercent: (r["discountPercent"] as? NSNumber)?.intValue ?? 100
            )
        }
    }

    /// 墨点余额（需登录）。取不到时调用方显示「—」，不要显示 0。
    static func pointsBalance(token: String?) async throws -> Int {
        let json = try await cacheAndFetch(
            .pointsHome, path: "/v1/points", scope: cacheScope, ttl: 0, token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        return (d["points"] as? NSNumber)?.intValue ?? (json["points"] as? NSNumber)?.intValue ?? 0
    }

    // MARK: - 主页用量（真实数据，2026-11-24）

    /// 本周额度状态。服务端 `GET /v1/quota/state`（Bearer）：
    /// `data = { ok, quota: { active, percent, left_pct, has_quota } }`。
    /// 产品要求**只展示百分比、不给具体点数**，所以这里也只有百分比。
    /// 拉取失败 / 未登录时调用方显示「—」，绝不回落到任何写死的数字。
    struct QuotaState {
        let active: Bool        // 是否会员（免费用户也有周额度，口径一致）
        let percent: Int        // 本周已用百分比 0–100
        let leftPct: Int        // 本周剩余百分比 0–100
        let hasQuota: Bool      // 还有没有可用额度
        /// 本周剩余额度折成「还能聊多少条」（服务端 `est_messages`，2026-11-25 上线）。
        ///
        /// 这个字段存在的原因：旧口径拿 `points.est_messages`（墨点余额 ÷ 均价）当条数，
        /// 免费用户余额是 0 → 首页恒显示「您大约还有 0 条消息额度」，
        /// 可他明明还有整周的免费额度。`0` 表示服务端没给（或确实归零），
        /// 调用方据此回落到「免费基线 × 剩余百分比」。
        let estMessages: Int
        /// 剩余额度折成的 token 当量（2026-11-27 上线，`tokens_left`）。
        /// 用户口径是「额度按 token 讲」，所以首页主文案优先用它；0 = 服务端没给。
        let tokensLeft: Int
        /// 买断额度包还剩百分之几（`pack_pct`，没买过包时为 0）。
        let packPct: Int
        /// 重置时刻（ISO-8601 字符串）。服务端未下发时为 nil —— 主页不显示「重置」那一行，
        /// 不写死、不自己编日期。
        let resetAt: String?
    }

    /// 免费用户默认可聊条数。产品口径「约 14、15 条」取 15；改这里即可配置。
    /// 这是产品常量（不是服务端返回值），断网时也能展示基线。
    static let freeMessageBaseline = 15

    static func quotaState(token: String?) async throws -> QuotaState {
        let json = try await cacheAndFetch(
            .quotaState, path: "/v1/quota/state", scope: cacheScope, ttl: 0, token: token)
        return parseQuotaState(json)
    }

    static func parseQuotaState(_ json: [String: Any]) -> QuotaState {
        // 外层信封 {"code":200,"data":{...}} 已被 request 摊平到顶层，两种结构都兜一下
        let d = (json["data"] as? [String: Any]) ?? json
        let q = (d["quota"] as? [String: Any]) ?? (json["quota"] as? [String: Any]) ?? d
        return QuotaState(
            active: (q["active"] as? Bool) ?? false,
            percent: (q["percent"] as? NSNumber)?.intValue ?? 0,
            leftPct: (q["left_pct"] as? NSNumber)?.intValue ?? 0,
            hasQuota: (q["has_quota"] as? Bool) ?? false,
            // 2026-11-25：服务端 `est_messages`。没这个字段的老版本服务端按 0 处理，
            // 由 HomeView 回落到「免费基线 × 剩余百分比」。
            estMessages: (q["est_messages"] as? NSNumber)?.intValue
                ?? (d["est_messages"] as? NSNumber)?.intValue ?? 0,
            tokensLeft: (q["tokens_left"] as? NSNumber)?.intValue
                ?? (d["tokens_left"] as? NSNumber)?.intValue ?? 0,
            packPct: (q["pack_pct"] as? NSNumber)?.intValue
                ?? (d["pack_pct"] as? NSNumber)?.intValue ?? 0,
            resetAt: (q["reset_at"] as? String) ?? (q["resetAt"] as? String)
                ?? (q["next_reset"] as? String) ?? (d["reset_at"] as? String)
        )
    }

    /// 主页墨点余额 + 「还能聊多少条」。服务端 `GET /v1/points`（Bearer）：
    /// `data = { points, yuan, rate, items }`，后端正在追加
    /// `avg_msg_cost`（每条消息平均消耗墨点）与 `est_messages`（预计还能聊多少条）。
    /// 新字段没上线时按产品口径用 `points / 100` 兜底（**不是旧版的 /35**）。
    struct PointsHome {
        let points: Int
        let estMessages: Int
        let avgMsgCost: Double  // 0 = 服务端还没给这个字段
    }

    static func pointsHome(token: String?) async throws -> PointsHome {
        let json = try await cacheAndFetch(
            .pointsHome, path: "/v1/points", scope: cacheScope, ttl: 0, token: token)
        return parsePointsHome(json)
    }

    static func parsePointsHome(_ json: [String: Any]) -> PointsHome {
        let d = (json["data"] as? [String: Any]) ?? json
        let pts = (d["points"] as? NSNumber)?.intValue
            ?? (json["points"] as? NSNumber)?.intValue ?? 0
        let avg = (d["avg_msg_cost"] as? NSNumber)?.doubleValue ?? 0

        // 优先用服务端算好的 est_messages；没有就 points/avg；再没有就 points/100 兜底
        let est: Int
        if let e = (d["est_messages"] as? NSNumber)?.intValue, e > 0 {
            est = e
        } else if avg > 0 {
            est = Int(Double(pts) / avg)
        } else {
            est = pts / 100
        }
        return PointsHome(points: pts, estMessages: max(0, est), avgMsgCost: avg)
    }

    // MARK: - 天气（主页问候用；默认按定位坐标，失败回落南昌）

    struct WeatherNow {
        let tempC: Int
        let descCN: String   // 中文描述；映射不到就保留英文原文
        let place: String    // 城市名（wttr.in 的 nearest_area）；南昌兜底时为「南昌」，可能为空
    }

    /// 缓存有效期 10 分钟
    private static let weatherTTL: TimeInterval = 600

    /// 按坐标查天气（主路径）。wttr.in 支持 `/{lat},{lon}?format=j1`。
    /// - 坐标保留 3 位小数拼 URL（≈100m，足够选城市），缓存 key 只用 2 位（≈1km）：
    ///   定位稍有漂移不会重复请求，真换城市 key 就变、旧缓存自动失效；
    /// - 坐标**只**在本地拼 URL 和当缓存 key，不上传我们自己的服务端，也不落其它持久化字段。
    static func weather(lat: Double, lon: Double, force: Bool = false) async throws -> WeatherNow {
        let cacheKey = String(format: "%.2f,%.2f", lat, lon)
        let query = String(format: "%.3f,%.3f", lat, lon)
        return try await fetchWeather(query: query, cacheKey: cacheKey, placeFallback: "", force: force)
    }

    /// 南昌兜底：定位被拒 / 超时 / 定位失败 / 按坐标查天气失败时用，行为与旧版一致。
    static func weatherNanchang(force: Bool = false) async throws -> WeatherNow {
        try await fetchWeather(query: "Nanchang", cacheKey: "nanchang", placeFallback: "南昌", force: force)
    }

    /// 天气请求主体：3 秒超时、10 分钟 UserDefaults 缓存、解析 temp_C / weatherDesc / nearest_area。
    /// 失败直接抛错，由调用方决定「不显示」——**绝不返回假数据**。
    /// ATS：wttr.in 是标准 HTTPS 证书，不需要动 Info.plist；不走 APIClient 的线路回落。
    private static func fetchWeather(
        query: String,
        cacheKey: String,
        placeFallback: String,
        force: Bool
    ) async throws -> WeatherNow {
        let d = UserDefaults.standard
        let key = "aevis.weather.v2." + cacheKey
        let atKey = key + ".at"

        if !force {
            let at = d.double(forKey: atKey)
            if at > 0, Date().timeIntervalSince1970 - at < weatherTTL,
               let cached = d.dictionary(forKey: key),
               let t = cached["temp"] as? Int,
               let desc = cached["desc"] as? String, !desc.isEmpty {
                let place = (cached["place"] as? String) ?? placeFallback
                return WeatherNow(tempC: t, descCN: desc, place: place)
            }
        }

        guard let url = URL(string: "https://wttr.in/\(query)?format=j1") else {
            throw APIError.decode("bad weather url")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3
        // wttr.in 对没有 UA 的请求偶尔会 400，给一个明确的 UA
        req.setValue("AevisApp/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError.http(http.statusCode, "天气服务不可用")
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let cur = (json["current_condition"] as? [[String: Any]])?.first else {
            throw APIError.decode("天气数据解析失败")
        }
        // wttr.in 的 temp_C 是字符串 "18"；兼容个别情况下给数字
        var temp: Int? = (cur["temp_C"] as? NSNumber)?.intValue
        if temp == nil, let s = cur["temp_C"] as? String { temp = Int(s) }
        guard let temp else { throw APIError.decode("天气温度缺失") }
        let en = ((cur["weatherDesc"] as? [[String: Any]])?.first?["value"] as? String) ?? ""

        // 城市名：nearest_area[0].areaName[0].value（按坐标查时就是用户所在城市）
        let area = (json["nearest_area"] as? [[String: Any]])?.first
        let areaName = ((area?["areaName"] as? [[String: Any]])?.first?["value"] as? String) ?? ""
        let w = WeatherNow(
            tempC: temp,
            descCN: cnWeather(en),
            place: areaName.isEmpty ? placeFallback : areaName
        )

        d.set(["temp": w.tempC, "desc": w.descCN, "place": w.place], forKey: key)
        d.set(Date().timeIntervalSince1970, forKey: atKey)
        return w
    }

    /// wttr.in 只给英文天气描述，这里做一层轻量中文映射（映射不到就保留英文，不猜）。
    private static func cnWeather(_ en: String) -> String {
        let s = en.lowercased()
        if s.isEmpty { return "" }
        if s.contains("thunder") { return "雷阵雨" }
        if s.contains("snow") || s.contains("sleet") || s.contains("blizzard") { return "雪" }
        if s.contains("rain") || s.contains("drizzle") || s.contains("shower") { return "雨" }
        if s.contains("fog") || s.contains("mist") { return "雾" }
        if s.contains("overcast") { return "阴" }
        if s.contains("cloud") { return "多云" }
        if s.contains("sunny") || s.contains("clear") { return "晴" }
        return en
    }

    /// 会员套餐。字段对齐 /v1/shop/products 的 items[]（注意 price_cents 带下划线）。
    /// id 是字符串主键（aevis_shop.py：p_x / p_xl / p_xxl / p_xllll），**不是数字** ——
    /// 旧版声明成 Int 会让 `as? NSNumber` 全部解析失败、会员列表恒空、下单 product_id 传错。
    /// 2026-11-24 会员改「固定 30 天 + 按量 4 档」，新增 week_total / percent / label。
    struct ShopProduct: Identifiable {
        let id: String
        let title: String
        let days: Int
        let priceCents: Int
        var weekTotal: Int = 0      // 每周额度（墨点）：300/450/1050/2250
        var percent: Int = 0        // 展示百分比：100/150/350/750
        var label: String = ""      // 档位短名：X / XL / XXL / XLLLL
        // 2026-11-24 后端新增：商品类型（member/uses）、面价、权益服务端下发
        var kind: String = "member"
        var uses: Int = 0
        var listPriceCents: Int = 0
        var discountPercent: Int = 100
        var benefits: [String] = []
        var grantPoints: Int = 0
        var freeMinutes: Int = 0
        var signinBonus: Int = 0
        var checkinBonusMultiplier: Int = 0
        var usesPerYuan: Int = 0
        var minSellUses: Int = 0
        /// 聊天额度包到账额度点数（kind == "quota" 时有效）
        var points: Int = 0
        /// 额度包折算的可聊条数（服务端按实际均价算，端上别自己除法）
        var estMessages: Int = 0
        /// 额度包折算的 token 当量（2026-11-27：额度按 token 讲，不再讲条数）
        var tokensTotal: Int = 0
        var chargeModels: [String] = []
        /// DeepSeek 按次 token 上限：{model: ["max_tokens": n, "input_chars": n]}
        var tokenCaps: [String: [String: Any]] = [:]
    }

    /// 会员套餐列表（公开接口）。顶层 `items`。
    static func shopProducts() async throws -> [ShopProduct] {
        let json = try await cacheAndFetch(.shopProducts, path: "/v1/shop/products", ttl: 1800)
        return parseShopProducts(json)
    }

    static func parseShopProducts(_ json: [String: Any]) -> [ShopProduct] {
        let d = (json["data"] as? [String: Any]) ?? json
        let rows = (d["items"] as? [[String: Any]]) ?? (json["items"] as? [[String: Any]]) ?? []
        return rows.compactMap { r in
            // 服务端 id 为字符串；容错兜数字（个别老部署可能下发 NSNumber）
            let ident: String
            if let s = r["id"] as? String, !s.isEmpty { ident = s }
            else if let n = r["id"] as? NSNumber { ident = n.stringValue }
            else { return nil }
            return ShopProduct(
                id: ident,
                title: (r["title"] as? String) ?? "",
                days: (r["days"] as? NSNumber)?.intValue ?? 0,
                priceCents: (r["price_cents"] as? NSNumber)?.intValue ?? 0,
                // 新字段容错：老服务端缺这些键时给 0/空串，不让解析崩
                weekTotal: (r["week_total"] as? NSNumber)?.intValue ?? 0,
                percent: (r["percent"] as? NSNumber)?.intValue ?? 0,
                label: (r["label"] as? String) ?? "",
                kind: (r["kind"] as? String) ?? "member",
                uses: (r["uses"] as? NSNumber)?.intValue ?? 0,
                listPriceCents: (r["list_price_cents"] as? NSNumber)?.intValue ?? 0,
                discountPercent: (r["discount_percent"] as? NSNumber)?.intValue ?? 100,
                benefits: (r["benefits"] as? [String]) ?? [],
                grantPoints: (r["grant_points"] as? NSNumber)?.intValue ?? 0,
                freeMinutes: (r["free_minutes"] as? NSNumber)?.intValue ?? 0,
                signinBonus: (r["signin_bonus"] as? NSNumber)?.intValue ?? 0,
                checkinBonusMultiplier: (r["checkin_bonus_multiplier"] as? NSNumber)?.intValue ?? 0,
                usesPerYuan: (r["uses_per_yuan"] as? NSNumber)?.intValue ?? 0,
                minSellUses: (r["min_sell_uses"] as? NSNumber)?.intValue ?? 0,
                // 额度包：服务端下发 points，老服务端只给 grant_points，两个都认
                points: (r["points"] as? NSNumber)?.intValue
                    ?? (r["grant_points"] as? NSNumber)?.intValue ?? 0,
                estMessages: (r["est_messages"] as? NSNumber)?.intValue ?? 0,
                tokensTotal: (r["tokens_total"] as? NSNumber)?.intValue ?? 0,
                chargeModels: (r["charge_models"] as? [String]) ?? [],
                tokenCaps: (r["token_caps"] as? [String: [String: Any]]) ?? [:]
            )
        }
    }

    // MARK: - 支付下单 / 查单（第 3 轮）
    //
    // 两套商品走各自的服务端接口，pay_url 都是易支付收银台（submit.php?...），
    // platform=ios 时服务端把 return_url 设成 aevis://pay?order=<单号>，付完能回 App。
    // 确认到账以「查单」为准，不信任前端跳转/回调：
    //   墨点 POST /v1/points/recharge       → orderNo / payUrl
    //        GET  /v1/points/recharge/<no>  → state(pending|paid|refunded) / points
    //   会员 POST /v1/shop/order            → order_id / pay_url / channel
    //        GET  /v1/shop/orders/<oid>     → state(pending|paid) / days

    /// 下单结果（墨点 / 会员统一形态）。
    struct PayOrder: Identifiable {
        enum Kind: String { case points, member }
        let orderID: String      // 查单用：墨点=orderNo，会员=order_id
        let payURL: String       // 易支付收银台地址（老服务端 / 兜底二维码内容）
        let kind: Kind
        /// 2.8 聚合短链：`https://aevis.lingyan.cyou/prod-api/aevis/v1/shop/paylink/<订单号>`，
        /// 按扫码 App 的 UA 自动跳微信或支付宝。空串 = 老服务端还没下发。
        var payLink: String = ""
        var uses: Int = 0        // 按次订单：购买的次数（后端 order 响应新增）
        /// 服务端下发的**真实支付通道**（2026-12-10 上线）：
        ///   · `alipay` → pay_url 是 `openapi.alipay.com/gateway.do?...`（支付宝 H5，App 能接管）
        ///   · `epay`   → 聚合短链（出微信码的收银台）
        /// 空串 = 老服务端还没下发，按老的「跳浏览器看收银台」走。
        var channel: String = ""
        var id: String { kind.rawValue + "-" + orderID }

        /// 归一化通道名：去空白、转小写。`channel` / `pay_channel` 两种下发都兼容
        /// （解析时已经合过一遍，这里再兜一次大小写/别名）。
        var payChannel: String {
            let c = channel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch c {
            case "alipay", "ali", "ali_pay", "alipay_h5": return "alipay"
            case "epay", "wxpay", "wechat", "wx": return "epay"
            default: return c
            }
        }

        /// 支付宝直跳：**不出二维码、不进 WebView**，直接交给系统（支付宝 App 接管）。
        var isAlipayDirect: Bool { payChannel == "alipay" }

        /// 直跳要用的链接：支付宝通道优先 `pay_url`（网关地址），
        /// 因为 `qrContent` 会优先取聚合短链 —— 那个链接对支付宝是错的目标。
        var directOpenURL: String {
            if isAlipayDirect { return payURL.isEmpty ? payLink : payURL }
            return qrContent
        }

        /// 二维码真正编码的内容：有聚合短链就用它，否则回落收银台地址。
        var qrContent: String { payLink.isEmpty ? payURL : payLink }
        var hasAggregateLink: Bool { !payLink.isEmpty }
    }

    /// 把外部支付链接交给系统打开（支付宝 App 会接管 `openapi.alipay.com` 的 H5）。
    /// 绝不走 `WKWebView`：支付宝页面检测到非浏览器会直接拒渲染。
    /// 系统拒绝打开（没装 App 且没有浏览器接管）时把链接复制到剪贴板，让用户手动粘贴。
    /// - Parameters:
    ///   - onOpened: 系统真的把链接接走之后回调（主线程），调用方在这里再记「为付款离开」。
    ///   - onFail: 打不开时回调一句人话（链接已复制到剪贴板）。
    @MainActor
    static func openDirectPayLink(_ link: String,
                                  onOpened: @escaping () -> Void,
                                  onFail: @escaping (String) -> Void) {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("http"), let u = URL(string: trimmed) else {
            if !trimmed.isEmpty { UIPasteboard.general.string = trimmed }
            onFail("支付链接无效，已复制到剪贴板")
            return
        }
        UIApplication.shared.open(u, options: [:]) { ok in
            DispatchQueue.main.async {
                if ok {
                    onOpened()
                } else {
                    UIPasteboard.general.string = trimmed
                    onFail("未找到可打开的应用，链接已复制到剪贴板")
                }
            }
        }
    }

    /// 支付宝通道：**直接唤起支付宝 App** 打开 H5 收银台（不经过 Safari）。正常流程走这里。
    ///
    /// 2026-12-14 19:51 用户新口径：「支付在 APP 里面完成，就不跳转到浏览器了」。
    /// 做法：把 https 收银台包成支付宝内置浏览器（H5 容器）的官方入口
    /// `alipays://platformapi/startapp?appId=20000067&url=<RFC3986 编码后的 url>&fromAppUrlScheme=aevis`。
    /// `fromAppUrlScheme` 是支付宝文档里的官方参数，值必须是 App 已注册的 URL scheme；
    /// 我们 Info.plist 里是 `aevis`（大小写固定）。付完支付宝会按它把 App 拉回前台，
    /// 到账仍靠服务端 notify + 收银台本页 `/state` 轮询确认。
    ///
    /// 注意：`appId=20000000` 不是 APP 支付入口（会打开已停服的「天猫同城购」服务窗），
    /// 正常不再走 `openAlipayNativeOrder`，那个方法只作 pay_url 缺失时的兜底保留。
    ///
    /// 为什么不用 `canOpenURL` 预判：iOS 9 起它要 `LSApplicationQueriesSchemes` 白名单，
    /// 没写就恒返回 false。这里直接 `open`，用系统回调的 `ok` 判断有没有 App 接住：
    /// 没装支付宝 / 被拦 → 回调 false → 调用方退回 App 内二维码面板。
    /// - Parameters:
    ///   - onOpened: 支付宝 App 接住之后回调（主线程）。
    ///   - onFail: 唤起失败回调（主线程，参数是一句人话）。
    @MainActor
    static func openAlipayApp(_ link: String,
                              onOpened: @escaping () -> Void,
                              onFail: @escaping (String) -> Void) {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("http") else {
            onFail("支付宝支付链接无效")
            return
        }
        // URL 作为 query 参数值要塞进 url= 里：只保留 RFC3986 unreserved 字符，
        // `?` `&` `=` `:` `/` 全部百分号编码（用 .urlQueryAllowed 会漏掉 & 和 =，参数会被截断）。
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let enc = trimmed.addingPercentEncoding(withAllowedCharacters: allowed),
              let u = URL(string: "alipays://platformapi/startapp?appId=20000067&url=\(enc)&fromAppUrlScheme=aevis") else {
            onFail("支付宝支付链接无效")
            return
        }
        UIApplication.shared.open(u, options: [:]) { ok in
            DispatchQueue.main.async {
                if ok { onOpened() } else { onFail("没能唤起支付宝，已改用 App 内扫码") }
            }
        }
    }

    /// 支付宝 **APP 支付**（alipay.trade.app.pay）原生唤起：服务端 native 模式返回的
    /// `order_str` 是一整串已签名订单参数，内含 `&` `=` 等字符。
    ///
    /// ⚠️ **仅作兜底保留（pay_url 缺失时才走到）**：
    ///   `alipays://platformapi/startapp?appId=20000000&appSeq=<毫秒时间戳>&orderStr=<RFC3986 编码>`
    /// 这条不是支付宝官方 APP 支付入口：`appId=20000000` 会打开已停服的「天猫同城购」服务窗
    /// （用户看到「很抱歉，您访问的应用天猫同城购已停止服务」）。正常流程走 `openAlipayApp`
    /// 的 `appId=20000067&fromAppUrlScheme=aevis` H5 容器。
    /// order_str 作为 query 值必须整体编码：只留 alphanumerics + `-._~`（RFC3986 unreserved），
    /// 用 `.urlQueryAllowed` 会漏掉 `&` `=`，参数会被截断（与 openAlipayApp 同一套编码口径）。
    ///
    /// 付完到账仍走服务端异步 notify，客户端靠收银台已有的
    /// `/v1/shop/paylink/<oid>/state` 轮询 + 回前台补查确认（不依赖 return_url 回跳）。
    ///
    /// 不用 `canOpenURL` 预判（没 LSApplicationQueriesSchemes 白名单恒 false）；直接 `open`，
    /// `alipays://` 没接住再试 `alipay://` 备选，全失败才回调 onFail 让 H5 退二维码。
    @MainActor
    static func openAlipayNativeOrder(_ orderStr: String,
                                      onOpened: @escaping () -> Void,
                                      onFail: @escaping (String) -> Void) {
        let trimmed = orderStr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            onFail("支付宝订单串为空")
            return
        }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let enc = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else {
            onFail("支付宝订单串编码失败")
            return
        }
        let seq = String(Int64(Date().timeIntervalSince1970 * 1000))
        let query = "appId=20000000&appSeq=\(seq)&orderStr=\(enc)"
        guard let u = URL(string: "alipays://platformapi/startapp?\(query)") else {
            onFail("支付宝订单串无效")
            return
        }
        UIApplication.shared.open(u, options: [:]) { ok in
            DispatchQueue.main.async {
                if ok {
                    onOpened()
                } else {
                    // 备选 scheme：部分版本支付宝也注册了 alipay://
                    if let alt = URL(string: "alipay://platformapi/startapp?\(query)") {
                        UIApplication.shared.open(alt, options: [:]) { ok2 in
                            DispatchQueue.main.async {
                                if ok2 { onOpened() }
                                else { onFail("没能唤起支付宝，已改用 App 内二维码") }
                            }
                        }
                    } else {
                        onFail("没能唤起支付宝，已改用 App 内二维码")
                    }
                }
            }
        }
    }

    /// 查单结果：paid 表示已到账；amount 是到账墨点数或天数；unit 是展示单位。
    struct PayVerifyResult {
        let paid: Bool
        let amount: Int
        let unit: String
    }

    /// 墨点充值下单。payType 只接受 alipay / wxpay（服务端其它值回落 wxpay）。
    static func pointsRecharge(package code: String, payType: String, token: String) async throws -> PayOrder {
        let json = try await request(
            "/v1/points/recharge", method: "POST",
            body: ["package": code, "payType": payType, "platform": "ios"],
            token: token
        )
        let d = (json["data"] as? [String: Any]) ?? json
        guard let no = d["orderNo"] as? String, !no.isEmpty else {
            throw APIError.decode("下单没有返回订单号")
        }
        return PayOrder(
            orderID: no,
            payURL: (d["payUrl"] as? String) ?? (d["pay_url"] as? String) ?? "",
            kind: .points,
            payLink: (d["pay_link"] as? String) ?? (d["payLink"] as? String) ?? "",
            channel: (d["channel"] as? String) ?? (d["pay_channel"] as? String) ?? ""
        )
    }

    /// 墨点查单：state == "paid" 即到账，points 为到账墨点数。
    static func pointsOrderStatus(orderNo: String, token: String) async throws -> (paid: Bool, points: Int) {
        let enc = orderNo.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? orderNo
        let scope = "points:\(orderNo)"
        do {
            let json = try await request("/v1/points/recharge/\(enc)", token: token)
            let d = (json["data"] as? [String: Any]) ?? json
            let result = ((d["state"] as? String) == "paid",
                          (d["points"] as? NSNumber)?.intValue ?? 0)
            // 2.8：最后一次查单结果落盘。支付完成瞬间网络抖一下也不能把已付订单显示成未付。
            HardCache.saveJSON(.payOrder, ["paid": result.0, "points": result.1], scope: scope)
            return result
        } catch {
            if let cached = HardCache.cachedJSON(.payOrder, scope: scope) {
                return ((cached["paid"] as? Bool) ?? false,
                        (cached["points"] as? NSNumber)?.intValue ?? 0)
            }
            throw error
        }
    }

    /// 会员下单。productID 为字符串主键（p30/p90/p365），pay_type 只接受 alipay / wxpay。
    static func memberOrder(productID: String, payType: String, token: String) async throws -> PayOrder {
        let json = try await request(
            "/v1/shop/order", method: "POST",
            body: ["product_id": productID, "pay_type": payType],
            token: token
        )
        let d = (json["data"] as? [String: Any]) ?? json
        guard let oid = d["order_id"] as? String, !oid.isEmpty else {
            throw APIError.decode("下单没有返回订单号")
        }
        return PayOrder(
            orderID: oid,
            payURL: (d["pay_url"] as? String) ?? (d["payUrl"] as? String) ?? "",
            kind: .member,
            payLink: (d["pay_link"] as? String) ?? (d["payLink"] as? String) ?? "",
            uses: (d["uses"] as? NSNumber)?.intValue ?? 0,
            channel: (d["channel"] as? String) ?? (d["pay_channel"] as? String) ?? ""
        )
    }

    /// 按次余额：`GET /v1/shop/ds-uses`
    /// - `balance` → `total / left / used`：DeepSeek 按次主池（`data.balance.uses_*`）
    /// - `claudeLeft`：Claude 独立按次池（`data.balance_claude.uses_left`），缺字段按 0
    /// - `pools`：`data.rule.pools`，模型 id → 池名（如 claude-sonnet-4-5 → claude、gemini-* → gemini / image）
    /// - `models`：`data.rule.models`，能用按次次数的模型全集；不在里面的按次模型没有次数包
    /// - `poolLeft`：池名 → 该池剩余次数（`data.balances.<池>.uses_left`）；
    ///   `balances` 缺失（老服务端）时用 `balance`→ds、`balance_claude`→claude 兜底拼出
    /// 老服务端没有 `balance_claude` / `rule` 字段时退回安全默认（0 / [:] / []），不报错。
    struct UsesBalance {
        let total: Int
        let left: Int
        let used: Int
        let claudeLeft: Int
        let pools: [String: String]
        let models: [String]
        let poolLeft: [String: Int]

        init(total: Int, left: Int, used: Int,
             claudeLeft: Int = 0,
             pools: [String: String] = [:],
             models: [String] = [],
             poolLeft: [String: Int] = [:]) {
            self.total = total
            self.left = left
            self.used = used
            self.claudeLeft = claudeLeft
            self.pools = pools
            self.models = models
            self.poolLeft = poolLeft
        }
    }
    static func dsUses(token: String) async throws -> UsesBalance {
        let json = try await cacheAndFetch(
            .usesBalance, path: "/v1/shop/ds-uses", scope: cacheScope, ttl: 0, token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        let b = (d["balance"] as? [String: Any]) ?? [:]
        let cb = (d["balance_claude"] as? [String: Any]) ?? [:]
        let rule = (d["rule"] as? [String: Any]) ?? [:]
        let rawPools = (rule["pools"] as? [String: Any]) ?? [:]
        let pools = rawPools.compactMapValues { $0 as? String }
        let models = ((rule["models"] as? [Any]) ?? []).compactMap { $0 as? String }
        let dsLeft = (b["uses_left"] as? NSNumber)?.intValue ?? 0
        let claudeLeft = (cb["uses_left"] as? NSNumber)?.intValue ?? 0
        // data.balances：池名 → { uses_left, ... }；老服务端没有该字段时用 balance / balance_claude 兜底
        var poolLeft: [String: Int] = [:]
        if let rawBalances = d["balances"] as? [String: Any] {
            for (name, value) in rawBalances {
                guard let obj = value as? [String: Any] else { continue }
                if let n = obj["uses_left"] as? NSNumber { poolLeft[name] = n.intValue }
            }
        }
        if poolLeft.isEmpty {
            poolLeft["ds"] = dsLeft
            poolLeft["claude"] = claudeLeft
        }
        return UsesBalance(
            total: (b["uses_total"] as? NSNumber)?.intValue ?? 0,
            left: dsLeft,
            used: (b["uses_used"] as? NSNumber)?.intValue ?? 0,
            claudeLeft: claudeLeft,
            pools: pools,
            models: models,
            poolLeft: poolLeft
        )
    }

    /// 按次订单查单（复用 /v1/shop/orders/<id>）：state=paid 且 uses>0 即到账。
    static func usesOrderStatus(orderID: String, token: String) async throws -> (paid: Bool, uses: Int) {
        let enc = orderID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? orderID
        let json = try await request("/v1/shop/orders/\(enc)", token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        return ((d["state"] as? String) == "paid",
                (d["uses"] as? NSNumber)?.intValue ?? 0)
    }

    /// 会员查单：state == "paid" 即到账，days 为到账天数。
    static func memberOrderStatus(orderID: String, token: String) async throws -> (paid: Bool, days: Int) {        let enc = orderID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? orderID
        let scope = "member:\(orderID)"
        do {
            let json = try await request("/v1/shop/orders/\(enc)", token: token)
            let d = (json["data"] as? [String: Any]) ?? json
            let result = ((d["state"] as? String) == "paid",
                          (d["days"] as? NSNumber)?.intValue ?? 0)
            HardCache.saveJSON(.payOrder, ["paid": result.0, "days": result.1], scope: scope)
            return result
        } catch {
            if let cached = HardCache.cachedJSON(.payOrder, scope: scope) {
                return ((cached["paid"] as? Bool) ?? false,
                        (cached["days"] as? NSNumber)?.intValue ?? 0)
            }
            throw error
        }
    }

    /// 聊天额度包查单：state == "paid" 即到账，points 为实际到账墨点。
    /// 走同一个 `/v1/shop/orders/<id>`，只是取 grant_points 而不是 days —— 额度包不加会员天数。
    static func quotaOrderStatus(orderID: String, token: String) async throws -> (paid: Bool, points: Int) {
        let enc = orderID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? orderID
        let json = try await request("/v1/shop/orders/\(enc)", token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        return ((d["state"] as? String) == "paid",
                (d["grant_points"] as? NSNumber)?.intValue ?? 0)
    }

    /// 免鉴权查单结果（`/v1/shop/paylink/<id>/state`，和网页「回到商家」结果页同一个接口）。
    struct PaylinkState {
        let paid: Bool
        let kind: String          // member / uses / points / quota
        let amountYuan: String    // 形如 "19.90"
        let uses: Int
        let points: Int
        let days: Int
    }

    /// 网页结果页点「回到 Aevis App」→ `aevis://pay?order=…`，App 用这个接口自己确认到账。
    /// 这条**不带 token**：订单号本身就是凭证，和短链同口径（没登录也能验）。
    static func paylinkState(orderID: String) async throws -> PaylinkState {
        let enc = orderID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? orderID
        let json = try await request("/v1/shop/paylink/\(enc)/state")
        let d = (json["data"] as? [String: Any]) ?? json
        return PaylinkState(
            paid: (d["state"] as? String) == "paid",
            kind: (d["kind"] as? String) ?? "member",
            amountYuan: (d["amount"] as? String) ?? "",
            uses: (d["uses"] as? NSNumber)?.intValue ?? 0,
            points: (d["points"] as? NSNumber)?.intValue ?? 0,
            days: (d["days"] as? NSNumber)?.intValue ?? 0
        )
    }

    /// 收银台出码结果：`GET /v1/shop/paylink/<单号>/pay?type=wxpay|alipay`（免登录）。
    /// `qrcode` 就是**可以直接画成二维码**的内容（微信 sjt 时是 liteapp 短链）；
    /// `scheme` 少数通道给 `weixin://…`，只在没有 qrcode 时才用。
    struct PaylinkCode {
        let ok: Bool
        let msg: String
        let qrcode: String
        let scheme: String
        let amount: String       // 形如 "19.90"：服务端金额，客户端不自己算
        let channel: String      // 服务端真实出码通道
        let via: String          // sjt / epay / payadmin / wx_skd
        /// 2026-12-30：服务端直出的小程序码图（`data:image/jpeg;base64,…` 或 http 图地址）。
        /// 用 var 带默认值（不是 let）：这样自动合成的 memberwise init 才能接收显式传参。
        var qrImage: String = ""
        var codeType: String = ""
        var qrPayload: String = ""

        /// 按图片显示（微信收款单小程序码 / 静态码图），而不是把内容拿去画二维码。
        var isImageQr: Bool {
            if !qrImage.isEmpty { return true }
            if codeType.contains("图片") || codeType.lowercased() == "image" { return true }
            if qrPayload.lowercased().hasPrefix("data:image/") { return true }
            return via.lowercased() == "sjt" && qrcode.lowercased().hasPrefix("http")
        }
        var displayQr: String {
            if isImageQr { return qrImage.isEmpty ? qrcode : qrImage }
            return qrPayload.isEmpty ? qrcode : qrPayload
        }
    }

    /// 2026-12-14 19:51 用户新口径：微信「App 内出码、截图扫码」。
    /// 和网页收银台走**同一个**出码接口（订单号即凭证，不需要 token）。
    /// 2026-12-30：带 `img=1` —— 云端才会下发真正的微信收款单小程序码（data URI 图片）；
    /// 不带时云端会降级成聚合短链二维码（App 里只能看到一个跳转链接码，付不了）。
    static func paylinkPay(orderID: String, type: String) async throws -> PaylinkCode {
        let enc = orderID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? orderID
        let t = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "alipay"
            ? "alipay" : "wxpay"
        let json = try await request("/v1/shop/paylink/\(enc)/pay?type=\(t)&img=1")
        let d = (json["data"] as? [String: Any]) ?? json
        return PaylinkCode(
            ok: (d["ok"] as? Bool) ?? false,
            msg: (d["msg"] as? String) ?? "",
            qrcode: (d["qrcode"] as? String) ?? "",
            scheme: (d["scheme"] as? String) ?? "",
            amount: (d["amount"] as? String) ?? "",
            channel: (d["channel"] as? String) ?? "",
            via: (d["via"] as? String) ?? "",
            qrImage: ((d["qr_image"] as? String)?.isEmpty == false ? d["qr_image"] as? String : nil)
                ?? (d["qr_url"] as? String) ?? "",
            codeType: (d["code_type"] as? String) ?? "",
            qrPayload: (d["qr_payload"] as? String) ?? ""
        )
    }

    /// 支付宝下单：`POST /v1/shop/alipay/create`（H5 收银台同款接口，返回 data 里的 ok/msg/pay_url/...）。
    struct AlipayCreate {
        let ok: Bool
        let msg: String
        let payUrl: String
        let orderStr: String
        let fallback: String
        let mobileUrl: String
    }

    static func alipayCreate(orderID: String, token: String) async throws -> AlipayCreate {
        let json = try await request(
            "/v1/shop/alipay/create", method: "POST",
            body: ["order_id": orderID, "pc": false], token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        return AlipayCreate(
            ok: (d["ok"] as? Bool) ?? false,
            msg: (d["msg"] as? String) ?? "",
            payUrl: (d["pay_url"] as? String) ?? "",
            orderStr: (d["order_str"] as? String) ?? "",
            fallback: (d["fallback"] as? String) ?? "",
            mobileUrl: (d["mobile_url"] as? String) ?? "")
    }

    /// 会员剩余天数（从 /v1/me 容错解析 membership.days_left；读不到返回 nil，界面显示占位）。
    static func membershipDays(token: String) async throws -> Int? {
        let json = try await cacheAndFetch(
            .memberState, path: "/v1/me", scope: cacheScope, ttl: 0, token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        guard let m = d["membership"] as? [String: Any] else { return nil }
        return (m["days_left"] as? NSNumber)?.intValue
    }

    // MARK: - 设备标识（验证码限流按「设备 + 邮箱」）

    /// 稳定的设备 ID：首次用 IDFV 生成后落 UserDefaults，之后每次都读同一个值。
    /// 同一台设备多次调用（含重启 App）返回同一个 id，服务端的 60 秒冷却/每日次数
    /// 才能按设备维度生效；卸载重装才会换（IDFV 本身的语义），可接受。
    static var deviceID: String {
        let key = "aevisDeviceID"
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty {
            return saved
        }
        let fresh = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }

    /// 发邮箱验证码（登录 / 找回 / 绑定共用）。带上 device_id 供服务端按设备+邮箱限流。
    /// 服务端发码只是把 6 位码写到 target=邮箱 的记录上，`email/bind` 验的也是同一条记录；
    /// purpose 保留参数以兼容旧调用，绑定页用默认值即可。
    static func sendEmailCode(email: String, purpose: String = "login") async throws {
        _ = try await request(
            "/v1/auth/email/code", method: "POST",
            body: ["email": email, "purpose": purpose, "device_id": deviceID]
        )
    }

    /// 给「当前登录账号自己的邮箱」发验证码（换绑时验原邮箱用）。
    /// 客户端只有打码后的 `a***@x.com`，拼不回真实地址；服务端按 uid 取真实邮箱发信。
    static func sendEmailCodeToSelf(token: String) async throws {
        _ = try await request(
            "/v1/auth/email/code", method: "POST",
            body: ["self": true], token: token
        )
    }

    /// 绑定 / 换绑邮箱：`POST /v1/auth/email/bind`。
    /// 首次绑定只需新邮箱验证码；换绑还要原邮箱验证码 `oldCode`（服务端按当前账号判断）。
    /// 成功返回服务端回显的真实邮箱（可能为空，空不影响调用方用提交的邮箱继续登录）。
    @discardableResult
    static func emailBind(token: String, email: String, code: String,
                          oldCode: String = "") async throws -> String {
        var body: [String: Any] = ["email": email, "code": code]
        if !oldCode.isEmpty { body["old_code"] = oldCode }
        let json = try await request(
            "/v1/auth/email/bind", method: "POST", body: body, token: token)
        let data = (json["data"] as? [String: Any]) ?? [:]
        return (json["email"] as? String) ?? (data["email"] as? String) ?? email
    }

    /// 验证码登录。
    static func loginByCode(email: String, code: String) async throws -> LoginResult {
        let json = try await request(
            "/v1/auth/login/email-code", method: "POST",
            body: ["email": email, "code": code]
        )
        guard let token = json["token"] as? String, !token.isEmpty else {
            throw APIError.decode((json["msg"] as? String) ?? "没有 token")
        }
        return LoginResult(token: token, uid: json["uid"] as? String ?? "")
    }

    /// 注册。`promoCode` 选填：随注册请求一起提交（服务端字段 `promo_code`），
    /// 注册成功即绑定并发奖；非法/重复只回 `promoApplied=false` + `promoMessage`，绝不影响注册。
    // MARK: - 手机号登录 / 注册（2026-12-25）
    /// 仅支持中国大陆手机号（+86，11 位，1 开头）。
    static func isMainlandPhone(_ phone: String) -> Bool {
        let t = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.range(of: "^1[3-9]\\d{9}$", options: .regularExpression) != nil
    }

    static func requireMainlandPhone(_ phone: String) throws {
        if !isMainlandPhone(phone) {
            throw APIError.decode("目前仅支持中国大陆手机号（+86）")
        }
    }

    static func sendPhoneCode(phone: String, scene: String = "register") async throws {
        try requireMainlandPhone(phone)
        _ = try await request(
            "/v1/auth/sms/send", method: "POST",
            body: ["phone": phone, "scene": scene, "device_id": deviceID]
        )
    }

    static func loginByPhone(phone: String, password: String) async throws -> LoginResult {
        try requireMainlandPhone(phone)
        let json = try await request(
            "/v1/auth/login/phone", method: "POST",
            body: ["phone": phone, "password": password, "device_id": deviceID]
        )
        guard let token = json["token"] as? String, !token.isEmpty else {
            throw APIError.decode((json["msg"] as? String) ?? "没有 token")
        }
        return LoginResult(token: token, uid: json["uid"] as? String ?? "")
    }

    /// 2027-01-01：短信验证码登录（自己的服务器 /v1/auth/sms/login）。
    static func loginBySmsCode(phone: String, code: String) async throws -> LoginResult {
        try requireMainlandPhone(phone)
        let json = try await request(
            "/v1/auth/sms/login", method: "POST",
            body: ["phone": phone, "code": code, "device_id": deviceID]
        )
        guard let token = json["token"] as? String, !token.isEmpty else {
            throw APIError.decode((json["msg"] as? String) ?? "没有 token")
        }
        return LoginResult(token: token, uid: json["uid"] as? String ?? "")
    }

    /// 登录态绑定 / 更换手机号（验证码由服务端校验）。
    static func bindPhone(phone: String, code: String, token: String) async throws {
        _ = try await request(
            "/v1/auth/phone/bind", method: "POST",
            body: ["phone": phone, "code": code], token: token
        )
    }

    /// 已登录态绑定 QQ（原生 SDK）：access_token + openid + 当前会话 token。
    static func qqBindSession(accessToken: String, openId: String, token: String) async throws -> (nickname: String, avatar: String) {
        let json = try await request(
            "/v1/auth/qq/bind-session", method: "POST",
            body: ["access_token": accessToken, "openid": openId], token: token
        )
        let qq = (json["qq"] as? [String: Any]) ?? [:]
        return ((qq["nickname"] as? String) ?? "", (qq["avatar"] as? String) ?? "")
    }

    /// QQ 原生 SDK 登录：access_token + openid → 服务端原生分支。
    static func qqNativeExchange(accessToken: String, openId: String) async throws -> LoginResult {
        let json = try await request(
            "/v1/auth/qq/exchange", method: "POST",
            body: ["access_token": accessToken, "openid": openId, "device_id": deviceID]
        )
        guard let token = json["token"] as? String, !token.isEmpty else {
            throw APIError.decode((json["msg"] as? String) ?? "需要绑定账号")
        }
        return LoginResult(token: token, uid: json["uid"] as? String ?? "")
    }

    static func resetPasswordByPhone(phone: String, code: String, newPassword: String) async throws -> LoginResult {
        try requireMainlandPhone(phone)
        let json = try await request(
            "/v1/auth/password/reset", method: "POST",
            body: ["phone": phone, "code": code, "new_password": newPassword]
        )
        guard let token = json["token"] as? String, !token.isEmpty else {
            throw APIError.decode((json["msg"] as? String) ?? "没有 token")
        }
        return LoginResult(token: token, uid: json["uid"] as? String ?? "")
    }

    static func registerByPhone(phone: String, password: String, code: String,
                                promoCode: String = "") async throws -> LoginResult {
        try requireMainlandPhone(phone)
        var payload: [String: Any] = ["phone": phone, "password": password, "code": code]
        let promo = promoCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !promo.isEmpty { payload["promo_code"] = promo }
        let json = try await request(
            "/v1/auth/register", method: "POST", body: payload
        )
        guard let token = json["token"] as? String, !token.isEmpty else {
            throw APIError.decode((json["msg"] as? String) ?? "没有 token")
        }
        return LoginResult(token: token, uid: json["uid"] as? String ?? "")
    }

    static func register(email: String, password: String, code: String,
                         promoCode: String = "") async throws -> LoginResult {
        var payload: [String: Any] = ["email": email, "password": password, "code": code]
        let promo = promoCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !promo.isEmpty { payload["promo_code"] = promo }
        let json = try await request(
            "/v1/auth/register", method: "POST", body: payload
        )
        guard let token = json["token"] as? String, !token.isEmpty else {
            throw APIError.decode((json["msg"] as? String) ?? "没有 token")
        }
        // request() 已把 data 里的键补到顶层；promoApplied 缺席 = 旧版后端没这功能（nil）。
        let applied: Bool? = (json["promoApplied"] as? Bool)
        return LoginResult(
            token: token,
            uid: json["uid"] as? String ?? "",
            promoApplied: applied,
            promoMessage: (json["promoMessage"] as? String) ?? "",
            promoPoints: (json["promoPoints"] as? NSNumber)?.intValue ?? 0,
            newcomerGift: (json["newcomerGift"] as? NSNumber)?.intValue ?? 0
        )
    }

    // MARK: - 忘记密码 / 修改密码（2026-12-09）

    /// 重置密码成功后的返回。**成功即已登录**：服务端直接下发 token，调用方要 `applyLogin`。
    struct ResetResult { let token: String; let email: String }

    /// 忘记密码：邮箱 + 6 位验证码 + 新密码 → 成功直接给 token（重置完就是登录态）。
    ///
    /// 这个接口的信封和别的不一样，必须单独解：
    ///   成功 `{code:200, data:{ok:true, token:"…", email:"…"}}`
    ///   失败 `{code:200, data:{ok:false, code:4106, msg:"…"}}`  ← **HTTP 200，顶层 code 也是 200**
    /// `attemptRequest` 只看顶层 code，所以这里要自己读 `data.ok` / `data.code` 再抛 `APIError.http`，
    /// 否则「邮箱没注册」会被当成成功。
    static func resetPassword(
        email: String, code: String, newPassword: String
    ) async throws -> ResetResult {
        let json = try await request(
            "/v1/auth/password/reset", method: "POST",
            body: ["email": email, "code": code, "new_password": newPassword]
        )
        // request() 会把 data 的键平铺到顶层，但**不覆盖**已存在的键（顶层 code=200 会赢），
        // 所以业务码/ok 必须从 data 里取；data 缺失时才退回顶层。
        let data = (json["data"] as? [String: Any]) ?? json
        let ok = (data["ok"] as? Bool) ?? (json["ok"] as? Bool) ?? false
        if !ok {
            let biz = (data["code"] as? NSNumber)?.intValue ?? 4000
            throw APIError.http(biz, (data["msg"] as? String) ?? "")
        }
        guard let token = (data["token"] as? String) ?? (json["token"] as? String),
              !token.isEmpty else {
            throw APIError.decode("没有 token")
        }
        let mail = (data["email"] as? String) ?? (json["email"] as? String) ?? email
        return ResetResult(token: token, email: mail)
    }

    /// 修改密码（需登录）。成功 `{code:200, data:{ok:true}}`；失败 4107 原密码不对 / 4104 太短。
    /// 与 reset 同款信封：业务码在 data 里，HTTP 200。
    static func changePassword(
        token: String, oldPassword: String, newPassword: String
    ) async throws {
        let json = try await request(
            "/v1/auth/password/change", method: "POST",
            body: ["old_password": oldPassword, "new_password": newPassword],
            token: token
        )
        let data = (json["data"] as? [String: Any]) ?? json
        // 没下发 ok 字段时按成功处理（顶层 code 非 200 的已被 request 抛掉）
        let ok = (data["ok"] as? Bool) ?? (json["ok"] as? Bool) ?? true
        if !ok {
            let biz = (data["code"] as? NSNumber)?.intValue ?? 4000
            throw APIError.http(biz, (data["msg"] as? String) ?? "")
        }
    }

    struct ModelInfo { let id: String; let name: String }

    static func models(token: String) async throws -> [ModelInfo] {
        let json = try await request("/v1/llm/models", token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        let arr = (d["models"] as? [[String: Any]]) ?? (d["rows"] as? [[String: Any]]) ?? []
        return arr.compactMap {
            guard let id = ($0["id"] as? String) ?? ($0["name"] as? String) else { return nil }
            return ModelInfo(id: id, name: ($0["name"] as? String) ?? id)
        }
    }

    // MARK: - 模型列表（2026-11-24 每角色独立选模型）

    /// 一个可对话模型（字段对齐 `GET /v1/llm/models` 的 data.models[]）。
    /// 该接口是**公开**的（无需登录也能拿），所以 `llmModels()` 不传 token。
    struct LLMModel: Identifiable, Equatable {
        let id: String          // 模型 id（deepseek-flash 等），发送时用
        let label: String       // 展示名（DeepSeek V4.1 Flash）
        let note: String        // 说明（可为空）
        let billing: String     // per_token / per_call
        let isDefault: Bool     // 服务端默认模型
        /// 预计每条消息扣多少墨点（服务端 `estPointsPerMsg`，2026-11-25 上线）。
        ///
        /// 公式与首页 `avg_msg_cost` 完全一致（4000 输入 + 500 输出），所以
        /// 「这里显示的单价 × 剩余条数」和首页「还能聊几条」能对上，不会自相矛盾。
        /// **0 = 老服务端没下发这个字段**，此时不显示价格（不显示「0 墨点」）。
        let estPointsPerMsg: Double

        /// 单条价格高于这个值就标警示色。
        /// 依据：同组价差能到 72 倍（deepseek-web 0.1 / kimi-k2.6 7.27），
        /// 用户点选前必须能一眼看出「这个贵」。阈值只在这里定义，别在页面里再写一次。
        static let priceyThreshold: Double = 3.0

        /// 计费方式的中文短标（给选择列表用）。
        var billingText: String {
            switch billing {
            case "per_token": return "按 token"
            case "per_call":  return "按次"
            default:          return billing.isEmpty ? "" : billing
            }
        }

        /// 列表里展示的「计费方式 · 单价」。
        /// 有价：`按次 · 7.3 墨点/条` / `按 token · 约 0.9 墨点/条`；无价：只显示计费方式。
        var priceText: String {
            guard estPointsPerMsg > 0 else { return billingText }
            let n = Self.formatPoints(estPointsPerMsg)
            // 按 token 是估算，加「约」；按次是固定扣，不加
            let prefix = billing == "per_token" ? "约 " : ""
            return "\(billingText) · \(prefix)\(n) 墨点/条"
        }

        /// 是否属于「贵」的那一档（用于警示配色）。
        var isPricey: Bool { estPointsPerMsg > Self.priceyThreshold }

        /// 墨点单价格式：<10 保留 1 位（7.3 / 0.9），≥10 取整（24 / 50）。
        /// 价差跨两个数量级，统一 `%.1f` 会让 50.6 和 0.9 一样长，反而不好扫。
        static func formatPoints(_ v: Double) -> String {
            if v >= 10 { return String(format: "%.0f", v) }
            if v >= 1 { return String(format: "%.1f", v) }
            return String(format: "%.2f", v).replacingOccurrences(of: "0$", with: "", options: .regularExpression)
        }

        /// 右上角按钮用的短名：label 取不到就退回 id。
        var shortLabel: String {
            // 尽量短：优先括号前的部分，仍过长就截断
            let base = label.isEmpty ? id : label
            return base.count > 12 ? String(base.prefix(12)) + "…" : base
        }
    }

    /// 一个可用的 AI 生图模型（字段对齐 `GET /v1/llm/models` 的 `data.images[]`）。
    ///
    /// 服务端把生图模型**只**放在 `data.images`，不在 `data.models` 里：
    /// 文本模型走 `/v1/llm/chat`，生图模型走 `/v1/llm/image`，两条链路不能混。
    struct LLMImageModel: Identifiable, Equatable {
        let id: String          // 模型 id（gemini-3.1-flash-lite-image），发 /v1/llm/image 时用
        let label: String       // 展示名
        let billingText: String // 服务端人话计费说明（如「按次 1.6 墨点/次」），可为空
        let priceCall: Double   // 每次生成扣多少墨点（priceCall / perCallPoints），0 = 老服务端没给

        /// 行里展示的计费文案：服务端 billingText 优先，没有就按 priceCall 拼。
        var priceText: String {
            let t = billingText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
            guard priceCall > 0 else { return "按次计费" }
            return "按次 \(LLMModel.formatPoints(priceCall)) 墨点/次"
        }
    }

    /// 解析 `/v1/llm/models` 的 `data.images`：缺失 / 非数组 / 空数组一律返回 []，
    /// 绝不因为老服务端没有 `images` 字段而抛错。
    static func parseImageModels(_ container: [String: Any]) -> [LLMImageModel] {
        guard let arr = container["images"] as? [[String: Any]], !arr.isEmpty else { return [] }
        return arr.compactMap { r in
            guard let id = (r["id"] as? String) ?? (r["name"] as? String), !id.isEmpty else { return nil }
            let label = (r["label"] as? String) ?? (r["name"] as? String) ?? id
            let bt = (r["billingText"] as? String) ?? ""
            let price = (r["priceCall"] as? NSNumber)?.doubleValue
                ?? (r["perCallPoints"] as? NSNumber)?.doubleValue
                ?? (r["estPointsPerMsg"] as? NSNumber)?.doubleValue
                ?? 0
            return LLMImageModel(id: id, label: label, billingText: bt, priceCall: price)
        }
    }

    /// 模型列表 + 服务端默认模型 id + 生图模型（`images`，老服务端没有 → 空数组）。
    struct LLMModelList {
        let defaultID: String
        let models: [LLMModel]
        let images: [LLMImageModel]

        /// 显式 init：`images` 给默认值，老的 `LLMModelList(defaultID:models:)` 调用点不用改。
        init(defaultID: String, models: [LLMModel], images: [LLMImageModel] = []) {
            self.defaultID = defaultID
            self.models = models
            self.images = images
        }
    }

    /// 是否生图模型：id 里带 `-image`（如 `gemini-3.1-flash-lite-image`）。
    /// 聊天页发送时据此分流：生图模型走 `/v1/llm/image`，不走 `/v1/llm/chat`。
    static func isImageModel(_ id: String) -> Bool {
        id.lowercased().contains("-image")
    }

    /// POST /v1/llm/image —— AI 生图（Bearer 用户 token，与 `/v1/llm/chat` 同一套鉴权）。
    ///
    /// body：`{"prompt": "...", "model": "gemini-3.1-flash-lite-image"}`；
    /// 成功返回 `data.url`（相对路径 `/v1/media/<sha1>.jpg`，调用方用 `mediaURL(_:)` 拼绝对地址）；
    /// 失败（401/402/400(4001/4004/4033)/502）由 `request` 统一抛带服务端 msg 的 `APIError`。
    static func generateImage(prompt: String, model: String) async throws -> String {
        guard let token = Session.shared.token, !token.isEmpty else {
            throw APIError.http(401, "登录已过期，请重新登录")
        }
        let json = try await request(
            "/v1/llm/image", method: "POST",
            body: ["prompt": prompt, "model": model],
            token: token
        )
        let d = (json["data"] as? [String: Any]) ?? json
        guard let url = d["url"] as? String, !url.isEmpty else {
            let msg = (d["msg"] as? String) ?? (json["msg"] as? String) ?? ""
            throw APIError.http(4004, msg.isEmpty ? "生图失败，请稍后再试" : msg)
        }
        return url
    }

    /// GET /v1/llm/models —— 公开接口（无需登录）。返回默认 id + 模型数组。
    static func llmModels() async throws -> LLMModelList {
        // 走 request（已内置线路回落）；该接口公开，不传 token 也能拿
        let json = try await request("/v1/llm/models")
        let d = (json["data"] as? [String: Any]) ?? json
        // 2026-12-01「模型全部接口驱动」：**不再有本地兜底模型 id**。
        // 原来这里 `?? "deepseek-flash"` 意味着「服务端忘了下发 default 就用 DeepSeek」——
        // 那是把产品决策写死在客户端。现在改成：显式 default → 标了 default 的那一行 →
        // 列表第一条 → 空串。空串时后端按自己的默认模型走（`/v1/llm/chat` 支持 model 为空）。
        let declaredDefault = (d["default"] as? String)
            ?? (json["default"] as? String)
            ?? ""
        let arr = (d["models"] as? [[String: Any]])
            ?? (d["rows"] as? [[String: Any]])
            ?? (json["models"] as? [[String: Any]])
            ?? []
        let models: [LLMModel] = arr.compactMap { r in
            guard let id = (r["id"] as? String) ?? (r["name"] as? String), !id.isEmpty else { return nil }
            return LLMModel(
                id: id,
                label: (r["label"] as? String) ?? (r["name"] as? String) ?? id,
                note: (r["note"] as? String) ?? "",
                billing: (r["billing"] as? String) ?? "",
                isDefault: boolLoose(r["default"]) || id == declaredDefault,
                // 老服务端没有这个字段 → 0 → 列表里不显示价格，不报错、不显示 0
                estPointsPerMsg: (r["estPointsPerMsg"] as? NSNumber)?.doubleValue
                    ?? (r["perCallPoints"] as? NSNumber)?.doubleValue ?? 0
            )
        }
        let defaultID: String
        if !declaredDefault.isEmpty {
            defaultID = declaredDefault
        } else if let flagged = models.first(where: { $0.isDefault }) {
            defaultID = flagged.id
        } else {
            defaultID = models.first?.id ?? ""
        }
        // AI 生图模型只在 data.images（老服务端没这个字段 → []，不抛错）
        let images = parseImageModels(d)
        return LLMModelList(defaultID: defaultID, models: models, images: images)
    }

    static func balance(token: String) async throws -> Int {
        let json = try await request("/v1/llm/balance", token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        return (d["balance"] as? Int) ?? (d["points"] as? Int) ?? 0
    }

    static func emojiList(token: String) async throws -> [[String: Any]] {
        let json = try await request("/v1/emoji/list", token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        return (d["rows"] as? [[String: Any]]) ?? (d["items"] as? [[String: Any]]) ?? []
    }

    /// 表情包广场条目（对齐 `GET /v1/emoji/list` 的 data.rows[]）。
    /// items 是图片相对/绝对 URL 数组；接口只返回 status=published，按 use_count 排序。
    struct EmojiPack: Identifiable, Codable {
        let id: String
        let name: String
        let intro: String
        let cover: String
        let useCount: Int
        let items: [String]
        var count: Int { items.count }
        /// 2026-12-11 广场重做：作者显示名（老后端没有 → 空，界面退回 `@官方`）。
        var author: String = ""
        /// 下载次数（后端新增 download_count；没有就用 use_count 兜底）。
        var downloads: Int = 0
        /// 是否动图包（后端 `animated=1` 才有，卡片右上角出「动图」角标）。
        var animated: Bool = false
        /// 上架时间，「最新」排序用。
        var createdAt: String = ""
    }

    static func emojiPacks(token: String?) async throws -> [EmojiPack] {
        let json = try await cacheAndFetch(
            .emojiPacks, path: "/v1/emoji/list", ttl: 1800, token: token)
        return parseEmojiPacks(json)
    }

    static func parseEmojiPacks(_ json: [String: Any]) -> [EmojiPack] {
        let d = (json["data"] as? [String: Any]) ?? json
        let rows = (d["rows"] as? [[String: Any]]) ?? (d["items"] as? [[String: Any]]) ?? []
        return rows.compactMap { r in
            let ident: String
            if let s = r["id"] as? String, !s.isEmpty { ident = s }
            else if let n = r["id"] as? NSNumber { ident = n.stringValue }
            else { return nil }
            let urls = (r["items"] as? [String]) ?? []
            let useCount = (r["use_count"] as? NSNumber)?.intValue ?? 0
            return EmojiPack(
                id: ident,
                name: (r["name"] as? String) ?? "未命名表情包",
                intro: (r["intro"] as? String) ?? "",
                cover: (r["cover_url"] as? String) ?? (urls.first ?? ""),
                useCount: useCount,
                items: urls,
                author: (r["author"] as? String) ?? "",
                downloads: (r["download_count"] as? NSNumber)?.intValue ?? useCount,
                animated: (r["animated"] as? NSNumber)?.intValue == 1,
                createdAt: (r["created_at"] as? String) ?? ""
            )
        }
    }

    /// 「我的分享」：`GET /v1/emoji/mine`（需要 X-Account）。
    static func emojiMine(account: String?, token: String?) async throws -> [EmojiPack] {
        let json = try await request("/v1/emoji/mine", token: token, account: account)
        return parseEmojiPacks(json)
    }

    /// 下载整组表情包（后端 `POST /v1/emoji/adopt` 把 download_count +1）。
    /// 后端还没升级时接口 404 —— 调用方吞掉错误，本地照样算「已下载」。
    @discardableResult
    static func adoptEmojiPack(id: String, account: String?, token: String?) async throws -> Int {
        let json = try await request(
            "/v1/emoji/adopt", method: "POST", body: ["id": id],
            token: token, account: account)
        let d = (json["data"] as? [String: Any]) ?? json
        return (d["downloads"] as? NSNumber)?.intValue ?? 0
    }

    /// 上传图片，返回服务端相对路径（安卓同接口、同字段）。
    ///
    /// ★ 2026-12-11 用户报「换头像提示格式不对」（安卓正常）：
    /// 后端 `POST /v1/media`（`srv_edit/aevis_media.py:83`）**只认 JSON**
    /// `{"ext":"jpg","data":"<base64>"}`，拿不到就用 `ext=""` 直接回
    /// `4002 不支持的格式：`。这里以前发的是 `multipart/form-data`，
    /// 后端 `request.get_json()` 拿到空 → ext 为空 → 就是那句「格式不对」。
    /// 现在照安卓的口径改成 JSON base64（字段名 ext / data 一个都不能差）。
    static func uploadImage(token: String, data: Data, filename: String) async throws -> String {
        guard let url = URL(string: base + "/v1/media") else { throw APIError.decode("bad url") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        // 这条请求不走 `request(...)` 那条公共头兜底，必须自己补 `X-Account`；
        // 但 `/v1/me` 的 email 是打码的（`a***@qq.com`），带上后端反而查不到人，
        // 所以和 `request(...)` 一样：含 `*` 的一律不发，让后端用 Bearer 反查。
        if let raw = Self.storedAccountEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty, !raw.contains("*") {
            req.setValue(raw, forHTTPHeaderField: "X-Account")
        }
        // ext 取文件名后缀，落不到白名单就按 jpg（后端 ALLOWED 里 jpg/jpeg/png/webp/gif）。
        let ext = (filename as NSString).pathExtension.lowercased()
        let safeExt = ["jpg", "jpeg", "png", "gif", "webp"].contains(ext) ? ext : "jpg"
        req.httpBody = try JSONSerialization.data(
            withJSONObject: ["ext": safeExt, "data": data.base64EncodedString()])

        let (respData, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        let json = (try? JSONSerialization.jsonObject(with: respData)) as? [String: Any] ?? [:]
        guard (200..<300).contains(code) else {
            Self.notifyIfAccountStatusBlocked(code)
            throw APIError.http(code, (json["msg"] as? String) ?? "")
        }
        let d = (json["data"] as? [String: Any]) ?? json
        let path = (d["url"] as? String) ?? (d["path"] as? String) ?? ""
        guard !path.isEmpty else { throw APIError.decode("上传没有返回路径") }
        return path
    }

    // MARK: - 语音转写（2026-12-14）

    /// 后端 ASR 是否可用。**现在是 `false`** —— `/v1/asr` 这个接口后端还没有，
    /// 打开等于每发一条语音先打一个 404。客户端此时自动落到
    /// 「系统识别 → 手动输入」（见 `VoiceTranscriber`）。
    /// 后端上线后把这里改成 `true`，其余代码一行都不用动。
    static let voiceASRReady = false

    /// 语音文件 → 文字。
    ///
    /// 编码方式和 `/v1/media` 一致：**JSON + base64**，不是 multipart
    /// （后端 `request.get_json()` 读不到 multipart，图片上传当年就踩过这个坑）。
    ///
    /// TODO(后端)：需要新增 `POST /v1/asr`
    ///   · 请求：`{"ext": "m4a", "data": "<base64>", "lang": "zh"}`
    ///   · 响应：`{"text": "…"}` 或 `{"data": {"text": "…"}}`（两种信封这里都认）
    ///   · 服务端只回**文字**，不回音频：客户端从不上行音频之外的东西，
    ///     转写文本才是发给 `/v1/llm/chat` 的正文（用户口径：AI 拿到的是文字）。
    static func transcribeVoice(fileURL: URL, token: String?) async throws -> String {
        guard let url = URL(string: base + "/v1/asr") else { throw APIError.decode("bad url: /v1/asr") }
        let data = try Data(contentsOf: fileURL)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token, !token.isEmpty {
            req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        // 这条不走 `request(...)` 的公共头兜底，和 `/v1/media` 一样自己补 `X-Account`
        // （`/v1/me` 的 email 是打码的，含 `*` 的一律不发，让后端用 Bearer 反查）。
        if let raw = Self.storedAccountEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty, !raw.contains("*") {
            req.setValue(raw, forHTTPHeaderField: "X-Account")
        }
        let ext = (fileURL.pathExtension.isEmpty ? "m4a" : fileURL.pathExtension).lowercased()
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "ext": ext,
            "data": data.base64EncodedString(),
            "lang": "zh",
        ])

        let (respData, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        let json = (try? JSONSerialization.jsonObject(with: respData)) as? [String: Any] ?? [:]
        guard (200..<300).contains(code) else {
            Self.notifyIfAccountStatusBlocked(code)
            throw APIError.http(code, (json["msg"] as? String) ?? "")
        }
        let d = (json["data"] as? [String: Any]) ?? json
        let text = (d["text"] as? String) ?? (d["result"] as? String) ?? ""
        guard !text.isEmpty else { throw APIError.decode("转写没有返回文字") }
        return text
    }

    /// 把本地会话推上云端（备份）。结构照安卓：`{convs:{pid:[…]}}`。
    static func backupPush(token: String, convs: [String: [[String: String]]]) async throws {
        _ = try await request(
            "/v1/chat/backup", method: "POST", body: ["convs": convs], token: token
        )
    }

    // MARK: - 本地人设上传（2026-12-12，2.82）

    /// `POST /v1/persona/private`：把 App 里自建的本地人设（`local-*`）正文传给云端。
    ///
    /// 为什么需要：QQ 机器人跑在服务端、只认服务端的人设正文。2.70 起人设彻底本地化，
    /// 正文从没上过云 → 机器人在 QQ 里只能用别的人设说话，用户看到的就是「人设没上传」。
    /// 服务端落在 `persona_public` 但 `status='private'`：不进广场、不进任何列表。
    ///
    /// **`id` 必须传客户端的本地 id**：后端按 `(account_id, src_local_id)` 幂等 UPDATE，
    /// 重复上传返回同一个 `PS…` id；**不传 id 会每次 INSERT 新建**，把 `persona_public`
    /// 刷爆，机器人刚接上的记忆也会突然跟人设对不上。
    ///
    /// - Returns: 服务端人设 id（`PS…`），异常时为空串。
    @discardableResult
    static func personaPrivatePush(
        token: String,
        localID: String,
        name: String,
        prompt: String,
        relation: String = "",
        tagline: String = "",
        avatar: String = ""
    ) async throws -> String {
        // `local://<id>` 只是本机头像占位，当 URL 存上去对机器人和后台都没意义，留空。
        let avatarURL = avatar.hasPrefix("local://") ? "" : avatar
        let body: [String: Any] = [
            "prompt": prompt,
            "name": name,
            "id": localID,
            "age": "",
            "gender": "other",
            "relation": relation.isEmpty ? "lover" : relation,
            "identity": "",
            "personality": "",
            "tagline": tagline,
            "avatar": avatarURL
        ]
        let json = try await request(
            "/v1/persona/private", method: "POST", body: body, token: token
        )
        return (json["id"] as? String) ?? ""
    }

    // MARK: - 微信扫码登录（2026-11-17，146）

    struct WXQR {
        let ticket: String
        let jumpURL: String    // weixin://dl/business/… 直接唤起小程序
        let imageURL: String   // /v1/auth/wx/qr/image?t=… 兜底二维码
    }

    /// `POST /v1/auth/wx/qr/create` → jump_url / image_url / ticket（149 实测字段）
    static func wxQRCreate() async throws -> WXQR {
        let json = try await request("/v1/auth/wx/qr/create", method: "POST", body: [:])
        let d = (json["data"] as? [String: Any]) ?? json
        return WXQR(
            ticket: (d["ticket"] as? String) ?? "",
            jumpURL: (d["jump_url"] as? String) ?? "",
            imageURL: (d["image_url"] as? String) ?? ""
        )
    }

    /// 微信轮询结果：token + 后端是否标记「还没邮箱」。
    /// 2.71：微信不再拿到 token 就直接登录；need_email 要先绑定邮箱。
    struct WXPollResult {
        let token: String
        let needEmail: Bool
    }

    /// `POST /v1/auth/wx/qr/poll`（带 ticket）→ 有 token 返回结果，未确认返回 nil。
    static func wxPollResult(ticket: String) async throws -> WXPollResult? {
        let json = try await request(
            "/v1/auth/wx/qr/poll", method: "POST", body: ["ticket": ticket]
        )
        let d = (json["data"] as? [String: Any]) ?? json
        let token = (d["token"] as? String) ?? (json["token"] as? String) ?? ""
        guard !token.isEmpty else { return nil }
        func flag(_ name: String) -> Bool {
            if let v = d[name] as? Bool { return v }
            if let v = json[name] as? Bool { return v }
            let s = (d[name] as? String) ?? (json[name] as? String) ?? ""
            return s == "1" || s.lowercased() == "true"
        }
        return WXPollResult(
            token: token,
            needEmail: flag("need_email") || flag("need_bind_email")
        )
    }

    /// 旧调用点兼容：只取 token，不带 need_email。
    static func wxQRPoll(ticket: String) async throws -> String? {
        try await wxPollResult(ticket: ticket)?.token
    }

    // MARK: - QQ 网页授权（149：服务端已配 client_id，不需要 AppID）

    struct QQAuth { let url: String; let state: String }

    static func qqAuthURL() async throws -> QQAuth {
        let json = try await request("/v1/auth/qq/url", method: "POST", body: [:])
        let d = (json["data"] as? [String: Any]) ?? json
        let url = (d["auth_url"] as? String) ?? (d["url"] as? String) ?? ""
        guard !url.isEmpty else { throw APIError.decode((json["msg"] as? String) ?? "授权地址为空") }
        return QQAuth(url: url, state: (d["state"] as? String) ?? "")
    }

    /// QQ 授权回来后，服务端发现该 QQ 没绑过 Aevis 账号时下发的绑定凭证。
    /// 字段对齐 `/v1/auth/qq/exchange` 的 `data.qq` + `data.bind_ticket`。
    struct QQNeedBind: Identifiable {
        let openid: String
        let unionid: String?
        let nickname: String?
        let avatar: String?
        let bind_ticket: String
        var id: String { bind_ticket }
    }

    enum QQLoginResult {
        case loggedIn(token: String)
        case needBind(QQNeedBind)
    }

    /// 用 QQ 授权 code 换 **Aevis** 登录 token；未绑定账号时返回绑定凭证而不是抛错。
    ///
    /// 2026-12-07：原来这里 POST 到 `/v1/auth/qqlogin`，但 101 上那条路由
    /// （`aevis_qqlogin.py`）是老 SDK 接口，只认 `access_token + openid`；
    /// code 的正确入口是 `/v1/auth/qq/exchange`（`AuthStore.qq_exchange`）。
    static func qqLogin(code: String, state: String) async throws -> QQLoginResult {
        _ = state
        NSLog("[QQLogin] POST /v1/auth/qq/exchange codeLen=\(code.count)")
        let json = try await request(
            "/v1/auth/qq/exchange", method: "POST",
            body: ["code": code, "redirect_uri": qqCallbackPrefix]
        )
        NSLog("[QQLogin] exchange 响应 status=\((json["status"] as? String) ?? "<无>") keys=\(json.keys.sorted().joined(separator: ","))")
        if (json["status"] as? String) == "need_bind" {
            let qq = (json["qq"] as? [String: Any]) ?? [:]
            let ticket = (json["bind_ticket"] as? String) ?? ""
            let openid = (qq["openid"] as? String) ?? ""
            guard !openid.isEmpty, !ticket.isEmpty else {
                throw APIError.decode("QQ 绑定信息不完整，请重试")
            }
            return .needBind(QQNeedBind(
                openid: openid,
                unionid: (qq["unionid"] as? String) ?? "",
                nickname: (qq["nickname"] as? String) ?? "",
                avatar: (qq["avatar"] as? String) ?? "",
                bind_ticket: ticket
            ))
        }
        if let t = json["token"] as? String, !t.isEmpty { return .loggedIn(token: t) }
        throw APIError.decode((json["msg"] as? String) ?? "QQ 登录失败")
    }

    /// 未绑定的 QQ + 已有邮箱密码 → 绑定并返回 Aevis token。
    /// 101 的 `POST /v1/auth/qq/bind` 要 `openid / bind_ticket / password / email`。
    static func qqBindAccount(openid: String, bindTicket: String,
                              email: String, password: String) async throws -> String {
        let json = try await request(
            "/v1/auth/qq/bind", method: "POST",
            body: ["openid": openid, "bind_ticket": bindTicket,
                   "email": email, "password": password]
        )
        if let t = json["token"] as? String, !t.isEmpty { return t }
        throw APIError.decode((json["msg"] as? String) ?? "绑定失败，请重试")
    }

    /// QQ SDK / 手Q 免登直接拿到的 `access_token + openid` → Aevis token。
    /// 101 的 `/v1/auth/qqlogin`（aevis_qqlogin.py）只认这两个字段并校验 appid。
    static func qqSDKLogin(accessToken: String, openid: String,
                           nickname: String = "", avatar: String = "") async throws -> String {
        let json = try await request(
            "/v1/auth/qqlogin", method: "POST",
            body: ["access_token": accessToken, "openid": openid,
                   "nickname": nickname, "avatar": avatar]
        )
        if let t = json["token"] as? String, !t.isEmpty { return t }
        throw APIError.decode((json["msg"] as? String) ?? "QQ 登录失败")
    }

    /// 回调前缀（服务端 redirect_uri），WKWebView 拦到它就从 query 取 code
    static let qqCallbackPrefix = "https://aevis.lingyan.cyou/prod-api/aevis/v1/auth/qq/callback"

    // MARK: - 云服务扫码登录（2027-01-01）

    /// 云服务托管登录页（WorkBuddy 域名，不依赖自家 API 存活）。
    /// 打开它 → 用户扫码/填账号 → 服务端 302 回
    /// `aevis://login?src=gate&provider=<wechat|email|phone>&gate=<64hex>&payload=v1.<b64url>.<b64url>`。
    static let gateLoginURL = "https://aevis.app.workbuddy.host/login.html?sharecode=5UDCJIXNTF&platform=ios"

    /// 云服务托管登录页（手机短信验证码入口，直接落到「手机登录」tab）。
    static let gateSmsLoginURL = "https://aevis.app.workbuddy.host/login.html?sharecode=5UDCJIXNTF&platform=ios&tab=phone"

    /// `POST /v1/auth/gate/exchange` 的响应（契约与 `aevis_social_login` 一致：
    /// 信封 `{code,data:{...},msg}`，`request` 可能已摊平，data / 顶层都兜一下）。
    struct GateExchange {
        let token: String
        let uid: String
        let needEmail: Bool
        let provider: String
        let isNew: Bool

        /// provider → 用户可见平台名：报错前缀与 toast 用。
        static func providerLabel(_ p: String) -> String {
            switch p.lowercased() {
            case "wechat", "wx": return "微信"
            case "email":        return "邮箱"
            case "phone":        return "手机号"
            default:             return "扫码"
            }
        }
    }

    /// 用回跳带回来的 gate + payload 换 **Aevis** 登录 token。
    /// 服务端没上线 / 凭证无效时抛 `APIError`（走 request 统一封装与错误文案）。
    static func gateExchange(gate: String, payload: String) async throws -> GateExchange {
        NSLog("[GateLogin] POST /v1/auth/gate/exchange gateLen=\(gate.count) payloadLen=\(payload.count)")
        let json = try await request(
            "/v1/auth/gate/exchange", method: "POST",
            body: ["gate": gate, "payload": payload]
        )
        NSLog("[GateLogin] exchange 响应 keys=\(json.keys.sorted().joined(separator: ","))")
        let d = (json["data"] as? [String: Any]) ?? json
        let token = (d["token"] as? String) ?? (json["token"] as? String) ?? ""
        let msg = (json["msg"] as? String) ?? ""
        guard !token.isEmpty else {
            throw APIError.decode(msg.isEmpty ? "扫码登录失败，请重试" : msg)
        }
        // need_email 的宽松解析与 `wxPollResult` 同口径：bool / "1" / "true" 都认。
        func flag(_ name: String) -> Bool {
            if let v = d[name] as? Bool { return v }
            if let v = json[name] as? Bool { return v }
            let s = (d[name] as? String) ?? (json[name] as? String) ?? ""
            return s == "1" || s.lowercased() == "true"
        }
        return GateExchange(
            token: token,
            uid: (d["uid"] as? String) ?? (json["uid"] as? String) ?? "",
            needEmail: flag("need_email"),
            provider: (d["provider"] as? String) ?? (json["provider"] as? String) ?? "",
            isNew: flag("is_new")
        )
    }

    // MARK: - 第三方聚合登录（微博 / 抖音…；后端 2026-12-09 已上线）

    /// `/v1/auth/social/providers` 下发的一个入口。
    ///
    /// 只描述「后端说这台设备能用」的方式；图标 / 文案由视图层按 key 决定，
    /// 这里不写死任何品牌，也不自己补后端没给的方式（iOS 上永远没有 huawei/xiaomi）。
    struct SocialProvider: Identifiable, Equatable {
        let key: String
        let name: String
        let vendor: String
        var id: String { key }
    }

    /// `GET /v1/auth/social/providers?os=ios[&manufacturer=…]`
    ///
    /// 失败抛 `APIError`（与 `qqAuthURL` 同一套 request 封装 + 错误处理）；
    /// 登录页对它**静默**：拿不到就不显示这一排，不打扰用户。
    static func socialProviders(os: String, manufacturer: String) async throws -> [SocialProvider] {
        func esc(_ s: String) -> String {
            s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
        }
        var path = "/v1/auth/social/providers?os=" + esc(os)
        if !manufacturer.isEmpty { path += "&manufacturer=" + esc(manufacturer) }
        let json = try await request(path)
        let rows = (json["providers"] as? [[String: Any]]) ?? []
        return rows.compactMap { row in
            let key = (row["key"] as? String) ?? ""
            guard !key.isEmpty else { return nil }        // 没有 key 的条目点了也没用，直接丢
            return SocialProvider(key: key,
                                  name: (row["name"] as? String) ?? "",
                                  vendor: (row["vendor"] as? String) ?? "")
        }
    }

    /// `GET /v1/auth/social/start?type=sina` → 授权页地址 + 可选扫码地址。
    ///
    /// 服务端把「没配好 / 平台暂不可用」放在 `ok:false + msg`（HTTP 与业务 code 都可能是 200），
    /// 所以这里显式抛 `APIError.http`，把后端那句 msg 原样带到界面（不许吞成「网络错误」）。
    static func socialStart(type: String) async throws -> (url: String, qrcode: String) {
        let esc = type.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? type
        let json = try await request("/v1/auth/social/start?type=" + esc)
        if let ok = json["ok"] as? Bool, !ok {
            let code = (json["code"] as? NSNumber)?.intValue ?? 0
            throw APIError.http(code, (json["msg"] as? String) ?? "第三方登录暂不可用")
        }
        return ((json["url"] as? String) ?? "", (json["qrcode"] as? String) ?? "")
    }

    // MARK: - 第三方账号绑定管理（2026-12-10，后端 aevis_auth.list_identities 已上线 101）
    //
    // 三个接口配合使用：
    //   列表 `GET /v1/me/identities`  →  绑 `GET /v1/auth/social/bind/start?type=`  →  解 `POST /v1/auth/unbind`
    // `platforms[]` 的 `key` 是平台标识（wechat / qq / sina…），`provider` 是**库内值**
    // （uz6_wx / uz6_sina / qq…）；解绑只认 `provider`，两者不能混用。

    /// `platforms[]` 的一行。
    struct IdentityPlatform: Identifiable, Equatable {
        let key: String          // wechat / qq / sina / douyin / huawei / xiaomi
        let name: String         // 展示名（后端 PLATFORM_LABELS：微信 / QQ / 微博…）
        let provider: String     // 解绑时**原样回传**的库内值：uz6_wx / uz6_sina / qq
        let bound: Bool
        let nickname: String
        let boundAt: String      // 服务端口径两种都有：`2026-11-13T06:51:08+00:00` / `2026-10-31 09:31:07`
        let canBind: Bool
        let canUnbind: Bool
        var id: String { key }

        /// 只取日期部分（副标题里不展示时分秒，太长且没意义）。
        var boundDate: String {
            boundAt.count >= 10 ? String(boundAt.prefix(10)) : boundAt
        }
    }

    /// `/v1/me/identities` 的解析结果。
    ///
    /// `email` / `phone` 只是**顺带**读出来（同一响应里本来就有），绑定邮箱那块 UI 仍走自己的流程，
    /// 这里不覆盖任何既有状态；后端把两者给成对象（`{bound, placeholder, value}`），
    /// 老版本可能是字符串，所以统一按「字符串 or 对象取 value」防着读。
    struct IdentitiesInfo {
        var platforms: [IdentityPlatform] = []
        var email: String = ""
        var phone: String = ""
        /// 「至少两种登录方式」才为真（后端 `can_unbind`）。
        var canUnbind: Bool = false
    }

    /// `GET /v1/me/identities`（Bearer）。
    ///
    /// 展示顺序 = 后端 `platforms` 数组顺序（微信→QQ→微博→抖音→华为→小米），客户端**不重排**。
    /// 老节点还没有 `platforms` 时退回旧的 `wechat` / `qq` 两个对象（只这两行，不编造其他平台）。
    static func identities(token: String) async throws -> IdentitiesInfo {
        let json = try await request("/v1/me/identities", token: token)
        let data = (json["data"] as? [String: Any]) ?? json

        var info = IdentitiesInfo()
        let rows = (data["platforms"] as? [[String: Any]])
            ?? (json["platforms"] as? [[String: Any]])
            ?? []
        info.platforms = rows.compactMap { row in
            let key = (row["key"] as? String) ?? ""
            guard !key.isEmpty else { return nil }   // 没有 key 的行点了也没用，直接丢
            // 2026-12-26：第三方绑定只保留 QQ（微信绑定已取消）
            if ["wechat", "wx"].contains(key.lowercased()) { return nil }
            let bound = (row["bound"] as? Bool) ?? false
            let rawName = (row["name"] as? String) ?? ""
            return IdentityPlatform(
                key: key,
                name: rawName.isEmpty ? key : rawName,
                provider: (row["provider"] as? String) ?? key,
                bound: bound,
                nickname: (row["nickname"] as? String) ?? "",
                boundAt: (row["bound_at"] as? String) ?? "",
                canBind: (row["can_bind"] as? Bool) ?? !bound,
                canUnbind: (row["can_unbind"] as? Bool) ?? false)
        }
        if info.platforms.isEmpty {
            info.platforms = legacyIdentityPlatforms(data)
        }

        func text(_ v: Any?) -> String {
            if let s = v as? String { return s }
            if let d = v as? [String: Any] { return (d["value"] as? String) ?? "" }
            return ""
        }
        info.email = text(data["email"] ?? json["email"])
        info.phone = text(data["phone"] ?? json["phone"])
        info.canUnbind = (data["can_unbind"] as? Bool) ?? (json["can_unbind"] as? Bool) ?? false
        return info
    }

    /// 老节点兼容：只有 `wechat` / `qq` 两个对象时拼出两行。
    private static func legacyIdentityPlatforms(_ json: [String: Any]) -> [IdentityPlatform] {
        let methods = (json["methods"] as? [Any]) ?? []
        let anyUnbind = (json["can_unbind"] as? Bool) ?? (methods.count > 1)
        var out: [IdentityPlatform] = []
        for (key, name) in [("wechat", "微信"), ("qq", "QQ")] {
            guard let row = json[key] as? [String: Any] else { continue }
            let bound = (row["bound"] as? Bool) ?? false
            out.append(IdentityPlatform(
                key: key, name: name,
                provider: (row["provider"] as? String) ?? key,
                bound: bound,
                nickname: (row["nickname"] as? String) ?? "",
                boundAt: (row["bound_at"] as? String) ?? "",
                canBind: !bound,
                canUnbind: bound && anyUnbind))
        }
        return out
    }

    /// `GET /v1/auth/social/bind/start?type=<key>`（Bearer）→ 绑定授权页地址。
    ///
    /// ⚠️ **QQ 不能调这里**：后端 `social_bind_start` 对 `type=qq` 直接回
    /// `{ok:false, code:4301}`，要求走 `/v1/auth/qq/bind-session` 的自建入口。
    /// 授权完成后平台 302 回后端，后端再 302 到 `aevis://bind?src=<key>&ok=1`
    /// （失败 `ok=0&err=<code>&msg=<中文>`）—— 客户端**绝不自己拼 uz6 地址**。
    static func socialBindStart(
        type: String, token: String
    ) async throws -> (url: String, qrcode: String, name: String) {
        let esc = type.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? type
        let json = try await request("/v1/auth/social/bind/start?type=" + esc, token: token)
        if let ok = json["ok"] as? Bool, !ok {
            let code = (json["code"] as? NSNumber)?.intValue ?? 0
            throw APIError.http(code, (json["msg"] as? String) ?? "暂时无法发起绑定")
        }
        return ((json["url"] as? String) ?? "",
                (json["qrcode"] as? String) ?? "",
                (json["name"] as? String) ?? "")
    }

    /// `POST /v1/auth/unbind`：解绑一种第三方身份。
    ///
    /// 业务码走 **HTTP 200 + body.code**（`attemptRequest` 已统一按信封抛 `APIError`）：
    ///   4041 最后一种登录方式 / 4044 需先绑真实邮箱 / 4045 需邮箱验证码 / 4040 provider 非法
    /// —— 这里只把后端那句中文原样抛出去，**不在客户端另编文案**。
    /// `code` 是邮箱验证码（4045 才需要）；本版 UI 没做验证码输入，留参数不挡后续接。
    static func unbindIdentity(provider: String, code: String = "", token: String) async throws {
        var body: [String: Any] = ["provider": provider]
        if !code.isEmpty { body["code"] = code }
        let json = try await request("/v1/auth/unbind", method: "POST", body: body, token: token)
        if let ok = json["ok"] as? Bool, !ok {
            let c = (json["code"] as? NSNumber)?.intValue ?? 0
            throw APIError.http(c, (json["msg"] as? String) ?? "解绑失败，请重试")
        }
    }

    // MARK: - 主动消息（服务端 aevis_proactive.py）

    struct ProactiveItem: Identifiable {
        let id: Int
        let personaID: String
        /// 服务端下发的角色名（可能为空；空时本地缓存兜底）
        let personaName: String
        let text: String
        let at: String
    }

    /// `GET /v1/proactive/pending`：未送达的主动消息（Bearer）。
    static func proactivePending(token: String) async throws -> [ProactiveItem] {
        let json = try await request("/v1/proactive/pending", token: token)
        let rows = (json["items"] as? [[String: Any]]) ?? []
        return rows.compactMap { row in
            guard let id = (row["id"] as? NSNumber)?.intValue,
                  let pid = row["persona_id"] as? String,
                  let text = row["text"] as? String, !text.isEmpty
            else { return nil }
            return ProactiveItem(id: id, personaID: pid,
                                 personaName: (row["persona_name"] as? String) ?? "",
                                 text: text,
                                 at: (row["at"] as? String) ?? "")
        }
    }

    /// `POST /v1/proactive/ack`：标记已送达，避免重复通知。
    static func proactiveAck(ids: [Int], token: String) async throws {
        guard !ids.isEmpty else { return }
        _ = try await request("/v1/proactive/ack", method: "POST",
                              body: ["ids": ids], token: token)
    }

    // MARK: - Bark（账号级，2026-12-07 后端已上线）

    struct BarkConfig {
        let key: String
        let server: String
        let updated: Bool
    }

    /// `GET /v1/proactive/bark`：读当前账号的 Bark 配置。
    static func proactiveBark(token: String) async throws -> BarkConfig {
        let json = try await request("/v1/proactive/bark", token: token)
        return BarkConfig(key: (json["bark_key"] as? String) ?? "",
                          server: (json["bark_server"] as? String) ?? "https://api.day.app",
                          updated: (json["updated"] as? Bool) ?? false)
    }

    /// `POST /v1/proactive/bark`：原文交给服务端规范化（完整链接/纯 key 都行）。
    static func saveProactiveBark(_ raw: String, token: String) async throws -> BarkConfig {
        let json = try await request("/v1/proactive/bark", method: "POST",
                                     body: ["bark_key": raw], token: token)
        return BarkConfig(key: (json["bark_key"] as? String) ?? "",
                          server: (json["bark_server"] as? String) ?? "https://api.day.app",
                          updated: (json["updated"] as? Bool) ?? false)
    }

    /// `POST /v1/proactive/bark/test`：让服务端立刻推一条，验证 Bark 链路。
    static func testProactiveBark(token: String) async throws -> String {
        let json = try await request("/v1/proactive/bark/test", method: "POST", body: [:], token: token)
        return (json["msg"] as? String) ?? "已发送，请查看手机通知"
    }

    /// `GET /v1/proactive/pref?persona_id=`：这个角色的主动唤醒开关。
    /// 后端返回 `{ok:1,item:{enabled:0/1,...}}`（不是统一 code 信封），所以直接读 item。
    static func proactivePref(token: String, personaID: String) async throws -> Bool {
        let json = try await request("/v1/proactive/pref?persona_id=\(personaID)", token: token)
        let item = (json["item"] as? [String: Any])
            ?? (json["data"] as? [String: Any]) ?? [:]
        return (item["enabled"] as? NSNumber)?.intValue == 1
    }

    /// `POST /v1/proactive/pref`：只改开关。后端对没带的字段用默认值（2026-12-14 起
    /// 60 分钟一档 + 0~30 分钟抖动 / 每天 14 条 / 静默 23-7 点；老默认 30/5 服务端自动升级）。
    static func saveProactivePref(token: String, personaID: String, enabled: Bool) async throws {
        _ = try await request("/v1/proactive/pref", method: "POST",
                              body: ["persona_id": personaID, "enabled": enabled ? 1 : 0],
                              token: token)
    }

    /// 「时间感知」：关掉后聊天不发环境快照（时间/城市/天气）。
    /// 按角色存 `aevisTimeAware_<pid>`，默认开。
    static func timeAwareEnabled(for persona: ChatPersona?) -> Bool {
        guard let pid = persona?.id, !pid.isEmpty else { return true }
        return UserDefaults.standard.object(forKey: "aevisTimeAware_\(pid)") as? Bool ?? true
    }

    // MARK: - Web 扫码登录 / 支付（与网页版 unified_site/assets/qrlogin.js 同接口）

    /// 网页版扫码登录/支付的二维码信息。
    /// 字段对齐 qrlogin.js：qr_url 是相对路径（自带 query），mini_url 是小程序码，
    /// ticket 用于轮询，code 是可选设备验证码，deep_link 用于「用 App 打开」。
    struct WebQR {
        let qrURL: String
        let miniURL: String
        let ticket: String
        let code: String
        let deepLink: String
    }

    /// 创建带登录态的二维码。POST /v1/web/auth/qr，body { device_id, scene }。
    /// 传 token 走 Authorization: Bearer —— 二维码因此携带当前登录态（网页版靠 cookie，App 靠 token）。
    /// token 由调用方从 Session 读取后传入，避免 APIClient 依赖 Session 单例。
    static func webAuthQR(scene: String = "", token: String?) async throws -> WebQR {
        let json = try await request(
            "/v1/web/auth/qr", method: "POST",
            body: ["device_id": deviceID, "scene": scene],
            token: token
        )
        return WebQR(
            qrURL: (json["qr_url"] as? String) ?? (json["qrUrl"] as? String) ?? "",
            miniURL: (json["mini_url"] as? String) ?? (json["miniUrl"] as? String) ?? "",
            ticket: (json["ticket"] as? String) ?? "",
            code: (json["code"] as? String) ?? "",
            deepLink: (json["deep_link"] as? String) ?? ""
        )
    }

    /// 网页版扫码轮询结果。GET /v1/web/auth/poll?t=<ticket>。
    /// status: pending / scanned / cancelled / expired / ok；ok 时带 token/uid/account/nickname。
    static func webAuthPoll(ticket: String, token: String?) async throws -> [String: Any] {
        let t = ticket.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ticket
        return try await request("/v1/web/auth/poll?t=\(t)", token: token)
    }

    // MARK: - 测速 / 自动切换（2026-11-17，147）

    enum LineState: Equatable {
        case probing
        case ok(Int)          // 毫秒（3 次中位数）
        case timeout
        case certFailed       // 仅直连：pin 没通过
        case unavailable      // 地址为空
    }

    /// 单次轻量探测，返回 **RTT** 毫秒；失败/超时返回 nil。供登录页线路选择 UI 显示延迟。
    ///
    /// 2026-12-01 改口径：原来走 `GET {base}/v1/app/config` 掐总时间，把
    /// DNS + TCP + TLS 全算进去了 —— 登录页显示的「80ms」里 60ms 是握手，
    /// 用户会以为服务器很慢。现在统一走 `pingInfo`（3 次取最小、复用连接），
    /// 与服务器状态页、自动换线用同一个数字，三处不会互相打脸。
    static func lineLatency(_ line: Line) async -> Int? {
        guard !line.base.isEmpty else { return nil }
        return (await pingInfo(line, timeout: 3))?.rtt
    }

    /// 在**指定线路**上裸发一次 GET：不走回落、不读 `lines`、不递归。
    ///
    /// 给 `AevisHosts` 拉 `/v1/app/config` 和测 `/v1/ping` 用 —— 那个时刻线路表本身还没定，
    /// 走 `request` 会 `lines` → `allAccountLines` → 又回来拉配置，成环。
    /// 返回 `(data, httpStatus)`；连接失败/超时返回 nil（与「返回了 4xx/5xx」区分开）。
    /// `bearer`：可选登录态。`/v1/app/bootstrap` 带上它，服务端才会在 2 秒一次的
    /// 引导快照里附带 `proactive`（主动消息未读指令，2026-12-14）。匿名请求不带。
    static func rawGet(_ path: String, line: Line,
                       timeout: TimeInterval = 4,
                       bearer: String? = nil) async -> (data: Data, status: Int)? {
        guard !line.base.isEmpty, let url = URL(string: line.base + path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer, !bearer.isEmpty {
            req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, resp) = try await makeSession(for: line).data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            // 收到任何 HTTP 响应都算「网络是通的」：`rawGet` 不经过 `performRequest`，
            // 但 `AevisHosts.store()` 之后要写 `.lineConfig`，而 HardCache 的写闸门看这个标记。
            NetState.setOnline(true)
            return (data, code)
        } catch {
            return nil
        }
    }

    // MARK: - 测速（2026-12-01 改口径：RTT ≠ 整趟耗时）

    /// 采集「建连成本」（DNS + TCP + TLS）。
    ///
    /// 为什么要它：用户看到状态页写「82ms」就以为服务器慢，其实其中 ~60ms 是握手，
    /// 复用连接之后真实往返只有 20ms 出头。两个数字必须分开显示，
    /// 否则「加做 keep-alive」这件事在界面上完全看不出来。
    ///
    /// 口径：`connectEnd` 之前已经含了 TCP + TLS（系统实现如此），如果再单独加
    /// `secureConnectionStart→secureConnectionEnd` 会**重复计算**，所以取
    /// `(secureConnectionEnd ?? connectEnd) - (domainLookupStart ?? connectStart)`。
    final class HandshakeProbe: NSObject, URLSessionTaskDelegate {
        private(set) var handshakeMs: Int = 0
        /// 本次请求是不是复用了已有连接（true = 没发生握手，`handshakeMs` 恒 0）。
        private(set) var reused = false

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            didFinishCollecting metrics: URLSessionTaskMetrics
        ) {
            guard let t = metrics.transactionMetrics.last else { return }
            reused = t.isReusedConnection
            if reused { handshakeMs = 0; return }
            // URLSessionTaskTransactionMetrics 的时间戳属性以 `Date` 结尾，
            // 且是 NSDate?（不是 Date?）—— 这里统一转成 Date 再做差。
            let start = (t.domainLookupStartDate ?? t.connectStartDate) as Date?
            let end = (t.secureConnectionEndDate ?? t.connectEndDate) as Date?
            guard let start, let end else { handshakeMs = 0; return }
            handshakeMs = max(0, Int(end.timeIntervalSince(start) * 1000))
        }
    }

    /// 一次 `/v1/ping` 测速结果。
    struct PingSample {
        /// 复用连接上的往返毫秒（3 次取**最小**，不是中位数）。
        ///
        /// 取最小值的理由：用户想知道的是「这条线路最好能多快」；中位数/均值会被
        /// 一次偶发调度抖动整体抬上去，而那一次抖动不代表线路质量。
        let rtt: Int
        /// 建连（DNS + TCP + TLS）毫秒。`0` = 本次直接复用了连接，没有握手发生。
        let handshake: Int
        let busy: Bool
        /// 服务器 5 分钟平均负载 / 核数（0 = 没读到）。选线时按它加权，
        /// 避免「延迟低但已经跑满」的机器被抢着用。
        var load5: Double = 0
        var cpus: Int = 1
    }

    /// 一次 `/v1/ping` 实测：**连打 3 次取最小 RTT**，并单独给出握手耗时。
    ///
    /// 第 1 次负责把连接建起来（很可能要付握手），后 2 次在**同一条复用连接**上测纯往返。
    /// 判定口径不变（2026-11-25 定的，别改，原因见下）：
    /// - **2xx/3xx → 可达**
    /// - **429 / 503 → 可达，照常计入 RTT**：被 nginx `limit_req` 限流不等于线路挂了。
    ///   只认 2xx 的话，「限流」会被误判成「线路不可用」，然后把整条线路从候选里剔掉
    ///   —— 那是比误报更糟的连锁反应（本来只是慢，结果变成没得用）。
    /// - **超时 / 连接失败 / TLS 失败 → 不可达**
    /// - **404 及其它 4xx/5xx → 不可达**：与 `probe()` 保持一致 ——
    ///   「nginx 活着但没挂 API」是半死状态，不能当可用线路收进候选。
    ///
    /// `busy` 读不到时按 false 处理（负载字段缺失不能让探针失败）。
    static func pingInfo(_ line: Line, timeout: TimeInterval = 2) async -> PingSample? {
        guard !line.base.isEmpty, let url = URL(string: line.base + "/v1/ping") else { return nil }
        let sess = makeSession(for: line)

        var cold: Int?
        var warm: [Int] = []
        var handshake = 0
        var busy = false
        var load5: Double = 0
        var cpus: Int = 1

        for i in 0..<3 {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = timeout
            req.cachePolicy = .reloadIgnoringLocalCacheData
            let probe = HandshakeProbe()
            let t0 = Date()
            do {
                let (data, resp) = try await sess.data(for: req, delegate: probe)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                let reachable = (200..<400).contains(code) || code == 429 || code == 503
                guard reachable else {
                    if i == 0 { return nil }   // 第一条就明确拒绝 → 半死状态，判不可达
                    break
                }
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                if i == 0 {
                    cold = ms
                    handshake = probe.reused ? 0 : probe.handshakeMs
                    // busy 只取第一次的样本：它是「此刻负载」，多打两次没有额外信息
                    let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                    let d = (json["data"] as? [String: Any]) ?? json
                    busy = boolLoose(d["busy"] ?? json["busy"])
                    load5 = doubleLoose(d["load5"] ?? json["load5"])
                    let c = intLoose(d["cpus"] ?? json["cpus"])
                    if c > 0 { cpus = c }
                } else {
                    warm.append(ms)
                }
            } catch {
                if i == 0 { return nil }
                break
            }
        }

        // 有暖样本就只用暖样本：冷样本里含握手，混进来会把最小值抬高
        guard let rtt = warm.min() ?? cold else { return nil }
        return PingSample(rtt: rtt, handshake: handshake, busy: busy, load5: load5, cpus: cpus)
    }

    private static func doubleLoose(_ any: Any?) -> Double {
        if let n = any as? NSNumber { return n.doubleValue }
        if let d = any as? Double { return d }
        if let s = any as? String, let v = Double(s) { return v }
        return 0
    }

    private static func intLoose(_ any: Any?) -> Int {
        if let n = any as? NSNumber { return n.intValue }
        if let i = any as? Int { return i }
        if let s = any as? String, let v = Int(s) { return v }
        return 0
    }

    /// 宽松布尔：真 bool / 1-0 / "true"-"false" 都认。探针读不到时返回 false。
    private static func boolLoose(_ any: Any?) -> Bool {
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber { return n.boolValue }
        if let s = any as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return t == "true" || t == "1" || t == "yes"
        }
        return false
    }

    /// 一次 `/v1/ping` 实测（最小 RTT 毫秒，不含握手）；不可达返回 nil。给 `AevisHosts` 排线路用。
    ///
    /// 保留原行为与方法名供其它调用点使用；内部复用 `pingInfo`，只取 RTT。
    static func pingLatency(_ line: Line, timeout: TimeInterval = 2) async -> Int? {
        (await pingInfo(line, timeout: timeout))?.rtt
    }

    /// 探一条线路：`GET {base}/v1/app/config`，2s 超时，3 次取中位数。
    static func probe(_ line: Line) async -> LineState {
        if line.base.isEmpty { return .unavailable }
        var samples: [Int] = []
        var certFail = false
        for _ in 0..<3 {
            var req = URLRequest(url: URL(string: line.base + "/v1/app/config")!)
            req.timeoutInterval = 2
            let sess = makeSession(for: line)
            let t0 = Date()
            do {
                let (_, resp) = try await sess.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                // 只认 2xx/3xx；404（"nginx 在但没挂 API"那种半死状态）以前被算成可用，
                // 导致坏线路进了自动切换候选，必须排除。
                if (200..<400).contains(code) {
                    samples.append(Int(Date().timeIntervalSince(t0) * 1000))
                }
            } catch {
                let ns = error as NSError
                // -1202/-1200 = 证书/信任问题，直连要单独报「证书失败」，别混成超时
                if line.pinning && (ns.code == -1202 || ns.code == -1200) { certFail = true }
            }
        }
        if certFail && samples.isEmpty { return .certFailed }
        guard !samples.isEmpty else { return .timeout }
        return .ok(samples.sorted()[samples.count / 2])
    }

    /// 兼容旧调用名：`request` 本身已内置回落，这里直接转发。
    static func requestWithFailover(
        _ path: String, method: String = "GET",
        body: [String: Any]? = nil, token: String? = nil, account: String? = nil
    ) async throws -> [String: Any] {
        try await request(path, method: method, body: body, token: token, account: account)
    }

    /// 回落试用态：非 nil 时 `currentLine` 优先用它（`request` 回落循环里不直接依赖它，
    /// 保留给未来单次试探场景；`request` 走的是 attemptRequest(line:) 不会污染全局）。
    private static var trialLineID: String?

    /// 封禁 / 冻结 / 注销：**无论从哪个接口回来**都要立刻清登录态回登录页。
    ///
    /// 收口在三个抛错点（`request` 的 HTTP 状态、`request` 的业务信封、`uploadMedia`、
    /// 聊天 SSE 状态码）统一广播，`Session` 订阅后 `signOut(reasonCode:)`。
    /// 不在每个页面各写一遍 —— 漏一个页面就等于「被封了还能继续用」或「文案又变回登录已过期」。
    static func notifyIfAccountStatusBlocked(_ code: Int) {
        guard APIError.isAccountStatusCode(code) else { return }
        NSLog("[APIClient] account status blocked: \(code)")
        NotificationCenter.default.post(
            name: .aevisAccountStatusBlocked,
            object: nil,
            userInfo: ["code": code]
        )
    }

    /// 判断是否「线路级错误」（值得换线）：SSL / 连不上 / 超时 / 线路不可用 / 5xx。
    /// 业务错误（401/402/403/4xx）不换线，直接抛给上层处理。
    static func isLineError(_ error: Error) -> Bool {
        if let api = error as? APIError, case let .http(code, _) = api {
            return code == 0 || (500...599).contains(code)
        }
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        switch ns.code {
        case NSURLErrorServerCertificateUntrusted,
             NSURLErrorSecureConnectionFailed,
             NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid,
             NSURLErrorClientCertificateRejected,
             NSURLErrorCannotConnectToHost,
             NSURLErrorTimedOut,
             NSURLErrorNetworkConnectionLost,
             NSURLErrorCannotFindHost,
             NSURLErrorDNSLookupFailed:
            return true
        default:
            return false
        }
    }

    /// 最近一次自动切换提示（列表/登录页顶部条用；读过即清）。
    static var lastSwitchNote: String = ""
}

// MARK: - 上下文与记忆（后端 aevis_context.py）
//
// 全部走 `request()` 的自动线路回落；token 省略时取 Session 当前登录态。
// 响应还是那套 ok() 信封：request() 已把 data 的键补到顶层，这里原样返回 json，
// 由 View 层的解析器兼容 `json["data"]` 与顶层两种形状。
//
// 2026-12-14 零砚：「记忆整理接口只是给它算力……只是存本地。」
// → 本层只负责**取算力结果**：`contextPremiseRebuild` / `contextCompress` 返回的摘要正文
//   由调用方落 `MemoryLocalStore`（本机，账号/角色隔离），客户端不上传、不备份这段正文；
//   服务端也可能只回 `local_only:true` 或空壳，调用方按「保持本机那份」处理，不算失败。
//   `contextPremiseUndo` 保留只为兼容老服务端（新服务端已返回 200 空操作 + `localOnly`），
//   App 内「撤销上一版」早已改纯本地回滚。
//   整理类接口必须带**每次新生成**的 `requestId`（见各方法注释），否则会被幂等挡下。
extension APIClient {
    private static func ctxToken(_ token: String?) -> String? {
        token ?? Session.shared.token
    }

    static func contextConfig(token: String? = nil) async throws -> [String: Any] {
        try await request("/v1/context/config", token: ctxToken(token))
    }

    static func contextSaveConfig(token: String? = nil, scope: String,
                                  body: [String: Any]) async throws -> [String: Any] {
        var payload = body
        payload["scope"] = scope
        return try await request("/v1/context/config", method: "POST",
                                 body: payload, token: ctxToken(token))
    }

    static func contextPremise(token: String? = nil) async throws -> [String: Any] {
        try await request("/v1/context/premise", token: ctxToken(token))
    }

    /// 重建一版前提提要（服务端**只出算力**：扣墨点 + 调 AI，正文由客户端落 `MemoryLocalStore`）。
    ///
    /// `requestId` 每次动作必须**新生成**（默认参数在每次调用时求值 → 一个 `UUID()`）：
    /// 服务端拿它做幂等 ref，同一个 id 再来一次既不调 AI 也不再扣费，直接回 409
    /// `{duplicate:true}`「这次整理已经处理过」。所以只有「同一次动作的重试」才复用同一个 id。
    static func contextPremiseRebuild(token: String? = nil, requestId: String = "") async throws -> [String: Any] {
        // 空串 = 这一次动作新生成一个 id（默认走这条：每点一次「重建」都是一次新的算力消费）；
        // 只有「同一次动作的原样重试」才把上次的 id 传回来复用。
        try await request("/v1/context/premise/rebuild", method: "POST",
                          body: ["requestId": requestId.isEmpty ? UUID().uuidString : requestId],
                          token: ctxToken(token))
    }

    static func contextPremiseHistory(token: String? = nil) async throws -> [String: Any] {
        try await request("/v1/context/premise/history", token: ctxToken(token))
    }

    static func contextPremiseUndo(token: String? = nil) async throws -> [String: Any] {
        try await request("/v1/context/premise/undo", method: "POST",
                          body: [:], token: ctxToken(token))
    }

    /// 立即压缩（同样只出算力）：`requestId` 语义与 `contextPremiseRebuild` 一致。
    static func contextCompress(token: String? = nil, requestId: String = "") async throws -> [String: Any] {
        // requestId 语义与 `contextPremiseRebuild` 完全一致：空串 → 每次新的 UUID。
        try await request("/v1/context/compress", method: "POST",
                          body: ["requestId": requestId.isEmpty ? UUID().uuidString : requestId],
                          token: ctxToken(token))
    }

    static func contextLast(token: String? = nil) async throws -> [String: Any] {
        try await request("/v1/context/last", token: ctxToken(token))
    }

    /// 长按气泡「记忆」：标记这条消息为重要记忆。
    @discardableResult
    static func contextMark(token: String? = nil, msg: String,
                            personaID: String? = nil) async throws -> [String: Any] {
        var body: [String: Any] = ["msg": msg]
        if let pid = personaID, !pid.isEmpty { body["persona_id"] = pid }
        return try await request("/v1/context/mark", method: "POST",
                                 body: body, token: ctxToken(token))
    }

    /// 长按气泡「回溯」：还原这条消息当时的上下文。
    static func contextRecall(token: String? = nil, msg: String) async throws -> [String: Any] {
        let enc = msg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? msg
        return try await request("/v1/context/recall?msg=\(enc)", token: ctxToken(token))
    }
}

// MARK: - 连接器（2027-01-02，米家扫码绑定 + Zepp Life 健康绑定）
//
// 全部走服务端代理（`/v1/connector/*`，Bearer）：小米/Zepp 的凭据只存服务端，
// 客户端不接触任何小米账号凭据。AI 控制工具（mi_control / mi_read）由服务端在
// 聊天 tools 里执行，客户端不需要也**不该**改聊天 tools 逻辑；`miControl` 仅留
// 一条客户端直调通道给「连接器」页的设备卡做手动测试用。

extension APIClient {
    /// 统一解析信封：服务端有的接口回 `{code, data}`，有的直接顶层给字段，两种都兼容。
    private static func connectorData(_ json: [String: Any]) -> [String: Any] {
        (json["data"] as? [String: Any]) ?? json
    }

    /// 米家设备（服务端按绑定账号拉 `device_list` 后下发；`allowed` = 在 AI 白名单里）。
    struct MiConnectorDevice: Identifiable, Equatable {
        let did: String
        let name: String
        let model: String
        let allowed: Bool
        var id: String { did }
    }

    /// `GET /v1/connector/status`：两卡初始态。
    struct ConnectorStatus {
        var miBound = false
        var miUserId = ""
        var zeppBound = false
        var zeppAccount = ""
    }

    /// `POST /v1/connector/mi/qr/start`：出码（`qrUrl` 是要用扫码 App 打开的确认 URL）。
    struct MiQrStart {
        let qrUrl: String
        let pollToken: String
        let expiresIn: Int
    }

    enum MiQrPollState: String {
        case waiting, scanned, confirmed, expired
        case unknown
    }

    struct MiQrPoll {
        let state: MiQrPollState
        let devices: [MiConnectorDevice]
    }

    /// Zepp Life 一天的健康摘要。
    struct ZeppDay: Identifiable {
        let date: String
        let steps: Int
        let sleepHours: Double
        let restingHr: Int
        var id: String { date }
    }

    // MARK: 状态

    static func connectorStatus(token: String? = nil) async throws -> ConnectorStatus {
        let json = try await request("/v1/connector/status", token: ctxToken(token))
        let d = connectorData(json)
        let mi = (d["mi"] as? [String: Any]) ?? [:]
        let zepp = (d["zepp"] as? [String: Any]) ?? [:]
        func flag(_ src: [String: Any], _ keys: [String]) -> Bool {
            for k in keys {
                if let v = src[k] as? Bool { return v }
                if let v = src[k] as? String { return v == "1" || v.lowercased() == "true" }
            }
            return false
        }
        return ConnectorStatus(
            miBound: flag(mi, ["bound", "bound_bind", "is_bound"]),
            miUserId: (mi["user_id"] as? String) ?? (mi["userId"] as? String) ?? (mi["account"] as? String) ?? "",
            zeppBound: flag(zepp, ["bound", "is_bound"]),
            zeppAccount: (zepp["account"] as? String) ?? (zepp["user_id"] as? String) ?? ""
        )
    }

    // MARK: 米家（扫码，零密码）

    static func miQrStart(token: String? = nil) async throws -> MiQrStart {
        let json = try await request("/v1/connector/mi/qr/start", method: "POST",
                                     body: [:], token: ctxToken(token))
        let d = connectorData(json)
        let qr = (d["qrUrl"] as? String) ?? (d["qr_url"] as? String) ?? ""
        let poll = (d["pollToken"] as? String) ?? (d["poll_token"] as? String) ?? ""
        guard !qr.isEmpty, !poll.isEmpty else {
            throw APIError.decode((json["msg"] as? String) ?? "出码失败")
        }
        return MiQrStart(
            qrUrl: qr,
            pollToken: poll,
            expiresIn: (d["expiresIn"] as? Int) ?? (d["expires_in"] as? Int) ?? 300
        )
    }

    /// 每 2 秒一次轮询。`pollToken` 走 query 的 `token` 参数（服务端契约），登录态仍是 Bearer。
    static func miQrPoll(token: String? = nil, pollToken: String) async throws -> MiQrPoll {
        let enc = pollToken.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? pollToken
        let json = try await request("/v1/connector/mi/qr/poll?token=\(enc)", token: ctxToken(token))
        let d = connectorData(json)
        let raw = ((d["state"] as? String) ?? (json["state"] as? String) ?? "").lowercased()
        let state = MiQrPollState(rawValue: raw) ?? .unknown
        return MiQrPoll(state: state, devices: parseMiDevices(connectorData(json)))
    }

    /// 绑定账号下的设备列表（`allowed` = 白名单勾选态）。
    static func miDevices(token: String? = nil) async throws -> [MiConnectorDevice] {
        let json = try await request("/v1/connector/mi/devices", token: ctxToken(token))
        return parseMiDevices(connectorData(json))
    }

    /// 白名单：勾选变化即整表 POST（服务端全量覆盖，客户端不做 diff）。
    @discardableResult
    static func miWhitelist(token: String? = nil, dids: [String]) async throws -> [String: Any] {
        try await request("/v1/connector/mi/whitelist", method: "POST",
                          body: ["dids": dids], token: ctxToken(token))
    }

    /// AI 控制通道（服务端执行；客户端 UI 不依赖它，仅供设备卡手动验证）。
    @discardableResult
    static func miControl(token: String? = nil, did: String, action: String,
                          params: [String: Any] = [:]) async throws -> [String: Any] {
        try await request("/v1/connector/mi/control", method: "POST",
                          body: ["did": did, "action": action, "params": params],
                          token: ctxToken(token))
    }

    static func miUnbind(token: String? = nil) async throws {
        _ = try await request("/v1/connector/mi/unbind", method: "POST",
                              body: [:], token: ctxToken(token))
    }

    // MARK: Zepp Life（账密，无扫码可用）

    /// 绑定成功返回的 `data` 里可能带昨日预览（`preview`），有就透传给调用方。
    @discardableResult
    static func zeppBind(token: String? = nil, account: String,
                         password: String) async throws -> [String: Any] {
        try await request("/v1/connector/zepp/bind", method: "POST",
                          body: ["account": account, "password": password],
                          token: ctxToken(token))
    }

    /// 近 N 天健康数据（每天一行：日期 · 步数 · 睡眠时长 · 静息心率）。
    static func zeppHealth(token: String? = nil, days: Int = 7) async throws -> [ZeppDay] {
        let json = try await request("/v1/connector/zepp/health?days=\(days)", token: ctxToken(token))
        let d = connectorData(json)
        let list = (d["days"] as? [Any]) ?? (d["items"] as? [Any]) ?? (d["list"] as? [Any]) ?? []
        var out: [ZeppDay] = []
        for item in list {
            guard let day = item as? [String: Any] else { continue }
            let date = (day["date"] as? String) ?? (day["date_time"] as? String) ?? ""
            guard !date.isEmpty else { continue }
            let steps = (day["steps"] as? Int) ?? (day["stp"] as? Int)
                ?? ((day["steps"] as? Double).map(Int.init)) ?? 0
            let sleep = (day["sleep_hours"] as? Double) ?? (day["sleepHours"] as? Double)
                ?? (day["sleep_h"] as? Double)
                ?? ((day["sleep_minutes"] as? Double).map { $0 / 60 }) ?? 0
            let rhr = (day["resting_hr"] as? Int) ?? (day["rhr"] as? Int)
                ?? ((day["resting_hr"] as? Double).map(Int.init)) ?? 0
            out.append(ZeppDay(date: date, steps: steps, sleepHours: sleep, restingHr: rhr))
        }
        return out
    }

    static func zeppUnbind(token: String? = nil) async throws {
        _ = try await request("/v1/connector/zepp/unbind", method: "POST",
                              body: [:], token: ctxToken(token))
    }

    // MARK: 解析

    private static func parseMiDevices(_ d: [String: Any]) -> [MiConnectorDevice] {
        let list = (d["devices"] as? [Any]) ?? (d["list"] as? [Any]) ?? []
        var out: [MiConnectorDevice] = []
        for item in list {
            guard let dev = item as? [String: Any] else { continue }
            let did = (dev["did"] as? String) ?? String((dev["did"] as? Int) ?? 0)
            guard !did.isEmpty, did != "0" else { continue }
            let name = (dev["name"] as? String) ?? "未命名设备"
            let model = (dev["model"] as? String) ?? ""
            let allowed: Bool = {
                for k in ["allowed", "whitelisted", "in_whitelist", "ai_allowed"] {
                    if let v = dev[k] as? Bool { return v }
                    if let v = dev[k] as? String { return v == "1" || v.lowercased() == "true" }
                }
                return false
            }()
            out.append(MiConnectorDevice(did: did, name: name, model: model, allowed: allowed))
        }
        return out
    }
}
