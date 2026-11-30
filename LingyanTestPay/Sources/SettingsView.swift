import SwiftUI

struct SettingsView: View {
    @ObservedObject private var cfg = Config.shared
    @State private var refreshing = false
    @State private var tip = ""
    @State private var showLogin = false

    var body: some View {
        NavigationStack {
            Form {
                Section("账号") {
                    HStack {
                        Text("账号"); Spacer(); Text(cfg.username.isEmpty ? "未登录" : cfg.username).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("权限"); Spacer()
                        Text(cfg.isAdmin ? "管理员" : (cfg.allowed ? "内测白名单" : "普通账号"))
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        Task { await refresh() }
                    } label: {
                        HStack {
                            Text("刷新权限状态")
                            if refreshing { Spacer(); ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(refreshing || !cfg.hasToken)
                    if !tip.isEmpty {
                        Text(tip).font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("功能") {
                    NavigationLink {
                        ScanLoginView()
                    } label: {
                        Label("扫码登录后台", systemImage: "qrcode.viewfinder")
                    }
                    Button {
                        showLogin = true
                    } label: {
                        Label(cfg.hasToken ? "切换账号" : "登录账号", systemImage: "person.badge.key")
                    }
                }

                Section("服务器") {
                    Text(Config.server).font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Button("退出登录", role: .destructive) { cfg.logout(); tip = "" }
                }

                Section {
                    Text("零砚内测通 · 小零工作室").font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("我的")
            .sheet(isPresented: $showLogin) {
                LoginView()
            }
        }
    }

    private func refresh() async {
        refreshing = true
        do {
            let d = try await API.shared.me(cfg.token)
            if let a = d["is_admin"] as? Bool { cfg.isAdmin = a }
            if let al = d["allowed"] as? Bool { cfg.allowed = al }
            tip = ((d["allowed"] as? Bool) ?? false) ? "有内测虚拟支付权限" : "没有内测权限，找站长开通"
        } catch {
            tip = error.localizedDescription
        }
        refreshing = false
    }
}
