import SwiftUI

/// 公告：控制客户端首启弹窗的文案。
/// 数据源 `GET/POST /ops/notice`。
struct AdminNoticeView: View {
    @EnvironmentObject private var state: AdminState

    @State private var title = ""
    @State private var body_ = ""
    @State private var enabled = false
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

                ACCard(title: "客户端公告", icon: "megaphone") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            Toggle("启用（打开 App 就弹）", isOn: $enabled)
                                .toggleStyle(.switch)
                                .font(.system(size: 13))
                            Spacer(minLength: 0)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("标题").font(.system(size: 11.5)).foregroundStyle(AC.textSec)
                            TextField("公告标题", text: $title)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 14))
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("正文").font(.system(size: 11.5)).foregroundStyle(AC.textSec)
                            TextEditor(text: $body_)
                                .font(.system(size: 13.5))
                                .frame(minHeight: 160)
                                .padding(8)
                                .background(AC.cardAlt, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .stroke(AC.hairline, lineWidth: 1)
                                )
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button {
                        Task { await save() }
                    } label: {
                        HStack(spacing: 6) {
                            if saving { ProgressView().scaleEffect(0.7).tint(.white) }
                            Text(saving ? "保存中…" : "保存公告")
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
        .navigationTitle("公告")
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

    @MainActor
    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let obj = try await AdminAPI.get("/ops/notice", token: state.token)
            let d = AdminAPI.payload(obj)
            title = (d["title"] as? String) ?? ""
            body_ = (d["body"] as? String) ?? (d["content"] as? String) ?? ""
            enabled = ((d["enabled"] as? Bool) ?? false) || ((d["enabled"] as? Int) ?? 0) != 0
            err = ""
        } catch {
            err = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    @MainActor
    private func save() async {
        saving = true
        defer { saving = false }
        do {
            _ = try await AdminAPI.post("/ops/notice", body: [
                "title": title, "body": body_, "enabled": enabled,
            ], token: state.token)
            state.flash("公告已保存")
        } catch {
            err = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// 版本与更新：当前版本表 + 改版本号 / 强制更新 / 下载地址。
/// 数据源 `GET/POST /ops/release`。
struct AdminReleaseView: View {
    @EnvironmentObject private var state: AdminState

    @State private var latest = ""
    @State private var downloadURL = ""
    @State private var forced = false
    @State private var notes = ""
    @State private var loading = false
    @State private var saving = false
    @State private var err = ""
    @State private var live = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if !live.isEmpty {
                    ACCard(title: "线上生效", icon: "checkmark.circle") {
                        Text(live)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(AC.ok)
                            .textSelection(.enabled)
                    }
                }
                if !err.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AC.bad)
                        Text(err).font(.system(size: 12.5)).foregroundStyle(AC.bad)
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(AC.bad.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                ACCard(title: "版本设置", icon: "arrow.up.circle") {
                    VStack(alignment: .leading, spacing: 12) {
                        field("最新版本", $latest, "2.63")
                        field("下载地址", $downloadURL, "https://aevis.cn/dl/...")
                        HStack(spacing: 10) {
                            Toggle("强制更新（不可跳过）", isOn: $forced)
                                .toggleStyle(.switch)
                                .font(.system(size: 13))
                            Spacer(minLength: 0)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("更新说明").font(.system(size: 11.5)).foregroundStyle(AC.textSec)
                            TextEditor(text: $notes)
                                .font(.system(size: 13))
                                .frame(minHeight: 120)
                                .padding(8)
                                .background(AC.cardAlt, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .stroke(AC.hairline, lineWidth: 1)
                                )
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button {
                        Task { await save() }
                    } label: {
                        HStack(spacing: 6) {
                            if saving { ProgressView().scaleEffect(0.7).tint(.white) }
                            Text(saving ? "保存中…" : "保存版本")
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
        .navigationTitle("版本与更新")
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

    private func field(_ label: String, _ text: Binding<String>, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11.5)).foregroundStyle(AC.textSec)
            TextField(hint, text: text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13.5, design: .monospaced))
        }
    }

    @MainActor
    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let obj = try await AdminAPI.get("/ops/release", token: state.token)
            let d = AdminAPI.payload(obj)
            latest = (d["latest_version"] as? String) ?? (d["latest"] as? String) ?? ""
            downloadURL = (d["download_url"] as? String) ?? (d["ipa_url"] as? String) ?? ""
            forced = ((d["force_update"] as? Bool) ?? false) || ((d["force"] as? Int) ?? 0) != 0
            notes = (d["notes"] as? String) ?? ""
            err = ""

            // 顺带取一次线上客户端看到的版本（最直观的"生效没生效"证据）
            if let o2 = try? await AdminAPI.get("/v1/app/update", query: ["platform": "ios"], token: state.token),
               let d2 = o2["data"] as? [String: Any] {
                let v = (d2["latest"] as? String) ?? "-"
                let f = (d2["force"] as? Bool) ?? false
                live = "latest=\(v)  force=\(f)  url=\((d2["ipaUrl"] as? String) ?? "-")"
            }
        } catch {
            err = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    @MainActor
    private func save() async {
        saving = true
        defer { saving = false }
        do {
            _ = try await AdminAPI.post("/ops/release", body: [
                "latest_version": latest,
                "download_url": downloadURL,
                "force_update": forced,
                "notes": notes,
            ], token: state.token)
            state.flash("版本已保存")
            await load()
        } catch {
            err = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
