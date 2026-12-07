import Foundation
import UIKit

/// 服务端主动消息轮询。
///
/// 接口（101 `aevis_proactive.py`）：
///   GET  /v1/proactive/pending  Bearer → `{ok:1, items:[{id, persona_id, text, at}]}`
///   POST /v1/proactive/ack      Bearer `{ids:[...]}` → `{ok:1}`
///
/// 只在前台跑：进前台立即拉一次 + 每 60 秒一次；进后台停掉，省电。
/// 拉到新消息 → 本地通知（App 活着时立刻能看到）+ 未读 +1 → 立刻 ack。
@MainActor
final class ProactiveCenter: ObservableObject {
    static let shared = ProactiveCenter()

    private var timer: Timer?
    private var polling = false
    /// 已处理过的最大消息 id（服务端自增 id），避免同一个 id 重复通知。
    private let lastSeenKey = "aevisLastSeenProactiveID"
    static let interval: TimeInterval = 60

    /// 进前台调用；重复调用幂等。
    func start() {
        installTimerIfNeeded()
        Task { await poll() }
    }

    /// 进后台调用。
    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func installTimerIfNeeded() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { _ in
            Task { @MainActor in
                await ProactiveCenter.shared.poll()
            }
        }
    }

    func poll() async {
        guard !polling else { return }
        guard let token = Session.shared.token, !token.isEmpty else { return }
        polling = true
        defer { polling = false }

        do {
            let items = try await APIClient.proactivePending(token: token)
            guard !items.isEmpty else { return }

            let lastSeen = UserDefaults.standard.integer(forKey: lastSeenKey)
            let fresh = items.filter { $0.id > lastSeen }.sorted { $0.id < $1.id }
            guard !fresh.isEmpty else { return }

            let personas = LocalStore.loadPersonas()
            // 先累计未读，再把最终总角标挂到每条通知上。
            var unread: [String: Int] = [:]
            for item in fresh {
                unread[item.personaID, default: 0] += 1
            }
            var total = 0
            for (pid, add) in unread {
                let n = LocalStore.unread(pid) + add
                LocalStore.setUnread(pid, n)
                total += n
            }

            for item in fresh {
                let name = personas.first(where: { $0.id == item.personaID })?.name ?? "TA"
                PushCenter.shared.notify(title: name, body: item.text,
                                         personaID: item.personaID,
                                         personaName: name, badge: total)
            }

            if let maxID = fresh.last?.id {
                UserDefaults.standard.set(maxID, forKey: lastSeenKey)
            }
            try? await APIClient.proactiveAck(ids: fresh.map(\.id), token: token)
            NSLog("[Proactive] 收到 \(fresh.count) 条主动消息，已通知并 ack")
        } catch {
            // 网络抖动不打断：60 秒后下一轮自己重试。
            NSLog("[Proactive] pending 失败：\(error.localizedDescription)")
        }
    }
}
