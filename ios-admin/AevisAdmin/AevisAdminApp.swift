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
///
/// ⚠️ 2026-12-07：这里**不能**标 `@MainActor`。
/// `@StateObject private var state = AdminState.shared` 在 App 的属性初始化器里求值，
/// 那是 nonisolated 上下文 —— 给类标 @MainActor 会直接编译不过
/// （"Call to main actor-isolated static property in a synchronous nonisolated context"）。
/// 改成不标注，所有写入口都保证在主线程（App/View 的 body、Task { @MainActor in }）。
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

    /// 轻提示：2.2 秒后自动消失。主线程保证（调用方都在 @MainActor 的 async 方法里）。
    func flash(_ msg: String) {
        DispatchQueue.main.async {
            self.toast = msg
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if self.toast == msg { self.toast = nil }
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
/// 左栏做**玻璃**（像 macOS Dock / iOS 系统侧边栏那种毛玻璃）。
struct AdminSplitView: View {
    @EnvironmentObject private var state: AdminState
    @State private var selection: AdminPage? = .dashboard

    var body: some View {
        NavigationSplitView {
            ZStack {
                // 玻璃底：ultraThinMaterial 会随背后内容折射
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                // 一层极淡的色偏，让玻璃偏冷一点，不像纯灰
                LinearGradient(
                    colors: [AC.accent.opacity(0.10), Color.clear, AC.accentDeep.opacity(0.06)],
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea()

                List(selection: $selection) {
                    Section("核心") {
                        ForEach(AdminPage.corePages) { page in
                            navRow(page)
                        }
                    }
                    Section("全部功能") {
                        ForEach(AdminPage.webPages) { page in
                            navRow(page)
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)   // 让玻璃透上来
                .background(Color.clear)
            }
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
                case .webAll:           AdminWebPage(web: .all)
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

    private func navRow(_ page: AdminPage) -> some View {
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
}

enum AdminPage: String, CaseIterable, Identifiable, Hashable {
    case dashboard, pricing, quota, notice, release, webAll

    var id: String { rawValue }

    /// 原生做的（体验最好，15 秒自动刷新）
    static var corePages: [AdminPage] { [.dashboard, .pricing, .quota, .notice, .release] }
    /// 整站入口：网页后台的左侧菜单里有全部 47 个页面，功能一个不缺
    static var webPages: [AdminPage] { [.webAll] }

    var title: String {
        switch self {
        case .dashboard: return "节点大盘"
        case .pricing:   return "模型定价"
        case .quota:     return "额度档位"
        case .notice:    return "公告"
        case .release:   return "版本与更新"
        case .webAll:    return "全部功能（网页版）"
        }
    }

    var subtitle: String? {
        switch self {
        case .dashboard: return "同步 / 压力 / 请求量"
        case .pricing:   return "按量或按次"
        case .quota:     return "四档周额度"
        case .notice:    return "客户端弹窗"
        case .release:   return "iOS / 安卓包"
        case .webAll:    return "47 个页面全在这里"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "chart.bar.xaxis"
        case .pricing:   return "yensign.circle"
        case .quota:     return "gauge.medium"
        case .notice:    return "megaphone"
        case .release:   return "arrow.up.circle"
        case .webAll:    return "square.grid.3x3"
        }
    }
}
