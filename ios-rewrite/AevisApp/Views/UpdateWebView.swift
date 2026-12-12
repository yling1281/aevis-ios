import SwiftUI
import WebKit

// MARK: - 更新弹窗的内嵌网页（2026-12-13）
//
// 用户要求：「更新弹窗改成 H5，点一下就跳全能签自动签名安装」。
// 展示层交给本地 HTML（`UpdatePageBuilder` 生成），Swift 这边只做两件事：
//   1. 透明底把 `WKWebView` 铺满 sheet（玻璃质感由 H5 的 `backdrop-filter` + 外层 sheet 材质共同完成）；
//   2. 收 JS 的 `window.webkit.messageHandlers.aevisUpdate.postMessage(...)`，转成一个 Swift 回调。
//
// 为什么不用 `SFSafariViewController` / 远程网址：
//   - 更新弹窗必须在**断网时也能弹**（版本比较是本地做的），远程页面一断就是白屏；
//   - 本地文件不需要任何网络权限、不受证书 / 线路影响，也不会被中间人改字。
//
// ⚠️ 消息名 `aevisUpdate` 是 H5 与 Swift 的**契约**，两边必须一字不差
//   （`UpdatePageBuilder` 的模板里硬编码同一个名字）。改名就要两处一起改。

/// 本地 HTML 的透明容器。`onAction` 收到的是 H5 里 `post('install')` / `post('later')` 的原样字符串。
struct UpdateWebView: UIViewRepresentable {
    /// JS 与 Swift 之间的消息通道名。改这里必须同步改 `UpdatePageBuilder` 的模板。
    static let handlerName = "aevisUpdate"

    /// 已经写好的本地 html 文件（`Documents/AevisUpdate/update.html`）。
    let fileURL: URL
    /// H5 发来的动作：`install` / `later`。回调在主线程。
    var onAction: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onAction: onAction)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // 页面是纯本地静态内容，只允许本地 JS（没有远程加载，所以不需要任何网络放行）
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // 注册消息通道：handler 强引用 coordinator，卸载时必须显式 remove（见 dismantleUIView）
        config.userContentController.add(context.coordinator, name: Self.handlerName)

        let web = WKWebView(frame: .zero, configuration: config)
        // 透明三件套：漏掉任何一个都会出现一块灰底，把 sheet 的玻璃背板盖死
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isOpaque = false
        // 页面自己按 env(safe-area-inset-*) 排版，这里再叠一层系统插入会双重留白。
        // `underPageBackgroundColor` 是 iOS 15+，本工程部署目标 16.0，可直接用。
        web.underPageBackgroundColor = .clear
        // 弹窗是定高容器：页面内部自己滚，不要再让 WebView 顶出一层回弹
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.showsVerticalScrollIndicator = false
        web.scrollView.bounces = false
        web.allowsBackForwardNavigationGestures = false
        web.allowsLinkPreview = false

        context.coordinator.controller = config.userContentController
        context.coordinator.loaded = fileURL
        // ⚠️ 只给 html 所在目录的读权限（`AevisUpdate/`），不能把整个 Documents 交出去
        web.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        // 每次弹窗内容（版本 / 说明）可能不同：html 路径不变但内容被重写过，按 mtime 判断太重，
        // 直接比对 coordinator 记下的 URL + 由调用方给 `.id(...)` 触发重建即可。
        // 这里只处理「URL 真的换了」的情况，避免无谓重载把用户正在读的说明顶回顶部。
        guard context.coordinator.loaded != fileURL else { return }
        context.coordinator.loaded = fileURL
        web.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
    }

    /// webview 销毁时把消息 handler 摘掉：`userContentController` 是**强引用**，
    /// 不摘会一直攥着 coordinator（连带它的闭包 → 整个弹窗视图）不释放。
    ///
    /// ⚠️ 必须用 coordinator 里存的那份 controller，**不能**写 `web.configuration.userContentController`：
    /// `WKWebView.configuration` 返回的是**副本**，在副本上 remove 等于什么都没做，handler 会泄漏。
    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.controller?.removeScriptMessageHandler(forName: handlerName)
        coordinator.controller = nil
        web.stopLoading()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        private let onAction: (String) -> Void
        /// 与 webview 共用的 content controller（卸载时用它摘 handler，见 `dismantleUIView`）
        var controller: WKUserContentController?
        /// 已加载的 html 路径（`updateUIView` 判断是否需要重载）
        var loaded: URL?
        /// 防连点的时间戳：0.8 秒内的同一次点击被系统 / 手指重复上报时只认一次。
        /// 不用「一次性」布尔值 —— 安装失败后用户还得能点「稍后」关掉弹窗。
        private var lastAt: Date = .distantPast

        init(onAction: @escaping (String) -> Void) {
            self.onAction = onAction
        }

        func userContentController(_ controller: WKUserContentController,
                                  didReceive message: WKScriptMessage) {
            guard message.name == UpdateWebView.handlerName else { return }
            // H5 只发字符串；收到别的类型（比如字典）一律当脏数据丢掉
            guard let action = message.body as? String else { return }
            guard action == "install" || action == "later" else { return }
            let now = Date()
            guard now.timeIntervalSince(lastAt) > 0.8 else { return }
            lastAt = now
            // WKScriptMessageHandler 的回调固定在主线程，直接转给 SwiftUI 侧即可
            onAction(action)
        }
    }
}
