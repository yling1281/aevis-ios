import Foundation
import SwiftUI

/// 聊天记录云端**单向备份**（2026-12-10 / 2.71 改）。
///
/// 用户明确要求「本地人设/聊天自己管，云端只做账号/算力/广场/表情包」：
/// 删除会话后不能从云端回灌，所以本类现在只保留 **push**，不再有探测 / 确认 /
/// 手动恢复 / 静默合并等任何 restore 路径。`parseConvMap` 仅作为解析工具保留，
/// 不在 App 内被调用。
final class CloudBackup: ObservableObject {
    static let shared = CloudBackup()

    /// 换账号通知的订阅句柄（单例常驻，不需要移除）。
    private var scopeObserver: NSObjectProtocol?

    private init() {
        // 2026-12-13：换账号时把还没发出去的推送掐掉。
        // 推送任务里的 token 是 A 的，但 payload 是**执行那一刻**才读 `LocalStore`；
        // 2 秒去抖窗口正好跨过换账号，就会把 B 的（空）会话推进 A 的云备份里。
        scopeObserver = NotificationCenter.default.addObserver(
            forName: .aevisAccountScopeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.pushTask?.cancel()
            self?.pushTask = nil
        }
    }

    /// 设置页显示用："云端已同步 N 条会话"。
    @Published var lastSyncText: String = ""

    /// 发消息后的去抖推送任务：新调用先 cancel 旧的，2 秒后执行。
    private var pushTask: Task<Void, Never>?

    // MARK: - 推送

    /// 发消息后调用：2 秒去抖，连续多次只推最后一次的本地全量状态。
    func pushIfNeeded(token: String?) {
        guard let token, !token.isEmpty else { return }
        pushTask?.cancel()
        pushTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            await pushNowInternal(token: token)
        }
    }

    /// 删会话 / 清空会话后调用：取消去抖并立刻全量覆盖推送。
    /// 后端 `POST /v1/chat/backup` 是整包覆盖写（`payload=excluded.payload`），
    /// 所以本地删掉 pid 后推上去的全量 convs 里就没有那条了，不会再被合回来。
    func pushNow(token: String?) {
        guard let token, !token.isEmpty else { return }
        pushTask?.cancel()
        pushTask = Task { await pushNowInternal(token: token) }
    }

    private func pushNowInternal(token: String) async {
        do {
            let r = try await pushConvsThrowing(token: token)
            await MainActor.run { self.lastSyncText = "云端已同步 \(r.convs) 条会话" }
            NSLog("[CloudBackup] pushed \(r.msgs) msgs / \(r.convs) convs")
        } catch {
            NSLog("[CloudBackup] push failed: \(error.localizedDescription)")
        }
    }

    /// 可抛错的推送核心（2026-12-12 从 `pushNowInternal` 原样抽出，**payload 与语义完全不变**）：
    /// 整包覆盖写 `{convs:{pid:[…]}}`，本地删掉的 pid 自然不在里面，所以不会被合回来。
    ///
    /// 单独暴露是为了给 `PersonaCloudSync` 用：设置页要显示「已同步 N 条消息」和**真实失败原因**，
    /// 而上面两个入口（`pushIfNeeded` / `pushNow`）历来只 NSLog、从不回话。
    @discardableResult
    func pushConvsThrowing(token: String) async throws -> (msgs: Int, convs: Int) {
        let convs = LocalStore.exportAll()
        var payload: [String: [[String: String]]] = [:]
        for (pid, rows) in convs {
            payload[pid] = rows.map { row in
                var d: [String: String] = [:]
                for (k, v) in row { d[k] = (v as? String) ?? "\(v)" }
                return d
            }
        }
        let total = payload.values.reduce(0) { $0 + $1.count }
        let convCount = payload.count
        try await APIClient.backupPush(token: token, convs: payload)
        return (total, convCount)
    }

    // MARK: - 解析工具（保留，当前不参与任何回灌路径）

    private static func parseConvMap(_ raw: Any?) -> [String: [[String: Any]]] {
        guard var root = raw as? [String: Any] else { return [:] }
        for _ in 0..<3 {
            if let d = root["data"] as? [String: Any] { root = d; continue }
            if let b = root["backup"] as? [String: Any] { root = b; continue }
            break
        }
        if let c = root["convs"] as? [String: Any] { root = c }
        if root.count == 1, let c = root["convs"] as? [String: Any] { root = c }
        var out: [String: [[String: Any]]] = [:]
        for (pid, value) in root {
            guard let rows = value as? [[String: Any]] else { continue }
            let normalized = rows.compactMap { normalizeMessage($0) }
            if !normalized.isEmpty { out[pid] = normalized }
        }
        return out
    }

    private static func normalizeMessage(_ row: [String: Any]) -> [String: Any]? {
        guard let role = row["role"] as? String,
              let content = row["content"] as? String else { return nil }
        var out: [String: Any] = ["role": role, "content": content]
        let w = (row["w"] as? String) ?? (row["who"] as? String) ?? ""
        let i = (row["i"] as? String) ?? (row["img"] as? String) ?? ""
        let q = (row["q"] as? String) ?? (row["quote"] as? String) ?? ""
        if !w.isEmpty { out["w"] = w }
        if !i.isEmpty { out["i"] = i }
        if !q.isEmpty { out["q"] = q }
        let xRaw: Any? = row["x"] ?? row["skip"]
        var x = ""
        if let s = xRaw as? String { x = s }
        else if let b = xRaw as? Bool, b { x = "1" }
        else if let n = xRaw as? Int, n != 0 { x = "1" }
        if !x.isEmpty { out["x"] = x }
        return out
    }
}
