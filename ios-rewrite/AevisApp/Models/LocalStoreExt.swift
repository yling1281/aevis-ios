import Foundation
import SwiftUI
import UIKit
import CryptoKit

/// LocalStore 的合并 / 导出扩展（2026-11-17，133）。
/// 不修改 Models.swift 的业务：这里自带账号目录下的 convs.json 路径
/// （`LocalStore.url` 是 private，跨文件扩展访问不到），只读写 convs.json。
///
/// 2026-12-13：两个路径都改成 `AccountScope` 的账号目录 —— 聊天记录 / 人设
/// 从此按登录账号隔离（A 的会话 B 登录后看不到）。
extension LocalStore {
    private static var convsURL: URL {
        // 换账号后第一次读写前把老的全局文件复制进本账号目录（幂等）。
        AccountScope.migrateIfNeeded()
        return AccountScope.file(AccountScope.convsFile)
    }

    // MARK: - 角色列表本地缓存（2026-11-24，断网也能看会话列表）

    /// 角色列表缓存文件：`Documents/u-<账号>/aevis-personas.json`。
    private static var personasURL: URL {
        AccountScope.migrateIfNeeded()
        return AccountScope.file(AccountScope.personasFile)
    }

    /// 把角色列表写到本地。**允许空数组**（2.70 起人设是本地唯一真源，
    /// 删光最后一个角色也必须落盘，否则删了又冒出来）。
    /// 永不抛异常：存不下也不能影响聊天。
    static func savePersonas(_ list: [Persona]) {
        do {
            let data = try JSONEncoder().encode(list)
            try data.write(to: personasURL, options: .atomic)
        } catch {
            NSLog("[LocalStoreExt] savePersonas failed: \(error.localizedDescription)")
        }
    }

    /// 读本地角色缓存；没有/损坏一律返回 `[]`（调用方据此走兜底）。
    static func loadPersonas() -> [Persona] {
        guard let data = try? Data(contentsOf: personasURL),
              let list = try? JSONDecoder().decode([Persona].self, from: data)
        else { return [] }
        return list
    }

    /// 兜底：缓存为空（首次装/被清）但本地 convs.json 里已经有会话时，
    /// 用会话 pid 构造最小角色（name 用 pid），保证**至少能点进去看到历史**。
    /// 按最后活跃时间倒序（本地有记录的排前面）。
    static func fallbackPersonas() -> [Persona] {
        let pids = Array(exportAll().keys)
        guard !pids.isEmpty else { return [] }
        return pids
            .sorted { (lastAt($0) ?? .distantPast) > (lastAt($1) ?? .distantPast) }
            .map { Persona(id: $0, name: $0.isEmpty ? "角色" : $0, tagline: "", avatar: "") }
    }

    /// 读出全部会话，原样返回（发消息后备份上云用）。
    static func exportAll() -> [String: [[String: Any]]] {
        guard let data = try? Data(contentsOf: convsURL),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: [[String: Any]]]
        else { return [:] }
        return dict
    }

    /// 把云端会话合并进本地，返回本次新增的条数。
    ///
    /// 去重策略（关键）：以 (role, content, w, i, q) 五元组做指纹。
    /// 本地已有该 pid → 本地消息全程保留、绝不删除；云端只在"本地完全没出现过"
    /// 时才补进来，且补进来的也加入指纹集合，保证重复恢复是幂等的。
    /// 本地没有该 pid → 整段写入。
    ///
    /// 2026-12-13 补两处（DeepSeek 导入暴露的）：
    /// · 写入的组一律补 `t`（缺的按「现在往前 N 分钟、逐条 +60 秒」保序填）；
    /// · 每组写 `convAt_<pid>`，和 `LocalStore.save`（Models.swift:297）同一个口径 ——
    ///   少了它，`ChatListView` 按 `lastAt` 排序时导入的会话全沉底、连时间都不显示。
    static func merge(cloud: [String: [[String: Any]]]) -> Int {
        guard !cloud.isEmpty else { return 0 }
        let now = Date().timeIntervalSince1970

        var dict = (try? Data(contentsOf: convsURL))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]

        // 五元组指纹：带长度前缀，避免分隔符与正文冲突
        func fingerprint(_ row: [String: Any]) -> String {
            let role = row["role"] as? String ?? ""
            let content = row["content"] as? String ?? ""
            let w = row["w"] as? String ?? ""
            let i = row["i"] as? String ?? ""
            let q = row["q"] as? String ?? ""
            return [role, content, w, i, q]
                .map { "\($0.utf8.count):\($0)" }
                .joined()
        }

        var totalAdded = 0
        for (pid, cloudRows) in cloud {
            let localRows = dict[pid] as? [[String: Any]] ?? []
            if localRows.isEmpty {
                // 本地没有该 pid：整段写入
                let stamped = stampMissingTimes(cloudRows, now: now)
                dict[pid] = stamped
                touchConvAt(pid: pid, rows: stamped, fallback: now)
                totalAdded += cloudRows.count
                continue
            }

            // 本地已有：本地全留，云端只补本地没出现过的
            var seen = Set(localRows.map(fingerprint))
            var merged = localRows
            var added = 0
            for row in cloudRows {
                let fp = fingerprint(row)
                guard !seen.contains(fp) else { continue }
                merged.append(row)
                seen.insert(fp)
                added += 1
            }
            let stamped = stampMissingTimes(merged, now: now)
            dict[pid] = stamped
            if added > 0 { touchConvAt(pid: pid, rows: stamped, fallback: now) }
            totalAdded += added
        }

        guard let data = try? JSONSerialization.data(withJSONObject: dict) else {
            NSLog("[LocalStoreExt] serialize failed")
            return totalAdded
        }
        do {
            try data.write(to: convsURL)
        } catch {
            NSLog("[LocalStoreExt] write failed: \(error.localizedDescription)")
        }
        // 2026-12-13：写库后必须**立刻**让会话列表重算，否则导入完退回列表还是老样子
        // （用户看到的就是「导入完了但什么也没多」）。DeepSeek 导入也走这里，一起受益。
        if totalAdded > 0 { notifyConvsChanged() }
        return totalAdded
    }

    /// 给缺 `t` 的行补一个**保序**的时间戳，返回同一组行。
    ///
    /// 为什么要补：`LocalStore.load` 把没有 `t` 的行读成 `ts = 0`（Models.swift:269），
    /// 于是「加好友天数」/最早消息时间全部失真；导入的行以前就是这样。
    /// 步长 60 秒、只补缺的：已有 `t` 的行原样保留，重复合并不会把时间戳刷成「现在」。
    private static func stampMissingTimes(_ rows: [[String: Any]], now: Double) -> [[String: Any]] {
        guard !rows.isEmpty else { return rows }
        var out = rows
        var last: Double = 0
        var missing = 0
        for row in out where timeValue(row["t"]) == nil { missing += 1 }
        guard missing > 0 else { return out }
        // 全部缺：从「现在 - 条数分钟」起步，最后一条 ≈ 现在
        var cursor = now - Double(rows.count) * 60
        for i in out.indices {
            if let t = timeValue(out[i]["t"]) {
                last = max(last, t)
                continue
            }
            if last > 0 { cursor = max(cursor, last + 60) } else { last = cursor }
            out[i]["t"] = cursor
            last = cursor
            cursor += 60
        }
        return out
    }

    /// `t` 可能是 NSNumber（JSON 解出来）或 Double（内存里构造的），都认。
    private static func timeValue(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue > 0 ? n.doubleValue : nil }
        if let d = value as? Double { return d > 0 ? d : nil }
        if let i = value as? Int { return i > 0 ? Double(i) : nil }
        return nil
    }

    /// 写会话列表用的「最后活跃时间」。键名与 `LocalStore.save`（Models.swift:297）一致。
    private static func touchConvAt(pid: String, rows: [[String: Any]], fallback: Double) {
        let maxTs = rows.compactMap { timeValue($0["t"]) }.max() ?? fallback
        UserDefaults.standard.set(maxTs, forKey: "convAt_\(pid)")
    }
}

// MARK: - 会话二级菜单需要的本地操作（2026-11-27）
//
// 全部落在本机：置顶/备注走 UserDefaults，清空/删除改 convs.json，
// 导出/导入是一个自包含 JSON（换机迁移用），不依赖服务端。

extension LocalStore {
    private static func pinKey(_ pid: String) -> String { "convpin_\(pid)" }
    private static func aliasKey(_ pid: String) -> String { "convalias_\(pid)" }

    static func isPinned(_ pid: String) -> Bool {
        UserDefaults.standard.bool(forKey: pinKey(pid))
    }

    static func setPinned(_ pid: String, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: pinKey(pid))
    }

    /// 返回操作后的状态，方便 UI 立刻翻转文案。
    @discardableResult
    static func togglePinned(_ pid: String) -> Bool {
        let next = !isPinned(pid)
        setPinned(pid, next)
        return next
    }

    /// 备注名（用户自己起的名字）。空 = 没设过。
    static func alias(_ pid: String) -> String {
        (UserDefaults.standard.string(forKey: aliasKey(pid)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func setAlias(_ pid: String, _ name: String) {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { UserDefaults.standard.removeObject(forKey: aliasKey(pid)) }
        else { UserDefaults.standard.set(t, forKey: aliasKey(pid)) }
    }

    /// 列表上该显示的名字：有备注用备注，没有用角色原名。
    static func displayName(_ pid: String, fallback: String) -> String {
        let a = alias(pid)
        return a.isEmpty ? fallback : a
    }

    /// 清空某个会话的消息，角色本身保留（下次进去还是这个人）。
    static func clearConv(_ pid: String) {
        var dict = (try? Data(contentsOf: convsURL))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        dict[pid] = [[String: Any]]()
        if let data = try? JSONSerialization.data(withJSONObject: dict),
           (try? data.write(to: convsURL)) != nil {
            // 2.71：本地清空后立刻全量覆盖云端，避免下次登录被旧备份合回来。
            CloudBackup.shared.pushNow(token: Session.shared.token)
        }
        setUnread(pid, 0)
    }

    /// 彻底删掉这个会话：消息 + 时间 + 未读 + 备注 + 置顶标记一起清。
    static func deleteConv(_ pid: String) {
        var dict = (try? Data(contentsOf: convsURL))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        dict.removeValue(forKey: pid)
        if let data = try? JSONSerialization.data(withJSONObject: dict),
           (try? data.write(to: convsURL)) != nil {
            // 2.71：删完本地立刻全量覆盖云端（POST 是整包覆盖），彻底割断回灌来源。
            CloudBackup.shared.pushNow(token: Session.shared.token)
        }
        let d = UserDefaults.standard
        d.removeObject(forKey: "convAt_\(pid)")
        d.removeObject(forKey: "unread_\(pid)")
        d.removeObject(forKey: aliasKey(pid))
        d.removeObject(forKey: pinKey(pid))
    }

    /// 会话最后一条消息的摘要（导出/列表预览共用）。
    static func lastLine(_ pid: String) -> String {
        guard let last = load(pid: pid).last else { return "" }
        if !last.img.isEmpty { return "[图片]" }
        if last.content.hasPrefix("[语音]") { return "[语音]" }
        return last.content.replacingOccurrences(of: "\n", with: " ")
    }

    // MARK: - 导出 / 导入（换机迁移）

    struct ChatArchive: Codable {
        var app: String
        var schema: Int
        var exportedAt: String
        var convs: [String: [[String: String]]]
        var aliases: [String: String]
        var pins: [String]
    }

    /// 把本地会话 + 备注 + 置顶收成 `ChatArchive`（导出 / 云端备份共用同一份）。
    private static func chatArchiveParts() -> (archive: ChatArchive, raw: [String: [[String: Any]]]) {
        let raw = exportAll()
        var convs: [String: [[String: String]]] = [:]
        for (pid, rows) in raw {
            convs[pid] = rows.map { row in
                var out: [String: String] = [:]
                for (k, v) in row {
                    if let s = v as? String { out[k] = s }
                }
                return out
            }
        }
        // 备注 / 置顶：扫一遍已知 pid（convs 的 key + 本地角色缓存）
        var aliases: [String: String] = [:]
        var pins: [String] = []
        var pids = Set(convs.keys)
        for p in loadPersonas() { pids.insert(p.id) }
        for pid in pids {
            let a = alias(pid)
            if !a.isEmpty { aliases[pid] = a }
            if isPinned(pid) { pins.append(pid) }
        }
        let archive = ChatArchive(app: "aevis", schema: 1,
                                  exportedAt: ISO8601DateFormatter().string(from: Date()),
                                  convs: convs, aliases: aliases, pins: pins)
        return (archive, raw)
    }

    /// 老格式（纯 JSON）字节。ZIP 里也复用它，**保留**这条路径让老工具/老包继续能用。
    static func exportChatJSON() -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try? enc.encode(chatArchiveParts().archive)
    }

    /// 可迁移的本地偏好**白名单**。
    ///
    /// 只放外观 / 聊天行为这类「换个手机还想一样」的键。
    /// **绝对不能**包含 token、密码、邮箱、手机号、X-Account 或任何密钥 ——
    /// 这个包会被用户随手发到群里。
    private static var portableSettingKeys: [String] {
        [
            "themeMode", "msgSize", "avatarMode", "annotDim",
            "aevisBubbleCompact", "aevisAutoTranslate",
            "aevisBubbleTheme", "aevisAvatarFrame",
            "aevisUserStatus", "aevisUserStatusExp",
            "aevisBgStyle", "aevisBgBlur", "aevisBgDim", "aevisBgPos"
        ]
    }

    private static var appVersionText: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.77"
    }

    /// 一张消息图 → 磁盘字节。缓存里没有就返回 nil（调用方记进 `imageMissing`，**不中断整包**）。
    private static func imageBytes(for img: String) -> Data? {
        if let url = URL(string: img),
           let file = ImageCache.shared.cacheFile(for: url),
           let data = try? Data(contentsOf: file), !data.isEmpty {
            return data
        }
        // 本机绝对路径 / file://（安卓包导入后的 `i`、本地插入的图）
        let path = img.hasPrefix("file://") ? (URL(string: img)?.path ?? "") : img
        if path.hasPrefix("/"),
           let data = try? Data(contentsOf: URL(fileURLWithPath: path)), !data.isEmpty {
            return data
        }
        return nil
    }

    /// 生成导出包（ZIP：文本 + 图片 + 人设 + 设置），返回可分享的 URL；失败返回 nil。
    ///
    /// 2026-12-11：从「单个 JSON」改成 ZIP。图片消息的 `i` 是远程 URL，离网就看不到 ——
    /// 所以把 `Documents/aevis-imgcache/` 里能命中的图一起打进去，换机后离线也有图。
    /// 包结构（三端统一，见 `ChatArchiveZip`）：manifest / chat.json / chats.json /
    /// images/index.json / images/<sha256>.img / personas.json / settings.json。
    static func exportChatArchive() -> URL? {
        let parts = chatArchiveParts()
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes]
        guard let chatData = try? enc.encode(parts.archive) else { return nil }

        var images: [(url: String, filename: String, data: Data)] = []
        var missing: [String] = []
        var seenURL = Set<String>()
        var msgCount = 0
        for (_, rows) in parts.raw {
            msgCount += rows.count
            for row in rows {
                guard let img = (row["i"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                      !img.isEmpty, seenURL.insert(img).inserted else { continue }
                if let data = imageBytes(for: img) {
                    images.append((url: img, filename: ChatArchiveZip.imageName(for: img), data: data))
                } else {
                    missing.append(img)
                }
            }
        }

        let personasData = try? JSONEncoder().encode(loadPersonas())
        let settingsData: Data? = {
            let d = UserDefaults.standard
            var out: [String: Any] = [:]
            for k in portableSettingKeys { if let v = d.object(forKey: k) { out[k] = v } }
            return try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
        }()

        var manifest: [String: Any] = [
            "app": "aevis",
            "schema": 2,
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "platform": "ios",
            "version": appVersionText,
            "convCount": parts.archive.convs.count,
            "msgCount": msgCount,
            "imageCount": images.count
        ]
        if !missing.isEmpty { manifest["imageMissing"] = missing }

        let zip = ChatArchiveZip.build(json: chatData, images: images,
                                       personas: personasData, settings: settingsData,
                                       manifest: manifest)
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmm"
        let url = dir.appendingPathComponent("aevis-chat-\(df.string(from: Date())).zip")
        do {
            try zip.write(to: url, options: .atomic)
            return url
        } catch {
            NSLog("[LocalStore] export zip failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: 导入

    /// 导入结果（给 UI 拼提示用）。
    struct ImportSummary {
        var convs = 0
        var msgs = 0
        var images = 0
        var personas = 0
        var settings = 0

        var text: String {
            var parts = ["导入 \(convs) 个会话", "\(msgs) 条消息"]
            if images > 0 { parts.append("\(images) 张图片") }
            if personas > 0 { parts.append("\(personas) 个角色") }
            return parts.joined(separator: " / ")
        }
    }

    /// 导入归档。只补不覆盖（复用 merge 的去重规则），返回 (会话数, 新增消息数)。
    /// 兼容两种包：ZIP（新，文本+图片+人设+设置）与纯 JSON（老，`ChatArchive`），按文件头分流。
    static func importChatArchive(from url: URL) throws -> (convs: Int, msgs: Int) {
        let r = try importChatArchiveDetailed(from: url)
        return (r.convs, r.msgs)
    }

    static func importChatArchiveSummary(from url: URL) throws -> String {
        try importChatArchiveDetailed(from: url).text
    }

    /// 真正的导入实现（2026-12-13 重写错误处理）。
    ///
    /// 三个「备份导入挂了」的真实原因都在这里兜住：
    ///   1. security-scoped：外部 URL 不 start 就是 0 字节 / Permission denied；
    ///   2. **失败必须说清是哪一步** —— 空文件 / 读不了 / 不是 zip 也不是 json / 解压失败 /
    ///      不是 Aevis 的包，每种一句人话，不再统一糊成「格式不支持」；
    ///   3. **导入完立刻可见**：写库后 `notifyConvsChanged()`，会话列表当场重算（见该方法注释）。
    static func importChatArchiveDetailed(from url: URL) throws -> ImportSummary {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard scoped || FileManager.default.isReadableFile(atPath: url.path) else {
            throw ChatArchiveError.noPermission
        }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw ChatArchiveError.readFailed(error.localizedDescription)
        }
        guard !data.isEmpty else { throw ChatArchiveError.empty }

        let summary: ImportSummary
        if ChatArchiveZip.isZip(data) {
            do {
                summary = try importZipPackage(data)
            } catch let e as ChatArchiveError {
                throw e        // 已经是人话（例如「不是 Aevis 的备份包」），别再包一层
            } catch let e as ChatArchiveZipError {
                throw ChatArchiveError.zip(e.errorDescription ?? "压缩包结构不对")
            } catch {
                throw ChatArchiveError.zip(error.localizedDescription)
            }
        } else if looksLikeJSON(data) {
            let archive: ChatArchive
            do {
                archive = try JSONDecoder().decode(ChatArchive.self, from: data)
            } catch let e as DecodingError {
                throw ChatArchiveError.notOurJSON(describe(e))
            } catch {
                throw ChatArchiveError.notOurJSON(error.localizedDescription)
            }
            var s = ImportSummary()
            s.convs = archive.convs.count
            s.msgs = mergeArchive(archive)
            summary = s
        } else {
            throw ChatArchiveError.notArchive
        }

        if summary.convs > 0 || summary.msgs > 0 || summary.images > 0 || summary.personas > 0 {
            notifyConvsChanged()
        }
        return summary
    }

    /// 把 `ChatArchive` 合进本地（会话 / 备注 / 置顶），返回新增消息数。
    @discardableResult
    private static func mergeArchive(_ archive: ChatArchive) -> Int {
        var cloud: [String: [[String: Any]]] = [:]
        for (pid, rows) in archive.convs {
            cloud[pid] = rows.map { $0 as [String: Any] }
        }
        let added = merge(cloud: cloud)
        for (pid, name) in archive.aliases where alias(pid).isEmpty {
            setAlias(pid, name)
        }
        for pid in archive.pins { setPinned(pid, true) }
        return added
    }

    private static func importZipPackage(_ data: Data) throws -> ImportSummary {
        let pkg = try ChatArchiveZip.unpack(data)
        var summary = ImportSummary()
        // 一个正常备份包至少有 manifest.json 或 chat.json；两个都没有 → 别装作导入成功
        guard pkg.chat != nil || pkg.manifest != nil else {
            throw ChatArchiveError.notOurPackage
        }
        // 图片：文件名照包里的写回缓存目录，再按 URL 建索引 —— 之后 `ImageCache` 直接命中，
        // 不用联网重下。文件名一律 `<sha256(url)>.img`（跨端稳定）。
        for img in pkg.images {
            if ImageCache.shared.restore(filename: img.filename, data: img.data) {
                summary.images += 1
            }
        }
        for (remote, file) in pkg.imageIndex where !remote.isEmpty && !file.isEmpty {
            ImageCache.shared.link(remote: remote, file: file)
        }
        var mergedPIDs: Set<String> = []
        if var archive = pkg.chat.flatMap({ try? JSONDecoder().decode(ChatArchive.self, from: $0) }) {
            // 跨端兼容：安卓包里 `i` 是 `images/<file>`，要还原成本机绝对路径才显示得出来。
            var convs = archive.convs
            for (pid, rows) in convs {
                convs[pid] = rows.map { row in
                    var r = row
                    if let i = r["i"], i.hasPrefix(ChatArchiveZip.Path.imageDir) {
                        let file = String(i.dropFirst(ChatArchiveZip.Path.imageDir.count))
                        if let path = ImageCache.shared.absolutePath(filename: file) { r["i"] = path }
                    }
                    return r
                }
            }
            archive.convs = convs
            mergedPIDs = Set(archive.convs.keys.filter { !(archive.convs[$0]?.isEmpty ?? true) })
            summary.convs = archive.convs.count
            summary.msgs = mergeArchive(archive)
        }
        if let p = pkg.personas { summary.personas = mergePersonas(p) }
        if let s = pkg.settings { summary.settings = applyImportedSettings(s) }
        // 换机场景：包里带着会话、本机却没有对应角色 → 会话列表根本不会出现这些行。
        // 补一个最小角色（名字 = pid，和 `fallbackPersonas()` 同规则），保证**导入后立刻能看见**。
        ensurePersonas(for: mergedPIDs)
        return summary
    }

    /// 给「有会话但没有角色」的 pid 补最小角色（只补不覆盖，已存在一律跳过）。
    private static func ensurePersonas(for pids: Set<String>) {
        guard !pids.isEmpty else { return }
        var list = loadPersonas()
        let have = Set(list.map { $0.id })
        let missing = pids.filter { !have.contains($0) }.sorted()
        guard !missing.isEmpty else { return }
        for pid in missing {
            list.append(Persona(id: pid,
                                name: pid.isEmpty ? "角色" : pid,
                                tagline: "从备份导入",
                                avatar: ""))
        }
        savePersonas(list)
        NSLog("[LocalStoreExt] ensurePersonas added \(missing.count)")
    }

    /// 会话数据变了 → 让会话列表 / 聊天页当场重算。
    ///
    /// 为什么复用 `PersonaStore.changed`：`ChatListView`（`:103`）和 `ChatView`（`:527`）只订阅
    /// 这一条通知，它们的 `reload()` 全读本地、不打网络；而那两个文件不在本次改动范围内，
    /// 另起一条新通知没人听（等于没发）。所以这里同时发两条：新通知留给以后接，
    /// 老通知保证「现在就有反应」。
    static func notifyConvsChanged() {
        NotificationCenter.default.post(name: .aevisConvsChanged, object: nil)
        NotificationCenter.default.post(name: PersonaStore.changed, object: nil)
    }

    /// 是不是 JSON 文本（不吃 BOM 也不算错：`JSONDecoder` 自己能处理 BOM）。
    private static func looksLikeJSON(_ data: Data) -> Bool {
        var probe = data.prefix(64)
        if probe.count >= 3, probe[probe.startIndex] == 0xEF,
           probe[probe.startIndex + 1] == 0xBB, probe[probe.startIndex + 2] == 0xBF {
            probe = probe.dropFirst(3)
        }
        for byte in probe {
            if byte == 0x7B || byte == 0x5B { return true }          // { 或 [
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { continue }
            break
        }
        return false
    }

    /// `DecodingError` → 一句人话（`error.localizedDescription` 只会说
    /// “The data couldn't be read because it isn't in the correct format.”）。
    private static func describe(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, _):
            return "缺少字段「\(key.stringValue)」"
        case .typeMismatch(_, let ctx):
            return "字段类型不对（\(pathText(ctx.codingPath))）"
        case .valueNotFound(_, let ctx):
            return "字段是空的（\(pathText(ctx.codingPath))）"
        case .dataCorrupted(let ctx):
            return ctx.debugDescription.isEmpty ? "内容不是合法的 JSON" : ctx.debugDescription
        @unknown default:
            return "内容不是合法的 JSON"
        }
    }

    private static func pathText(_ path: [CodingKey]) -> String {
        let joined = path.map { $0.stringValue }.joined(separator: ".")
        return joined.isEmpty ? "根节点" : joined
    }

    /// 人设：**只补不覆盖**（本地已有同 id 的一律跳过），返回补进来的个数。
    @discardableResult
    private static func mergePersonas(_ data: Data) -> Int {
        if let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            return appendPersonas(rows)
        }
        // 也认 `{"personas":[…]}` 这种包了一层的
        if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let rows = obj["personas"] as? [[String: Any]] {
            return appendPersonas(rows)
        }
        return 0
    }

    private static func appendPersonas(_ rows: [[String: Any]]) -> Int {
        var list = loadPersonas()
        var ids = Set(list.map { $0.id })
        var added = 0
        for o in rows {
            guard let id = (o["id"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty, !ids.contains(id) else { continue }
            list.append(Persona(
                id: id,
                name: (o["name"] as? String) ?? "未命名角色",
                tagline: (o["tagline"] as? String) ?? (o["desc"] as? String) ?? "",
                avatar: (o["avatar"] as? String) ?? "",
                persona: (o["persona"] as? String) ?? (o["prompt"] as? String) ?? "",
                relation: (o["relation"] as? String) ?? ""
            ))
            ids.insert(id)
            added += 1
        }
        if added > 0 { savePersonas(list) }
        return added
    }

    /// 设置：**只写本地还空着的键**（不覆盖用户现有选择），返回写入个数。
    @discardableResult
    private static func applyImportedSettings(_ data: Data) -> Int {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return 0 }
        let d = UserDefaults.standard
        var n = 0
        for k in portableSettingKeys {
            guard let v = obj[k], d.object(forKey: k) == nil else { continue }
            d.set(v, forKey: k)
            n += 1
        }
        return n
    }
}

// MARK: - 备份导入的通知 / 错误（2026-12-13）

extension Notification.Name {
    /// 本地会话数据变了（导入备份 / 合并 DeepSeek / 清空）。会话列表可直接订阅它刷新。
    static let aevisConvsChanged = Notification.Name("aevisConvsChanged")
}

/// 备份导入的**分类错误**：每一种都有一句能照着做的事，页面直接显示 `localizedDescription`。
///
/// 以前这里全靠 `try Data(contentsOf:)` / `JSONDecoder().decode` 直接抛，
/// 用户看到的只有 “The data couldn't be read because it isn't in the correct format.” ——
/// 等于没说。现在能分清：没权限 / 文件是空的 / 读不动 / 不是 zip 也不是 json /
/// 是我们不认识的 json / zip 结构坏了 / 不是 Aevis 的备份包。
enum ChatArchiveError: LocalizedError {
    case empty
    case noPermission
    case readFailed(String)
    case notArchive
    case notOurJSON(String)
    case zip(String)
    case notOurPackage

    var errorDescription: String? {
        switch self {
        case .empty:
            return "这个文件是空的（0 字节）。如果是 iCloud 里的，先在「文件」App 里点一下下载再试"
        case .noPermission:
            return "没有权限读这个文件。先在「文件」App 里把它下载到本机（云朵图标消失）再导入"
        case .readFailed(let why):
            return "读这个文件失败：\(why)"
        case .notArchive:
            return "这既不是 Aevis 的备份 zip，也不是备份 json（看着像图片或别的格式）"
        case .notOurJSON(let why):
            return "这个 json 不是 Aevis 的聊天备份：\(why)。"
                + "备份包请选导出得到的 .zip（文本 + 图片 + 人设都在里面）"
        case .zip(let why):
            return "压缩包解析失败：\(why)"
        case .notOurPackage:
            return "这个 zip 里没有 manifest.json / chat.json，不是 Aevis 导出的备份包"
        }
    }
}



//
// 用户要求：「头像如果在的话就硬缓存，检测到更新了才给你更新」。
// 做法：
//   1. 加载过就落盘：`Documents/aevis-imgcache/<sha256(url)>.img`，元数据同目录 `.json`
//      （ETag / Last-Modified / 最后校验时间）；
//   2. 下次**先读磁盘立刻出图**，不转圈；断网也照样有图；
//   3. 后台再发一个带 `If-None-Match` / `If-Modified-Since` 的轻请求：
//      304 → 只更新时间戳，什么图都不换；200 → 覆盖磁盘并刷新 UI。
// 只服务头像这类小图，文件名按 URL 固定，不做容量淘汰（量级 = 角色数 + 1）。

final class ImageCache {
    static let shared = ImageCache()

    /// 同一个 URL 10 分钟内只校验一次，避免切 tab / 列表重绘反复打接口
    private let revalidateInterval: TimeInterval = 600
    private let fm = FileManager.default
    private let dir: URL
    /// 索引文件读写锁（导出/导入在后台线程，普通读图在主线程）。
    private let indexLock = NSLock()

    private init() {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = docs.appendingPathComponent("aevis-imgcache", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    // MARK: URL → 文件 的索引（2026-12-11，导出/导入用）
    //
    // 磁盘文件名是 `sha256(scope + "|" + url)`，而聊天图片的 scope 带消息 UUID
    // （`sticker:<msgUUID>`）—— 从 URL **反推不出文件名**，导出时就找不到图。
    // 所以落盘时顺手记一条 `URL → 文件名`，导出的包（`images/index.json`）也用它；
    // 导入时按 URL 建索引，`cached()` 就能直接命中，不用联网重下。

    private var indexURL: URL { dir.appendingPathComponent("aevis-urlindex.json") }

    private func readIndex() -> [String: String] {
        guard let data = try? Data(contentsOf: indexURL),
              let map = (try? JSONSerialization.jsonObject(with: data)) as? [String: String]
        else { return [:] }
        return map
    }

    /// 记一条映射（同 URL 覆盖）。失败只 NSLog，不影响看图。
    fileprivate func link(remote: String, file: String) {
        guard !remote.isEmpty, !file.isEmpty else { return }
        indexLock.lock()
        defer { indexLock.unlock() }
        var map = readIndex()
        guard map[remote] != file else { return }
        map[remote] = file
        if let data = try? JSONSerialization.data(withJSONObject: map, options: [.sortedKeys]) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    /// 该 URL 在磁盘上的缓存文件（先查索引，再按两个已知 scope 兜底猜）。
    func cacheFile(for url: URL) -> URL? {
        let key = url.absoluteString
        indexLock.lock()
        let file = readIndex()[key]
        indexLock.unlock()
        if let file, !file.contains("/") {
            let path = dir.appendingPathComponent(file)
            if fm.fileExists(atPath: path.path) { return path }
        }
        for scope in ["", "chatimg"] {
            let path = imagePath(url, scope: scope)
            if fm.fileExists(atPath: path.path) { return path }
        }
        return nil
    }

    /// 导入：把包里的图片写回缓存目录（**文件名照包里的**，保证索引能对上）。
    func restore(filename: String, data: Data) -> Bool {
        guard !filename.isEmpty, !filename.contains("/"), !filename.contains(".."),
              !data.isEmpty else { return false }
        let path = dir.appendingPathComponent(filename)
        if fm.fileExists(atPath: path.path) { return true }
        do {
            try data.write(to: path, options: .atomic)
            return true
        } catch {
            NSLog("[ImageCache] restore \(filename) failed: \(error.localizedDescription)")
            return false
        }
    }

    /// 缓存文件的绝对路径（安卓包里 `i` 是 `images/<file>`，得还原成本机路径才显示得出来）。
    func absolutePath(filename: String) -> String? {
        guard !filename.isEmpty, !filename.contains("/"), !filename.contains("..") else { return nil }
        let path = dir.appendingPathComponent(filename)
        return fm.fileExists(atPath: path.path) ? path.path : nil
    }

    // MARK: 路径（文件名 = scope + URL 的 SHA256）
    //
    // 2.8：scope 参与哈希。头像必须跟 uid / persona id 绑定，否则同一个视图被复用去显示
    // 另一个人时，磁盘上如果两个 URL 恰好一致（例如后端返回空串），就可能串图。

    private func stem(_ url: URL, scope: String) -> String {
        SHA256.hash(data: Data((scope + "|" + url.absoluteString).utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private func imagePath(_ url: URL, scope: String) -> URL {
        dir.appendingPathComponent(stem(url, scope: scope) + ".img")
    }

    private func metaPath(_ url: URL, scope: String) -> URL {
        dir.appendingPathComponent(stem(url, scope: scope) + ".json")
    }

    private func readMeta(_ url: URL, scope: String) -> [String: Any] {
        guard let data = try? Data(contentsOf: metaPath(url, scope: scope)),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return obj
    }

    private func writeMeta(_ url: URL, scope: String, _ meta: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: meta) else { return }
        try? data.write(to: metaPath(url, scope: scope), options: .atomic)
    }

    // MARK: 读 / 校验

    /// 磁盘缓存（小图同步读）。没有就 nil —— 调用方直接显示占位，**不要转圈**。
    ///
    /// 先按 `scope` 的规范文件名读；miss 了再查 URL 索引 —— 从备份包导入的图
    /// （文件名是 `<sha256(url)>.img`，和运行时 scope 无关）靠这一步才能立刻显示。
    func cached(_ url: URL, scope: String = "") -> UIImage? {
        if let data = try? Data(contentsOf: imagePath(url, scope: scope)),
           let img = UIImage(data: data) {
            return img
        }
        if let file = cacheFile(for: url), let data = try? Data(contentsOf: file) {
            return UIImage(data: data)
        }
        return nil
    }

    /// 条件请求：真变了才返回新图；304 / 未到校验间隔 / 断网都返回 nil（保留旧图）。
    /// 2.8：改用 APIClient 的线路 session —— 直连是自签证书，URLSession.shared 会直接 SSL 失败，
    /// 这正是「广场头像加载不出来」的根因；北京线路仍走 shared。
    func revalidate(_ url: URL, scope: String = "") async -> UIImage? {
        let meta = readMeta(url, scope: scope)
        let now = Date().timeIntervalSince1970
        if let checked = meta["checked"] as? Double, now - checked < revalidateInterval { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        if let etag = meta["etag"] as? String, !etag.isEmpty {
            req.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lm = meta["lastModified"] as? String, !lm.isEmpty {
            req.setValue(lm, forHTTPHeaderField: "If-Modified-Since")
        }

        do {
            let (data, resp) = try await APIClient.mediaSession(for: url).data(for: req)
            guard let http = resp as? HTTPURLResponse else { return nil }

            // 304：服务器说没变 —— 只刷新校验时间，图不动
            if http.statusCode == 304 {
                var m = meta
                m["checked"] = now
                writeMeta(url, scope: scope, m)
                return nil
            }
            guard (200..<300).contains(http.statusCode), let img = UIImage(data: data) else { return nil }
            let name = stem(url, scope: scope) + ".img"
            try? data.write(to: imagePath(url, scope: scope), options: .atomic)
            link(remote: url.absoluteString, file: name)   // 导出/导入靠它找图
            writeMeta(url, scope: scope, [
                "etag": http.value(forHTTPHeaderField: "ETag") ?? "",
                "lastModified": http.value(forHTTPHeaderField: "Last-Modified") ?? "",
                "checked": now
            ])
            return img
        } catch {
            return nil       // 断网 / 超时：保留磁盘旧图，什么都不做
        }
    }
}

/// 头像专用：磁盘缓存优先 + 后台条件校验的 `AsyncImage` 替代品。
///
/// 与 `AsyncImage` 的区别：
/// - 只要磁盘有图就**立刻**显示，不会因为网络慢一直转圈；
/// - 占位只在「真的没图」时出现（首次加载 / 断网且无缓存）；
/// - 后台 304 时不重绘，图变了才更新。
struct CachedRemoteImage<Placeholder: View>: View {
    let url: URL?
    /// 身份作用域：uid / persona.id / pack.id。参与磁盘文件名，防止列表复用时串图。
    var scope: String = ""
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder()
            }
        }
        .task(id: "\(scope)|\(url?.absoluteString ?? "")") {
            // 2.8 修「头像串图」：身份一变先清空上一张，再读新身份的磁盘图。
            // 旧版只在 `if let disk` 成功时赋值，新 URL 没有缓存时上一张会一直挂着。
            image = nil
            guard let url else { return }
            // 1) 先读磁盘：有就立刻出图（不转圈）
            image = HardCache.image(url: url, scope: scope)
            // 2) 后台条件请求：304 什么都不做，真变了才换
            if let fresh = await HardCache.refreshImage(url: url, scope: scope) { image = fresh }
        }
    }
}
