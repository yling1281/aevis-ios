import SwiftUI

struct SettingsView: View {
    @ObservedObject private var cfg = Config.shared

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
                }
                Section("服务器") {
                    Text(Config.server).font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Button("退出登录", role: .destructive) { cfg.logout() }
                }
                Section {
                    Text("零砚内测通 · 小零工作室").font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("我的")
        }
    }
}
