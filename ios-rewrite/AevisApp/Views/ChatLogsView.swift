import SwiftUI

/// 对话历史（按竞品截图 1:1 还原）：标题「对话历史」+ 一行说明 + 每轮记录 + 点一条看明细。
///
/// 数据只来自 `GET /v1/chat/logs`（items[] / next，后端 `srv_edit/aevis_growth.py` 的 chat_logs）：
///   id / request_id / at / persona / role / model / status / chars / tokens / est / bars / content
/// 后端**没有**的元素一律不渲染，不编数据：
///   · 事件类型（截图里的「对话 / compact」）→ 后端无此字段，用真实的 role 派生「用户提问 / 助手回复」
///   · 「请求体 39,577 字」→ 只有本条内容字数 chars，就写「字」，不谎称请求体
///   · 「实际回复：A ✓ → B ✓」模型链 → 后端无，不画
///   · 单轮墨点 → 后端无（墨点只有 stats 里的汇总），不显示 0.00 墨点
///   · 请求体分段构成（人设 / 工具协议 / 聊天记录 …）→ 后端无，故没有图例
/// 分段条用后端真给的 `bars`（本条正文切 16 段的字数分布），16 段循环 8 色。
/// `est=1` = token 是历史估算值、不可信 → 显示「—」而不是 0（既定规则，别改）。
struct ChatLogsView: View {
    @EnvironmentObject private var session: Session
    /// 自绘返回胶囊要用：本页藏掉了系统导航栏，返回只能自己发。
    @Environment(\.dismiss) private var dismiss

    @State private var items: [GrowthAPI.ChatLogEntry] = []
    @State private var nextCursor: String? = nil
    @State private var loading = false
    @State private var loaded = false
    @State private var selected: GrowthAPI.ChatLogEntry? = nil

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                Text("和这个角色的每一轮对话：时间、实际回答的模型、用量。"
                     + "所选模型出错、改由别的模型回复时，这里会列出试过的模型。")
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
                    .padding(.bottom, 2)

                if items.isEmpty {
                    emptyState
                } else {
                    ForEach(items) { entry in
                        logCard(entry)
                    }
                    loadMoreRow
                }
            }
            .padding(16)
            // 底部安全区：最后一行要能滚到 home indicator 之上（30 会被吞掉一截）。
            .padding(.bottom, 48)
        }
        .background(Color.clear)
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        // 2026-12-14：和设置里其它二级页同一套顶栏 —— 自绘磨砂返回胶囊。
        // 父页已经把导航栏藏了，这里再靠系统返回键就是「进得去、退不出来」。
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                AEBackPill(title: "对话历史") { dismiss() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 6)
        }
        // 系统导航栏整条藏掉：否则会和自绘胶囊叠成两条顶栏。
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("对话历史")
        .navigationBarTitleDisplayMode(.inline)
        .hidesCapsuleDock()
        .toolbar(.hidden, for: .tabBar)
        .task { await self.reload() }
        .sheet(item: $selected) { entry in
            ChatLogSheet(entry: entry)
        }
    }

    // MARK: - 单条记录

    private func logCard(_ entry: GrowthAPI.ChatLogEntry) -> some View {
        Button {
            self.selected = entry
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(headLine(entry))
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(mainLine(entry))
                    .font(.ae(size: 13, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                if ChatLogText.hasBars(entry) {
                    SegmentedBar(values: entry.bars)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(AE.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// 第一行：时间 · 类型 ·（人设）。截图首行是「时间 · 对话」，我们的事件类型只能由 role 得出。
    private func headLine(_ entry: GrowthAPI.ChatLogEntry) -> String {
        var parts = [ChatLogText.stamp(entry), ChatLogText.kind(entry)]
        if !entry.persona.isEmpty { parts.append(entry.persona) }
        if entry.status == "fail" { parts.append("失败") }
        return parts.joined(separator: " · ")
    }

    /// 主行：模型 · 用量 · 字数（用的都是后端真字段）。
    private func mainLine(_ entry: GrowthAPI.ChatLogEntry) -> String {
        var parts = [entry.model.isEmpty ? "（未记录模型）" : entry.model,
                     ChatLogText.tokens(entry)]
        if entry.chars > 0 { parts.append("\(ChatLogText.thousands(entry.chars)) 字") }
        return parts.joined(separator: " · ")
    }

    // MARK: - 空态 / 加载更多

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.ae(size: 26))
                .foregroundStyle(AE.textSecondary)
            Text(loaded ? "这个角色还没有对话记录" : "加载中…")
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .background(AE.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var loadMoreRow: some View {
        if nextCursor != nil {
            Button {
                Task { await self.loadMore() }
            } label: {
                HStack(spacing: 6) {
                    if loading { ProgressView().controlSize(.mini) }
                    Text(loading ? "加载中…" : "加载更多")
                        .font(.ae(size: 12, weight: .medium))
                        .foregroundStyle(AE.accent)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(AE.accentSoft, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(loading)
        }
    }

    // MARK: - 数据（cursor/limit 语义沿用旧逻辑，只把范围改成全部）

    private func reload() async {
        await MainActor.run {
            loading = true
            nextCursor = nil
        }
        // range=all：这是「每一轮对话」的全量历史，截图里也没有时间范围切换。
        let result = await GrowthAPI.chatLogs(
            cursor: nil, token: session.token, limit: 20, range: "all")
        await MainActor.run {
            items = result.rows
            nextCursor = result.nextCursor
            loading = false
            loaded = true
        }
    }

    private func loadMore() async {
        guard !loading, let cursor = nextCursor else { return }
        await MainActor.run { loading = true }
        let result = await GrowthAPI.chatLogs(
            cursor: cursor, token: session.token, limit: 20, range: "all")
        await MainActor.run {
            if !result.rows.isEmpty {
                var seen = Set(items.map { $0.id })
                let fresh = result.rows.filter { seen.insert($0.id).inserted }
                items.append(contentsOf: fresh)
            }
            nextCursor = result.nextCursor
            loading = false
        }
    }
}

// MARK: - 共用取词 / 格式化

private enum ChatLogText {
    /// 后端 bars 全是 0（空内容）时不算有分布，别画空条。
    static func hasBars(_ e: GrowthAPI.ChatLogEntry) -> Bool {
        e.bars.contains { $0 > 0 }
    }

    /// 「2026-11-25 03:44:04」。新版后端写的是 UTC ISO（带 T），转本机时区；
    /// 老格式（空格分隔、本地时间）原样显示，免得凭空加 8 小时。
    static func stamp(_ e: GrowthAPI.ChatLogEntry) -> String {
        let raw = (e.at.isEmpty ? e.createdAt : e.at).trimmingCharacters(in: .whitespaces)
        if raw.isEmpty { return "—" }
        if raw.contains("T"), let local = utcToLocal(raw) { return local }
        return String(raw.prefix(19)).replacingOccurrences(of: "T", with: " ")
    }

    private static func utcToLocal(_ raw: String) -> String? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        guard let date = parser.date(from: String(raw.prefix(19))) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    /// 事件类型：后端没有 kind 字段，只能按 role 说真话。
    static func kind(_ e: GrowthAPI.ChatLogEntry) -> String {
        switch e.role {
        case "user": return "用户提问"
        case "assistant": return "助手回复"
        default: return "对话"
        }
    }

    /// est=1 是历史估算值 → 「—」，不显示 0，也不假装精确。
    static func tokens(_ e: GrowthAPI.ChatLogEntry) -> String {
        if e.est == 1 { return "用量 —" }
        if e.tokens > 0 { return "\(thousands(e.tokens)) tokens" }
        return "用量 —"
    }

    static func thousands(_ n: Int) -> String {
        if n <= 0 { return "0" }
        let digits = String(n)
        if digits.count <= 3 { return digits }
        var out = ""
        for (i, ch) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return out
    }
}

// MARK: - 彩色分段条

/// 一行彩色分段条：按每段占比分宽度（后端 bars = 本条正文切 16 段的字数）。
/// 固定 8 色循环：深靛 / 紫 / 青 / 橙 / 橙红 / 绿 / 蓝 / 灰绿。
private struct SegmentedBar: View {
    let values: [Int]
    var height: CGFloat = 8

    private static let colors: [Color] = [
        Color.hex(0x2F3A56),  // 深靛
        Color.hex(0x8B5CF6),  // 紫
        Color.hex(0x22B8CF),  // 青
        Color.hex(0xF59E0B),  // 橙
        Color.hex(0xF06A4A),  // 橙红
        Color.hex(0x38A169),  // 绿
        Color.hex(0x3B82F6),  // 蓝
        Color.hex(0x7C8B8A)   // 灰绿
    ]

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let total = max(values.reduce(0, +), 1)
            HStack(spacing: 0) {
                ForEach(Array(values.enumerated()), id: \.offset) { idx, value in
                    Rectangle()
                        .fill(SegmentedBar.colors[idx % SegmentedBar.colors.count])
                        .frame(width: width * CGFloat(max(value, 0)) / CGFloat(total),
                               height: height)
                }
            }
            .frame(width: width, alignment: .leading)
            .clipped()
        }
        .frame(height: height)
        .background(AE.accentSoft)
        .clipShape(Capsule())
    }
}

// MARK: - 明细 sheet

/// 点一条记录从底部弹出的明细。只列后端真有的字段；
/// 截图里的「请求体 X 字」「人设 32% / 工具协议 25% …」没有数据来源，不编。
private struct ChatLogSheet: View {
    let entry: GrowthAPI.ChatLogEntry
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("本条明细")
                            .font(.ae(size: 17, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                        Spacer(minLength: 0)
                        if entry.chars > 0 {
                            Text("\(ChatLogText.thousands(entry.chars)) 字")
                                .font(.ae(size: 13))
                                .foregroundStyle(AE.textSecondary)
                        }
                    }

                    Text(ChatLogText.stamp(entry) + " · " + ChatLogText.kind(entry))
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)

                    if ChatLogText.hasBars(entry) {
                        SegmentedBar(values: entry.bars)
                        Text("内容分布 · 本条正文切 \(entry.bars.count) 段")
                            .font(.ae(size: 10))
                            .foregroundStyle(AE.textSecondary)
                    }

                    VStack(spacing: 0) {
                        detailRow("时间", ChatLogText.stamp(entry))
                        divider
                        detailRow("类型", ChatLogText.kind(entry))
                        divider
                        detailRow("人设", entry.persona.isEmpty ? "—" : entry.persona)
                        divider
                        detailRow("模型", entry.model.isEmpty ? "—" : entry.model)
                        divider
                        detailRow("用量", ChatLogText.tokens(entry))
                        divider
                        detailRow("字数", "\(ChatLogText.thousands(entry.chars)) 字")
                        divider
                        detailRow("状态", entry.status == "fail" ? "失败" : "成功")
                        divider
                        detailRow("请求 ID", entry.requestId.isEmpty ? "—" : entry.requestId)
                    }
                    .padding(.horizontal, 12)
                    .background(AE.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if entry.est == 1 {
                        Text("这一轮的 token 是历史估算值，不计入用量统计，所以这里显示「—」。")
                            .font(.ae(size: 11))
                            .foregroundStyle(AE.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !entry.content.isEmpty {
                        Text(entry.content)
                            .font(.ae(size: 13))
                            .foregroundStyle(AE.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(AE.accentSoft,
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    Button {
                        dismiss()
                    } label: {
                        Text("知道了")
                            .font(.ae(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(AE.accentDeep,
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
                .padding(16)
            }
            .background(Color.clear)
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var divider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.12))
            .frame(height: 1)
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            HStack(spacing: 6) {
                Circle()
                    .fill(AE.textSecondary.opacity(0.35))
                    .frame(width: 5, height: 5)
                Text(label)
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
            }
            .frame(width: 84, alignment: .leading)
            Text(value)
                .font(.ae(size: 12))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 9)
    }
}
