import SwiftUI

@main
struct AevisAdminApp: App {
    @StateObject private var state = AdminState.shared

    var body: some Scene {
        WindowGroup {
            AdminRootView()
                .environmentObject(state)
                .tint(AC.accent)
        }
    }
}

/// 全局状态：管理员令牌 + 当前页面。
@MainActor
final class AdminState: ObservableObject {
    static let shared = AdminState()

    @Published var token: String = UserDefaults.standard.string(forKey: "admToken") ?? ""
    @Published var loggedIn = false
    @Published var toast: String?

    private init() {
        loggedIn = !token.isEmpty
    }

    func save(_ t: String) {
        token = t
        UserDefaults.standard.set(t, forKey: "admToken")
        loggedIn = !t.isEmpty
    }

    func logout() {
        token = ""
        UserDefaults.standard.removeObject(forKey: "admToken")
        loggedIn = false
    }

    func flash(_ msg: String) {
        toast = msg
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if toast == msg { toast = nil }
        }
    }
}

struct AdminRootView: View {
    @EnvironmentObject private var state: AdminState

    var body: some View {
        if state.loggedIn {
            AdminSplitView()
        } else {
            AdminLoginView()
        }
    }
}

/// iPad 横屏：左导航 + 右内容（跟电脑端那套一样的结构）。
struct AdminSplitView: View {
    @EnvironmentObject private var state: AdminState
    @State private var selection: AdminPage? = .dashboard

    var body: some View {
        NavigationSplitView {
            List(AdminPage.allCases, selection: $selection) { page in
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(page.title).font(.system(size: 15, weight: .medium))
                        if let sub = page.subtitle {
                            Text(sub).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: page.icon).foregroundStyle(AC.accent)
                }
                .tag(page)
            }
            .listStyle(.sidebar)
            .navigationTitle("Aevis 后台")
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    Button("退出登录") { state.logout() }
                        .font(.system(size: 13))
                }
            }
        } detail: {
            NavigationStack {
                switch selection {
                case .dashboard, .none: AdminDashboardView()
                case .pricing:          AdminPricingView()
                case .quota:            AdminQuotaView()
                case .notice:           AdminNoticeView()
                case .release:          AdminReleaseView()
                case .users:            AdminWebPage(web: .users)
                case .orders:           AdminWebPage(web: .orders)
                case .cards:            AdminWebPage(web: .cards)
                case .personas:         AdminWebPage(web: .personas)
                case .tickets:          AdminWebPage(web: .tickets)
                case .qqbot:            AdminWebPage(web: .qqbot)
                case .maintenance:      AdminWebPage(web: .maintenance)
                case .logs:             AdminWebPage(web: .logs)
                }
            }
        }
        .overlay(alignment: .top) {
            if let t = state.toast {
                Text(t)
                    .font(.system(size: 13))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }
}

enum AdminPage: String, CaseIterable, Identifiable, Hashable {
    case dashboard, pricing, quota, notice, release
    case users, orders, cards, personas, tickets, qqbot, maintenance, logs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard:   return "节点大盘"
        case .pricing:     return "模型定价"
        case .quota:       return "额度档位"
        case .notice:      return "公告"
        case .release:     return "版本与更新"
        case .users:       return "用户"
        case .orders:      return "订单"
        case .cards:       return "卡密"
        case .personas:    return "AI 人设"
        case .tickets:     return "客服工单"
        case .qqbot:       return "QQ 机器人"
        case .maintenance: return "维护公告"
        case .logs:        return "日志"
        }
    }

    var subtitle: String? {
        switch self {
        case .dashboard: return "同步 / 压力 / 请求量"
        case .pricing:   return "按量或按次"
        case .quota:     return "四档周额度"
        case .notice:    return "客户端弹窗"
        case .release:   return "iOS / 安卓包"
        default:         return nil
        }
    }

    var icon: String {
        switch self {
        case .dashboard:   return "chart.bar.xaxis"
        case .pricing:     return "yensign.circle"
        case .quota:       return "gauge.medium"
        case .notice:      return "megaphone"
        case .release:     return "arrow.up.circle"
        case .users:       return "person.2"
        case .orders:      return "list.bullet.rectangle"
        case .cards:       return "creditcard"
        case .personas:    return "sparkles"
        case .tickets:     return "envelope"
        case .qqbot:       return "bubble.left.and.bubble.right"
        case .maintenance: return "wrench.and.screwdriver"
        case .logs:        return "doc.text.magnifyingglass"
        }
    }

    /// WebView 兜底的路径（若依老后台对应页）。
    var webPath: String? {
        switch self {
        case .users:       return "/admin/member/users"
        case .orders:      return "/admin/trade/orders"
        case .cards:       return "/admin/trade/cards"
        case .personas:    return "/admin/ai/personas"
        case .tickets:     return "/admin/service/tickets"
        case .qqbot:       return "/admin/im/qq"
        case .maintenance: return "/admin/system/maintenance"
        case .logs:        return "/admin/system/logs"
        default:           return nil
        }
    }
}
