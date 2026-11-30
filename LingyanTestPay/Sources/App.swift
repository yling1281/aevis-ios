import SwiftUI

@main
struct LingyanTestPayApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// 根视图：未登录 → 登录页；已登录 → 主 Tab。
/// -demo 启动参数跳过登录（供 CI 截图自检）。
struct RootView: View {
    @ObservedObject private var cfg = Config.shared

    var body: some View {
        Group {
            if cfg.hasToken || Config.isDemo {
                MainTabs()
            } else {
                LoginView()
            }
        }
    }
}
