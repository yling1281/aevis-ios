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
                        .font(.system(size: 12.5))
                        .foregroundStyle(AE.textSecondary)

                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("≈ \(last.usedText.isEmpty ? "0" : last.usedText) / \(last.budgetText.isEmpty ? "0" : last.budgetText)")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                        Text("· \(last.modeLabel)")
                            .font(.system(size: 12.5))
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
                            .font(.system(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 2)
                    }

                    if !tip.isEmpty {
                        Text(tip)
                            .font(.system(size: 12))
                            .foregroundStyle(AE.textSecondary)
                    }

                    HStack(spacing: 12) {
                        Button {
                            showIndex = true
                        } label: {
                            Text("记忆索引")
                                .font(.system(size: 14, weight: .medium))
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
                                .font(.system(size: 14, weight: .medium))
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
                    .font(.system(size: 13.5))
                    .foregroundStyle(AE.textPrimary)
                HStack(spacing: 4) {
                    Text("≈\(item.text)")
                    Text("·\(Int(item.pct.rounded()))%")
                }
                .font(.system(size: 12))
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
// 数据来自 `/v1/context/premise/history`，空列表显示占位，不造假版本。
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
                                .font(.system(size: 30))
                                .foregroundStyle(AE.textSecondary)
                            Text(tip.isEmpty ? "还没有记忆索引，先做一次压缩吧" : tip)
                                .font(.system(size: 12.5))
                                .foregroundStyle(AE.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 70)
                    } else {
                        ForEach(items) { p in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(p.versionLabel)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(AE.textPrimary)
                                    if p.isCurrent {
                                        Text("使用中")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(AE.accent)
                                            .padding(.horizontal, 7).padding(.vertical, 3)
                                            .background(AE.accentSoft, in: Capsule())
                                    }
                                    if p.undone {
                                        Text("已撤销")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(AE.textSecondary)
                                    }
                                    Spacer()
                                }
                                Text("\(p.dateRange) · \(p.msgCount)条 · \(p.segments)段 · 约≈\(p.chars)字")
                                    .font(.system(size: 12))
                                    .foregroundStyle(AE.textSecondary)
                                if !p.summary.isEmpty {
                                    Text(p.summary)
                                        .font(.system(size: 12))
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
                        .font(.system(size: 13))
                        .foregroundStyle(AE.textSecondary)

                    section(title: "当时的几句原话") {
                        if messages.isEmpty {
                            Text("没有找到这条消息的聊天记录")
                                .font(.system(size: 12.5))
                                .foregroundStyle(AE.textSecondary)
                        } else {
                            ForEach(Array(messages.enumerated()), id: \.offset) { pair in
                                let row = pair.element
                                HStack(alignment: .top, spacing: 8) {
                                    Text((row["role"] as? String) == "user" ? "我" : "TA")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(AE.accent)
                                        .frame(width: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(row["content"] as? String ?? "")
                                            .font(.system(size: 13))
                                            .foregroundStyle(AE.textPrimary)
                                            .lineLimit(4)
                                        Text(row["time"] as? String ?? "")
                                            .font(.system(size: 11))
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
                            .font(.system(size: 12.5))
                            .foregroundStyle(AE.textPrimary)
                        if !premise.summary.isEmpty {
                            Text(premise.summary)
                                .font(.system(size: 12))
                                .foregroundStyle(AE.textSecondary)
                                .lineLimit(5)
                        }
                    }

                    section(title: "当时的记忆设置") {
                        Text("\(config.memoryMode == "auto" ? "自动压缩" : "只带最近几轮") · \(config.tierDesc.isEmpty ? config.tier : config.tierDesc) · 最多带 \(config.maxContextChars) 字")
                            .font(.system(size: 12.5))
                            .foregroundStyle(AE.textPrimary)
                    }

                    if !marks.isEmpty {
                        section(title: "标记为重要的记忆") {
                            ForEach(Array(marks.enumerated()), id: \.offset) { pair in
                                Text(pair.element["content"] as? String ?? "")
                                    .font(.system(size: 12))
                                    .foregroundStyle(AE.textSecondary)
                                    .lineLimit(2)
                            }
                        }
                    }

                    if !tip.isEmpty {
                        Text(tip).font(.system(size: 12)).foregroundStyle(AE.textSecondary)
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
                .font(.system(size: 14, weight: .semibold))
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
