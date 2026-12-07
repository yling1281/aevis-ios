import SwiftUI

/// 节点大盘：服务器状态 / 数据同步 / 压力 / 每分钟请求量。
/// 数据源 `GET /v1/admin/nodes/overview?minutes=N`。
struct AdminDashboardView: View {
    @EnvironmentObject private var state: AdminState

    @State private var minutes = 5
    @State private var groups: [AdminGroup] = []
    @State private var nodes: [AdminNode] = []
    @State private var online = 0
    @State private var msAvg = 0
    @State private var leaseHolder = ""
    @State private var leaseAlive = false
    @State private var loading = false
    @State private var err = ""
    @State private var lastAt = Date()

    private let windows = [5, 15, 60, 360]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                header
                if !err.isEmpty { errorBar }
                kpiRow
                nodeGrid
                groupCard
            }
            .padding(18)
        }
        .adminPageBackground()
        .navigationTitle("节点大盘")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await load() }
                } label: {
                    if loading { ProgressView().scaleEffect(0.7) }
                    else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(loading)
            }
        }
        .task { await load(); await autoRefresh() }
    }

    // MARK: 头

    private var header: some View {
        HStack(spacing: 10) {
            Text("窗口")
                .font(.system(size: 12))
                .foregroundStyle(AC.textSec)
            Picker("", selection: $minutes) {
                ForEach(windows, id: \.self) { m in
                    Text(m < 60 ? "\(m) 分钟" : "\(m / 60) 小时").tag(m)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 340)
            .onChange(of: minutes) { _ in Task { await load() } }

            Spacer(minLength: 6)

            Text("\(lastAt.formatted(date: .omitted, time: .standard)) 刷新")
                .font(.system(size: 11))
                .foregroundStyle(AC.textSec)

            ACTag(text: leaseAlive ? "主库 \(leaseHolder)" : "租约异常",
                  tint: leaseAlive ? AC.ok : AC.bad)
        }
    }

    private var errorBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AC.bad)
            Text(err).font(.system(size: 12.5)).foregroundStyle(AC.bad)
            Spacer(minLength: 0)
            Button("重试") { Task { await load() } }
                .font(.system(size: 12, weight: .semibold))
        }
        .padding(12)
        .background(AC.bad.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: KPI

    private var kpiRow: some View {
        HStack(spacing: 12) {
            ACCard {
                ACStat(label: "在线节点", value: "\(nodes.filter { !$0.ip.isEmpty }.count) / \(nodes.count)",
                       tint: AC.ok)
            }
            ACCard {
                ACStat(label: "窗口请求", value: acNum(groups.reduce(0) { $0 + $1.count }))
            }
            ACCard {
                ACStat(label: "错误数", value: acNum(groups.reduce(0) { $0 + $1.err }),
                       tint: groups.reduce(0) { $0 + $1.err } > 0 ? AC.bad : AC.textPri)
            }
            ACCard {
                ACStat(label: "平均延迟", value: "\(msAvg) ms",
                       tint: msAvg > 400 ? AC.warn : AC.textPri)
            }
        }
    }

    // MARK: 节点卡片

    private var nodeGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
            ForEach(nodes) { n in
                ACCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Text(n.label)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(AC.textPri)
                            ACTag(text: roleText(n.role), tint: roleTint(n.role))
                            Spacer(minLength: 4)
                            Text(n.ip)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(AC.textSec)
                        }

                        HStack(spacing: 8) {
                            syncBadge(n)
                        }

                        ACBar(label: "CPU", detail: String(format: "%.0f%%", n.cpu), ratio: n.cpu / 100)
                        ACBar(label: "内存",
                              detail: "\(acGB(n.memUsed)) / \(acGB(n.memTotal)) G",
                              ratio: n.memTotal > 0 ? n.memUsed / n.memTotal : 0)
                        ACBar(label: "磁盘",
                              detail: "\(acGB(n.diskUsed)) / \(acGB(n.diskTotal)) G",
                              ratio: n.diskTotal > 0 ? n.diskUsed / n.diskTotal : 0)

                        Divider().overlay(AC.hairline)

                        HStack(spacing: 0) {
                            miniStat("负载", String(format: "%.2f", n.load1))
                            miniStat("并发", "\(n.conn)")
                            miniStat("处理中", "\(n.inflight)")
                            miniStat("请求/窗口", acNum(n.online))
                            miniStat("运行", acUptime(n.uptime))
                        }
                    }
                }
            }
        }
    }

    private func syncBadge(_ n: AdminNode) -> some View {
        HStack(spacing: 6) {
            if n.hotLag >= 0 {
                ACTag(text: "热同步 \(n.hotLag)s", tint: n.hotLag > 60 ? AC.warn : AC.ok)
            } else if n.hotLag == -2 {
                ACTag(text: "热同步失败", tint: AC.bad)
            }
            if n.replicaLag >= 0 {
                ACTag(text: "整库 \(lagText(n.replicaLag))", tint: n.replicaLag > 120 ? AC.warn : AC.ok)
            } else if n.replicaLag == -2 {
                ACTag(text: "整库同步失败", tint: AC.bad)
            }
            Spacer(minLength: 0)
        }
    }

    private func miniStat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(AC.textPri)
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(AC.textSec)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: 功能分组（中文业务分类）

    private var groupCard: some View {
        ACCard(title: "按功能分组的请求量", icon: "square.grid.2x2") {
            if groups.isEmpty {
                Text("窗口内没有请求记录").font(.system(size: 12)).foregroundStyle(AC.textSec)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], spacing: 10) {
                    ForEach(groups) { g in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(g.name)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(AC.textPri)
                            HStack(spacing: 8) {
                                Text(acNum(g.count))
                                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                                    .foregroundStyle(AC.accent)
                                if g.err > 0 {
                                    Text("错 \(g.err)")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(AC.bad)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(AC.cardAlt, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
            }
        }
    }

    // MARK: 数据

    @MainActor
    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let obj = try await AdminAPI.get("/v1/admin/nodes/overview",
                                             query: ["minutes": "\(minutes)"], token: state.token)
            let d = AdminAPI.payload(obj)

            if let raw = d["groups"] as? [[String: Any]] {
                groups = raw.compactMap { g in
                    let name = (g["grp"] as? String) ?? ""
                    guard !name.isEmpty else { return nil }
                    return AdminGroup(id: name, name: name,
                                      count: (g["c"] as? Int) ?? 0,
                                      err: (g["e"] as? Int) ?? 0)
                }
            }
            if let raw = d["nodes"] as? [[String: Any]] {
                nodes = raw.compactMap { AdminNode($0) }
            }
            online = (d["online"] as? Int) ?? 0
            msAvg = (d["ms_avg"] as? Int) ?? 0
            if let lease = d["lease"] as? [String: Any] {
                leaseAlive = (lease["alive"] as? Bool) ?? false
                leaseHolder = (lease["holder"] as? String) ?? ""
            }
            lastAt = Date()
            err = ""
        } catch {
            err = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// 每 15 秒自动刷一次（软刷新，服务端变了马上能看到）
    @MainActor
    private func autoRefresh() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            if Task.isCancelled { break }
            await load()
        }
    }

    private func roleText(_ r: String) -> String {
        switch r {
        case "master", "primary": return "主"
        case "standby", "slave":  return "从"
        default: return r.isEmpty ? "节点" : r
        }
    }

    private func roleTint(_ r: String) -> Color {
        switch r {
        case "master", "primary": return AC.ok
        case "standby", "slave":  return AC.accent
        default: return AC.textSec
        }
    }

    private func lagText(_ s: Int) -> String {
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        return "\(s / 3600)h"
    }
}
