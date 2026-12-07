import SwiftUI
import WebKit

/// 低频页面用内置 WebView 装老的若依页面 —— 功能立刻齐全，不用一页页重写。
///
/// 登录态：若依前端把 token 存在 localStorage（key 通常是 `Admin-Token` 或 `token`），
/// 这里在页面加载前注入一次，省得再登一遍。
/// ⚠️ 这是过渡方案：等你用习惯了哪一页，再单独搬成原生。
struct AdminWebPage: View {
    @EnvironmentObject private var state: AdminState
    let web: WebTarget

    var body: some View {
        AdminWebContainer(path: web.path, token: state.token, title: web.title)
            .navigationTitle(web.title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

enum WebTarget {
    case users, orders, cards, personas, tickets, qqbot, maintenance, logs

    var title: String {
        switch self {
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

    /// 若依前端路由（hash 模式不需要，这套是 history 模式）
    var path: String {
        switch self {
        case .users:       return "/admin/member/users"
        case .orders:      return "/admin/trade/orders"
        case .cards:       return "/admin/trade/cards"
        case .personas:    return "/admin/ai/personas"
        case .tickets:     return "/admin/service/tickets"
        case .qqbot:       return "/admin/im/qq"
        case .maintenance: return "/admin/system/maintenance"
        case .logs:        return "/admin/system/logs"
        }
    }
}

struct AdminWebContainer: UIViewRepresentable {
    let path: String
    let token: String
    let title: String

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        // 先注入登录态（若依前端读 localStorage）
        let js = """
        (function(){
          try {
            localStorage.setItem('Admin-Token', '\(token)');
            localStorage.setItem('token', '\(token)');
          } catch (e) {}
        })();
        """
        let script = WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        cfg.userContentController.addUserScript(script)
        // 允许内联媒体（有的页面会用）
        cfg.allowsInlineMediaPlayback = true

        let v = WKWebView(frame: .zero, configuration: cfg)
        v.isInspectable = true
        v.allowsBackForwardNavigationGestures = true
        v.scrollView.contentInsetAdjustmentBehavior = .never
        v.backgroundColor = UIColor(AC.bg)
        v.isOpaque = false

        if let url = URL(string: "https://k7m2x9q4.aevis.cn" + path) {
            v.load(URLRequest(url: url))
        }
        return v
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
