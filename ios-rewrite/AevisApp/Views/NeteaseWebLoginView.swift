import SwiftUI
import WebKit

// MARK: - App 内网页登录 / PC 网页版扫码（四种登录里靠 webview 的两种）
//
// 用户原话：
//   「我们本地它本地出个浏览器，是那个网易的登录页面，官方登录页面，然后去获取它那个，
//     等于就是直接去获取登录态，手机号码登录。这里面的所有东西都是本地的，不经过服务器。」
//   「那个 PC 扫码我们有两种 PC 扫码登录方式，一种是模拟 PC 端的，就是打开网页，
//     内置浏览器打开网页，打开那个 PC 网页版，然后进行扫码。」
//
// ⚠️ 为什么必须是 `WKWebView`：
//   `SFSafariViewController` / `ASWebAuthenticationSession` 跑在**独立进程**，
//   登录完 App 读不到 cookie，等于白做。
//   这里用 `WKWebsiteDataStore.default()`（App 与 webview 共享同一份默认存储），
//   登录后可以直接从 `WKHTTPCookieStore.getAllCookies` 读出 `MUSIC_U`。

// MARK: 两种 webview 模式

enum NeteaseWebLoginMode {
    /// 移动版登录页：页面上就是手机号 / 验证码表单，用户直接填
    case mobileLogin
    /// PC 版登录页：页面自己渲染二维码，用户拿网易云 App 扫
    case pcScan

    var title: String {
        switch self {
        case .mobileLogin: return "登录网易云"
        case .pcScan: return "PC 网页版扫码"
        }
    }

    /// 两个 UA **必须分开**（团队口径）：
    /// 移动 UA 拿到的是手机登录页；桌面 UA 才会渲染 PC 登录页（含二维码）。
    var userAgent: String {
        switch self {
        case .mobileLogin:
            return "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        case .pcScan:
            // 用 App 的 UA / 移动 UA 会被网易云导向「下载 App」，二维码根本不出来
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                + "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
        }
    }

    var startURL: URL {
        let raw: String
        switch self {
        case .mobileLogin: raw = "https://music.163.com/login?targetUrl=%2F"
        case .pcScan: raw = "https://music.163.com/#/login"
        }
        return URL(string: raw) ?? URL(fileURLWithPath: "/")
    }

    /// PC 页面按桌面宽度排版，塞进手机窄屏会横向溢出 → 缩到 0.8
    var pageZoom: CGFloat {
        switch self {
        case .mobileLogin: return 1
        case .pcScan: return 0.8
        }
    }
}

// MARK: - 登录态探测（读 cookie 里有没有 MUSIC_U）

@MainActor
final class NeteaseWebProbe: ObservableObject {
    @Published var progress: Double = 0
    @Published var pageTitle: String = ""
    @Published var done = false

    /// 成功回调：`MUSIC_U=…; __csrf=…` 整串
    var onCookie: (String) -> Void = { _ in }

    private weak var webView: WKWebView?
    private var observer: NSKeyValueObservation?
    private var pollTask: Task<Void, Never>?

    /// 挂上 webview：顺带订阅加载进度（顶栏那条细线）
    func attach(_ web: WKWebView) {
        webView = web
        observer = web.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            let value = view.estimatedProgress
            Task { @MainActor in self?.progress = value }
        }
    }

    /// 0.8 秒一轮，最多 60 轮（≈48 秒）。
    ///
    /// 为什么不能只靠 `didFinish`：网易云登录是前端路由（SPA），
    /// 跳转不一定再触发一次 delegate；轮询是兜底，也是最稳的那一条。
    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            for _ in 0..<60 {
                if Task.isCancelled { return }
                guard let self else { return }
                let hit = await self.checkOnce()
                if hit || Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        observer?.invalidate()
        observer = nil
    }

    /// 查一次 cookie；拿到非空 `MUSIC_U` 就回调并返回 true
    @discardableResult
    func checkOnce() async -> Bool {
        guard !done else { return true }
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            store.getAllCookies { cont.resume(returning: $0) }
        }
        let mine = cookies.filter { $0.domain.contains("163.com") && !$0.value.isEmpty }
        guard let musicU = mine.first(where: { $0.name == "MUSIC_U" })?.value, !musicU.isEmpty else {
            return false
        }
        // 同名只留一个；MUSIC_U 排第一（`__csrf` / `NMTID` 有就一起带上，服务端后续接口要用）
        var pairs: [String: String] = [:]
        for c in mine where pairs[c.name] == nil { pairs[c.name] = c.value }
        pairs["MUSIC_U"] = musicU
        let rest = pairs.keys.filter { $0 != "MUSIC_U" }.sorted()
        let cookie = (["MUSIC_U=\(musicU)"] + rest.map { "\($0)=\(pairs[$0] ?? "")" }).joined(separator: "; ")

        done = true
        stop()
        onCookie(cookie)
        return true
    }
}

// MARK: - UIViewRepresentable

@MainActor
struct NeteaseWebLoginView: UIViewRepresentable {
    let mode: NeteaseWebLoginMode
    let probe: NeteaseWebProbe

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // 与 App 共享默认存储：只有这样登录完才读得到 MUSIC_U
        config.websiteDataStore = WKWebsiteDataStore.default()

        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = mode.userAgent
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.pageZoom = mode.pageZoom
        probe.attach(web)
        web.load(URLRequest(url: mode.startURL))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.stopLoading()
        uiView.navigationDelegate = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(probe: probe) }

    // `didCommit` / `didFinish` 各查一次（SPA 有时只打其中一次），剩下的交给轮询
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let probe: NeteaseWebProbe

        init(probe: NeteaseWebProbe) {
            self.probe = probe
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            Task { @MainActor in await probe.checkOnce() }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let title = webView.title ?? ""
            Task { @MainActor in
                probe.pageTitle = title
                await probe.checkOnce()
            }
        }
    }
}

// MARK: - 整页（顶栏 + 进度 + webview）

/// 带「关闭 + 加载进度」的网页登录页。真正干活的是上面的 representable，
/// 这层只负责别让用户盯着死白屏。
@MainActor
struct NeteaseWebLoginPage: View {
    let mode: NeteaseWebLoginMode
    let onSuccess: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var probe = NeteaseWebProbe()

    var body: some View {
        VStack(spacing: 0) {
            header

            ZStack(alignment: .top) {
                NeteaseWebLoginView(mode: mode, probe: probe)
                    .ignoresSafeArea(edges: .bottom)

                if probe.progress > 0, probe.progress < 1, !probe.done {
                    ProgressView(value: probe.progress)
                        .progressViewStyle(.linear)
                        .tint(AE.accent)
                        .frame(height: 2)
                }
            }
        }
        .background(Color.adaptive(dark: AE.bgDark, light: AE.bgLight))
        .onAppear {
            probe.onCookie = { cookie in
                NeteaseAPI.adoptCookie(cookie)
                NeteaseSession.shared.refresh()
                onSuccess(cookie)
                // 昵称头像异步补，不挡「关页面」
                Task {
                    await NeteaseAPI.refreshProfile()
                    NeteaseSession.shared.refresh()
                }
                dismiss()
            }
            probe.startPolling()
        }
        .onDisappear { probe.stop() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(AE.textPrimary.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")

            VStack(alignment: .leading, spacing: 1) {
                Text(mode.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text(probe.done ? "登录成功" : "登录在手机上完成，不经过服务器")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
            }

            Spacer(minLength: 0)

            if probe.progress > 0, probe.progress < 1, !probe.done {
                Text("\(Int(probe.progress * 100))%")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }
}

// MARK: - 清 cookie（退出登录时用）

/// 退出登录要把 WKWebView 那份 cookie 也清掉，否则下次打开网页登录页还认着上一个号。
/// 放在这个文件里，`NeteaseAPI` 就不用自己 `import WebKit`。
enum NeteaseWebCookies {
    static func purge() {
        let store = WKWebsiteDataStore.default().httpCookieStore
        store.getAllCookies { cookies in
            for c in cookies where c.domain.contains("163.com") {
                store.delete(c)
            }
        }
    }
}
