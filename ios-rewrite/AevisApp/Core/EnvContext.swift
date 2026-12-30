import Foundation
import CoreLocation

/// 聊天环境快照（2026-12-10 2.70）：城市 / 天气 / 坐标 / 时间。
///
/// 用户反馈「AI 读取不了天气和位置」的根因：定位与天气只在主页用过，
/// 聊天请求的 system 里没有任何环境信息。这里把两者收成一个统一快照，
/// 主页和聊天页共用同一份缓存，聊天发送时按需附到 system 里。
struct EnvSnapshot: Equatable, Sendable {
    /// 城市名（wttr.in nearest_area；失败回落「南昌」）。
    var city: String
    var tempC: Int
    /// 中文天气描述（晴 / 多云 / 雨…）。
    var desc: String
    var lat: Double?
    var lon: Double?
    var at: Date
    /// true = 定位失败/被拒，天气按南昌估算。
    var approximate: Bool
    /// 是否已获得定位授权。
    var locationAuthorized: Bool

    /// 拼进聊天 system 的中文环境说明（**不含人设**，由调用方与人设空一行拼接）。
    ///
    /// 2026-12-30 修「聊着聊着时间段对不上 / 前头不搭后语」：
    /// 以前这里格式化的是快照时间 `at`（天气缓存 10 分钟、失败还会退回昨天落盘的旧快照，
    /// 甚至持久化跨天），于是 system 里写的「现在时间」可能是几小时前甚至昨天的 ——
    /// 上一轮说早上、下一轮又变晚上。**「现在时间」必须永远取发送这一刻的 Date()**，
    /// 天气/城市沿用快照没问题。
    var systemNote: String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        let place = city.isEmpty ? "用户所在城市" : city
        var lines: [String] = []
        lines.append("当前环境：\(place)，\(desc)，\(tempC)℃。现在时间：\(df.string(from: Date()))。用户所在地为\(place)。")
        if !locationAuthorized {
            lines.append("用户未授权定位，以下天气按南昌估算。")
        } else if approximate {
            lines.append("定位暂不可用，以下天气按南昌估算。")
        }
        return lines.joined(separator: "\n")
    }
}

/// 环境快照的单一入口（2.70）。
///
/// - 复用主页原有的「一次性定位」`OneShotLocation`（现在只此一份，HomeView 也调这里）；
/// - 快照缓存 10 分钟（与 `APIClient.weather` 的 TTL 对齐）；
/// - 聊天页用 `maxWait` 限时，**绝不因为天气把消息卡住**：超时就退回旧缓存 / 不带环境。
final class EnvContext: @unchecked Sendable {
    static let shared = EnvContext()

    /// 快照新鲜度窗口（秒）。
    private static let ttl: TimeInterval = 600
    private static let persistedKey = "aevis.env.snapshot.v1"

    private var cached: EnvSnapshot?

    private init() {
        cached = Self.loadPersisted()
    }

    /// 取当前环境。
    /// - 有新鲜缓存 → 立即返回；
    /// - 否则最多等 `maxWait` 秒：够快就返回新数据，慢了退回旧缓存（可能 nil）。
    /// - `allowPrompt`：是否允许弹定位权限框（主页 true；聊天发送 false，避免莫名其妙弹窗）。
    func snapshot(maxWait: TimeInterval = 1.5,
                  force: Bool = false,
                  allowPrompt: Bool = false) async -> EnvSnapshot? {
        if !force, let c = cached, Date().timeIntervalSince(c.at) < Self.ttl {
            return c
        }
        let previous = cached
        let wait = maxWait > 0 ? maxWait : 1.5
        let refreshTask = Task { await self.refresh(force: force, allowPrompt: allowPrompt) }
        let timeoutTask = Task { () -> EnvSnapshot? in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            return previous
        }
        let result = await withTaskGroup(of: EnvSnapshot?.self) { group in
            group.addTask { await refreshTask.value }
            group.addTask { await timeoutTask.value }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        refreshTask.cancel()
        timeoutTask.cancel()
        if let result { cached = result }
        return result ?? cached
    }

    /// 真正去定位 + 查天气。失败尽量退回缓存，返回 nil 表示彻底没有。
    private func refresh(force: Bool, allowPrompt: Bool) async -> EnvSnapshot? {
        let loc = OneShotLocation.shared
        let authorized = loc.isAuthorized
        var lat: Double?
        var lon: Double?
        var w: APIClient.WeatherNow?

        if let coord = await loc.currentCoordinate(timeout: 5, allowPrompt: allowPrompt) {
            lat = coord.latitude
            lon = coord.longitude
            w = try? await APIClient.weather(lat: coord.latitude, lon: coord.longitude, force: force)
        }
        if Task.isCancelled { return cached }

        var approximate = false
        if w == nil {
            w = try? await APIClient.weatherNanchang(force: force)
            approximate = true
        }
        if Task.isCancelled { return cached }
        guard let w else { return cached }

        let snap = EnvSnapshot(
            city: w.place.isEmpty ? (approximate ? "南昌" : "") : w.place,
            tempC: w.tempC,
            desc: w.descCN,
            lat: lat,
            lon: lon,
            at: Date(),
            approximate: approximate,
            locationAuthorized: authorized
        )
        cached = snap
        Self.persist(snap)
        return snap
    }

    // MARK: - 落盘（冷启动第一帧也有环境可用）

    private static func persist(_ s: EnvSnapshot) {
        var d: [String: Any] = [
            "city": s.city,
            "temp": s.tempC,
            "desc": s.desc,
            "at": s.at.timeIntervalSince1970,
            "approx": s.approximate,
            "auth": s.locationAuthorized,
        ]
        if let lat = s.lat { d["lat"] = lat }
        if let lon = s.lon { d["lon"] = lon }
        UserDefaults.standard.set(d, forKey: persistedKey)
    }

    private static func loadPersisted() -> EnvSnapshot? {
        guard let d = UserDefaults.standard.dictionary(forKey: persistedKey),
              let desc = d["desc"] as? String, !desc.isEmpty,
              let temp = d["temp"] as? Int else { return nil }
        return EnvSnapshot(
            city: (d["city"] as? String) ?? "",
            tempC: temp,
            desc: desc,
            lat: d["lat"] as? Double,
            lon: d["lon"] as? Double,
            at: Date(timeIntervalSince1970: (d["at"] as? Double) ?? 0),
            approximate: (d["approx"] as? Bool) ?? false,
            locationAuthorized: (d["auth"] as? Bool) ?? false
        )
    }
}

// MARK: - 一次性定位（只为环境快照）
//
// 从 HomeView 搬来（2.70），**全 App 只保留这一份 CLLocationManager**。
//
// - `requestLocation()` 只取一次坐标就停，不做持续定位（省电）；
// - `CLLocationManager` 必须在主线程创建并强引用着，否则回调不触发 —— 所以用单例，
//   不放在 View 的 `@State`（视图重建会重建 manager）；
// - 首次 `.notDetermined` 时先 `requestWhenInUseAuthorization()`，授权结果回来后**再** `requestLocation()`；
// - 5 秒超时兜底：用户不点弹窗 / 关掉定位服务时不会把 UI 卡住，直接返回 nil 交给调用方降级；
// - 坐标只保存在内存里（10 分钟），不写 UserDefaults、不上传，仅用于拼 wttr.in URL。
final class OneShotLocation: NSObject, CLLocationManagerDelegate {
    static let shared = OneShotLocation()

    private lazy var manager: CLLocationManager = {
        let m = CLLocationManager()
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyKilometer   // 只看城市天气，公里级足够且省电
        return m
    }()

    private var continuation: CheckedContinuation<CLLocationCoordinate2D?, Never>?
    private var timeoutTask: Task<Void, Never>?
    /// 本次请求的定位超时（授权解决后按它计时）
    private var activeTimeout: TimeInterval = 5
    /// 内存级缓存（10 分钟）：避免切 tab 回来重复定位、重复弹权限
    private var lastCoordinate: CLLocationCoordinate2D?
    private var lastAt: Date?

    /// 是否已授权定位（不弹框）。CLLocationManager 只在主线程访问，
    /// 非主线程调用时同步切到主线程读一次。
    var isAuthorized: Bool {
        func read() -> Bool {
            let s = manager.authorizationStatus
            return s == .authorizedWhenInUse || s == .authorizedAlways
        }
        if Thread.isMainThread { return read() }
        var ok = false
        DispatchQueue.main.sync { ok = read() }
        return ok
    }

    /// 取一次当前坐标。授权被拒 / 超时 / 定位失败都返回 nil，不抛错。
    /// - `allowPrompt = false`：未授权时**不弹权限框**，直接返回 nil（聊天发送用）。
    func currentCoordinate(timeout seconds: TimeInterval = 5,
                           allowPrompt: Bool = true) async -> CLLocationCoordinate2D? {
        if let c = lastCoordinate, let at = lastAt, Date().timeIntervalSince(at) < 600 {
            return c
        }
        if !allowPrompt, !isAuthorized { return nil }
        return await withCheckedContinuation { cont in
            DispatchQueue.main.async {
                // 已有请求在等：本次直接放弃（调用方会回落南昌），避免两次 requestLocation 抢回调
                guard self.continuation == nil else {
                    cont.resume(returning: nil)
                    return
                }
                self.continuation = cont
                self.activeTimeout = seconds

                switch self.manager.authorizationStatus {
                case .notDetermined:
                    // 等用户点系统权限弹窗：这里放宽到 20 秒（读弹窗要时间），
                    // 授权一回来会重置成 5 秒的「定位」超时，见 delegate。
                    self.startTimeout(max(seconds, 20))
                    self.manager.requestWhenInUseAuthorization()
                case .authorizedWhenInUse, .authorizedAlways:
                    self.startTimeout(seconds)
                    self.manager.requestLocation()
                default:
                    self.startTimeout(seconds)
                    self.finish(nil)                               // 已拒绝 / 受家长控制等
                }
            }
        }
    }

    // MARK: CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            guard continuation != nil else { return }
            manager.requestLocation()
            startTimeout(activeTimeout)  // 授权已解决，接下来只等定位本身（默认 5 秒）
        case .notDetermined:
            break                       // 首次设置 delegate 就会回调一次，等用户选择
        default:
            finish(nil)                 // denied / restricted：立刻降级到南昌
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        finish(locations.last?.coordinate)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(nil)
    }

    // MARK: 内部

    /// 统一收口：只 resume 一次 continuation，并清掉超时任务。
    private func finish(_ coord: CLLocationCoordinate2D?) {
        DispatchQueue.main.async {
            self.timeoutTask?.cancel()
            self.timeoutTask = nil
            if let c = coord {
                self.lastCoordinate = c
                self.lastAt = Date()
            }
            guard let cont = self.continuation else { return }
            self.continuation = nil
            cont.resume(returning: coord)
        }
    }

    private func startTimeout(_ seconds: TimeInterval) {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if Task.isCancelled { return }
            self?.finish(nil)
        }
    }
}
