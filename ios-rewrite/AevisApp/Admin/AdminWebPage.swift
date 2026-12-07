import SwiftUI
import WebKit

/// 整站入口：装整个网页后台，左侧菜单里有全部 47 个页面 —— 功能一个不缺。
///
/// 为什么不逐页内嵌：47 个路由路径靠猜，写错一个就白屏；
/// 而网页后台自己有一套完整的菜单，直接给它整站反而最稳。
/// 高频的 5 个页面（大盘/定价/额度/公告/版本）已经做成原生，体验更好。
struct AdminWebPage: View {
    @EnvironmentObject private var state: AdminState
    let web: WebTarget

    var body: some View {
        AdminWebContainer(path: web.path, token: state.token, title: web.title)
            .navigationTitle(web.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Text("网页版")
                        .font(.system(size: 11))
                        .foregroundStyle(AC.textSec)
                }
            }
    }
}

enum WebTarget {
    /// 整站（进 /admin/ 首页，左侧菜单自己带全部页面）
    case all

    var title: String {
        switch self {
        case .all: return "全部功能"
        }
    }

    var path: String {
        switch self {
        case .all: return "/admin/"
        }
    }
}

struct AdminWebContainer: UIViewRepresentable {
    let path: String
    let token: String
    let title: String

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        // 若依前端把 token 存在 localStorage，页面加载前先注入，省得再登一遍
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
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []

        let v = WKWebView(frame: .zero, configuration: cfg)
        // isInspectable 是 iOS 16.4+，工程 deployment target 是 16.0 —— 必须包版本判断
        if #available(iOS 16.4, *) {
            v.isInspectable = true
        }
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
