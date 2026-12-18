import Foundation

// MARK: - 更新弹窗 H5 页面（2026-12-13）
//
// 用户要求：「更新弹窗别用原生 SwiftUI 了，做成内嵌 H5」。
// 这一层只负责**生成一段自包含的 HTML**（无外链、无网络请求、无第三方 JS），
// 写到 `Documents/AevisUpdate/update.html`，交给 `UpdateWebView` 用
// `loadFileURL(_:allowingReadAccessTo:)` 加载。
//
// 为什么用本地文件而不是 `loadHTMLString`：
//   - 本地文件有稳定的 `baseURL`，将来要放图标 / 字体进同目录不用改加载逻辑；
//   - `loadHTMLString` 的 baseURL 若是远端会触发网络，若是 nil 则相对路径全废，坑更多。
//
// ⚠️ 契约：页面里的消息通道名必须是 `aevisUpdate`（与 `UpdateWebView.handlerName` 一致）。
//
// ⚠️ 模板里**故意不写 Swift 插值**：所有动态值走 `__XXX__` 占位符，最后统一
// `replacingOccurrences`。原因有两条：
//   1. 用户数据（更新说明来自接口）必须先做 HTML 转义再进模板，插值很容易漏掉；
//   2. CSS / JS 里的 `{` `}` 与 Swift 字符串插值的 `\(...)` 混在一段多行字符串里，
//      静态检查脚本按字符扫括号时会算错账（本仓库 `tools/_ios_selfcheck.py` 第 7 项）。

enum UpdatePageBuilder {

    /// 落盘目录名（在 `Documents/` 下，仅此一个子目录，读权限也只给到这里）
    static let folderName = "AevisUpdate"
    static let fileName = "update.html"

    // MARK: - 页面入参

    /// 渲染一屏更新弹窗所需的全部数据（与 `AppUpdateCenter.UpdateInfo` 解耦，便于单测 / 复用）。
    struct Content: Equatable {
        /// 当前安装版本（`CFBundleShortVersionString`）
        var currentVersion: String
        /// 服务端下发的最新版本
        var latestVersion: String
        /// 当前 build（`CFBundleVersion`）
        var build: String
        /// 更新说明（接口 changelog，按 `\n` 拆行）
        var notes: String
        /// 强制更新：隐藏「稍后」，且不能下滑关闭（关闭逻辑在 SwiftUI 层）
        var force: Bool
        /// 走 OTA（系统安装页）还是走全能签，只影响底部那行小字
        var hasOTA: Bool
        /// TestFlight 安装的包：点更新跳 TestFlight
        var isTestFlight: Bool = false
    }

    // MARK: - 目录 / 路径

    /// `Documents/AevisUpdate/`，不存在就建。
    static func directory() throws -> URL {
        let base = try FileManager.default.url(
            for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let dir = base.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 页面最终的落盘路径（不保证文件已存在）。
    static func pageURL() throws -> URL {
        try directory().appendingPathComponent(fileName, isDirectory: false)
    }

    // MARK: - 转义

    /// HTML 转义：接口 changelog 是**外部输入**，原样塞进页面等于开一个注入口子
    /// （`<script>` / `<img onerror>` 都能执行，而这里跑的是 App 内的 webview）。
    static func escape(_ raw: String) -> String {
        var out = raw.replacingOccurrences(of: "&", with: "&amp;")
        out = out.replacingOccurrences(of: "<", with: "&lt;")
        out = out.replacingOccurrences(of: ">", with: "&gt;")
        out = out.replacingOccurrences(of: "\"", with: "&quot;")
        out = out.replacingOccurrences(of: "'", with: "&#39;")
        return out
    }

    /// 更新弹窗里那颗图标：**用 App 真实图标**（用户 2026-12-13：「更新 Logo 用真实 Logo」）。
    ///
    /// 图标是以 `AppIcon60x60@2x/@3x.png` 直接放进 bundle 根目录的（见 pbxproj 的
    /// Resources 阶段），不在 asset catalog 里，所以 `UIImage(named: "AppIcon")` 拿不到，
    /// 要按文件名取。取到后转 `data:` URL **内嵌**进 HTML —— 不依赖把 PNG 复制到
    /// `Documents/AevisUpdate/`，也就不会出现「文件没复制成功、页面上一块白」。
    ///
    /// 全部取不到时退回自绘 svg（纯墨靛蓝底 + 白色 A），保证永远有图，不留空框。
    static func logoHTML() -> String {
        var iconData: Data?

        // 路径一：按名字精确取。注意 `@3x` 后缀在 Bundle 里可能被当成缩放标记，
        // 所以三个名字都试，取到即用。
        let candidates: [(String, String)] = [
            ("AppIcon60x60@3x", "png"),   // 180x180，优先（最清晰）
            ("AppIcon60x60@2x", "png"),   // 120x120
            ("icon-source", "png")        // 兜底：源图（若将来登记进 Resources）
        ]
        for (name, ext) in candidates {
            if let url = Bundle.main.url(forResource: name, withExtension: ext),
               let d = try? Data(contentsOf: url), !d.isEmpty {
                iconData = d
                break
            }
        }

        // 路径二：扫 bundle 根目录里所有 `AppIcon*.png`，挑字节数最大的那个。
        // 这条路不依赖 Bundle 对 `@2x/@3x` 的解析规则，只要图标进了包就一定拿得到。
        if iconData == nil,
           let root = Bundle.main.resourceURL,
           let items = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            let icons = items
                .filter { $0.lastPathComponent.hasPrefix("AppIcon") && $0.pathExtension == "png" }
                .sorted { lhs, rhs in
                    let l = (try? lhs.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    let r = (try? rhs.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    return l > r
                }
            for url in icons {
                if let d = try? Data(contentsOf: url), !d.isEmpty {
                    iconData = d
                    break
                }
            }
        }

        if let data = iconData {
            let b64 = data.base64EncodedString()
            return "<img class=\"logo-img\" alt=\"Aevis\" src=\"data:image/png;base64," + b64 + "\">"
        }
        return fallbackLogoSVG
    }

    /// 兜底图标：墨靛蓝圆角方块 + 白色 A + 暖色墨点（无渐变，不用外部资源）。
    static let fallbackLogoSVG: String = {
        var s = "<svg viewBox=\"0 0 46 46\" width=\"44\" height=\"44\" aria-hidden=\"true\">"
        s += "<rect x=\"0\" y=\"0\" width=\"46\" height=\"46\" rx=\"13\" fill=\"#2F3A56\"></rect>"
        s += "<path d=\"M22.6 12.4 L31.2 33.4 L26.5 33.4 L22.6 22.9 L18.7 33.4 L14 33.4 Z\" fill=\"#FBF8F2\"></path>"
        s += "<circle cx=\"33.2\" cy=\"14.2\" r=\"2.4\" fill=\"#E8B08A\"></circle>"
        s += "</svg>"
        return s
    }()

    /// 更新说明 → `<li>` 列表。空行丢掉；整段为空时给一句兜底文案（不许出现空列表）。
    static func notesItems(_ notes: String) -> String {
        var items: [String] = []
        for line in notes.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            items.append("<li>" + escape(text) + "</li>")
        }
        if items.isEmpty {
            items.append("<li>本次更新包含稳定性改进与问题修复。</li>")
        }
        return items.joined(separator: "\n          ")
    }

    // MARK: - 生成 + 落盘

    /// 写 `update.html`，返回文件 URL。失败（沙盒不可写等）由调用方回落原生界面。
    @discardableResult
    static func write(_ content: Content) throws -> URL {
        let url = try pageURL()
        let html = render(content)
        // atomic：先写临时文件再改名，避免「写到一半被点开」拿到半个页面
        try html.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// 纯函数：Content → HTML 字符串（不碰磁盘，便于自检 / 复用）。
    static func render(_ content: Content) -> String {
        // 强制更新：隐藏「稍后」按钮 + 多一段分步指引（按钮可直接走 install）
        let laterDisplay = content.force ? "none" : "flex"
        let forceBlockDisplay = content.force ? "flex" : "none"
        // 2026-12-13 第二次改：用户真机实测「更新的不行」，拍板**直接下载 IPA**。
        // 全能签 / itms-services 那两级已经撤掉（见 `AppUpdate.openInstall`），
        // 所以文案只讲一件事：点一下 → 浏览器下载 → 丢进签名工具。
        let hint = content.isTestFlight
            ? "点下方按钮会打开 TestFlight，在那里把 Aevis 更新到最新版本。"
            : "点下方按钮直接用浏览器下载安装包（国内节点），下完用全能签等签名工具导入安装。"

        var html = template
        html = html.replacingOccurrences(of: "__CURRENT__", with: escape(content.currentVersion))
        html = html.replacingOccurrences(of: "__LATEST__", with: escape(content.latestVersion))
        html = html.replacingOccurrences(of: "__BUILD__", with: escape(content.build))
        html = html.replacingOccurrences(of: "__NOTES__", with: notesItems(content.notes))
        html = html.replacingOccurrences(of: "__LATER_DISPLAY__", with: laterDisplay)
        html = html.replacingOccurrences(of: "__FORCE_DISPLAY__", with: forceBlockDisplay)
        html = html.replacingOccurrences(of: "__HINT__", with: escape(hint))
        // 真实 App 图标（data: URL）。这一段是**受控的 HTML 片段**，不是用户输入，
        // 所以不做 escape —— escape 会把标签和 base64 里的字符全毁掉。
        html = html.replacingOccurrences(of: "__LOGO__", with: logoHTML())
        return html
    }

    // MARK: - 模板

    /// 自包含模板：暗色玻璃卡片 + 深浅色两套变量 + 安全区适配。
    ///
    /// 视觉口径（与原生版 `UpdateSheet` 对齐，换成技术手段实现）：
    /// - 品牌色沿用 `AE`：浅色 `#2F3A56` / 深色 `#A9B7D8`，主按钮是深墨靛蓝实底 + 白字；
    /// - 玻璃 = `backdrop-filter: blur()`（iOS WKWebView 从 14 起支持）；
    ///   不支持时 `@supports not` 分支把卡片换成不透明 rgba 兜底，不会变成全透明鬼影；
    /// - 字体统一 `-apple-system`，中文自动落到苹方；`viewport-fit=cover` + `env(safe-area-inset-*)`
    ///   保证刘海 / 底部横条不压字。
    private static var template: String {
        """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, viewport-fit=cover">
        <meta name="color-scheme" content="light dark">
        <title>Aevis 更新</title>
        <style>
          /* 2026-12-13 全量重做（用户：「更新页面为什么弹窗现在变成这样子了」）。
             上一版三个毛病：① `.card` 用 `flex:1 1 auto` 撑满整屏，更新说明只有一条时
             中间空出一大片；② 底部按钮被 `margin-top:auto` 顶到最远，卡片看着像断了；
             ③ 右上角有个半透明圆斑，是 `backdrop-filter` 叠在无背景元素上的渲染残影。
             这一版：卡片**贴底、高度跟内容走**，内容多才滚动；不用任何装饰性伪元素。 */
          * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }

          html, body {
            margin: 0;
            padding: 0;
            background: transparent;
          }
          body {
            min-height: 100vh;
            display: flex;
            flex-direction: column;
            /* 贴底升起：卡片多高就多高，剩余空间留在上方（露出后面模糊的主页） */
            justify-content: flex-end;
            padding: 0 12px calc(10px + env(safe-area-inset-bottom)) 12px;
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", sans-serif;
            color: #1C2231;
            -webkit-font-smoothing: antialiased;
          }

          .card {
            width: 100%;
            max-height: 88vh;
            display: flex;
            flex-direction: column;
            gap: 14px;
            padding: 20px 18px 16px 18px;
            border-radius: 28px;
            background: rgba(250, 249, 246, 0.95);
            -webkit-backdrop-filter: saturate(180%) blur(24px);
            backdrop-filter: saturate(180%) blur(24px);
            box-shadow: 0 18px 48px rgba(20, 24, 36, 0.16), 0 0 0 0.5px rgba(31, 45, 63, 0.07);
          }

          /* ---- 头部：图标 + 标题 + 版本行 ---- */
          .head {
            display: flex;
            align-items: center;
            gap: 12px;
            flex: 0 0 auto;
          }
          .logo {
            width: 46px;
            height: 46px;
            flex: 0 0 46px;
            /* iOS 图标圆角约 22.5%，46 * 0.225 ≈ 10.4，取 11 最像屏幕上那颗 */
            border-radius: 11px;
            overflow: hidden;
            background: rgba(47, 58, 86, 0.06);
            box-shadow: 0 3px 10px rgba(20, 24, 36, 0.10);
          }
          .logo-img,
          .logo svg {
            display: block;
            width: 100%;
            height: 100%;
            object-fit: cover;
          }
          .titles {
            min-width: 0;
            display: flex;
            flex-direction: column;
            gap: 4px;
          }
          .title {
            font-size: 17px;
            font-weight: 700;
            line-height: 1.2;
            letter-spacing: 0.2px;
          }
          .subline {
            display: flex;
            align-items: center;
            gap: 6px;
            font-size: 12px;
            line-height: 1.2;
          }
          .ver-old { color: #8A90A0; font-variant-numeric: tabular-nums; }
          .arrow { color: #B4BAC8; font-size: 11px; }
          .ver-new { color: #2F3A56; font-weight: 700; font-variant-numeric: tabular-nums; }
          .chip {
            padding: 1px 7px;
            border-radius: 8px;
            background: rgba(47, 58, 86, 0.08);
            color: #5A6478;
            font-size: 10.5px;
            font-variant-numeric: tabular-nums;
          }

          /* ---- 更新内容：自适应高度，超了内部滚动 ---- */
          .section {
            display: flex;
            flex-direction: column;
            gap: 8px;
            min-height: 0;
            padding: 12px 14px;
            border-radius: 16px;
            background: rgba(255, 255, 255, 0.72);
            box-shadow: inset 0 0 0 0.5px rgba(31, 45, 63, 0.06);
          }
          .section-title {
            flex: 0 0 auto;
            font-size: 13px;
            font-weight: 700;
            color: #2F3A56;
          }
          .notes {
            margin: 0;
            padding: 0;
            list-style: none;
            min-height: 0;
            max-height: 34vh;
            overflow-y: auto;
            -webkit-overflow-scrolling: touch;
          }
          .notes li {
            position: relative;
            padding-left: 13px;
            font-size: 13.5px;
            line-height: 1.6;
            color: #3A4152;
            word-break: break-word;
          }
          .notes li + li { margin-top: 6px; }
          .notes li::before {
            content: "";
            position: absolute;
            left: 2px;
            top: 0.62em;
            width: 5px;
            height: 5px;
            border-radius: 50%;
            background: #A9B0C2;
          }

          /* ---- 强制更新的分步指引（非强制时 display:none）---- */
          .force-block {
            display: __FORCE_DISPLAY__;
            flex-direction: column;
            gap: 8px;
            flex: 0 0 auto;
            padding: 12px 14px;
            border-radius: 16px;
            background: rgba(47, 58, 86, 0.055);
          }
          .force-title { font-size: 13px; font-weight: 700; color: #2F3A56; }
          .step {
            display: flex;
            align-items: flex-start;
            gap: 8px;
            font-size: 12.5px;
            line-height: 1.5;
            color: #4A5265;
          }
          .step-num {
            flex: 0 0 16px;
            width: 16px;
            height: 16px;
            margin-top: 1px;
            border-radius: 50%;
            background: #2F3A56;
            color: #FFFFFF;
            font-size: 10px;
            font-weight: 700;
            text-align: center;
            line-height: 16px;
          }

          /* ---- 底部：说明 + 主按钮 + 稍后 ---- */
          .foot {
            display: flex;
            flex-direction: column;
            gap: 10px;
            flex: 0 0 auto;
          }
          .hint {
            font-size: 11.5px;
            line-height: 1.55;
            color: #7A8296;
          }
          button {
            font-family: inherit;
            border: 0;
            cursor: pointer;
            -webkit-appearance: none;
          }
          .primary {
            display: flex;
            align-items: center;
            justify-content: center;
            height: 52px;
            border-radius: 14px;
            background: #2F3A56;
            color: #FFFFFF;
            font-size: 16px;
            font-weight: 600;
            letter-spacing: 0.3px;
            box-shadow: 0 8px 20px rgba(47, 58, 86, 0.20);
            transition: transform 0.12s ease, opacity 0.12s ease;
          }
          .primary:active { transform: scale(0.985); opacity: 0.92; }
          .ghost {
            display: __LATER_DISPLAY__;
            align-items: center;
            justify-content: center;
            height: 42px;
            border-radius: 12px;
            background: transparent;
            color: #8A90A0;
            font-size: 14px;
            transition: background 0.12s ease;
          }
          .ghost:active { background: rgba(31, 45, 63, 0.05); }

          /* ---- 深色 ---- */
          @supports not ((-webkit-backdrop-filter: blur(1px)) or (backdrop-filter: blur(1px))) {
            .card { background: rgb(250, 249, 246); }
            @media (prefers-color-scheme: dark) {
              .card { background: rgb(22, 24, 30); }
            }
          }
          @media (prefers-color-scheme: dark) {
            body { color: #EDEFF5; }
            .card {
              background: rgba(22, 24, 30, 0.95);
              box-shadow: 0 18px 48px rgba(0, 0, 0, 0.42), 0 0 0 0.5px rgba(255, 255, 255, 0.08);
            }
            .ver-old { color: #8890A4; }
            .ver-new { color: #C6D0E8; }
            .chip { background: rgba(169, 183, 216, 0.14); color: #A9B7D8; }
            .section { background: rgba(255, 255, 255, 0.06); box-shadow: inset 0 0 0 0.5px rgba(255, 255, 255, 0.07); }
            .section-title { color: #C6D0E8; }
            .notes li { color: #C9CEDA; }
            .notes li::before { background: #6B7488; }
            .force-block { background: rgba(169, 183, 216, 0.10); }
            .force-title { color: #C6D0E8; }
            .step { color: #A8B0C2; }
            .step-num { background: #A9B7D8; color: #16181E; }
            .hint { color: #8890A4; }
            .primary { background: #A9B7D8; color: #16181E; box-shadow: 0 8px 20px rgba(0, 0, 0, 0.32); }
            .ghost { color: #98A0B4; }
            .ghost:active { background: rgba(255, 255, 255, 0.06); }
          }
        </style>
        </head>
        <body>
          <div class="card">
            <div class="head">
              <div class="logo">__LOGO__</div>
              <div class="titles">
                <div class="title">Aevis __LATEST__ 更新</div>
                <div class="subline">
                  <span class="ver-old">__CURRENT__</span>
                  <span class="arrow">&#8594;</span>
                  <span class="ver-new">__LATEST__</span>
                  <span class="chip">当前 build __BUILD__</span>
                </div>
              </div>
            </div>

            <div class="section">
              <div class="section-title">更新内容</div>
              <ul class="notes">
                  __NOTES__
              </ul>
            </div>

            <div class="force-block">
              <div class="force-title">安装包已就绪（__LATEST__）</div>
              <div class="step"><span class="step-num">1</span><span>点下方「下载安装包」，浏览器会开始下载</span></div>
              <div class="step"><span class="step-num">2</span><span>下完在「文件」里找到它，用全能签导入签名安装</span></div>
              <div class="step"><span class="step-num">3</span><span>装好后重新打开 Aevis 即可继续使用</span></div>
            </div>

            <div class="foot">
              <div class="hint">__HINT__</div>
              <button class="primary" onclick="post('install')">下载安装包</button>
              <button class="ghost" onclick="post('later')">稍后</button>
            </div>
          </div>
          <script>
            function post(action) {
              var bridge = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.aevisUpdate;
              if (bridge) {
                bridge.postMessage(action);
              }
            }
          </script>
        </body>
        </html>
        """
    }
}
