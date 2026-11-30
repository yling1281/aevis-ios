import Foundation
import Network

/// 网络路径变化监听（2026-12-01）。
///
/// ## 为什么需要它
/// 用户实测（江西，WiFi=电信 / 流量=移动）：
/// - 电信到厦门同网约 20ms → 福建主库（`api.lingyan.cyou`）最快；
/// - 移动到厦门**跨网**稳定 80 多 ms，而到北京 BGP 只有 30ms。
///
/// 也就是说「最优线路」是随**网络类型**变的。而 App 原来的换线逻辑是
/// `slowThresholdMs = 3000`（连续 2 次超过 3 秒才换），80ms 永远够不着；
/// `orderedLines` 又把持久化的 `preferredLineID` 排第一 —— 于是用户在电信下
/// 成功用过福建，切到移动流量后就被钉死在 80ms 的福建上，北京 30ms 完全没人用。
///
/// **感知网络变化**是这件事的前提：路径变了就主动重测一次，而不是等它慢到 3 秒。
///
/// ## 回调策略（别改成"每次 pathUpdate 都回调"）
/// `NWPathMonitor` 的回调非常频繁（WiFi 信号强弱、接口增删都会触发），
/// 每次都重测 2-3 条线路的 ping 会把网络和 CPU 都打满。所以只在两种情况下回调：
/// 1. **接口类型发生变化**（`wifi` ↔ `cellular` ↔ `wiredEthernet`）——
///    这正是「最优线路」会变的场景；
/// 2. **从不可用恢复到可用**（断网 → 有网）—— 恢复后原来的首选可能已经不是最优。
///
/// 同类切换（两个 WiFi 之间漫游）不回调：线路质量通常不变，白测一轮没意义。
/// 首次拿到路径时也**不**回调 —— 那只是"启动时知道了自己是什么网"，
/// 不是"网络变了"，而且冷启动本来就会拉 gate + config 并测速一次。
enum NetPathMonitor {
    /// `NWPathMonitor` 必须被强引用住，否则 `start(queue:)` 之后立刻被释放，回调再也不来。
    private static var monitor: NWPathMonitor?
    /// 上一次的接口类型。`nil` = 上一次是不可用 / 还没有基线。
    private static var lastType: NWInterface.InterfaceType?
    /// 是否已经拿到过一次基线（首帧不回调，见类型注释）。
    private static var hasBaseline = false

    private static let lock = NSLock()

    /// 启动监听。**任何时刻最多只有一个 monitor**：
    /// 重复调用时先 `cancel()` 掉旧的再装新的（回调也换成最新的），
    /// 这样视图重建 / 多次 `.task` 不会累积出第二个监听源、不会重复回调。
    ///
    /// - Parameter onChange: 在主线程回调。参数是**新**的接口类型，`nil` 表示「恢复但拿不到类型」。
    static func start(onChange: @escaping (NWInterface.InterfaceType?) -> Void) {
        lock.lock()
        let previous = Self.monitor
        Self.monitor = nil
        // 基线也要重置：新回调需要重新拿到自己的第一次路径，不能继承旧 monitor 的基线
        lastType = nil
        hasBaseline = false
        lock.unlock()
        previous?.cancel()

        let monitor = NWPathMonitor()
        lock.lock()
        Self.monitor = monitor
        lock.unlock()

        // 专用串行队列：`pathUpdateHandler` 在这条队列上被调用，
        // 不能占用 main（它可能在 App 启动最忙的时候连续触发）。
        let queue = DispatchQueue(label: "cyou.lingyan.aevis.netpath", qos: .utility)

        monitor.pathUpdateHandler = { path in
            let satisfied = (path.status == .satisfied)
            // `.satisfied` 时取第一个可用接口类型；不可用时置 nil（只记状态，不回调）
            let type: NWInterface.InterfaceType? =
                satisfied ? path.availableInterfaces.first?.type : nil

            lock.lock()
            let hadBaseline = hasBaseline
            let previous = lastType
            lastType = type
            if satisfied { hasBaseline = true }
            lock.unlock()

            // 首帧只建基线，不回调（那不是"网络变了"）
            guard hadBaseline else { return }
            // 不可用：只更新状态，别在断网瞬间狂测
            guard let type else { return }
            // 同类型：不回调（漫游 / 信号强弱不改变最优线路）
            guard previous != type else { return }

            DispatchQueue.main.async { onChange(type) }
        }

        monitor.start(queue: queue)
    }

    /// 当前接口类型（`nil` = 未知 / 不可用）。给状态页 / 日志用。
    static var currentType: NWInterface.InterfaceType? {
        lock.lock()
        defer { lock.unlock() }
        return lastType
    }

    /// 给日志 / 界面用的中文名。
    static func name(_ type: NWInterface.InterfaceType?) -> String {
        guard let type else { return "未知" }
        switch type {
        case .wifi: return "WiFi"
        case .cellular: return "蜂窝"
        case .wiredEthernet: return "有线"
        case .loopback: return "本机"
        case .other: return "其它"
        default: return "其它"
        }
    }
}
