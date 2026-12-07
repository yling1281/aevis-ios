import SwiftUI

/// 模型定价：显示「上游成本」和「折算后的售价」，按量/按次都支持。
///
/// 换算依据（`aevis_llm.py:28-45` 的注释，已逐行核对）：
///   input_micro = 微元 / 千 token → 元/百万 token = input_micro / 1000
///   1 元 = 100 墨点；售价 = 上游价 × markup
///   墨点 / 1K token = (input_micro / 1000) × markup × 300 / 1000
/// 例：deepseek-chat 输入 2000 → ¥2.00/百万 → 0.60 墨点/1K
struct AdminPricingView: View {
    @EnvironmentObject private var state: AdminState

    @State private var models: [[String: Any]] = []
    @State private var loading = false
    @State private var err = ""
    @State private var keyword = ""
    @State private var onlyActive = true

    private var rows: [AdminPrice] {
        models.compactMap { AdminPrice($0) }
            .filter { p in
                if onlyActive && !p.active { return false }
                if keyword.isEmpty { return true }
                return p.label.localizedCaseInsensitiveContains(keyword)
                    || p.id.localizedCaseInsensitiveContains(keyword)
            }
            .sorted { $0.id < $1.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().overlay(AC.hairline)
            content
        }
        .adminPageBackground()
        .navigationTitle("模型定价")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(AC.textSec)
                TextField("搜索模型", text: $keyword)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .frame(width: 180)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(AC.cardAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Toggle("只看启用", isOn: $onlyActive)
                .toggleStyle(.switch)
                .font(.system(size: 12.5))

            Spacer(minLength: 0)

            Text("\(rows.count) 个模型")
                .font(.system(size: 12))
                .foregroundStyle(AC.textSec)

            Button {
                Task { await load() }
            } label: {
                if loading { ProgressView().scaleEffect(0.7) }
                else { Label("刷新", systemImage: "arrow.clockwise").font(.system(size: 12.5)) }
            }
            .buttonStyle(.plain)
            .disabled(loading)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var content: some View {
        if !err.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AC.bad)
                Text(err).font(.system(size: 12.5)).foregroundStyle(AC.bad)
                Spacer(minLength: 0)
            }
            .padding(14)
        }

        ScrollView {
            LazyVStack(spacing: 10) {
                headerRow
                ForEach(rows) { p in
                    row(p, raw: models.first { ($0["model"] as? String) == p.id } ?? [:])
                }
            }
            .padding(18)
        }
    }

    private var headerRow: some View {
        HStack(spacing: 12) {
            Text("模型").frame(width: 220, alignment: .leading)
            Text("模式").frame(width: 70, alignment: .leading)
            Text("上游成本（¥/百万）").frame(maxWidth: .infinity, alignment: .leading)
            Text("售价（墨点/1K）").frame(maxWidth: .infinity, alignment: .leading)
            Text("按次（墨点）").frame(width: 90, alignment: .trailing)
            Text("状态").frame(width: 56, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(AC.textSec)
        .padding(.horizontal, 14)
    }

    private func row(_ p: AdminPrice, raw: [String: Any]) -> some View {
        let inMicro = (raw["input_micro"] as? Int) ?? 0
        let outMicro = (raw["output_micro"] as? Int) ?? 0
        let markup = (raw["markup"] as? Double) ?? 1.0
        let mode = p.mode

        // 元/百万 token
        let inYuan = Double(inMicro) / 1000
        let outYuan = Double(outMicro) / 1000
        // 墨点 / 1K token
        let inPoints = inYuan * markup * 300 / 1000
        let outPoints = outYuan * markup * 300 / 1000

        return ACCard {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.label)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(AC.textPri)
                        .lineLimit(1)
                    Text(p.id)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(AC.textSec)
                }
                .frame(width: 220, alignment: .leading)

                ACTag(text: mode == "per_token" ? "按量" : "按次",
                      tint: mode == "per_token" ? AC.accent : AC.warn)
                    .frame(width: 70, alignment: .leading)

                VStack(alignment: .leading, spacing: 1) {
                    Text(String(format: "入 ¥%.2f / 出 ¥%.2f", inYuan, outYuan))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(AC.textSec)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 1) {
                    Text(String(format: "入 %.2f / 出 %.2f", inPoints, outPoints))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(AC.accent)
                    Text("markup ×\(String(format: "%.2f", markup))")
                        .font(.system(size: 10))
                        .foregroundStyle(AC.textSec)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(p.priceCall > 0 ? String(format: "%.1f", p.priceCall) : "—")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(p.priceCall > 0 ? AC.textPri : AC.textSec)
                    .frame(width: 90, alignment: .trailing)

                ACTag(text: p.active ? "在售" : "下架",
                      tint: p.active ? AC.ok : AC.textSec)
                    .frame(width: 56, alignment: .trailing)
            }
        }
    }

    @MainActor
    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let obj = try await AdminAPI.get("/v1/admin/prices", token: state.token)
            let d = AdminAPI.payload(obj)
            models = (d["models"] as? [[String: Any]]) ?? []
            err = ""
        } catch {
            err = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
