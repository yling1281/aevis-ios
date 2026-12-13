import Foundation
import SwiftUI

/// 本地人设 + 聊天记录的**上行同步**（2026-12-12，2.82）。
///
/// 用户原话：「还有那个全部的一个聊天记录和人设不会上传上。」
/// QQ 机器人跑在服务端，只读服务端的人设正文和 `chat_backup` 里的会话：
/// - 2.70 起人设彻底本地化（`local-*`），正文**从来没上过云** → 机器人在 QQ 里
///   只能用别的人设说话，用户看到的就是「人设没上传」；
/// - 聊天记录只有「发完消息」「删/清会话」两处会推，切人设、回前台都不推 →
///   用户在 QQ 里看到的永远是几天前的对话。
///
/// 分工（**别在这里另写一套 payload**）：
/// - 人设 → `APIClient.personaPrivatePush`（`POST /v1/persona/private`，后端靠 `id` 幂等 UPDATE）
/// - 聊天记录 → `CloudBackup.pushConvsThrowing`（`POST /v1/chat/backup`，整包覆盖）。
///   删会话「不回灌」的语义留在 `CloudBackup` 那一处，本类只是调用方。
///
/// 原则：
/// 1. **全异步**：所有推送都在 `Task` 里跑，主线程只做节流判断，聊天不卡。
/// 2. **不丢数据**：推送失败只记错误，绝不改本地；下次触发重推。
/// 3. **失败不静默**：`lastError` 落 `UserDefaults`，设置页显示真实原因
///    （`APIError.localizedDescription` → `userFacingMessage`，不许糊成「网络不太稳定」）。
@MainActor
final class PersonaCloudSync: ObservableObject {
    static let shared = PersonaCloudSync()

    /// 换账号通知的订阅句柄（单例常驻，不需要移除）。
    private var scopeObserver: NSObjectProtocol?

    private init() {
        let d = UserDefaults.standard
        lastAtText = d.string(forKey: Key.at) ?? ""
        syncedMsgs = d.integer(forKey: Key.msgs)
        syncedPersonas = d.integer(forKey: Key.personas)
        lastError = d.string(forKey: Key.error) ?? ""
        // 已成功推过的 pid 也要跨启动留着：否则重启后推一个人设就把「已同步 N 个」重置成 1。
        let ids = d.string(forKey: Key.ids) ?? ""
        pushedOK = Set(ids.split(separator: ",").map(String.init).filter { !$0.isEmpty })
        if !pushedOK.isEmpty { syncedPersonas = pushedOK.count }
        // 2026-12-13：换账号 —— 排队中的补推必须掐掉（token 是上一个人的，
        // payload 却在执行时才读本机，正好跨过换账号就会把新账号的空数据推给旧账号），
        // 节流指纹也一起清空，别让新账号的人设被上一个人的「30 秒内推过」挡住。
        scopeObserver = NotificationCenter.default.addObserver(
            forName: .aevisAccountScopeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.resetScopeState() }
        }
    }

    /// 换账号后清掉内存里的节流状态（不动已经落盘的统计数字）。
    private func resetScopeState() {
        trailingConvTask?.cancel()
        trailingConvTask = nil
        lastPushed.removeAll()
        lastConvPushAt = nil
        lastFullPushAt = nil
        pushedOK.removeAll()
        // 新账号一个都还没推过：别把上一个人的「已同步 N 个」挂在设置页上。
        syncedPersonas = 0
    }

    /// 持久化 key：杀 App 重进设置页也要能看到上次状态（任务书指定命名）。
    enum Key {
        /// 上次成功同步时间（`MM-dd HH:mm`）。
        static let at = "aevisCloudSyncAt"
        /// 已同步消息条数。
        static let msgs = "aevisCloudSyncMsgs"
        /// 已同步人设数量。
        static let personas = "aevisCloudSyncPersonas"
        /// 上次失败原因。单独存一份，否则重启后只剩「尚未同步」，用户查不到为什么。
        static let error = "aevisCloudSyncError"
        /// 已成功推送的本地人设 pid（逗号分隔），用来算准「已同步人设数量」。
        static let ids = "aevisCloudSyncPersonaIDs"
    }

    // MARK: - 设置页读数（全部 @Published，同步完自动重绘）

    @Published private(set) var lastAtText = ""
    @Published private(set) var syncedMsgs = 0
    @Published private(set) var syncedPersonas = 0
    /// 空串 = 最近一次是成功 / 还没同步过。
    @Published private(set) var lastError = ""
    /// 「立即同步」进行中（按钮转圈 + 防重复点击）。
    @Published private(set) var syncing = false

    // MARK: - 节流状态（内存，不落盘）

    /// pid → (正文指纹, 上次成功推送时刻)。同一个人设 30 秒内、正文没变就不重复推。
    private var lastPushed: [String: (fp: Int, at: Date)] = [:]
    private let personaThrottle: TimeInterval = 30
    /// 已成功推上去的 pid（内存）。用来算「已同步人设数量」，避免拿本地人设总数糊人。
    private var pushedOK: Set<String> = []
    /// 聊天记录推送节流（任务书：30 秒一次，不要每条消息都推）。
    private var lastConvPushAt: Date?
    private let convThrottle: TimeInterval = 30
    /// 节流窗口内又来消息时，安排一次「窗口结束时补推」，只留最后一个任务。
    private var trailingConvTask: Task<Void, Never>?
    /// 回前台全量同步的节流（每次切回 App 都全量推太浪费）。
    private var lastFullPushAt: Date?
    private let fullThrottle: TimeInterval = 60

    // MARK: - ① 人设（唯一入口）

    /// 推送单个本地人设。非 `local-*`（云端人设）、正文为空、没登录 → 直接跳过。
    static func pushPersona(_ p: Persona, token: String?) async {
        await shared.pushPersonaInternal(p, token: token, force: false)
    }

    /// 单个推送。`force: true` 跳过 30 秒节流（手动「立即同步」用）。
    /// - Returns: 是否成功推上去。
    @discardableResult
    func pushPersonaInternal(_ p: Persona, token: String?, force: Bool = false) async -> Bool {
        guard p.id.hasPrefix("local-") else { return false }   // 云端人设不需要推
        guard let token, !token.isEmpty else { return false }
        let prompt = p.persona.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return false }             // 后端要求 prompt 非空
        let fp = Self.fingerprint(p)
        if !force, let last = lastPushed[p.id], last.fp == fp,
           Date().timeIntervalSince(last.at) < personaThrottle {
            return true                                          // 刚推过、正文没变
        }
        do {
            _ = try await APIClient.personaPrivatePush(
                token: token,
                localID: p.id,
                name: p.name,
                prompt: p.persona,
                relation: p.relation,
                tagline: p.tagline,
                avatar: p.avatar
            )
            lastPushed[p.id] = (fp, Date())
            pushedOK.insert(p.id)
            syncedPersonas = pushedOK.count
            let d = UserDefaults.standard
            d.set(syncedPersonas, forKey: Key.personas)
            d.set(pushedOK.sorted().joined(separator: ","), forKey: Key.ids)
            clearError()
            NSLog("[PersonaCloudSync] persona \(p.id) pushed")
            return true
        } catch {
            record(error)
            return false
        }
    }

    // MARK: - ② 聊天记录

    /// 立刻推一次全量会话（可抛错版本，带条数）。
    private func pushConvs(token: String) async {
        do {
            let r = try await CloudBackup.shared.pushConvsThrowing(token: token)
            syncedMsgs = r.msgs
            UserDefaults.standard.set(r.msgs, forKey: Key.msgs)
            markSyncedNow()
            clearError()
            NSLog("[PersonaCloudSync] convs pushed \(r.msgs) msgs / \(r.convs) convs")
        } catch {
            record(error)
        }
    }

    // MARK: - 触发点（缺一个就等于没同步）

    /// **切人设 / 进聊天页**（`ChatView.onAppear` 调）：该人设正文 + 聊天记录各推一次。
    /// 人设走 30 秒指纹节流，聊天记录走 30 秒窗口节流。
    func onOpenPersona(_ p: Persona, token: String?) {
        guard let token, !token.isEmpty else { return }
        Task { [weak self] in
            await self?.pushPersonaInternal(p, token: token)
        }
        pushConvsThrottled(token: token)
    }

    /// **发完消息**：节流 30 秒推一次（不是每条都推）。
    /// 窗口内再发的消息不丢：安排「窗口结束时补推」，只留最后一个任务。
    func onMessageSent(token: String?) {
        guard let token, !token.isEmpty else { return }
        if let last = lastConvPushAt,
           Date().timeIntervalSince(last) < convThrottle {
            scheduleTrailingConvPush(token: token, elapsed: Date().timeIntervalSince(last))
            return
        }
        lastConvPushAt = Date()
        Task { [weak self] in
            await self?.pushConvs(token: token)
        }
    }

    /// **回前台**（`AevisApp` 的 `scenePhase == .active` 调）：全部本地人设 + 全量会话。
    /// 60 秒内只做一次，避免锁屏/下拉通知中心反复触发时变成轮询。
    func onForeground(token: String?) {
        guard let token, !token.isEmpty else { return }
        if let last = lastFullPushAt, Date().timeIntervalSince(last) < fullThrottle { return }
        lastFullPushAt = Date()
        syncAll(token: token)
    }

    // MARK: - 全量同步（设置页「立即同步」＋ 回前台共用）

    /// 所有 `local-*` 人设 + 全量会话。已在跑就忽略（防连点）。
    func syncAll(token: String?) {
        guard !syncing else { return }
        guard let token, !token.isEmpty else {
            record(APIError.http(401, "登录已过期，请重新登录"))
            return
        }
        syncing = true
        Task { [weak self] in
            guard let self else { return }
            await self.runFullSync(token: token)
            self.syncing = false
        }
    }

    /// 全量：逐个推本地人设（失败继续推下一个，但记住第一条错误），最后推全量会话。
    /// 一次都没成功才把「上次成功时间」往后推，失败时设置页显示的就是上次成功时间 + 真实原因。
    private func runFullSync(token: String) async {
        for p in PersonaStore.all() where p.id.hasPrefix("local-") {
            let prompt = p.persona.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prompt.isEmpty else { continue }
            _ = await pushPersonaInternal(p, token: token, force: true)
        }
        await pushConvs(token: token)
    }

    // MARK: - 内部：节流 / 记账 / 错误

    private func pushConvsThrottled(token: String) {
        if let last = lastConvPushAt,
           Date().timeIntervalSince(last) < convThrottle { return }
        lastConvPushAt = Date()
        Task { [weak self] in
            await self?.pushConvs(token: token)
        }
    }

    private func scheduleTrailingConvPush(token: String, elapsed: TimeInterval) {
        trailingConvTask?.cancel()
        let wait = max(0.5, convThrottle - elapsed)
        trailingConvTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.trailingConvTask = nil
            self.lastConvPushAt = Date()
            await self.pushConvs(token: token)
        }
    }

    /// 正文指纹：正文 + 名字 + 关系 + 头像任一变化都要重推（机器人的名字也跟着变）。
    private static func fingerprint(_ p: Persona) -> Int {
        var h = Hasher()
        h.combine(p.persona)
        h.combine(p.name)
        h.combine(p.relation)
        h.combine(p.tagline)
        h.combine(p.avatar)
        return h.finalize()
    }

    private func markSyncedNow() {
        let text = Self.stampFormatter.string(from: Date())
        lastAtText = text
        UserDefaults.standard.set(text, forKey: Key.at)
    }

    /// 记下真实失败原因（跨启动保留）。`APIError` 的 `localizedDescription` 已经是
    /// `userFacingMessage` 翻好的话术（402/409/503/4xx 都吃服务端 msg），不再二次糊。
    private func record(_ error: Error) {
        let raw = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = raw.isEmpty ? "同步失败，请稍后再试" : raw
        lastError = text
        UserDefaults.standard.set(text, forKey: Key.error)
        NSLog("[PersonaCloudSync] failed: \(text)")
    }

    private func clearError() {
        guard !lastError.isEmpty else { return }
        lastError = ""
        UserDefaults.standard.removeObject(forKey: Key.error)
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()
}
