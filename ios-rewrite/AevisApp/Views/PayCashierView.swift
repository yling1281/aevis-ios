import SwiftUI
import WebKit

// MARK: - 内置 H5 收银台（全屏 + 玻璃）
//
// 2026-12-14 20:03 用户口径（覆盖同一天 19:51 的纯 SwiftUI 二维码面板）：
//   「这个的话你就让它界面全屏，然后那些玻璃啥的也要带上；二维码中间出来，也可以从下往上，
//     自己选；出二维码，支付宝就直接跳转。」
//   「其实就是内置 H5，H5 的那个模板源码塞里面，然后拿接口对接服务器，去找服务器去要东西。」
//
// 所以这里**不是原生页面**，而是把后端 `_cashier_page` 那套 H5 收银台离线化后塞进 App bundle
// （`Resources/pay_cashier.html`，单文件内联 CSS/JS/二维码库），再用全屏 WKWebView 加载：
//
//   AppBackground()（原生背景透出来 → 页面里的玻璃卡片才有东西可透）
//   ├─ topBar：原生玻璃工具条（左「关闭」/ 中「收银台 + 订单尾号」/ 右「刷新」）
//   └─ WKWebView（透明）→ pay_cashier.html
//
// 分工：
//   · 配置（订单号 / token / 渠道 / 金额 / 商品名 / 邮箱 / 兜底链接 / 公网 apiBase）
//     在 `documentStart` 由 `WKUserScript` 注入成 `window.__AEVIS_PAY__`；
//   · 数据全部由 H5 用 JS fetch 去服务器要：
//       GET  {apiBase}/v1/shop/paylink/<oid>/pay?type=wxpay|alipay   → 出码（qrcode / scheme）
//       GET  {apiBase}/v1/shop/paylink/<oid>/state                   → 查单（3 秒轮询 / 回前台补查）
//       POST {apiBase}/v1/shop/alipay/create {order_id, pc:false}    → 支付宝 pay_url
//     万一同源 fetch 被 CORS 拦（理论上不会：baseURL 就是公网入口，同源），H5 会自动改走
//     `aevisPay.fetch` 原生桥，由本文件用 URLSession 代发并回填；
//   · 支付宝：native 模式 H5 调 `aevisPay.openAlipayNative`（orderStr 原样传，不在 H5 拼 URL）
//     → `APIClient.openAlipayNativeOrder` 用 alipays:// appId=20000000 拉起 APP 支付；
//     无 order_str（降级 wap）才走 `aevisPay.openAlipay` → `APIClient.openAlipayApp`（内置浏览器 H5）。
//     唤起失败回调 `window.__aevisAlipayResult(false,msg)`，H5 自己退回 App 内二维码抽屉 + 复制链接兜底；
//   · 到账：APP 支付不靠 return_url 回跳，走服务端 notify + 本页 /state 轮询（回前台 onForeground 补查）。
//     H5 收到 `/state` 的 paid 后 `postMessage({action:'paid'})` → 这里换算成
//     `APIClient.PayVerifyResult` 交给宿主（关闭全屏 + 弹成功卡）。
//
// iOS 16 兼容：不用双参 onChange / scrollTargetBehavior / ContentUnavailableView。

/// 原生桥 / 资源 / 公网入口的常量与小工具。
enum PayCashierBridge {
    /// JS → Swift 的消息通道名（H5 里 `window.webkit.messageHandlers.aevisPay`）。
    static let handler = "aevisPay"
    /// bundle 里的离线收银台模板（Resources/pay_cashier.html）。
    static let resourceName = "pay_cashier"
    static let resourceExt = "html"
    /// 公网反代入口：`https://aevis.lingyan.cyou/prod-api/aevis` 代理到后端全部 `/v1/*`
    /// （paylink 短链、收银台网页都在这条域名下，公开证书、有正常 TLS）。
    ///
    /// 为什么不用 `APIClient.activeLine.base`（`api.lingyan.cyou`）：那台是自签证书，
    /// 只认 `APIClient.PinDelegate`，WKWebView 走系统校验会直接白屏；
    /// 而且 H5 的 fetch 需要和页面 baseURL **同源**才不会被 CORS 拦。
    static let apiBase = "https://aevis.lingyan.cyou/prod-api/aevis"

    /// 把 Swift 字符串转成合法的 JS 字符串字面量（JSON 编码，去掉外层方括号）。
    static func jsString(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [s], options: []),
              let arr = String(data: data, encoding: .utf8), arr.count >= 2 else { return "\"\"" }
        return String(arr.dropFirst().dropLast())
    }

    /// 生成 documentStart 注入脚本：`window.__AEVIS_PAY__ = {...}`（数据全是服务端下单返回 + 登录态）。
    static func configJS(_ conf: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: conf, options: [])) ?? Data("{}".utf8)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        return "window.__AEVIS_PAY__ = \(json);"
    }
}

/// 让 SwiftUI 这层能对 WKWebView 下指令（回前台补查、刷新）。参照 `NeteaseWebProbe` 的写法。
@MainActor
final class PayCashierProbe: ObservableObject {
    weak var web: WKWebView?

    func eval(_ js: String) {
        web?.evaluateJavaScript(js, completionHandler: nil)
    }
}

@MainActor
struct PayCashierView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var probe = PayCashierProbe()

    /// 订单号（`/v1/shop/paylink/<单号>/pay|state` 用；订单号本身就是凭证）
    let orderID: String
    /// 当前登录 token（支付宝 `/v1/shop/alipay/create` 会带 Bearer；不带也能降级）
    let token: String
    /// 传给 `/pay?type=`：`"wxpay"`（微信 / 易支付）或 `"alipay"`
    let payType: String
    /// 服务端真实通道（只用于日志 / 文案判断）
    let channel: String
    /// 下单接口返回的实付金额（`/state` 的 amount 回来之前先用它占位，之后以服务端为准）
    let amountYuan: String
    /// 商品标题（「充值 100 墨点」「开通 AEVIS 会员 · 30 天」…）
    let itemTitle: String
    let userName: String
    let userEmail: String
    /// 出码失败 / 复制链接用的兜底链接（下单返回的聚合短链，没有就是收银台地址）
    let fallbackLink: String
    /// 到账回调：宿主关全屏 + 弹成功卡
    let onPaid: (APIClient.PayVerifyResult) -> Void
    /// 用户点「关闭」：宿主把全屏收起来（未支付也能回到下单页）
    let onClose: () -> Void

    var body: some View {
        ZStack {
            // 原生背景透出来：H5 里的玻璃卡片（rgba 白 + backdrop-filter）叠在它上面
            AppBackground().ignoresSafeArea()

            VStack(spacing: 4) {
                topBar
                PayCashierWeb(conf: conf, probe: probe, onPaid: onPaid, onClose: onClose)
            }
            .padding(.top, 2)
        }
        // 回前台立刻补查一次：从支付宝 / 微信切回来那几秒最容易「已付但还没认」
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            probe.eval("window.__aevisOnForeground && window.__aevisOnForeground()")
        }
        .onDisappear { probe.web = nil }
    }

    /// 注入给 H5 的配置（全部是服务端下单返回值 / 登录态，客户端不编订单数据）。
    private var conf: [String: Any] {
        [
            "apiBase": PayCashierBridge.apiBase,
            "token": token,
            "orderId": orderID,
            "payType": payType,
            "channel": channel,
            "amountYuan": amountYuan,
            "itemTitle": itemTitle,
            "userName": userName,
            "userEmail": userEmail,
            "fallbackLink": fallbackLink,
            "pointsName": HotConfig.pointsName()
        ]
    }

    // MARK: - 顶部玻璃工具条

    private var topBar: some View {
        ZStack {
            VStack(spacing: 1) {
                Text("收银台")
                    .font(.ae(size: 15.5, weight: .bold, design: .rounded))
                    .foregroundStyle(AE.textPrimary)
                if !orderID.isEmpty {
                    Text("订单尾号 \(String(orderID.suffix(8)))")
                        .font(.ae(size: 10.5, weight: .medium))
                        .foregroundStyle(AE.textSecondary)
                }
            }
            .frame(maxWidth: .infinity)

            HStack {
                Button { closeTapped() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "xmark")
                            .font(.ae(size: 11.5, weight: .bold))
                        Text("关闭")
                            .font(.ae(size: 13.5, weight: .semibold))
                    }
                    .foregroundStyle(AE.textPrimary)
                    .padding(.horizontal, 13)
                    .frame(height: 36)
                    .glassSurface(in: Capsule(), material: .thin,
                                  fillOpacity: 0.16, strokeOpacity: 0.24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭收银台")

                Spacer(minLength: 0)

                Button { reload() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.ae(size: 11.5, weight: .bold))
                        Text("刷新")
                            .font(.ae(size: 13.5, weight: .semibold))
                    }
                    .foregroundStyle(AE.accent)
                    .padding(.horizontal, 13)
                    .frame(height: 36)
                    .glassSurface(in: Capsule(), material: .thin, tint: AE.accent,
                                  fillOpacity: 0.12, strokeOpacity: 0.24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新收银台")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 2)
    }

    private func closeTapped() {
        onClose()
    }

    private func reload() {
        // 优先让页面自己重置（保留注入的配置、不重载整页 → 不闪）；没有该函数再 reload 整页
        probe.web?.evaluateJavaScript("typeof window.__aevisReload === 'function' ? (window.__aevisReload(), true) : false") { res, _ in
            let handled = (res as? Bool) ?? false
            if !handled {
                Task { @MainActor in probe.web?.reload() }
            }
        }
    }
}

// MARK: - WKWebView 封装

@MainActor
struct PayCashierWeb: UIViewRepresentable {
    let conf: [String: Any]
    let probe: PayCashierProbe
    let onPaid: (APIClient.PayVerifyResult) -> Void
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(orderID: (conf["orderId"] as? String) ?? "",
                    probe: probe, onPaid: onPaid, onClose: onClose)
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        let ucc = cfg.userContentController
        // 1) JS → 原生：aevisPay（paid / openAlipay / openUrl / copy / fetch / close）
        ucc.add(context.coordinator, name: PayCashierBridge.handler)
        // 2) 原生 → JS：配置注入（documentStart，H5 脚本执行前就有）
        let script = WKUserScript(source: PayCashierBridge.configJS(conf),
                                  injectionTime: .atDocumentStart, forMainFrameOnly: true)
        ucc.addUserScript(script)
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []

        let v = WKWebView(frame: .zero, configuration: cfg)
        v.navigationDelegate = context.coordinator
        // 透明底：让 SwiftUI 的 AppBackground 从 H5 底下透出来（玻璃卡片才有氛围）
        v.isOpaque = false
        v.backgroundColor = .clear
        v.scrollView.backgroundColor = .clear
        v.scrollView.contentInsetAdjustmentBehavior = .never
        v.scrollView.keyboardDismissMode = .onDrag
        v.allowsBackForwardNavigationGestures = false
        v.allowsLinkPreview = false
        context.coordinator.webView = v
        probe.web = v
        load(into: v)
        return v
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onPaid = onPaid
        context.coordinator.onClose = onClose
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: PayCashierBridge.handler)
        uiView.configuration.userContentController.removeAllUserScripts()
    }

    /// 从 bundle 读离线模板，用公网入口做 baseURL（同源 → H5 的 fetch 不被 CORS 拦）。
    private func load(into webView: WKWebView) {
        let base = URL(string: PayCashierBridge.apiBase + "/")
        guard let url = Bundle.main.url(forResource: PayCashierBridge.resourceName,
                                        withExtension: PayCashierBridge.resourceExt),
              let html = try? String(contentsOf: url, encoding: .utf8) else {
            let fallback = "<!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'>"
                + "<body style=\"font:15px -apple-system;padding:40px 24px;text-align:center;color:#1B2233\">"
                + "<p>收银台资源缺失，请关闭后重试。</p></body>"
            webView.loadHTMLString(fallback, baseURL: base)
            return
        }
        webView.loadHTMLString(html, baseURL: base)
    }

    // MARK: - Coordinator（JS 桥 + 导航拦截）
    //
    // 注意：这里**不**给 Coordinator 标 `@MainActor` —— WKNavigationDelegate / WKScriptMessageHandler
    // 的协议方法在不同 SDK 上可能被标成 @MainActor、也可能不是；按 `NeteaseWebLoginView` 的既有写法，
    // 保持普通 NSObject，只在真正要碰 UI / @MainActor API 的地方用 `Task { @MainActor in … }` 跳回去，
    // 这样两套 SDK 都能编过。

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let orderID: String
        let probe: PayCashierProbe
        var onPaid: (APIClient.PayVerifyResult) -> Void
        var onClose: () -> Void
        weak var webView: WKWebView?
        /// 到账只认一次（H5 的轮询 / 手动「我已完成支付」可能各触发一次）。
        private var paidFired = false

        init(orderID: String, probe: PayCashierProbe,
             onPaid: @escaping (APIClient.PayVerifyResult) -> Void,
             onClose: @escaping () -> Void) {
            self.orderID = orderID
            self.probe = probe
            self.onPaid = onPaid
            self.onClose = onClose
        }

        /// 主线程上下发 JS（WKWebView 的 evaluateJavaScript 必须在主线程）。
        @MainActor
        private func eval(_ js: String) {
            webView?.evaluateJavaScript(js, completionHandler: nil)
        }

        // MARK: JS → 原生

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.name == PayCashierBridge.handler,
                  let body = message.body as? [String: Any],
                  let action = body["action"] as? String else { return }
            Task { @MainActor [weak self] in
                self?.handle(action: action, body: body)
            }
        }

        @MainActor
        private func handle(action: String, body: [String: Any]) {
            switch action {
            case "paid":
                handlePaid(body)
            case "openAlipay":
                openAlipay((body["url"] as? String) ?? "")
            case "openAlipayNative":
                openAlipayNative((body["orderStr"] as? String) ?? "")
            case "openUrl":
                openExternalScheme((body["url"] as? String) ?? "")
            case "copy":
                let text = (body["text"] as? String) ?? ""
                if !text.isEmpty { UIPasteboard.general.string = text }
            case "fetch":
                nativeFetch(body)
            case "close":
                onClose()
            default:
                break
            }
        }

        /// 支付宝：用 `alipays://platformapi/startapp?appId=20000067&url=<编码后的收银台>` 直接唤起 App。
        /// 唤起成功 / 失败都回调 H5（失败时 H5 自己退到 App 内二维码抽屉）。
        @MainActor
        private func openAlipay(_ link: String) {
            APIClient.openAlipayApp(link, onOpened: { [weak self] in
                self?.eval("window.__aevisAlipayResult && window.__aevisAlipayResult(true, '')")
            }, onFail: { [weak self] msg in
                self?.eval("window.__aevisAlipayResult && window.__aevisAlipayResult(false, \(PayCashierBridge.jsString(msg)))")
            })
        }

        /// 支付宝原生 APP 支付（alipay.trade.app.pay）：H5 把服务端下发的 order_str 原样
        /// 经 bridge 传过来（内含 `&` `=`，绝不在 H5 拼 URL），这里交给 APIClient 做 RFC3986
        /// 编码后塞进 `alipays://platformapi/startapp?orderStr=` 拉起支付宝。
        /// 付完**不靠 return_url 回跳**：到账走服务端 notify + 本页 /state 轮询确认，
        /// 唤起成功回调 `__aevisAlipayResult(true)` 会触发 poll(true) 开始轮询。
        @MainActor
        private func openAlipayNative(_ orderStr: String) {
            guard !orderStr.isEmpty else {
                eval("window.__aevisAlipayResult && window.__aevisAlipayResult(false, '支付宝订单串为空')")
                return
            }
            APIClient.openAlipayNativeOrder(orderStr, onOpened: { [weak self] in
                self?.eval("window.__aevisAlipayResult && window.__aevisAlipayResult(true, '')")
            }, onFail: { [weak self] msg in
                self?.eval("window.__aevisAlipayResult && window.__aevisAlipayResult(false, \(PayCashierBridge.jsString(msg)))")
            })
        }

        /// H5 给了非 http(s) scheme（weixin:// 等，少数通道只回 scheme 时）：交给系统拉起。
        @MainActor
        private func openExternalScheme(_ raw: String) {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty, let u = URL(string: s), let scheme = u.scheme?.lowercased(),
                  scheme != "http", scheme != "https" else { return }
            UIApplication.shared.open(u, options: [:], completionHandler: nil)
        }

        /// 原生代发（CORS / 离线 fetch 的兜底）：代发完把结果回填给 H5 的 `__aevisFetchDone`。
        @MainActor
        private func nativeFetch(_ body: [String: Any]) {
            guard let id = body["id"] as? String,
                  let urlStr = body["url"] as? String,
                  let url = URL(string: urlStr),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else { return }
            let method = ((body["method"] as? String) ?? "GET").uppercased()
            let headers = (body["headers"] as? [String: Any]) ?? [:]
            let payload = (body["body"] as? String) ?? ""
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = 15
            for (k, v) in headers {
                if let s = v as? String { req.setValue(s, forHTTPHeaderField: k) }
            }
            if method != "GET" { req.httpBody = payload.data(using: .utf8) }
            URLSession.shared.dataTask(with: req) { [weak self] data, resp, _ in
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let idJS = PayCashierBridge.jsString(id)
                let textJS = PayCashierBridge.jsString(text)
                Task { @MainActor in
                    self?.eval("window.__aevisFetchDone && window.__aevisFetchDone(\(idJS), \(status), \(textJS))")
                }
            }.resume()
        }

        /// H5 收到 `/state` 的 `paid` 后通知到账。到账明细以服务端 `/state` 为准（再查一次拿到完整字段），
        /// 查不到才用 H5 带过来的字段兜底（同样是服务端返回值）。
        @MainActor
        private func handlePaid(_ body: [String: Any]) {
            guard !paidFired else { return }
            paidFired = true
            let oid = orderID
            Task { @MainActor [weak self] in
                guard let self else { return }
                var result: APIClient.PayVerifyResult? = nil
                if !oid.isEmpty, let st = try? await APIClient.paylinkState(orderID: oid), st.paid {
                    let info = PayReturnInfo(orderID: oid, state: st)
                    result = APIClient.PayVerifyResult(paid: true, amount: info.amount, unit: info.unit)
                }
                if result == nil { result = Self.result(fromPage: body) }
                if let result { self.onPaid(result) }
            }
        }

        /// 页面兜底字段（`/state` 的 `kind / uses / points / days`）→ 成功卡要的 `PayVerifyResult`。
        /// 换算口径与 `PayReturnInfo` 完全一致（额度包按 token 讲，不冒充墨点）。
        private static func result(fromPage body: [String: Any]) -> APIClient.PayVerifyResult {
            let kind = (body["kind"] as? String) ?? "member"
            func int(_ key: String) -> Int { (body[key] as? NSNumber)?.intValue ?? 0 }
            switch kind {
            case "uses":
                return APIClient.PayVerifyResult(paid: true, amount: int("uses"), unit: "次")
            case "points":
                return APIClient.PayVerifyResult(paid: true, amount: int("points"), unit: HotConfig.pointsName())
            case "quota":
                let wan = Int((Double(int("points") * 4500) / 10000.0).rounded())
                return APIClient.PayVerifyResult(paid: true, amount: wan, unit: "万 token 额度")
            default:
                return APIClient.PayVerifyResult(paid: true, amount: int("days"), unit: "天会员")
            }
        }

        // MARK: 导航拦截

        /// 只放行 http(s) / about / data / blob（页面本身）；
        /// `aevis://` 走 `PayReturnCenter` 既有处理；`alipays://` / `weixin://` 等交给系统拉起 App。
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url,
                  let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
                decisionHandler(.allow)
                return
            }
            if scheme == "aevis" {
                decisionHandler(.cancel)
                // `PayReturnCenter` 是 @MainActor 单例：跳主线程走既有回跳处理
                Task { @MainActor in PayReturnCenter.shared.handle(url) }
                return
            }
            if scheme == "http" || scheme == "https" || scheme == "about" || scheme == "data" || scheme == "blob" {
                decisionHandler(.allow)
                return
            }
            // alipays:// / alipay:// / weixin:// / weixinpay:// …：别让 WebView 去加载（会报错空白）
            decisionHandler(.cancel)
            Task { @MainActor in
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {}
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {}
    }
}
