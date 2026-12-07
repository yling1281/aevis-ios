import SwiftUI

/// 额度档位：四档会员的周额度 / 百分比 / 价格。
/// 数据源 `GET /quota`（注意：后端 `read_cfg()` 里写死 `WHERE active=1`，
/// 所以下架的档位这里看不到 —— 若以后要管下架档位，需要后端先改那条 SQL）。
struct AdminQuotaView: View {
    @EnvironmentObject private var state: AdminState

    @State private var freeWeek = 0
    @State private var tiers: [AdminTier] = []
    @State private var draft: [String: Int] = [:]
    @State private var loading = false
    @State private var saving = false
    @State private var err = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if !err.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AC.bad)
                        Text(err).font(.system(size: 12.5)).foregroundStyle(AC.bad)
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(AC.bad.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                ACCard(title: "免费额度", icon: "gift") {
                    HStack(spacing: 10) {
                        Text("每周免费墨点")
                            .font(.system(size: 13))
                            .foregroundStyle(AC.textSec)
                        TextField("0", value: $freeWeek, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 110)
                            .font(.system(size: 14, design: .monospaced))
                        Text("墨点 / 周")
                            .font(.system(size: 12))
                            .foregroundStyle(AC.textSec)
                        Spacer(minLength: 0)
                    }
                }

                ACCard(title: "会员档位", icon: "gauge.medium") {
                    VStack(spacing: 0) {
                        ForEach(Array(tiers.enumerated()), id: \.element.id) { idx, t in
                            if idx > 0 { Divider().overlay(AC.hairline).padding(.vertical, 8) }
                            tierRow(t)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Spacer()
                    Button {
                        Task { await save() }
                    } label: {
                        HStack(spacing: 6) {
                            if saving { ProgressView().scaleEffect(0.7).tint(.white) }
                            Text(saving ? "保存中…" : "保存全部")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .frame(height: 38)
                        .background(AC.accentDeep.opacity(saving ? 0.6 : 1),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(saving)
                }
            }
            .padding(18)
        }
        .adminPageBackground()
        .navigationTitle("额度档位")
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
        .task { await load() }
    }

    private func tierRow(_ t: AdminTier) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    ACTag(text: t.label.isEmpty ? t.id : t.label, tint: AC.accent)
                    Text(t.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(AC.textPri)
                }
                Text("\(t.days) 天 · ¥\(String(format: "%.2f", Double(t.priceCents) / 100)) · 额度 \(t.percent)%")
                    .font(.system(size: 11))
                    .foregroundStyle(AC.textSec)
            }
            .frame(width: 260, alignment: .leading)

            HStack(spacing: 8) {
                Text("每周额度")
                    .font(.system(size: 12))
                    .foregroundStyle(AC.textSec)
                TextField("0", value: Binding(
                    get: { draft[t.id] ?? t.weekTotal },
                    set: { draft[t.id] = $0 }
                ), format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 110)
                .font(.system(size: 14, design: .monospaced))
                Text("墨点")
                    .font(.system(size: 12))
                    .foregroundStyle(AC.textSec)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    @MainActor
    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let obj = try await AdminAPI.get("/quota", token: state.token)
            let d = AdminAPI.payload(obj)
            freeWeek = (d["free_week_points"] as? Int) ?? 0
            let raw = (d["products"] as? [[String: Any]]) ?? []
            tiers = raw.compactMap { AdminTier($0) }
            draft = [:]
            err = ""
        } catch {
            err = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    @MainActor
    private func save() async {
        saving = true
        defer { saving = false }
        var body: [String: Any] = ["free_week_points": freeWeek]
        for (pid, wk) in draft { body[pid] = wk }
        do {
            _ = try await AdminAPI.post("/quota/cfg", body: body, token: state.token)
            state.flash("已保存")
            await load()
        } catch {
            err = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
