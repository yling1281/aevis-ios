import SwiftUI

// MARK: - 上下文与记忆：共享数据模型（解析统一收口在这里）
//
// 后端 `ok()` 信封由 APIClient 拆过一层，`data` 里的键也可能被补到顶层，
// 所以每个解析器都同时兼容 `json["data"]` 与顶层两种形状。

struct ContextConfigData {
    var followGlobal = true
    var memoryMode = "auto"          // auto / recent
    var tier = "long"                // economy / balanced / long / custom
    var tierDesc = ""
    var maxContextChars = 65536
    var maxReplyChars = 4096
    var maxQueryPerReply = 0
    var maxRawMsgs = 100
    var premiseLength = "long"       // short / medium / long
    var v2Retrieval = true

    static func parse(_ any: [String: Any]?) -> ContextConfigData {
        guard let d = any else { return ContextConfigData() }
        var c = ContextConfigData()
        c.followGlobal = d.ctxBool("followGlobal", default: true)
        c.memoryMode = d.ctxString("memoryMode", default: "auto")
        c.tier = d.ctxString("tier", default: "long")
        c.tierDesc = d.ctxString("tierDesc")
        c.maxContextChars = d.ctxInt("maxContextChars", default: 65536)
        c.maxReplyChars = d.ctxInt("maxReplyChars", default: 4096)
        c.maxQueryPerReply = d.ctxInt("maxQueryPerReply", default: 0)
        c.maxRawMsgs = d.ctxInt("maxRawMsgs", default: 100)
        c.premiseLength = d.ctxString("premiseLength", default: "long")
        c.v2Retrieval = d.ctxBool("v2Retrieval", default: true)
        return c
    }
}

struct ContextPremiseData: Identifiable {
    var id: Int { version }
    var version = 0
    var versionLabel = "第0版"
    var summary = ""
    var msgCount = 0
    var dateFrom = ""
    var dateTo = ""
    var dateRange = ""
    var segments = 0
    var chars = 0
    var createdAt = ""
    var undone = false
    var isCurrent = false

    static func parse(_ any: [String: Any]?) -> ContextPremiseData {
        guard let d = any else { return ContextPremiseData() }
        var p = ContextPremiseData()
        p.version = d.ctxInt("version")
        p.versionLabel = d.ctxString("versionLabel", default: "第\(p.version)版")
        p.summary = d.ctxString("summary")
        p.msgCount = d.ctxInt("msgCount")
        p.dateFrom = d.ctxString("dateFrom")
        p.dateTo = d.ctxString("dateTo")
        p.dateRange = d.ctxString("dateRange")
        p.segments = d.ctxInt("segments")
        p.chars = d.ctxInt("chars")
        p.createdAt = d.ctxString("createdAt")
        p.undone = d.ctxBool("undone")
        p.isCurrent = d.ctxBool("isCurrent")
        return p
    }
}

// MARK: - 记忆整理结果：只存本机（2026-12-14）
//
// 零砚原话：「记忆整理接口的话，只是说给它算力知道吧？……还是存本地知道吧？只是存本地。」
// 所以 `/v1/context/premise/rebuild`、`/v1/context/compress` 只当**算力**用：
// 服务端读聊天 → 出摘要 → 按量扣墨点 → 正文回给客户端，**正文不进服务器库、也不进云备份**。
//
// 存储位置沿用现有本地存储命名（`AccountScope`，换账号天然隔离，互不可见）：
//   `Documents/u-<账号短标识>/aevis-memory.json`
// 结构（按「账号 / 角色」分桶，空 personaID 落 `_account`）：
//   { "schema": 1, "updatedAt": 1765…,
//     "buckets": { "_account": { "current": {版本字段}, "history": [ {版本字段}, … ] } } }
//   · `current` = 现在用的那一版；`history` = 上一版在前（「撤销上一版」纯本地回滚）。
//   · 版本字段只留界面要用的：version / versionLabel / summary / msgCount / segments /
//     chars / dateFrom / dateTo / dateRange / createdAt / sections / source / savedAt。
//     `costPoints` / `pointsLeft` 是一次性回报，不落盘。
//
// 三条口径：
// 1. 读永远同步、不抛；写失败只 NSLog（和 `LocalStore` / `HardCache` 一致）。
// 2. **不参与云备份**：`CloudBackup.pushConvsThrowing` 只整包推 `LocalStore.exportAll()` 的会话，
//    本文件不在任何上传清单里 —— 记忆正文不出本机。以后加同步时也别把它塞进 backup payload。
// 3. 服务端仍可能返回旧形状（version/summary），也可能只回 `local_only:true` 或空壳：
//    两种都照常解析，空壳不覆盖本机那份，不报错。
enum MemoryLocalStore {
    /// 文件名（账号目录内）。
    static let fileName = "aevis-memory.json"
    /// 落盘结构版本：字段语义变了 +1，旧文件按空处理（记忆是算力买来的结果，不做迁移脚本）。
    static let schema = 1
    /// 最多留几版历史：一次整理一版，12 版足够回退，也不至于把文件撑大。
    static let maxHistory = 12
    /// 「账号级」桶名（没有 personaID 时）。
    static let accountBucket = "_account"

    /// 留在本机的字段白名单（服务端多给的计费回报一律丢弃）。
    private static let fields = [
        "version", "versionLabel", "summary", "msgCount", "segments", "chars",
        "dateFrom", "dateTo", "dateRange", "createdAt", "sections"
    ]

    /// 文件读写同一把锁：整理回调可能从后台 task 落盘，页面同时在读。
    private static let ioLock = NSLock()

    private static var url: URL {
        // 首次访问前把老账号数据搬进新目录（幂等）；`file()` 保证目录已存在。
        AccountScope.migrateIfNeeded()
        return AccountScope.file(fileName)
    }

    /// 桶名：有角色按角色，没有就账号级。
    static func bucket(_ persona: String) -> String {
        let p = persona.trimmingCharacters(in: .whitespacesAndNewlines)
        return p.isEmpty ? accountBucket : p
    }

    // MARK: 读

    /// 当前版（没整理过 → nil）。
    static func current(persona: String = "") -> [String: Any]? {
        ioLock.lock()
        defer { ioLock.unlock() }
        let all = readAll()
        let b = bucketDict(all, persona)
        return b["current"] as? [String: Any]
    }

    /// 历史版本，最新在前（不含 current）。
    static func history(persona: String = "") -> [[String: Any]] {
        ioLock.lock()
        defer { ioLock.unlock() }
        let all = readAll()
        let b = bucketDict(all, persona)
        return (b["history"] as? [[String: Any]]) ?? []
    }

    /// 能不能撤销（本机有上一版）。
    static func canUndo(persona: String = "") -> Bool {
        !history(persona: persona).isEmpty
    }

    // MARK: 写

    /// 把一次整理结果落本机：覆盖 `current`，**原 current 推进 `history`**（供「撤销上一版」）。
    ///
    /// 没有任何可用正文（空壳 / `local_only` 且不带 summary）时返回 nil —— 绝不写空版本，
    /// 否则页面会被一份空白的「第 N 版」盖掉。
    ///
    /// - Parameters:
    ///   - raw: 服务端返回的摘要字典（已剥掉 `data` / `premise` 外壳）。
    ///   - source: `rebuild` / `compress` / `server`，只用于排查。
    @discardableResult
    static func promote(_ raw: [String: Any], source: String, persona: String = "") -> [String: Any]? {
        var snap = snapshot(raw)
        guard !snap.ctxString("summary").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || snap.ctxInt("version") > 0 else { return nil }

        ioLock.lock()
        defer { ioLock.unlock() }
        var all = readAll()
        var buckets = (all["buckets"] as? [String: Any]) ?? [:]
        let key = bucket(persona)
        var b = (buckets[key] as? [String: Any]) ?? [:]
        let cur = b["current"] as? [String: Any]
        var hist = (b["history"] as? [[String: Any]]) ?? []

        // 版本号：服务端给了就用；只回正文（算力形态）就在本机自增一版，
        // 保证「第 N 版」单调、撤销能对上号。
        //
        // 2026-12-14 补：服务端不再落库后 `version` 恒等于 `MAX+1`（连着整理几次都是同一个号），
        // 所以「同号但正文不同」也算撞号 → 本机自增，不然历史里会堆一串同名版本。
        let sameNo = cur?.ctxInt("version") == snap.ctxInt("version")
        let sameText = cur?.ctxString("summary") == snap.ctxString("summary")
        let collided = sameNo && !sameText
        if snap.ctxInt("version") <= 0 || collided {
            let curV = cur?.ctxInt("version") ?? 0
            let topV = hist.first?.ctxInt("version") ?? 0
            let v = max(curV, topV) + 1
            snap["version"] = v
            snap["versionLabel"] = "第\(v)版"
            // 正文首行自带「第N版 · 」前缀 → 本机改号后一起换掉，
            // 免得卡片标题写「第14版」而正文第一行还写「第13版」。
            let text = snap.ctxString("summary")
            if text.hasPrefix("第"), let r = text.range(of: "版 · ") {
                snap["summary"] = "第\(v)版 · " + String(text[r.upperBound...])
            }
        }
        snap["source"] = source
        snap["savedAt"] = Date().timeIntervalSince1970

        if let cur, !(cur.ctxInt("version") == snap.ctxInt("version")
                      && cur.ctxString("summary") == snap.ctxString("summary")) {
            // 和 current 一模一样（同一版重试 / 重复落盘）就不进历史，免得「撤销」撤出个复制品。
            hist.insert(cur, at: 0)
        }
        // 同一版重复落盘（重试 / 换设备后首次拉取）只留一份，别把历史刷成噪声。
        var seen = Set<Int>()
        hist = hist.filter { row in
            let v = row.ctxInt("version")
            guard v > 0 else { return true }
            return seen.insert(v).inserted
        }
        if hist.count > maxHistory { hist = Array(hist.prefix(maxHistory)) }

        b["current"] = snap
        b["history"] = hist
        buckets[key] = b
        all["buckets"] = buckets
        writeAll(all)
        return snap
    }

    /// 撤销上一版：**纯本地**回滚，不请求服务端。
    ///
    /// 把 `history` 头部恢复成 `current`，原 current 压到 history **末尾**
    /// （不丢：继续点就是一路往回退，退到底会提示「没有可撤销的上一版」）。
    /// - Returns: 回滚后的当前版；没有历史 → nil。
    @discardableResult
    static func undo(persona: String = "") -> [String: Any]? {
        ioLock.lock()
        defer { ioLock.unlock() }
        var all = readAll()
        var buckets = (all["buckets"] as? [String: Any]) ?? [:]
        let key = bucket(persona)
        var b = (buckets[key] as? [String: Any]) ?? [:]
        var hist = (b["history"] as? [[String: Any]]) ?? []
        guard !hist.isEmpty else { return nil }

        let prev = hist.removeFirst()
        if let cur = b["current"] as? [String: Any] { hist.append(cur) }
        if hist.count > maxHistory { hist = Array(hist.prefix(maxHistory)) }

        b["current"] = prev
        b["history"] = hist
        buckets[key] = b
        all["buckets"] = buckets
        writeAll(all)
        return prev
    }

    /// 服务端这次只给了算力、没存正文（`local_only` / 空壳）：**不算失败**，
    /// 页面继续显示本机那份，别弹错误。
    static func isLocalOnly(_ raw: [String: Any]) -> Bool {
        if raw.ctxBool("local_only") || raw.ctxBool("localOnly") { return true }
        return raw.ctxString("summary").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 只有白名单字段的一份快照（顺带把 `sections` 这种嵌套数组按原样带走）。
    private static func snapshot(_ raw: [String: Any]) -> [String: Any] {
        var d: [String: Any] = [:]
        for key in fields {
            guard let v = raw[key], !(v is NSNull) else { continue }
            d[key] = v
        }
        return d
    }

    // MARK: 磁盘

    private static func readAll() -> [String: Any] {
        guard let data = try? Data(contentsOf: url),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ["schema": schema]
        }
        // 结构版本不对：不当数据用（也不删文件，留给排查）。
        if let v = obj["schema"] as? NSNumber, v.intValue != schema {
            NSLog("[MemoryLocalStore] schema \(v.intValue) != \(schema), ignore")
            return ["schema": schema]
        }
        return obj
    }

    private static func bucketDict(_ all: [String: Any], _ persona: String) -> [String: Any] {
        guard let buckets = all["buckets"] as? [String: Any],
              let b = buckets[bucket(persona)] as? [String: Any] else { return [:] }
        return b
    }

    private static func writeAll(_ root: [String: Any]) {
        var out = root
        out["schema"] = schema
        out["updatedAt"] = Date().timeIntervalSince1970
        guard JSONSerialization.isValidJSONObject(out),
              let data = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]) else {
            NSLog("[MemoryLocalStore] encode failed, skip write")
            return
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("[MemoryLocalStore] write failed: \(error.localizedDescription)")
        }
    }
}

struct ContextLastItem: Identifiable {
    var id: String { key }
    let key: String
    let label: String
    let text: String
    let pct: Double
    let chars: Int
    let tokens: Int

    static func parse(_ any: [String: Any]) -> ContextLastItem {
        ContextLastItem(
            key: any.ctxString("key"),
            label: any.ctxString("label"),
            text: any.ctxString("text"),
            pct: any.ctxDouble("pct"),
            chars: any.ctxInt("chars"),
            tokens: any.ctxInt("tokens")
        )
    }
}

struct ContextLastData {
    var time = ""
    var mode = "auto"
    var modeLabel = "自动压缩"
    var used = 0
    var usedTokens = 0
    var budget = 0
    var usedText = ""
    var budgetText = ""
    var items: [ContextLastItem] = []
    var omittedCount = 0
    var omittedHint = ""

    /// 进度条比例：0...1，后端预算为 0 时兜底 0，不画满屏。
    var ratio: Double {
        guard budget > 0 else { return 0 }
        return min(1, max(0, Double(usedTokens) / Double(budget)))
    }

    static func parse(_ json: [String: Any]) -> ContextLastData {
        let d = (json["data"] as? [String: Any]) ?? json
        var s = ContextLastData()
        s.time = d.ctxString("time")
        s.mode = d.ctxString("mode", default: "auto")
        s.modeLabel = d.ctxString("modeLabel", default: "自动压缩")
        s.used = d.ctxInt("used")
        s.usedTokens = d.ctxInt("usedTokens")
        s.budget = d.ctxInt("budget")
        s.usedText = d.ctxString("usedText")
        s.budgetText = d.ctxString("budgetText")
        s.omittedCount = d.ctxInt("omittedCount")
        s.omittedHint = d.ctxString("omittedHint")
        if let arr = d["items"] as? [[String: Any]] {
            s.items = arr.map { ContextLastItem.parse($0) }
        }
        return s
    }
}

// MARK: - 字典安全取值（只给本模块用，不改全局 APIClient）
extension Dictionary where Key == String, Value == Any {
    func ctxString(_ k: String, default fallback: String = "") -> String {
        (self[k] as? String) ?? fallback
    }
    func ctxInt(_ k: String, default fallback: Int = 0) -> Int {
        if let n = self[k] as? NSNumber { return n.intValue }
        if let s = self[k] as? String, let v = Int(s) { return v }
        return fallback
    }
    func ctxDouble(_ k: String, default fallback: Double = 0) -> Double {
        if let n = self[k] as? NSNumber { return n.doubleValue }
        if let s = self[k] as? String, let v = Double(s) { return v }
        return fallback
    }
    func ctxBool(_ k: String, default fallback: Bool = false) -> Bool {
        if let n = self[k] as? NSNumber { return n.boolValue }
        if let s = self[k] as? String { return s == "1" || s.lowercased() == "true" }
        return fallback
    }
}

// MARK: - 「这次带了什么」底部弹窗
//
// 严格照截图：标题 + 「最近一次发送 · 12-08 18:07」+「≈ 15.7k / 26.6k · 自动压缩」
// + 棕/橙/蓝三段进度条 + 三条明细 + 未带上提示 + 底部两个按钮。
// 所有数字都来自 `/v1/context/last`，本地不写死任何统计值。
struct ContextLastSheet: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

    /// 点「上下文设置」→ 关掉弹窗后由外层 push ContextMemoryView（Sheet 内不能 push）。
    var onOpenSettings: (() -> Void)? = nil

    @State private var last = ContextLastData()
    @State private var loading = true
    @State private var tip = ""
    @State private var showIndex = false

    /// 三段颜色：棕（人设）/ 橙（前提摘要）/ 蓝（聊天原话），和截图一致。
    private let segmentColors: [Color] = [
        Color.hex(0xB4896B), Color.hex(0xE2A259), Color.hex(0x6B93C9)
    ]

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    Text("最近一次发送 · \(last.time.isEmpty ? "—" : last.time)")
                        .font(.ae(size: 12.5))
                        .foregroundStyle(AE.textSecondary)

                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("≈ \(last.usedText.isEmpty ? "0" : last.usedText) / \(last.budgetText.isEmpty ? "0" : last.budgetText)")
                            .font(.ae(size: 19, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                        Text("· \(last.modeLabel)")
                            .font(.ae(size: 12.5))
                            .foregroundStyle(AE.textSecondary)
                    }

                    segmentBar

                    VStack(spacing: 12) {
                        ForEach(Array(last.items.enumerated()), id: \.element.id) { pair in
                            detailRow(pair.element, color: segmentColors[min(pair.offset, 2)])
                        }
                    }

                    if !last.omittedHint.isEmpty {
                        Text(last.omittedHint)
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 2)
                    }

                    if !tip.isEmpty {
                        Text(tip)
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                    }

                    HStack(spacing: 12) {
                        Button {
                            showIndex = true
                        } label: {
                            Text("记忆索引")
                                .font(.ae(size: 14, weight: .medium))
                                .foregroundStyle(AE.accent)
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)

                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                onOpenSettings?()
                            }
                        } label: {
                            Text("上下文设置")
                                .font(.ae(size: 14, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 4)
                }
                .padding(20)
                .padding(.bottom, 24)
            }
            // 2026-12-12：sheet 也有系统不透明底，自己垫一张背景
            .appBackground()
            .navigationTitle("这次带了什么")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }.foregroundStyle(AE.accent)
                }
            }
            .glassSheetBackground()
            .task { await load() }
            .sheet(isPresented: $showIndex) {
                ContextIndexSheet()
                    .environmentObject(session)
            }
        }
    }

    /// 分段进度条：每段的宽度 = 该项占比 × 整条长度，剩余部分是灰色轨道。
    private var segmentBar: some View {
        GeometryReader { geo in
            let track = max(0, geo.size.width)
            ZStack(alignment: .leading) {
                Capsule().fill(AE.accentSoft)
                HStack(spacing: 2) {
                    ForEach(Array(last.items.enumerated()), id: \.element.id) { pair in
                        let w = track * CGFloat(min(1, max(0, pair.element.pct / 100.0)))
                        if w > 0 {
                            Capsule()
                                .fill(segmentColors[min(pair.offset, 2)])
                                .frame(width: w)
                        }
                    }
                }
                // 已用 / 预算 的总进度提示线（不盖住三段色，只画一条细线）
                Rectangle()
                    .fill(AE.textPrimary.opacity(0.55))
                    .frame(width: max(0, track * CGFloat(last.ratio)), height: 2)
                    .offset(y: 9)
            }
        }
        .frame(height: 20)
    }

    private func detailRow(_ item: ContextLastItem, color: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(color).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.label)
                    .font(.ae(size: 13.5))
                    .foregroundStyle(AE.textPrimary)
                HStack(spacing: 4) {
                    Text("≈\(item.text)")
                    Text("·\(Int(item.pct.rounded()))%")
                }
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
            }
            Spacer(minLength: 6)
        }
    }

    private func load() async {
        do {
            let json = try await APIClient.contextLast(token: session.token)
            await MainActor.run {
                last = ContextLastData.parse(json)
                loading = false
            }
        } catch {
            await MainActor.run {
                tip = APIError.userFacingMessage(code: (error as? APIError).map {
                    if case let .http(c, _) = $0 { return c }
                    return 0
                } ?? 0, serverMessage: error.localizedDescription)
                loading = false
            }
        }
    }
}

// MARK: - 记忆索引（版本历史）
//
// 「记忆索引」在设置页与「这次带了什么」里各出现一次，共用同一个视图。
//
// 2026-12-14：正文只存本机，所以索引**先读本机**（`MemoryLocalStore`：current + history）；
// 本机一版都没有时才回退到 `/v1/context/premise/history`（老服务端 / 迁移期）。
// 空列表显示占位，不造假版本。
struct ContextIndexSheet: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

    @State private var items: [ContextPremiseData] = []
    @State private var tip = ""

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    if items.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "books.vertical")
                                .font(.ae(size: 30))
                                .foregroundStyle(AE.textSecondary)
                            Text(tip.isEmpty ? "还没有记忆索引，先做一次压缩吧" : tip)
                                .font(.ae(size: 12.5))
                                .foregroundStyle(AE.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 70)
                    } else {
                        ForEach(items) { p in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(p.versionLabel)
                                        .font(.ae(size: 14, weight: .semibold))
                                        .foregroundStyle(AE.textPrimary)
                                    if p.isCurrent {
                                        Text("使用中")
                                            .font(.ae(size: 10.5, weight: .medium))
                                            .foregroundStyle(AE.accent)
                                            .padding(.horizontal, 7).padding(.vertical, 3)
                                            .background(AE.accentSoft, in: Capsule())
                                    }
                                    if p.undone {
                                        Text("已撤销")
                                            .font(.ae(size: 10.5))
                                            .foregroundStyle(AE.textSecondary)
                                    }
                                    Spacer()
                                }
                                Text("\(p.dateRange) · \(p.msgCount)条 · \(p.segments)段 · 约≈\(p.chars)字")
                                    .font(.ae(size: 12))
                                    .foregroundStyle(AE.textSecondary)
                                if !p.summary.isEmpty {
                                    Text(p.summary)
                                        .font(.ae(size: 12))
                                        .foregroundStyle(AE.textSecondary)
                                        .lineLimit(3)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
                        }
                    }
                }
                .padding(18)
            }
            // 2026-12-12：sheet 也有系统不透明底，自己垫一张背景
            .appBackground()
            .navigationTitle("记忆索引")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.foregroundStyle(AE.accent)
                }
            }
            .glassSheetBackground()
            .task { await load() }
        }
    }

    private func load() async {
        // 1) 本机：current 打「使用中」，history 按新旧排（最新在前）。
        let localCurrent = MemoryLocalStore.current()
        let localHistory = MemoryLocalStore.history()
        if localCurrent != nil || !localHistory.isEmpty {
            var rows: [ContextPremiseData] = []
            if let localCurrent {
                var p = ContextPremiseData.parse(localCurrent)
                p.isCurrent = true
                rows.append(p)
            }
            for row in localHistory {
                var p = ContextPremiseData.parse(row)
                p.isCurrent = false
                rows.append(p)
            }
            await MainActor.run { items = rows; tip = "" }
            return
        }
        // 2) 本机一版都没有 → 老服务端还有历史就看一眼（只读，不落本机）。
        do {
            let json = try await APIClient.contextPremiseHistory(token: session.token)
            let d = (json["data"] as? [String: Any]) ?? json
            let rows = (d["items"] as? [[String: Any]]) ?? []
            await MainActor.run { items = rows.map { ContextPremiseData.parse($0) } }
        } catch {
            await MainActor.run { tip = error.localizedDescription }
        }
    }
}

// MARK: - 回溯（长按菜单动作）
//
// 传整条消息文本给 `/v1/context/recall?msg=`，展示当时的几句原话、当时摘要和配置。
struct ContextRecallSheet: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss
    let msg: String

    @State private var messages: [[String: Any]] = []
    @State private var premise = ContextPremiseData()
    @State private var config = ContextConfigData()
    @State private var marks: [[String: Any]] = []
    @State private var tip = ""

    private var shortMsg: String {
        let t = msg.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(t.prefix(18)) + (t.count > 18 ? "…" : "")
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("「\(shortMsg)」当时的上下文")
                        .font(.ae(size: 13))
                        .foregroundStyle(AE.textSecondary)

                    section(title: "当时的几句原话") {
                        if messages.isEmpty {
                            Text("没有找到这条消息的聊天记录")
                                .font(.ae(size: 12.5))
                                .foregroundStyle(AE.textSecondary)
                        } else {
                            ForEach(Array(messages.enumerated()), id: \.offset) { pair in
                                let row = pair.element
                                HStack(alignment: .top, spacing: 8) {
                                    Text((row["role"] as? String) == "user" ? "我" : "TA")
                                        .font(.ae(size: 11, weight: .semibold))
                                        .foregroundStyle(AE.accent)
                                        .frame(width: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(row["content"] as? String ?? "")
                                            .font(.ae(size: 13))
                                            .foregroundStyle(AE.textPrimary)
                                            .lineLimit(4)
                                        Text(row["time"] as? String ?? "")
                                            .font(.ae(size: 11))
                                            .foregroundStyle(AE.textSecondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }

                    section(title: "当时带的前提摘要") {
                        Text(premise.versionLabel + " · " + premise.dateRange +
                             " · \(premise.msgCount)条 · 约≈\(premise.chars)字")
                            .font(.ae(size: 12.5))
                            .foregroundStyle(AE.textPrimary)
                        if !premise.summary.isEmpty {
                            Text(premise.summary)
                                .font(.ae(size: 12))
                                .foregroundStyle(AE.textSecondary)
                                .lineLimit(5)
                        }
                    }

                    section(title: "当时的记忆设置") {
                        Text("\(config.memoryMode == "auto" ? "自动压缩" : "只带最近几轮") · \(config.tierDesc.isEmpty ? config.tier : config.tierDesc) · 最多带 \(config.maxContextChars) 字")
                            .font(.ae(size: 12.5))
                            .foregroundStyle(AE.textPrimary)
                    }

                    if !marks.isEmpty {
                        section(title: "标记为重要的记忆") {
                            ForEach(Array(marks.enumerated()), id: \.offset) { pair in
                                Text(pair.element["content"] as? String ?? "")
                                    .font(.ae(size: 12))
                                    .foregroundStyle(AE.textSecondary)
                                    .lineLimit(2)
                            }
                        }
                    }

                    if !tip.isEmpty {
                        Text(tip).font(.ae(size: 12)).foregroundStyle(AE.textSecondary)
                    }
                }
                .padding(18)
            }
            // 2026-12-12：sheet 也有系统不透明底，自己垫一张背景（材质会把它柔化，不抢内容）
            .appBackground()
            .navigationTitle("回溯")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.foregroundStyle(AE.accent)
                }
            }
            .glassSheetBackground()
            .task { await load() }
        }
    }

    @ViewBuilder
    private func section<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.ae(size: 14, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
    }

    private func load() async {
        do {
            let json = try await APIClient.contextRecall(token: session.token, msg: msg)
            let d = (json["data"] as? [String: Any]) ?? json
            await MainActor.run {
                messages = (d["messages"] as? [[String: Any]]) ?? []
                premise = ContextPremiseData.parse(d["premise"] as? [String: Any])
                config = ContextConfigData.parse(d["config"] as? [String: Any])
                marks = (d["marks"] as? [[String: Any]]) ?? []
            }
        } catch {
            await MainActor.run { tip = error.localizedDescription }
        }
    }
}
