import SwiftUI

/// 日志看板（按用户截图做）：时间范围 + 两个入口 + 四宫格统计 + 消耗趋势 + 模型占比 + 每轮日志。
/// 数字全部来自 `/v1/chat/logs/stats`，列表来自 `/v1/chat/logs`；
/// est=1 的 token 是估算值、不可信，后端统计只累加 est=0，客户端只展示不据此算账。
/// 接口失败 / 空数据一律显示占位与重试，不生成本地假数据。
struct ChatLogsView: View {
    @EnvironmentObject private var session: Session

    private let rangeTabs = ["今天", "近7天", "近30天", "全部"]
    private let rangeKeys = ["today", "7d", "30d", "all"]

    @State private var rangeIndex = 1                 // 默认近7天
    @State private var stats: GrowthAPI.ChatLogStats? = nil
    @State private var items: [GrowthAPI.ChatLogEntry] = []
    @State private var nextCursor: String? = nil
    @State private var loadingStats = false
    @State private var loadingList = false
    @State private var statsLoaded = false
    @State private var listLoaded = false
    @State private var statsError = ""
    @State private var listError = ""
    @State private var query = ""
    @State private var roleFilter = 0
    @State private var modelFilter = 0
    @State private var statusFilter = 0
    @State private var selectedEntry: GrowthAPI.ChatLogEntry? = nil
    @State private var showUsage = false
    @State private var showRequests = false

    private var range: String {
        rangeKeys[min(max(rangeIndex, 0), rangeKeys.count - 1)]
    }

    private var modelOptions: [String] {
        ["全部"] + (stats?.modelShare.map { $0.name } ?? [])
    }

    private var roleValue: String {
        ["", "user", "assistant"][min(max(roleFilter, 0), 2)]
    }

    private var statusValue: String {
        ["", "ok", "fail"][min(max(statusFilter, 0), 2)]
    }

    private var modelValue: String {
        let opts = modelOptions
        guard modelFilter > 0, opts.indices.contains(modelFilter) else { return "" }
        return opts[modelFilter]
    }

    private struct LogGroup: Identifiable {
        let id: String
        let title: String
        var items: [GrowthAPI.ChatLogEntry]
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                SegmentedTabs(tabs: rangeTabs, selected: $rangeIndex)
                    .frame(maxWidth: 360)
                    .onChange(of: rangeIndex) { _ in
                        Task { await self.reloadAll() }
                    }

                entryRow(systemImage: "chart.bar.doc.horizontal", title: "额度与小鱼干明细") {
                    self.showUsage = true
                }
                entryRow(systemImage: "list.bullet.rectangle", title: "请求记录") {
                    self.showRequests = true
                }

                statsSection
                logsSection
            }
            .padding(16)
            .padding(.bottom, 30)
        }
        .background(Color.clear)
        .navigationTitle("日志")
        .navigationBarTitleDisplayMode(.inline)
        .hidesCapsuleDock()
        .toolbar(.hidden, for: .tabBar)
        .task { await self.reloadAll() }
        .onChange(of: roleFilter) { _ in Task { await self.reloadList() } }
        .onChange(of: modelFilter) { _ in Task { await self.reloadList() } }
        .onChange(of: statusFilter) { _ in Task { await self.reloadList() } }
        .sheet(item: $selectedEntry) { entry in
            ChatLogDetailView(entry: entry)
        }
        .sheet(isPresented: $showUsage) {
            UsageLedgerSheet(token: self.session.token)
        }
        .sheet(isPresented: $showRequests) {
            RequestRecordsSheet(range: self.range, token: self.session.token)
        }
    }

    // MARK: - 顶部两个入口

    private func entryRow(systemImage: String, title: String,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 28, height: 28)
                    .background(
                        AE.accentSoft,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AE.textSecondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .glassCard(cornerRadius: 16, material: .thin, tintOpacity: 0.16)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 统计区

    private var statsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if stats == nil && loadingStats {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("统计加载中…")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
                .glassCard(cornerRadius: AE.cardRadius, material: .thin, tintOpacity: 0.16)
            } else if let s = stats {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10)
                    ],
                    spacing: 10
                ) {
                    statCard(
                        title: "对话轮数",
                        value: "\(s.rounds)轮",
                        note: s.failed > 0 ? "失败 \(s.failed) 轮" : "全部正常"
                    )
                    statCard(
                        title: "常用模型【按次】",
                        value: s.topModel?.name ?? "—",
                        note: s.topModel.map { "\($0.rounds)轮 · \(Int($0.share * 100))%" }
                            ?? "暂无记录"
                    )
                    statCard(
                        title: "Token 消耗",
                        value: "\(compact(s.tokens.total)) tokens",
                        note: "每轮约 \(compact(s.tokens.perRound))"
                    )
                    statCard(
                        title: "小鱼干消耗",
                        value: "\(s.points.total)",
                        note: "每轮约 \(s.points.perRound)"
                    )
                }
                trendCard(s)
                modelShareCard(s)
            } else if statsLoaded {
                placeholder(
                    statsError.isEmpty ? "暂无统计数据" : statsError,
                    retry: { Task { await self.reloadStats() } }
                )
            }
        }
    }

    private func statCard(title: String, value: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(value)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(note)
                .font(.system(size: 10))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .frame(minHeight: 88)
        .glassCard(cornerRadius: AE.cardRadius, material: .thin, tintOpacity: 0.16)
    }

    /// 原生 SwiftUI 柱状图：按天 token，最高那天在顶部标注。不引第三方图表库。
    private func trendCard(_ s: GrowthAPI.ChatLogStats) -> some View {
        let maxV = s.series.map { $0.tokens }.max() ?? 0
        let peak = s.series.max { $0.tokens < $1.tokens }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("消耗趋势")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
                if let peak, maxV > 0 {
                    Text("\(peak.d) \(compact(maxV)) tokens")
                        .font(.system(size: 10))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }
            }
            if s.series.isEmpty {
                Text("暂无趋势数据")
                    .font(.system(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 96)
            } else {
                GeometryReader { geo in
                    let step = geo.size.width / CGFloat(max(s.series.count, 1))
                    let barW = max(3, min(16, step * 0.62))
                    let h: CGFloat = 82
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(Array(s.series.enumerated()), id: \.offset) { idx, point in
                            VStack(spacing: 4) {
                                ZStack(alignment: .bottom) {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(AE.accentSoft.opacity(0.7))
                                        .frame(width: barW, height: h)
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(LinearGradient(
                                            colors: [AE.accent, AE.brandPurple],
                                            startPoint: .bottom, endPoint: .top
                                        ))
                                        .frame(
                                            width: barW,
                                            height: max(2, h * CGFloat(point.tokens)
                                                        / CGFloat(max(maxV, 1)))
                                        )
                                }
                                Text(barLabel(point, idx: idx, count: s.series.count))
                                    .font(.system(size: 9))
                                    .foregroundStyle(AE.textSecondary)
                                    .lineLimit(1)
                                    .frame(width: max(step, 20), alignment: .center)
                            }
                            .frame(width: step, alignment: .bottom)
                        }
                    }
                    .frame(height: h + 16, alignment: .bottom)
                }
                .frame(height: 110)
            }
        }
        .padding(14)
        .glassCard(cornerRadius: AE.cardRadius, material: .thin, tintOpacity: 0.16)
    }

    private func modelShareCard(_ s: GrowthAPI.ChatLogStats) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("模型占比")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
                Text("共 \(s.rounds) 轮")
                    .font(.system(size: 11))
                    .foregroundStyle(AE.textSecondary)
            }
            if s.modelShare.isEmpty {
                Text("暂无模型数据")
                    .font(.system(size: 12))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 36)
            } else {
                ForEach(Array(s.modelShare.enumerated()), id: \.offset) { _, m in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(color(hex: m.color))
                                .frame(width: 8, height: 8)
                            Text(m.name)
                                .font(.system(size: 12))
                                .foregroundStyle(AE.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Text("\(m.rounds)轮 · \(Int(m.share * 100))%")
                                .font(.system(size: 11))
                                .foregroundStyle(AE.textSecondary)
                        }
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(AE.accentSoft)
                                    .frame(height: 6)
                                Capsule()
                                    .fill(color(hex: m.color))
                                    .frame(
                                        width: max(2, g.size.width
                                                   * CGFloat(min(max(m.share, 0), 1))),
                                        height: 6
                                    )
                            }
                        }
                        .frame(height: 6)
                    }
                }
            }
        }
        .padding(14)
        .glassCard(cornerRadius: AE.cardRadius, material: .thin, tintOpacity: 0.16)
    }

    // MARK: - 每轮日志

    private var logsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("每轮日志")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
                if !items.isEmpty {
                    Text("\(items.count) 条")
                        .font(.system(size: 11))
                        .foregroundStyle(AE.textSecondary)
                }
            }

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(AE.textSecondary)
                    TextField("搜索请求 ID", text: $query)
                        .font(.system(size: 13))
                        .submitLabel(.search)
                        .onSubmit { Task { await self.reloadList() } }
                    if !query.isEmpty {
                        Button {
                            self.query = ""
                            Task { await self.reloadList() }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(AE.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .glassCard(cornerRadius: 14, material: .thin, tintOpacity: 0.16)

                HStack(spacing: 8) {
                    filterMenu(title: "角色", options: ["全部", "用户", "助手"],
                               selection: $roleFilter)
                    filterMenu(title: "模型", options: modelOptions,
                               selection: $modelFilter)
                    filterMenu(title: "状态", options: ["全部", "成功", "失败"],
                               selection: $statusFilter)
                }
            }

            if items.isEmpty {
                placeholder(
                    listLoaded
                        ? (listError.isEmpty ? "暂无日志" : listError)
                        : "日志加载中…",
                    retry: listLoaded ? { Task { await self.reloadList() } } : nil
                )
            } else {
                ForEach(groupedItems) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(AE.textSecondary)
                            .padding(.leading, 4)
                        ForEach(group.items) { entry in
                            logRow(entry)
                        }
                    }
                }
                if nextCursor != nil {
                    Button {
                        Task { await self.loadMore() }
                    } label: {
                        HStack(spacing: 6) {
                            if loadingList { ProgressView().controlSize(.mini) }
                            Text(loadingList ? "加载中…" : "加载更多")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(AE.accent)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(AE.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(loadingList)
                }
            }
        }
    }

    private func filterMenu(title: String, options: [String],
                            selection: Binding<Int>) -> some View {
        let current = options.indices.contains(selection.wrappedValue)
            ? options[selection.wrappedValue] : title
        return Menu {
            ForEach(0..<options.count, id: \.self) { i in
                Button {
                    selection.wrappedValue = i
                } label: {
                    HStack {
                        Text(options[i])
                        if selection.wrappedValue == i {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(current)
                    .font(.system(size: 11))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9))
            }
            .foregroundStyle(AE.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(AE.accentSoft, in: Capsule())
        }
    }

    private func logRow(_ entry: GrowthAPI.ChatLogEntry) -> some View {
        let isUser = entry.role == "user"
        let name = entry.persona.isEmpty ? (isUser ? "我" : "助手") : entry.persona
        let p = Persona(id: name, name: name, tagline: "", avatar: "")
        return Button {
            self.selectedEntry = entry
        } label: {
            HStack(alignment: .top, spacing: 10) {
                PersonaAvatar(persona: p, size: 34)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                        if !entry.model.isEmpty {
                            Text(entry.model)
                                .font(.system(size: 10))
                                .foregroundStyle(AE.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(AE.accentSoft, in: Capsule())
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Circle()
                            .fill(entry.status == "fail" ? Color.red : Color.green)
                            .frame(width: 7, height: 7)
                        Text(timeText(entry))
                            .font(.system(size: 10))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                    Text(entry.content.isEmpty ? "（无摘要）" : entry.content)
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .glassCard(cornerRadius: AE.cardRadius, material: .thin, tintOpacity: 0.16)
        }
        .buttonStyle(.plain)
    }

    private func placeholder(_ text: String,
                             retry: (@escaping () -> Void)? = nil) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 28))
                .foregroundStyle(AE.textSecondary)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
            if let retry {
                Button(action: retry) {
                    Text("重试")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AE.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .glassCard(cornerRadius: AE.cardRadius, material: .thin, tintOpacity: 0.16)
    }

    // MARK: - 数据

    private func reloadAll() async {
        await reloadStats()
        await reloadList()
    }

    private func reloadStats() async {
        await MainActor.run {
            loadingStats = true
            statsError = ""
        }
        let result = await GrowthAPI.chatLogStats(range: range, token: session.token)
        await MainActor.run {
            stats = result
            loadingStats = false
            statsLoaded = true
            if result == nil {
                statsError = "统计加载失败，请检查网络后重试"
            }
            if modelFilter >= 1 + (result?.modelShare.count ?? 0) {
                modelFilter = 0
            }
        }
    }

    private func reloadList() async {
        await MainActor.run {
            loadingList = true
            listError = ""
            nextCursor = nil
        }
        let result = await GrowthAPI.chatLogs(
            cursor: nil, token: session.token, limit: 20, range: range,
            q: query.trimmingCharacters(in: .whitespacesAndNewlines),
            role: roleValue, model: modelValue, status: statusValue
        )
        await MainActor.run {
            items = result.rows
            nextCursor = result.nextCursor
            loadingList = false
            listLoaded = true
            if result.rows.isEmpty {
                listError = "暂无符合条件的日志（或网络不可用）"
            }
        }
    }

    private func loadMore() async {
        guard !loadingList, let cursor = nextCursor else { return }
        await MainActor.run { loadingList = true }
        let result = await GrowthAPI.chatLogs(
            cursor: cursor, token: session.token, limit: 20, range: range,
            q: query.trimmingCharacters(in: .whitespacesAndNewlines),
            role: roleValue, model: modelValue, status: statusValue
        )
        await MainActor.run {
            if !result.rows.isEmpty {
                var seen = Set(items.map { $0.id })
                let fresh = result.rows.filter { seen.insert($0.id).inserted }
                items.append(contentsOf: fresh)
            }
            nextCursor = result.nextCursor
            loadingList = false
        }
    }

    // MARK: - 小工具

    private func compact(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1_000_000.0) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000.0) }
        return "\(n)"
    }

    private func barLabel(_ point: GrowthAPI.ChatLogStats.SeriesPoint,
                          idx: Int, count: Int) -> String {
        if count <= 8 {
            return point.label.isEmpty ? String(point.d.suffix(2)) : point.label
        }
        let every = max(1, count / 5)
        return idx % every == 0 ? String(point.d.suffix(5)) : ""
    }

    private func color(hex raw: String) -> Color {
        let s = raw.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return AE.accent }
        return Color.hex(v)
    }

    private var groupedItems: [LogGroup] {
        var order: [String] = []
        var map: [String: [GrowthAPI.ChatLogEntry]] = [:]
        for entry in items {
            let key = dayKey(entry)
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(entry)
        }
        return order.compactMap { key in
            guard let list = map[key] else { return nil }
            return LogGroup(id: key, title: dayTitle(key), items: list)
        }
    }

    private func dayKey(_ entry: GrowthAPI.ChatLogEntry) -> String {
        let raw = entry.at.isEmpty ? entry.createdAt : entry.at
        return String(raw.prefix(10))
    }

    /// 后端 created_at 是 UTC ISO（"2026-12-10T..."），这里按本机日历显示「昨天·12月10日周四」。
    private func dayTitle(_ key: String) -> String {
        let parser = DateFormatter()
        parser.dateFormat = "yyyy-MM-dd"
        parser.locale = Locale(identifier: "zh_CN")
        guard let date = parser.date(from: key) else { return key }
        let cal = Calendar.current
        let days = cal.dateComponents(
            [.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: Date())
        ).day ?? 0
        let md = DateFormatter()
        md.dateFormat = "MM月dd日"
        let week = ["日", "一", "二", "三", "四", "五", "六"]
        let wd = week[min(max(cal.component(.weekday, from: date) - 1, 0), 6)]
        let base = "\(md.string(from: date))周\(wd)"
        if days == 0 { return "今天·\(base)" }
        if days == 1 { return "昨天·\(base)" }
        return base
    }

    private func timeText(_ entry: GrowthAPI.ChatLogEntry) -> String {
        let raw = entry.at.isEmpty ? entry.createdAt : entry.at
        guard raw.count >= 16 else { return "" }
        return String(raw.dropFirst(11).prefix(5))
    }
}

// MARK: - 单轮详情

private struct ChatLogDetailView: View {
    let entry: GrowthAPI.ChatLogEntry
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    infoRow("请求 ID", entry.requestId.isEmpty ? "—" : entry.requestId)
                    infoRow("时间", entry.at.isEmpty ? entry.createdAt : entry.at)
                    infoRow("角色", entry.role == "user" ? "用户" : "助手")
                    infoRow("人设", entry.persona.isEmpty ? "—" : entry.persona)
                    infoRow("模型", entry.model.isEmpty ? "—" : entry.model)
                    infoRow("状态", entry.status == "fail" ? "失败" : "成功")
                    // est=1 是估算值：只展示，明确标注不可信、不计入统计。
                    infoRow(
                        "Token",
                        entry.est == 1
                            ? "\(entry.tokens)（估算值，不计入统计）"
                            : "\(entry.tokens)"
                    )
                    infoRow("字数", "\(entry.chars)")
                    VStack(alignment: .leading, spacing: 6) {
                        Text("内容")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                        Text(entry.content.isEmpty ? "（无内容）" : entry.content)
                            .font(.system(size: 13))
                            .foregroundStyle(AE.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .glassCard(cornerRadius: AE.cardRadius, material: .thin, tintOpacity: 0.16)
                }
                .padding(16)
            }
            .background(Color.clear)
            .navigationTitle("日志详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
                .frame(width: 76, alignment: .leading)
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }
}

// MARK: - 额度与小鱼干明细

private struct UsageLedgerSheet: View {
    let token: String?
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [GrowthAPI.UsageLogEntry] = []
    @State private var next: String? = nil
    @State private var loading = false
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    if rows.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "fish")
                                .font(.system(size: 28))
                                .foregroundStyle(AE.textSecondary)
                            Text(loaded ? "暂无用量流水（或网络不可用）" : "加载中…")
                                .font(.system(size: 12))
                                .foregroundStyle(AE.textSecondary)
                            if loaded {
                                Button {
                                    Task { await self.load(cursor: nil, append: false) }
                                } label: {
                                    Text("重试")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(AE.accent)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                    } else {
                        ForEach(rows) { row in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: row.type == "points" ? "fish" : "number")
                                    .font(.system(size: 14))
                                    .foregroundStyle(AE.accent)
                                    .frame(width: 26, height: 26)
                                    .background(AE.accentSoft, in: Capsule())
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.reason.isEmpty
                                         ? (row.type == "points" ? "小鱼干消耗" : "按次消耗")
                                         : row.reason)
                                        .font(.system(size: 13))
                                        .foregroundStyle(AE.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text("\(row.model.isEmpty ? "—" : row.model) · \(row.createdAt)")
                                        .font(.system(size: 10))
                                        .foregroundStyle(AE.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Text(row.type == "points" ? "-\(row.amount)" : "-\(row.amount)次")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(AE.textPrimary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .glassCard(cornerRadius: 16, material: .thin, tintOpacity: 0.16)
                        }
                        if next != nil {
                            Button {
                                Task { await self.load(cursor: self.next, append: true) }
                            } label: {
                                HStack(spacing: 6) {
                                    if loading { ProgressView().controlSize(.mini) }
                                    Text(loading ? "加载中…" : "加载更多")
                                        .font(.system(size: 12, weight: .medium))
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
                }
                .padding(16)
            }
            .background(Color.clear)
            .navigationTitle("额度与小鱼干明细")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task { await self.load(cursor: nil, append: false) }
        }
    }

    private func load(cursor: String?, append: Bool) async {
        guard !loading else { return }
        await MainActor.run { loading = true }
        let result = await GrowthAPI.usageLogs(cursor: cursor, token: token, limit: 20)
        await MainActor.run {
            if append {
                var seen = Set(rows.map { $0.id })
                let fresh = result.rows.filter { seen.insert($0.id).inserted }
                rows.append(contentsOf: fresh)
            } else {
                rows = result.rows
            }
            next = result.nextCursor
            loading = false
            loaded = true
        }
    }
}

// MARK: - 请求记录

private struct RequestRecordsSheet: View {
    let range: String
    let token: String?
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [GrowthAPI.ChatLogEntry] = []
    @State private var selected: GrowthAPI.ChatLogEntry? = nil
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    if rows.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 28))
                                .foregroundStyle(AE.textSecondary)
                            Text(loaded ? "暂无请求记录（或网络不可用）" : "加载中…")
                                .font(.system(size: 12))
                                .foregroundStyle(AE.textSecondary)
                            if loaded {
                                Button {
                                    Task { await self.load() }
                                } label: {
                                    Text("重试")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(AE.accent)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                    } else {
                        ForEach(rows) { row in
                            Button {
                                self.selected = row
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(row.requestId.isEmpty ? "（无请求 ID）" : row.requestId)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(AE.textPrimary)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                        Circle()
                                            .fill(row.status == "fail" ? Color.red : Color.green)
                                            .frame(width: 7, height: 7)
                                    }
                                    Text("\(row.persona.isEmpty ? "—" : row.persona) · "
                                         + "\(row.model.isEmpty ? "—" : row.model) · "
                                         + "\(row.at.isEmpty ? row.createdAt : row.at)")
                                        .font(.system(size: 10))
                                        .foregroundStyle(AE.textSecondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .glassCard(cornerRadius: 16, material: .thin, tintOpacity: 0.16)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
            }
            .background(Color.clear)
            .navigationTitle("请求记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task { await self.load() }
            .sheet(item: $selected) { entry in
                ChatLogDetailView(entry: entry)
            }
        }
    }

    private func load() async {
        let result = await GrowthAPI.chatLogs(
            cursor: nil, token: token, limit: 50, range: range)
        await MainActor.run {
            rows = result.rows
            loaded = true
        }
    }
}
