import Foundation
import UIKit

/// 服务端主动消息轮询。
///
/// 接口（101 `aevis_proactive.py`）：
///   GET  /v1/proactive/pending  Bearer → `{ok:1, items:[{id, persona_id, text, at}]}`
///   POST /v1/proactive/ack      Bearer `{ids:[...]}` → `{ok:1}`
///
/// 前台立即拉一次 + 每 60 秒一次；开了「后台保持在线」时后台每 20 秒一次
/// （静音保活让进程持续存活，这个定时器在后台照常触发），关掉则进后台 stop()。
/// 拉到新消息 → 本地通知 + 未读 +1 → 立刻 ack。
@MainActor
final class ProactiveCenter: ObservableObject {
    static let shared = ProactiveCenter()

    private var timer: Timer?
    private var polling = false
    private var backgroundMode = false
    /// 已处理过的最大消息 id（服务端自增 id），避免同一个 id 重复通知。
    private let lastSeenKey = "aevisLastSeenProactiveID"
    /// 服务端「有未读」指令（bootstrap 2 秒一次）的去重/限频状态（2026-12-14）。
    private var lastHintAt: TimeInterval = 0
    private var lastHintLatest = 0

    /// 主动消息已写进本地会话时广播；userInfo["pid"] = 角色 id。
    /// ChatView 监听它，正开着这个会话就把新消息接进列表（否则要退出重进才看得到）。
    static let arrived = Notification.Name("aevisProactiveArrived")

    static let foregroundInterval: TimeInterval = 60
    /// 后台轮询间隔（2026-12-14：300 秒 → 20 秒）。
    /// 静音保活让 App 在后台保持运行，定时器才能真正跑起来；20 秒足够「及时提醒」，
    /// 一次 pending 请求很小，耗电/流量可控。超过 20 秒没回包时 `polling` 会挡住重入。
    static let backgroundInterval: TimeInterval = 20

    /// 用户可在「设置 → 连接器中心」关闭「主动感知」（2026-12-31，build 182）。
    /// 默认开启；关闭后不再轮询 / 接收服务端主动消息。
    static let enabledChanged = Notification.Name("aevisProactiveEnabledChanged")

    nonisolated static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: "aevisProactiveOn") == nil { return true }
        return UserDefaults.standard.bool(forKey: "aevisProactiveOn")
    }

    /// 进前台 / 后台调用；`background` 决定轮询间隔，重复调用幂等。
    func start(background: Bool = false) {
        guard Self.isEnabled else { stop(); return }
        if timer == nil || backgroundMode != background {
            backgroundMode = background
            installTimer()
        }
        Task { await poll() }
    }

    /// 关掉后台保活或进后台但未开启保活时调用。
    func stop() {
        timer?.invalidate()
        timer = nil
        backgroundMode = false
    }

    private func installTimer() {
        timer?.invalidate()
        let interval = backgroundMode ? Self.backgroundInterval : Self.foregroundInterval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            Task { @MainActor in
                await ProactiveCenter.shared.poll()
            }
        }
        NSLog("[Proactive] 轮询间隔 \(Int(interval))s（\(backgroundMode ? "后台" : "前台")）")
    }

    /// 服务端下发「有主动消息」指令（随 2 秒一次的 `/v1/app/bootstrap` 带回来的
    /// `proactive:{unread, latest}`，见 `AppBootstrap.fetchOnce`）。
    ///
    /// - 有新 id：立刻 `poll()` 去拉 `/v1/proactive/pending`（最多 3 秒触发一次）；
    /// - 还是那批未读（比如刚才网络失败没 ack 成功）：每 15 秒重试一次；
    /// - unread == 0：清掉去重状态，等下一条。
    /// 这样用户在聊天页/别的页面时，新主动消息 2~4 秒内就能进来弹通知，不用等 60 秒定时器。
    func onHint(unread: Int, latest: Int) {
        guard Self.isEnabled else { return }
        if unread <= 0 {
            lastHintLatest = 0
            return
        }
        guard latest > 0 else { return }
        let now = Date().timeIntervalSince1970
        let isNew = latest != lastHintLatest
        if now - lastHintAt < 3 { return }
        if !isNew && now - lastHintAt < 15 { return }
        lastHintAt = now
        lastHintLatest = latest
        Task { await poll() }
    }

    func poll() async {
        guard Self.isEnabled else { return }
        guard !polling else { return }
        guard let token = Session.shared.token, !token.isEmpty else { return }
        polling = true
        defer { polling = false }

        do {
            let items = try await APIClient.proactivePending(token: token)
            guard !items.isEmpty else { return }

            let lastSeen = UserDefaults.standard.integer(forKey: lastSeenKey)
            let fresh = items.filter { $0.id > lastSeen }.sorted { $0.id < $1.id }
            if fresh.isEmpty {
                // 本地已经处理过（lastSeen 已更新）但服务端还没收到 ack —— 补一次 ack，
                // 否则服务端 unread 永远 >0、bootstrap 每 2 秒都在提示。
                try? await APIClient.proactiveAck(ids: items.map(\.id), token: token)
                return
            }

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
                // 2026-12-11 用户要求：**对方主动找你的话，聊天记录要在本地留存**。
                // 之前只发通知 + 加未读，打开会话是空的 —— 等于消息丢了。
                // 现在先把话写进本地会话，再通知；顺序很重要：先落盘，再去推通知，
                // 否则用户顺着通知点进来可能读不到那条。
                //
                // 2026-12-14：主动消息里可能带着「想和你一起听」的指令块
                // （`<listen_invite>{…}</listen_invite>`，见 `ListenInviteCard.swift`）。
                // 这里剥出来存进 `Msg.invite` → 聊天页渲染成卡片，通知正文也是人话不是 JSON。
                // TODO(后端)：`/v1/proactive/pending` 目前只有 `text`，后端把标记塞进 text 即可生效。
                let parsed = ListenInviteMarkup.split(item.text)
                var msg = Msg(role: "assistant", content: parsed.text)
                if let invite = parsed.invite { msg.invite = invite.encoded() }
                var conv = LocalStore.load(pid: item.personaID)
                conv.append(msg)
                LocalStore.save(pid: item.personaID, msgs: conv)
                LocalStore.notifyConvsChanged()

                // 正停在这个会话里的界面立刻接上（ChatView 监听这个通知）。
                NotificationCenter.default.post(name: Self.arrived,
                                                object: nil,
                                                userInfo: ["pid": item.personaID])

                // 优先用服务端下发的角色名，本地缓存只做兜底，最后才「TA」。
                let name = item.personaName.isEmpty
                    ? (personas.first(where: { $0.id == item.personaID })?.name ?? "TA")
                    : item.personaName
                // 纯邀请卡（正文空）时通知正文用卡片文案，别推一条空白通知
                var body = parsed.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if body.isEmpty, let invite = parsed.invite {
                    body = "想和你一起听《\(invite.songName)》"
                }
                PushCenter.shared.notify(title: name, body: body,
                                         personaID: item.personaID,
                                         personaName: name, badge: total)
            }

            if let maxID = fresh.last?.id {
                UserDefaults.standard.set(maxID, forKey: lastSeenKey)
            }
            // ack 所有拉到的未读（含 id <= lastSeen 的陈旧行），把服务端 unread 清零
            try? await APIClient.proactiveAck(ids: items.map(\.id), token: token)
            NSLog("[Proactive] 收到 \(fresh.count) 条主动消息，已通知并 ack")
        } catch {
            // 网络抖动不打断：下一轮定时器（前台 60 秒 / 后台 20 秒）自己重试。
            NSLog("[Proactive] pending 失败：\(error.localizedDescription)")
        }
    }
}
