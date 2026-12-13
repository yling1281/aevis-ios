import Foundation
import UIKit
import WebKit
import CryptoKit

/// JS → Swift 消息通道名（H5 模板与 Swift 两侧必须一字不差）。
private let modelLogoHandlerName = "aevisLogo"

/// 模型品牌图（后台热更新 `hotcfg.assets.models`）的读取 + 栅格化 + 磁盘缓存。
///
/// 后台下发的是 **SVG**（`https://aevis.cn/dl/logos/*.svg`），而 `UIImage` / `AsyncImage`
/// 都不能直接解 SVG，所以这里用一个常驻的隐藏 `WKWebView` 把 SVG 画进 canvas，再导出 PNG。
/// 一个 App 只创建一次 webview，每个 `(url, ver)` 只栅格化一次，结果落盘；
/// 断网 / 没配 assets / 下载失败 / JS 失败全部静默返回 nil，由 `ModelBrandIcon` 回落本地自绘。
///
/// 缓存目录：`Caches/model-logos/<sha1(url)>.png` + 同名 `.ver` 记录版本号。
/// `ver` 没变就不重新下载、也不重新栅格化。
@MainActor
final class ModelLogoStore: NSObject, WKScriptMessageHandler {
    static let shared = ModelLogoStore()

    /// 一张新图落盘后发出，视图据此把 `UIImage` 换上（不依赖单元格重建）。
    static let didUpdate = Notification.Name("aevis.modelLogoDidUpdate")

    private struct Remote {
        let url: String
        let ver: Int
    }

    private let fm = FileManager.default
    private let dir: URL
    private let mem = NSCache<NSString, UIImage>()
    private var remotes: [String: Remote] = [:]   // init 里 super.init 之后从磁盘索引恢复
    private var lastSync: Date = .distantPast
    private var inFlight: Set<String> = []
    private var webView: WKWebView?
    private var callbacks: [String: (UIImage?) -> Void] = [:]

    private override init() {
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = caches.appendingPathComponent("model-logos", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        mem.countLimit = 48
        super.init()
        remotes = ModelLogoStore.readIndex()
    }

    // MARK: - 读缓存

    /// 同步读已落盘的图。没配置 / 没下载过 / 文件被系统清掉 → nil（调用方自绘兜底）。
    /// 只做内存 + 文件读取和一次节流的配置解析，**不发任何请求、不阻塞网络**。
    func cachedImage(for modelID: String) -> UIImage? {
        syncIfNeeded(force: false)
        if let img = mem.object(forKey: modelID as NSString) { return img }
        guard let r = remotes[modelID],
              let img = UIImage(contentsOfFile: pngURL(url: r.url).path) else { return nil }
        mem.setObject(img, forKey: modelID as NSString)
        return img
    }

    /// 异步取图：先命中缓存，否则下载 SVG → webview 栅格化 → 落盘 → 回调 UI 重绘。
    func image(for modelID: String) async -> UIImage? {
        syncIfNeeded(force: true)
        guard let r = remotes[modelID], !r.url.isEmpty else { return nil }

        let png = pngURL(url: r.url)
        let storedVer = (try? String(contentsOf: verURL(url: r.url), encoding: .utf8)) ?? ""
        let fresh = storedVer == String(r.ver)
        if fresh, let img = UIImage(contentsOfFile: png.path) {
            mem.setObject(img, forKey: modelID as NSString)
            return img
        }
        if let img = mem.object(forKey: modelID as NSString), fresh { return img }
        // 去重按 URL 而不是 modelID：线上 7 个 deepseek-* 共用同一个 SVG，
        // 同时出现时只下载 / 栅格化一次；其余行靠 didUpdate 通知从缓存取图。
        let key = stem(r.url)
        guard !inFlight.contains(key) else { return nil }
        inFlight.insert(key)
        defer { inFlight.remove(key) }

        guard let svg = await fetchText(r.url), !svg.isEmpty else { return nil }
        guard let img = await rasterize(svg, key: key) else { return nil }

        if let data = img.pngData() {
            try? data.write(to: png, options: .atomic)
            try? String(r.ver).write(to: verURL(url: r.url), atomically: true, encoding: .utf8)
            Self.writeIndex(remotes)
        }
        mem.setObject(img, forKey: modelID as NSString)
        NotificationCenter.default.post(name: Self.didUpdate, object: nil)
        return img
    }

    /// 批量预取（列表出现时的首帧之后调用）。失败静默，不占 UI。
    func prefetch(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            for id in ids where !id.isEmpty {
                _ = await self.image(for: id)
            }
        }
    }

    // MARK: - 配置（唯一来源：HotConfig → bootstrap / hotcfg 硬缓存）

    /// 不强制时 3 秒内只解析一次（视图 body 每帧都会调 `cachedImage`）。
    private func syncIfNeeded(force: Bool) {
        if !force, Date().timeIntervalSince(lastSync) < 3 { return }
        lastSync = Date()
        let remote = HotConfig.modelAssets()
        guard !remote.isEmpty else { return }   // 后台还没配：保留磁盘索引，不把已有图判死
        var next: [String: Remote] = [:]
        for (id, asset) in remote where !asset.url.isEmpty {
            next[id] = Remote(url: asset.url, ver: asset.ver)
        }
        if !next.isEmpty { remotes = next }
    }

    // MARK: - 磁盘（索引 / PNG / ver 三件套）

    private func stem(_ url: String) -> String {
        Insecure.SHA1.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func pngURL(url: String) -> URL {
        dir.appendingPathComponent(stem(url) + ".png", isDirectory: false)
    }

    private func verURL(url: String) -> URL {
        dir.appendingPathComponent(stem(url) + ".ver", isDirectory: false)
    }

    private static func readIndex() -> [String: Remote] {
        guard let data = try? Data(contentsOf: Self.sharedIndexURL()),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return [:] }
        var out: [String: Remote] = [:]
        for (id, raw) in obj {
            guard let o = raw as? [String: Any], let url = o["u"] as? String, !url.isEmpty else { continue }
            let ver = (o["v"] as? NSNumber)?.intValue ?? 0
            out[id] = Remote(url: url, ver: ver)
        }
        return out
    }

    /// 实例方法拿到目录，静态读取时从同目录推导（避免 `shared` 递归初始化）。
    private static func sharedIndexURL() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("model-logos/index.json", isDirectory: false)
    }

    private static func writeIndex(_ remotes: [String: Remote]) {
        var obj: [String: Any] = [:]
        for (id, r) in remotes { obj[id] = ["u": r.url, "v": r.ver] }
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
        try? data.write(to: sharedIndexURL(), options: .atomic)
    }

    // MARK: - 下载

    private func fetchText(_ urlString: String) async -> String? {
        guard let url = URL(string: urlString),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("image/svg+xml,text/plain,*/*", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - SVG → PNG（隐藏 WKWebView，只创建一次）

    private func ensureWebView() {
        guard webView == nil else { return }
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.userContentController.add(self, name: modelLogoHandlerName)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 128, height: 128), configuration: config)
        web.isHidden = true
        web.isOpaque = false
        web.backgroundColor = .clear
        web.loadHTMLString(Self.canvasHTML, baseURL: nil)
        webView = web
    }

    private func rasterize(_ svg: String, key: String) async -> UIImage? {
        ensureWebView()
        guard let web = webView else { return nil }
        // loadHTMLString 是异步的：脚本没就绪时evaluate 会失败，短重试即可，不发第二条网络请求。
        for _ in 0..<10 {
            let ready = (try? await web.evaluateJavaScript("window.__logoReady === true")) as? Bool ?? false
            if ready { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let script = "window.__drawLogo(\(Self.jsLiteral(svg)), \(Self.jsLiteral(key)));"
        return await withCheckedContinuation { cont in
            callbacks[key] = { img in cont.resume(returning: img) }
            web.evaluateJavaScript(script) { [weak self] _, _ in
                Task { @MainActor in
                    // 成功路径由 WKScriptMessage 回调；这里兜住 JS 抛错，保证 continuation 只 resume 一次。
                    guard let self else { return }
                    if self.callbacks.removeValue(forKey: key) != nil {
                        cont.resume(returning: nil)
                    }
                }
            }
        }
    }

    @objc nonisolated func userContentController(_ userContentController: WKUserContentController,
                                                 didReceive message: WKScriptMessage) {
        guard message.name == modelLogoHandlerName,
              let obj = message.body as? [String: Any],
              let key = obj["k"] as? String else { return }
        let base64 = obj["d"] as? String ?? ""
        Task { @MainActor in
            let cb = self.callbacks.removeValue(forKey: key)
            var img: UIImage?
            if let data = Data(base64Encoded: base64), !data.isEmpty { img = UIImage(data: data) }
            cb?(img)
        }
    }

    private static func jsLiteral(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch.value {
            case 34: out += "\\\""
            case 92: out += "\\\\"
            case 10: out += "\\n"
            case 13: out += "\\r"
            default: out.unicodeScalars.append(ch)
            }
        }
        return out + "\""
    }

    /// 页面只做一件事：把 SVG 塞进 128×128 canvas，导出 PNG base64 回 Swift。
    /// 无外链、无网络请求；`1em` / `100×100` / `180×180` 三种 viewBox 都统一缩到画布。
    private static let canvasHTML = #"""
    <!doctype html><html><head><meta charset="utf-8"><style>
    html,body{margin:0;padding:0;background:transparent;}
    #box{width:128px;height:128px;}#box svg{display:block;}
    </style></head><body><div id="box"></div><script>
    window.__logoReady = false;
    window.__drawLogo = function (text, key) {
      function done(data) {
        window.webkit.messageHandlers.aevisLogo.postMessage({k:key,d:data});
      }
      try {
        var box = document.getElementById('box');
        box.innerHTML = text;
        var el = box.firstElementChild;
        if (!el) { done(''); return; }
        if (!el.getAttribute('viewBox')) {
          var vw = parseFloat(el.getAttribute('width')) || 128;
          var vh = parseFloat(el.getAttribute('height')) || 128;
          el.setAttribute('viewBox', '0 0 ' + vw + ' ' + vh);
        }
        el.setAttribute('width', '128');
        el.setAttribute('height', '128');
        var xml = new XMLSerializer().serializeToString(el);
        var img = new Image();
        img.onload = function () {
          try {
            var c = document.createElement('canvas');
            c.width = 128; c.height = 128;
            var ctx = c.getContext('2d');
            ctx.clearRect(0, 0, 128, 128);
            ctx.drawImage(img, 0, 0, 128, 128);
            done(c.toDataURL('image/png').split(',')[1]);
          } catch (e) { done(''); }
        };
        img.onerror = function () { done(''); };
        img.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(xml);
      } catch (e) { done(''); }
    };
    window.__logoReady = true;
    </script></body></html>
    """#
}
