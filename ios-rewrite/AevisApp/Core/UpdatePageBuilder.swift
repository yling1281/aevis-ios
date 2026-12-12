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
        // 2026-12-13 按服务端新契约（`ipaUrl` + `otaUrl` + `installHint=ota`）改文案：
        // 点下去先唤起全能签（能直接签名安装），没装才转系统安装页，最后才是浏览器下载。
        let hint = content.hasOTA
            ? "点「立即更新」优先唤起全能签自动签名安装；未安装全能签时转系统安装页，仍失败则用浏览器下载。"
            : "点「立即更新」会唤起全能签下载并签名安装；没装全能签则改用浏览器下载，再用签名工具安装。"

        var html = template
        html = html.replacingOccurrences(of: "__CURRENT__", with: escape(content.currentVersion))
        html = html.replacingOccurrences(of: "__LATEST__", with: escape(content.latestVersion))
        html = html.replacingOccurrences(of: "__BUILD__", with: escape(content.build))
        html = html.replacingOccurrences(of: "__NOTES__", with: notesItems(content.notes))
        html = html.replacingOccurrences(of: "__LATER_DISPLAY__", with: laterDisplay)
        html = html.replacingOccurrences(of: "__FORCE_DISPLAY__", with: forceBlockDisplay)
        html = html.replacingOccurrences(of: "__HINT__", with: escape(hint))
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
          :root {
            --ink: #1C2231;
            --ink-dim: #6B7183;
            --accent: #2F3A56;
            --card-fill: rgba(255, 255, 255, 0.56);
            --card-line: rgba(255, 255, 255, 0.74);
            --card-shadow: 0 14px 36px rgba(28, 34, 49, 0.12);
            --chip: rgba(47, 58, 86, 0.08);
            --panel: rgba(255, 255, 255, 0.42);
            --panel-line: rgba(47, 58, 86, 0.10);
            --btn-text: #FFFFFF;
            --ghost: rgba(47, 58, 86, 0.06);
          }
          @media (prefers-color-scheme: dark) {
            :root {
              --ink: #F2F1EC;
              --ink-dim: #9EA2AE;
              --accent: #A9B7D8;
              --card-fill: rgba(30, 32, 40, 0.54);
              --card-line: rgba(255, 255, 255, 0.10);
              --card-shadow: 0 14px 36px rgba(0, 0, 0, 0.46);
              --chip: rgba(169, 183, 216, 0.14);
              --panel: rgba(255, 255, 255, 0.05);
              --panel-line: rgba(255, 255, 255, 0.08);
              --btn-text: #16181F;
              --ghost: rgba(255, 255, 255, 0.07);
            }
          }
          * {
            box-sizing: border-box;
            -webkit-tap-highlight-color: transparent;
          }
          html, body {
            margin: 0;
            padding: 0;
            height: 100%;
            background: transparent;
          }
          body {
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", sans-serif;
            color: var(--ink);
            -webkit-font-smoothing: antialiased;
            -webkit-user-select: none;
            user-select: none;
            display: flex;
            padding: calc(12px + env(safe-area-inset-top)) 16px calc(12px + env(safe-area-inset-bottom)) 16px;
          }
          .card {
            flex: 1 1 auto;
            min-height: 0;
            display: flex;
            flex-direction: column;
            border-radius: 26px;
            padding: 20px 18px 16px 18px;
            background: var(--card-fill);
            border: 1px solid var(--card-line);
            box-shadow: var(--card-shadow);
            -webkit-backdrop-filter: blur(26px) saturate(170%);
            backdrop-filter: blur(26px) saturate(170%);
            overflow: hidden;
          }
          @supports not ((backdrop-filter: blur(2px)) or (-webkit-backdrop-filter: blur(2px))) {
            .card { background: rgba(250, 249, 246, 0.96); }
            @media (prefers-color-scheme: dark) {
              .card { background: rgba(22, 24, 30, 0.96); }
            }
          }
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
            border-radius: 15px;
            overflow: hidden;
            box-shadow: 0 6px 16px rgba(28, 34, 49, 0.22);
          }
          .logo svg { display: block; width: 46px; height: 46px; }
          .titles { min-width: 0; }
          .title {
            font-size: 18px;
            font-weight: 700;
            letter-spacing: 0.2px;
            line-height: 1.25;
            color: var(--accent);
          }
          .subline {
            margin-top: 4px;
            font-size: 11.5px;
            color: var(--ink-dim);
            font-variant-numeric: tabular-nums;
            display: flex;
            align-items: center;
            gap: 6px;
          }
          .ver-old { text-decoration: line-through; opacity: 0.8; }
          .arrow { opacity: 0.55; }
          .ver-new {
            font-weight: 700;
            color: var(--accent);
          }
          .chip {
            margin-left: 2px;
            padding: 1px 7px;
            border-radius: 8px;
            font-size: 10.5px;
            font-weight: 600;
            color: var(--ink-dim);
            background: var(--chip);
            font-variant-numeric: tabular-nums;
            text-decoration: none;
          }
          .force-block {
            flex: 0 0 auto;
            display: __FORCE_DISPLAY__;
            flex-direction: column;
            gap: 7px;
            margin-top: 14px;
            padding: 12px 13px;
            border-radius: 16px;
            background: var(--panel);
            border: 1px solid var(--panel-line);
          }
          .force-title {
            font-size: 12.5px;
            font-weight: 600;
            color: var(--accent);
          }
          .step {
            display: flex;
            align-items: flex-start;
            gap: 8px;
            font-size: 12px;
            line-height: 1.45;
            color: var(--ink-dim);
          }
          .step-num {
            flex: 0 0 16px;
            width: 16px;
            height: 16px;
            margin-top: 1px;
            border-radius: 50%;
            background: var(--accent);
            color: var(--btn-text);
            font-size: 10px;
            font-weight: 700;
            line-height: 16px;
            text-align: center;
          }
          .section {
            flex: 0 1 auto;
            min-height: 0;
            max-height: 320px;
            display: flex;
            flex-direction: column;
            margin-top: 14px;
            padding: 14px 14px 10px 14px;
            border-radius: 18px;
            background: var(--panel);
            border: 1px solid var(--panel-line);
          }
          .section-title {
            flex: 0 0 auto;
            font-size: 12.5px;
            font-weight: 600;
            color: var(--accent);
            letter-spacing: 0.3px;
          }
          .notes {
            flex: 0 1 auto;
            min-height: 0;
            max-height: 250px;
            margin: 9px 0 0 0;
            padding: 0 2px 0 0;
            list-style: none;
            overflow-y: auto;
            -webkit-overflow-scrolling: touch;
            font-size: 13.5px;
            line-height: 1.62;
            color: var(--ink);
          }
          .notes li {
            position: relative;
            padding-left: 14px;
            margin: 0 0 7px 0;
            word-break: break-word;
          }
          .notes li:last-child { margin-bottom: 0; }
          .notes li::before {
            content: "";
            position: absolute;
            left: 2px;
            top: 8px;
            width: 5px;
            height: 5px;
            border-radius: 50%;
            background: var(--accent);
            opacity: 0.6;
          }
          .foot {
            flex: 0 0 auto;
            margin-top: auto;
            padding-top: 14px;
          }
          .hint {
            font-size: 11px;
            line-height: 1.5;
            color: var(--ink-dim);
            margin-bottom: 10px;
          }
          button {
            font-family: inherit;
            border: 0;
            width: 100%;
            cursor: pointer;
          }
          .primary {
            height: 50px;
            border-radius: 15px;
            font-size: 15.5px;
            font-weight: 600;
            color: var(--btn-text);
            background: linear-gradient(180deg, #404C6B 0%, #2F3A56 100%);
            box-shadow: 0 8px 20px rgba(47, 58, 86, 0.30);
            transition: transform 0.12s ease, box-shadow 0.12s ease;
          }
          @media (prefers-color-scheme: dark) {
            .primary {
              background: linear-gradient(180deg, #C3CFE8 0%, #A9B7D8 100%);
              box-shadow: 0 8px 20px rgba(0, 0, 0, 0.34);
            }
          }
          .primary:active {
            transform: scale(0.978);
            box-shadow: 0 4px 12px rgba(47, 58, 86, 0.24);
          }
          .ghost {
            display: __LATER_DISPLAY__;
            align-items: center;
            justify-content: center;
            height: 36px;
            margin-top: 8px;
            border-radius: 12px;
            border: 1px solid var(--panel-line);
            font-size: 13px;
            font-weight: 500;
            color: var(--ink-dim);
            background: var(--chip);
          }
          .ghost:active { opacity: 0.7; }
        </style>
        </head>
        <body>
          <div class="card">
            <div class="head">
              <div class="logo">
                <svg viewBox="0 0 46 46">
                  <defs>
                    <linearGradient id="aevisMark" x1="0" y1="0" x2="1" y2="1">
                      <stop offset="0" stop-color="#A99BF5"></stop>
                      <stop offset="0.55" stop-color="#6F7CA8"></stop>
                      <stop offset="1" stop-color="#2F3A56"></stop>
                    </linearGradient>
                  </defs>
                  <rect x="0" y="0" width="46" height="46" rx="15" fill="url(#aevisMark)"></rect>
                  <path d="M22.6 12.4 L31.2 33.4 L26.5 33.4 L22.6 22.9 L18.7 33.4 L14 33.4 Z" fill="#FFF8EC"></path>
                  <circle cx="33.4" cy="13.6" r="2.6" fill="#FFC6A6"></circle>
                </svg>
              </div>
              <div class="titles">
                <div class="title">Aevis __LATEST__ 更新</div>
                <div class="subline">
                  <span class="ver-old">__CURRENT__</span>
                  <span class="arrow">&#8594;</span>
                  <span class="ver-new">__LATEST__</span>
                  <span class="chip">build __BUILD__</span>
                </div>
              </div>
            </div>

            <div class="force-block">
              <div class="force-title">安装包已就绪（__LATEST__）</div>
              <div class="step"><span class="step-num">1</span><span>点下方「立即更新」，在全能签中下载并导入</span></div>
              <div class="step"><span class="step-num">2</span><span>按全能签提示完成签名与安装</span></div>
              <div class="step"><span class="step-num">3</span><span>装好后重新打开 Aevis 即可继续使用</span></div>
            </div>

            <div class="section">
              <div class="section-title">更新内容</div>
              <ul class="notes">
                  __NOTES__
              </ul>
            </div>

            <div class="foot">
              <div class="hint">__HINT__</div>
              <button class="primary" onclick="post('install')">立即更新</button>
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
