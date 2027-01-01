import Foundation
import CryptoKit
import Combine
import CoreFoundation

// MARK: - 服务器签名

/// 服务端下发数据的 HMAC-SHA256 校验（`/v1/app/gate`、`/v1/app/config`、本地硬缓存共用）。
///
/// 契约（与后端 `srv_edit/_sig_ref.py` 必须**逐字节**一致，别单方面改）：
/// ```
/// canonical = json.dumps(data_without_sig, sort_keys=True,
///                        separators=(",", ":"), ensure_ascii=False)
/// sig       = hmac_sha256(key, canonical.encode("utf-8")).hexdigest()   # 小写
/// ```
/// 难点在 canonical：Python 与 Swift 的 JSON 序列化默认行为不一致，
/// 所以这里**自己写**一个 canonical 序列化器，而不是复用 `JSONSerialization`：
/// - 键按 Unicode 码位升序（`sort_keys=True` 的效果）；
/// - `,` `:` 做分隔符，**没有空格**（`separators=(",", ":")`）；
/// - 布尔输出 `true` / `false`，**不能**走 NSNumber 分支（会变成 `1` / `0`，签名必错）；
/// - 整数输出不带小数点，浮点用最短往返表示（Swift 的 `Double.description` 与 Python `repr` 同口径）；
/// - 非 ASCII 字符**原样输出**，不转 `\uXXXX`（`ensure_ascii=False`）。
enum AppSignature {

    /// ⚠️⚠️ 占位阶段：**必须等后端 `srv_edit/_sig_ref.py` 交付后填进来**，两边一字不差。
    ///
    /// 为空时 `verify(...)` 一律放行 —— 这是刻意的：
    /// 后端签名接口还没上线就把校验打开，等于把所有用户挡在门外（而且拦的是唯一入口）。
    /// 后端上线、key 填上之后，`verify` 自动变成强校验，**客户端无需再改一行**。
    ///
    /// 注意：key 内置在二进制里，它防的是「中间人改包 + 本地文件被改」，
    /// 不是防逆向（有越狱设备的攻击者能扒出来）。这是客户端校验的固有上限，别指望更多。
    static let hmacKey = ""

    /// 校验是否真的在生效（key 非空）。给日志 / 状态页显示用。
    static var enforced: Bool { !hmacKey.isEmpty }

    // MARK: - 规范化

    /// Foundation 对象 → Python `json.dumps(..., sort_keys=True, separators=(",",":"), ensure_ascii=False)` 等价串。
    static func canonical(_ value: Any) -> String {
        if value is NSNull { return "null" }
        if let n = value as? NSNumber {
            // CFBoolean 必须先判：`NSNumber(value: true) as? Bool` 能过，
            // 但直接按数字输出会得到 "1"，与 Python 的 "true" 不符。
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            if CFNumberIsFloatType(n) {
                let d = n.doubleValue
                if !d.isFinite { return "null" }
                // Swift 的 Double.description 是「最短可往返」表示，与 Python repr 一致：
                // 1.0 → "1.0"、0.1 → "0.1"、1e-07 → "1e-07"。
                return String(d)
            }
            return String(n.int64Value)
        }
        if let s = value as? String { return quote(s) }
        if let b = value as? Bool { return b ? "true" : "false" }
        if let a = value as? [Any] {
            return "[" + a.map(canonical).joined(separator: ",") + "]"
        }
        if let o = value as? [String: Any] {
            let keys = o.keys.sorted()
            var parts: [String] = []
            parts.reserveCapacity(keys.count)
            for k in keys {
                parts.append(quote(k) + ":" + canonical(o[k] ?? NSNull()))
            }
            return "{" + parts.joined(separator: ",") + "}"
        }
        return "null"
    }

    /// JSON 字符串字面量。转义集合严格按 Python 的 `json.encoder.py_encode_basestring`：
    /// `"` `\` 和 C0 控制字符转义，其余（含 `/`、中文、emoji）**原样**。
    static func quote(_ s: String) -> String {
        var out = "\""
        out.reserveCapacity(s.count + 2)
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 {
                    out += String(format: "\\u%04x", u.value)
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        out += "\""
        return out
    }

    // MARK: - HMAC

    /// `HMAC-SHA256(key, message)` → 小写 hex。key 为空时返回空串（调用方据此跳过校验）。
    static func hex(_ message: String, key: String = AppSignature.hmacKey) -> String {
        guard !key.isEmpty,
              let k = key.data(using: .utf8),
              let m = message.data(using: .utf8) else { return "" }
        let mac = HMAC<SHA256>.authenticationCode(for: m, using: SymmetricKey(data: k))
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    /// 校验一个**已摊平的信封对象**（可含 `data` 子对象）。
    ///
    /// 放行条件（任一）：
    /// 1. 内置 key 还没配置（占位阶段，见 `hmacKey` 注释）；
    /// 2. 服务端没下发 `sig`（后端签名尚未上线）；
    /// 3. 签名一致。
    ///
    /// 只有「key 已配置 + 服务端给了 sig + 算出来不一样」才返回 false —— 这才是真篡改。
    static func verify(payload: [String: Any]) -> Bool {
        guard enforced else { return true }
        guard let sig = (payload["sig"] as? String)?.lowercased(), !sig.isEmpty else { return true }
        // 签的是「不含 sig 的原始 data」，`sig_at` / `ttl` 留在被签内容里。
        var body = payload
        body.removeValue(forKey: "sig")
        let expect = hex(canonical(body))
        guard !expect.isEmpty else { return false }
        return constantTimeEquals(expect, sig)
    }

    /// 定长比较，避免按字节提前返回泄漏「前几位对了几位」。
    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}

// MARK: - 线程安全的网络 / 门禁状态

/// `APIClient` 在后台线程也要读这些值，不能碰 `@MainActor` 的 `AppGate`。
///
/// 语义分开，别混：
/// - `online`  = 上一次网络交互**真的收到了 HTTP 响应**。断了 → 离线只读骨架（禁写）。
/// - `allowed` = 门禁放行（`/v1/app/gate` 回了 `allow=true`）。false → 整个业务界面进不去。
///
/// `online` 乐观初值 true：冷启动第一个请求还没回来时不能把所有写操作都拦掉，
/// 否则「首次启动 + 快速点一个按钮」会莫名报离线。真离线会在第一个请求全线路失败时置 false。
enum NetState {
    private static let lock = NSLock()
    private static var onlineStorage = true
    private static var allowedStorage = false

    static var isOnline: Bool {
        lock.lock(); defer { lock.unlock() }
        return onlineStorage
    }

    static var isAllowed: Bool {
        lock.lock(); defer { lock.unlock() }
        return allowedStorage
    }

    static func setOnline(_ value: Bool) {
        lock.lock()
        let changed = onlineStorage != value
        onlineStorage = value
        lock.unlock()
        if changed { NotificationCenter.default.post(name: .aevisNetStateChanged, object: nil) }
    }

    static func setAllowed(_ value: Bool) {
        lock.lock()
        let changed = allowedStorage != value
        allowedStorage = value
        lock.unlock()
        if changed { NotificationCenter.default.post(name: .aevisGateChanged, object: nil) }
    }
}

extension Notification.Name {
    /// 门禁状态变了（放行 / 拦截）。UI 用它即时收掉或放出主界面。
    static let aevisGateChanged = Notification.Name("aevis.gate.changed")
    /// 在线 / 离线切换。用于「离线只读骨架」提示条。
    static let aevisNetStateChanged = Notification.Name("aevis.net.state.changed")
}

// MARK: - 信封解析（非 actor 隔离，任何线程都能调）

/// `/v1/app/*` 的响应解析工具。
///
/// 单独拎出来而不是挂在 `AppGate` 上：`AppGate` 是 `@MainActor`，它的 static 成员
/// 也带 actor 隔离 —— 而 `AevisHosts`（后台线程、在 `refresh()` 里）也要解信封，
/// 挂过去就得加 `await`，等于为了一个纯函数白白跳一次 actor。
enum AppJSON {
    /// 信封解开：`request` 已把 `data` 的键补到顶层，但字段也可能只在 `data` 里。
    static func unwrap(_ json: [String: Any]) -> [String: Any] {
        if let d = json["data"] as? [String: Any] { return d }
        return json
    }

    /// 宽松布尔：真 bool / `1`-`0` / `"true"`-`"false"`。
    ///
    /// 与 `AppUpdateCenter.boolValue` 同口径但**方向相反**：这里读的是 `allow` / 开关，
    /// 读错的后果是「该拦的没拦」，所以宁可严 —— 拿不到明确 true 就当没有。
    static func bool(_ any: Any?) -> Bool {
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber { return n.boolValue }
        if let s = any as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return t == "true" || t == "1" || t == "yes"
        }
        return false
    }
}

// MARK: - 门禁

/// 启动门禁 + 功能开关热更新（「空壳 App + 服务器最大权限」的核心）。
///
/// 设计原则（用户原话：「App 就是个空壳，一切听服务器的」）：
/// 1. **没有 `allow==true` 就不让进**。断网、超时、HTTP 非 200、签名不过，
///    一律落到「需要联网」占位页。**没有任何本地缓存可以放行** —— 这条是硬要求，
///    别为了「离线可用」在这里加 `if let cached {...}`，那等于把门禁拆了。
/// 2. **开关即时生效**：冷启动、每 5 分钟、每次回前台各拉一次
///    `/v1/app/config` 的 `features`，页面读同一个 `AevisHosts.featureEnabled`。
/// 3. **进入之后**服务器把 `allow` 改成 false → 立刻回占位页（服务器最大权限）。
///    只有「网络失败」才网开一面：已在用的人不该因为一次抖动被踢出去，
///    此时降级成「离线只读骨架」（`NetState.isOnline = false`，写操作全部拒绝）。
@MainActor
final class AppGate: ObservableObject {
    static let shared = AppGate()

    /// 门禁三态。`blocked` 带文案，直接上屏。
    enum Phase: Equatable {
        case checking
        case blocked(reason: String, detail: String)
        case ready
    }

    @Published private(set) var phase: Phase = .checking
    /// 服务端下发的维护公告（`allow=true` 时也可能有，主界面顶部展示）。
    @Published private(set) var maintenanceText: String = ""
    /// 服务端维护开关（`maintenance=true`）。为真时**整页拦截**，与 allow 无关：
    /// 用户要求「维修期间只能停在维修页，不能缩起来、不能进 App」。—— 2026-12-05
    @Published private(set) var maintenance: Bool = false
    /// 功能开关版本号：每次 `/v1/app/config` 刷完 +1，让观察它的视图重绘。
    /// （`AevisHosts` 是纯 static，没有 `objectWillChange`，只能靠这个信号。）
    @Published private(set) var featuresTick: Int = 0
    /// 在线状态镜像（来源是 `NetState`，这里只负责让 SwiftUI 刷新）。
    @Published private(set) var online: Bool = NetState.isOnline
    /// 全局轻提示（离线点了写操作之类）。由 `AevisApp` 根视图挂一个 toast。
    @Published var toast: String?

    /// 两次刷新的最小间隔。回前台很频繁（锁屏、切 App 都算），不节流会把接口打爆。
    static let minRefreshInterval: TimeInterval = 60
    /// 后台定时刷新周期（用户要求：每 5 分钟）。
    /// 2026-12-06 用户要求：功能开关 / 更新 / 封锁都靠轮询，10–20 秒一次。
    /// 之前是 5 分钟，后台把功能关掉后用户还能继续用很久 —— 不符合「检测到关闭就直接关」。
    static let backgroundRefreshInterval: TimeInterval = 15

    private var lastRefresh: Date = .distantPast
    private var ticker: Task<Void, Never>?
    private var started = false

    private init() {}

    // MARK: - 对外状态

    /// 唯一给 UI 用的判定：true 才允许渲染任何业务页面。
    var allowed: Bool {
        if case .ready = phase { return true }
        return false
    }

    /// 当前版本的展示串（`2.20`），gate / config 都要带。
    static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.0.0"
    }

    static var appBuild: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0"
    }

    // MARK: - 启动

    /// 冷启动入口：先过门禁，过了才拉配置 + 起定时器。
    /// 顺序不能反 —— `/v1/app/config` 的落盘受「在线」约束，而「在线」由第一个成功请求确立。
    func bootstrap() async {
        guard !started else { return }
        started = true
        observeNetState()
        await refresh(force: true)
        guard allowed else { return }
        await refreshFeatures()
        startTicker()
    }

    /// 占位页「重试」按钮。强制忽略节流。
    func retry() async {
        phase = .checking
        await refresh(force: true)
        guard allowed else { return }
        await refreshFeatures()
        if ticker == nil { startTicker() }
    }

    /// 回前台调用。受 `minRefreshInterval` 节流。
    func refreshIfNeeded() async {
        guard allowed else {
            // 还没放行过（占位页挂着）：用户切回来就当作一次重试，但同样要节流，
            // 否则「切来切去」会把 gate 打成高频轮询。
            await refresh(force: false)
            return
        }
        await refresh(force: false)
        await refreshFeatures()
    }

    // MARK: - gate

    private func refresh(force: Bool) async {
        if !force, Date().timeIntervalSince(lastRefresh) < Self.minRefreshInterval { return }
        lastRefresh = Date()

        let ver = Self.appVersion.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? Self.appVersion
        let path = "/v1/app/gate?platform=ios&version=\(ver)&build=\(Self.appBuild)&channel=beta"

        do {
            let json = try await APIClient.request(path, token: Session.shared.token)
            NetState.setOnline(true)
            let payload = AppJSON.unwrap(json)

            // 签名不过 = 有人在中间改包，一律拦截（key 未配置时 verify 恒 true，见 AppSignature）
            guard AppSignature.verify(payload: payload) else {
                NSLog("[AppGate] gate 签名校验失败，拦截")
                block(reason: "需要联网",
                      detail: "服务器响应校验失败。请检查网络后重试；若持续出现，请更新到最新版本。")
                return
            }

            maintenanceText = (payload["maintenance_text"] as? String)
                ?? (payload["notice_text"] as? String)
                ?? ""

            // 2026-12-05：维护开关优先于 allow。维护期间一律拦截，且没有任何"进 App"的路径。
            maintenance = AppJSON.bool(payload["maintenance"])
            if maintenance {
                let detail = maintenanceText.isEmpty
                    ? "服务器正在维修，请稍后重试。"
                    : maintenanceText
                NSLog("[AppGate] 维护中，整页拦截")
                block(reason: "服务器正在维修", detail: detail)
                return
            }

            guard AppJSON.bool(payload["allow"]) else {
                let detail = maintenanceText.isEmpty
                    ? ((payload["msg"] as? String) ?? "服务器暂时不允许这台设备使用，请稍后再试。")
                    : maintenanceText
                NSLog("[AppGate] gate 未放行（allow!=true）")
                block(reason: "服务暂时不可用", detail: detail)
                return
            }

            phase = .ready
            NetState.setAllowed(true)
        } catch {
            if allowed {
                // 已经在用：一次网络抖动不踢人，降级为离线只读骨架（见类型注释第 3 条）
                NetState.setOnline(false)
                NSLog("[AppGate] gate 刷新失败，保留已放行状态：\(error.localizedDescription)")
            } else {
                // 云端兜底公告（2027-01-01）：自家 API 网络级全挂（连不上/超时，不是业务错误，
                // 走到这里必然是线路级失败 —— 业务错误在上层就 throw 了）时，
                // 试着从 WorkBuddy 云服务域名读「服务器维护中」说明；读到就走现有维护拦截页，
                // 读不到保持现状静默（兜底源自己挂了不再造新故障）。
                if let fb = await GateStatus.fetchMaintenanceNotice() {
                    NSLog("[AppGate] 使用云端兜底维护公告")
                    block(reason: fb.title.isEmpty ? "服务器正在维修" : fb.title,
                          detail: fb.body.isEmpty ? "服务器正在维修，请稍后重试。" : fb.body)
                    return
                }
                block(reason: "需要联网",
                      detail: "无法连接服务器（\(error.localizedDescription)）。\nAevis 需要联网才能使用，请检查网络后重试。")
            }
        }
    }

    private func block(reason: String, detail: String) {
        phase = .blocked(reason: reason, detail: detail)
        NetState.setAllowed(false)
        // 拦截时把内存里的开关表清掉：放行后重新拉，避免带着旧开关闪一下。
        featuresTick &+= 1
    }

    // MARK: - config / 功能开关

    /// 拉 `/v1/app/config`（线路 + features），失败静默保留旧值。
    func refreshFeatures() async {
        await AevisHosts.refresh()
        // 顺带拉一次**全量**配置快照（/v1/app/bootstrap：开关 / 维护 / 更新 / 热配置全在里面），
        // 冷启动首帧就能拿到最新的一版；轮询本身由 AppBootstrap 自己管。
        await AppBootstrap.shared.refreshNow()
        featuresTick &+= 1
        if !AevisHosts.maintenanceText.isEmpty {
            maintenanceText = AevisHosts.maintenanceText
        }
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                // `try?` + 显式 sleep：被 cancel 时 sleep 抛错退出循环，不空转
                try? await Task.sleep(nanoseconds: UInt64(Self.backgroundRefreshInterval * 1_000_000_000))
                if Task.isCancelled { return }
                guard let self else { return }
                await self.refresh(force: true)
                if self.allowed { await self.refreshFeatures() }
            }
        }
    }

    private func observeNetState() {
        // 返回的 token 故意丢弃：`AppGate.shared` 与进程同寿命，没必要反注册
        _ = NotificationCenter.default.addObserver(
            forName: .aevisNetStateChanged, object: nil, queue: .main
        ) { [weak self] _ in
            // 通知在任意线程发，回到主线程改 @Published
            Task { @MainActor in
                guard let self else { return }
                let online = NetState.isOnline
                guard self.online != online else { return }
                self.online = online
                // 掉线时提示一次：用户点任何写操作都会被网络层拒绝，
                // 提前说清楚「现在是只读骨架」，比他在五个页面各撞一次墙好。
                if !online { self.toast = "网络连接已断开，当前只能查看已缓存的内容。" }
            }
        }
    }
}
