import SwiftUI
import UIKit

// MARK: - 块模型

/// 协议正文里的**一个排版块**（标题 / 段落 / 列表项 / 分隔线 / 文号行）。
///
/// 为什么要有这一层：`NSAttributedString` 整篇渲染交给 SwiftUI `Text` 时，段间距、
/// 悬挂缩进、分隔线这三样**根本没法表达**（`Text` 只有一个 `lineSpacing`）。
/// 所以按块级标签切段，再一块一块套样式 —— 这才是用户要的「看起来就是那些」。
struct RichBlock: Identifiable {
    enum Kind: Equatable {
        case h1
        case h2
        case h3
        case paragraph
        /// 列表项；`marker` 是「•」（`<ul>`）或「1.」（`<ol>`）
        case listItem(marker: String)
        case rule
        /// 文号 / 版本 / 生效日期那一行
        case meta
        /// 表格的一行（SDK 清单 / 权限清单主要靠表格）。单元格用「｜」连成一行文字，
        /// 手机上不强行画 6 列网格（列一多就挤成一团，横滑又难发现）。
        case tableRow(isHeader: Bool)
    }

    let id: Int
    let kind: Kind
    /// 已按块级字号 + 字重渲染好的富文本（`rule` 是空 `Text`）
    let content: Text
}

// MARK: - HTML → 块数组

extension RichBlock {

    /// 块级字号 / 字重。服务端内联的 `font-size:19px` 一律**不认** —— App 自己定，
    /// 否则后台改个字号排版就崩。`weight` 只是兜底：块内 `<strong>` 仍会抬成 semibold。
    static func style(_ kind: Kind) -> (size: CGFloat, weight: Font.Weight) {
        switch kind {
        case .h1: return (20, .semibold)
        case .h2: return (17, .semibold)
        case .h3: return (15, .semibold)
        case .paragraph: return (13.5, .regular)
        case .listItem: return (13.5, .regular)
        case .meta: return (11.5, .regular)
        case .rule: return (13.5, .regular)
        case .tableRow(let isHeader): return (12.5, isHeader ? .semibold : .regular)
        }
    }

    /// 把整篇 HTML 切成按文档顺序排列的块。
    ///
    /// 正则口径（全部先抹掉 `script` / `style` / 注释，否则 CSS 会被当正文打出来）：
    /// - `<h1>…</h1>`、`<h2>`、`<h3>`、`<h4>`（`h4` 降级当 `h3` 用，避免出现第四级样式）
    /// - `<p>…</p>`：普通段落
    /// - `<li>…</li>`：块内 HTML 取 group 1，类型（`ul` / `ol`）另判
    /// - `<tr>…</tr>`：表格一行（SDK 清单/权限清单全是表格）
    /// - `<hr>`：分隔线（没有内层 HTML）
    /// - 叶子 `<div>`：文号/版本/生效日期那行（服务端会把 `class="meta"` 改写成
    ///   `color:#8a8a8e` 的内联样式，所以**不能只认 class**，两者都认）、结尾的 `.note`
    ///
    /// 每类标签各自独立扫描 + 按出现位置排序合并，不用一条巨型正则去匹配整篇
    /// （巨型正则遇到嵌套 `div` 会整篇匹配失败，退回一坨纯文本）。
    static func parse(_ html: String) -> [RichBlock] {
        let src = stripNoise(html)
        guard !src.isEmpty else { return [] }

        let ns = src as NSString
        let full = NSRange(location: 0, length: ns.length)

        var hits: [(loc: Int, end: Int, kind: Kind, inner: String)] = []

        let specs: [(String, Kind)] = [
            ("<h1[^>]*>([\\s\\S]*?)</h1\\s*>", .h1),
            ("<h2[^>]*>([\\s\\S]*?)</h2\\s*>", .h2),
            ("<h3[^>]*>([\\s\\S]*?)</h3\\s*>", .h3),
            ("<h4[^>]*>([\\s\\S]*?)</h4\\s*>", .h3),
            // `<li>` 先按段落登记，真正的 kind 在下面按所属列表改写
            ("<li[^>]*>([\\s\\S]*?)</li\\s*>", .paragraph),
            ("<p[^>]*>([\\s\\S]*?)</p\\s*>", .paragraph),
            // 表格一行：`<tr>…</tr>`，单元格在 cellText 里用「｜」连起来
            ("<tr[^>]*>([\\s\\S]*?)</tr\\s*>", .tableRow(isHeader: false)),
        ]

        for (pattern, kind) in specs {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            else { continue }
            for m in re.matches(in: src, range: full) where m.numberOfRanges > 1 {
                let loc = m.range.location
                var inner = ns.substring(with: m.range(at: 1))
                var realKind = kind
                if kind == .paragraph && pattern.hasPrefix("<li") {
                    realKind = .listItem(marker: listMarker(at: loc, in: ns))
                } else if pattern.hasPrefix("<tr") {
                    // 表头行（含 `<th>`）加粗，其余当普通行
                    realKind = .tableRow(isHeader: inner.lowercased().contains("<th"))
                    inner = cellText(inner)
                }
                hits.append((loc, loc + m.range.length, realKind, inner))
            }
        }

        // `<hr>` 没有内层 HTML，单独扫
        if let re = try? NSRegularExpression(pattern: "<hr\\b[^>]*>", options: [.caseInsensitive]) {
            for m in re.matches(in: src, range: full) {
                hits.append((m.range.location, m.range.location + m.range.length, .rule, ""))
            }
        }

        // 叶子 `<div>`：文号行（服务端已把 `class="meta"` 改写成 `color:#8a8a8e` 的内联样式）、
        // 结尾的 `.note` 之类。**含块级子标签的 div（`.preamble` / `.qrbox`）跳过** ——
        // 里面的 `<p>` 会被上面的正则单独收走，这里再收一次就重复了。
        if let re = try? NSRegularExpression(pattern: "<div([^>]*)>([\\s\\S]*?)</div\\s*>",
                                             options: [.caseInsensitive]) {
            for m in re.matches(in: src, range: full) where m.numberOfRanges > 2 {
                let attrs = ns.substring(with: m.range(at: 1)).lowercased()
                let inner = ns.substring(with: m.range(at: 2))
                if containsBlockTag(inner) { continue }
                let kind: Kind = (attrs.contains("8a8a8e") || inner.contains("文号"))
                    ? .meta : .paragraph
                hits.append((m.range.location, m.range.location + m.range.length, kind, inner))
            }
        }

        hits.sort { $0.loc < $1.loc }

        var blocks: [RichBlock] = []
        var consumed = -1
        for hit in hits {
            // 与已接受的块重叠（嵌套的 `<p>` 套在 `<li>` 里之类）：只留外层
            if hit.loc < consumed { continue }
            consumed = hit.end

            let st = style(hit.kind)
            let built = build(hit.inner, size: st.size, weight: st.weight)
            if hit.kind != .rule,
               built.plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue    // 空块（全是 `&nbsp;` / 空白）不占位
            }
            blocks.append(RichBlock(id: blocks.count, kind: hit.kind, content: built.text))
        }

        if blocks.isEmpty {
            // 整篇一个块级标签都没有（或者整篇被一个 div 包着）：退化成一段，别给空白页
            let st = style(.paragraph)
            let whole = build(src, size: st.size, weight: st.weight)
            if !whole.plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return [RichBlock(id: 0, kind: .paragraph, content: whole.text)]
            }
        }
        return blocks
    }

    // MARK: 单块 → 富文本

    /// 块内 HTML → 富文本。
    ///
    /// **只取字体（字重），颜色一律丢掉** —— 服务端内联的是 `color:#333` 这种浅色模式值，
    /// 带进暗色模式就是黑字压黑底。颜色统一由视图层覆盖成 `AE.textPrimary` / `AE.textSecondary`。
    ///
    /// 字重靠 `UIFont` 的符号特性判断（`<strong>/<b>` 会被 WebKit 的 HTML 导入器标成 bold）；
    /// 判不出来也不算错 —— 块级 `style()` 给的字重就是兜底。
    private static func build(_ inner: String,
                              size: CGFloat,
                              weight: Font.Weight) -> (text: Text, plain: String) {
        // 快路径：块内根本不含标签（协议正文里占绝大多数）→ 直接解实体，
        // 不走 WebKit 的 HTML 导入器。55 个块挨个走一次 NSAttributedString 会让开页明显卡一下。
        let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.contains("<") {
            let plain = normalizeSpace(decodeEntities(trimmed))
            return (Text(plain).font(.ae(size: size, weight: weight)), plain)
        }

        guard let attr = attributed(inner) else {
            // 解析不出来（标签畸形 / 空块）：退回原有的纯文本剥离
            let plain = AgreementContentStore.htmlToPlainText(inner)
            return (Text(plain).font(.ae(size: size, weight: weight)), plain)
        }
        let plain = attr.string
        guard !plain.isEmpty else {
            return (Text("").font(.ae(size: size, weight: weight)), "")
        }

        var out = Text("")
        let ns = plain as NSString
        attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length)) { attrs, range, _ in
            let chunk = ns.substring(with: range)
            let bold = isBold(attrs[.font] as? UIFont)
            out = out + Text(chunk).font(.ae(size: size, weight: bold ? .semibold : weight))
        }
        return (out, plain)
    }

    /// 单块 HTML 交给系统解析（补一个最小文档头，缺 charset 时会解析出乱码）。
    private static func attributed(_ inner: String) -> NSAttributedString? {
        let wrapped = "<html><head><meta charset=\"utf-8\"></head><body>\(inner)</body></html>"
        guard let data = wrapped.data(using: .utf8) else { return nil }
        return try? NSAttributedString(
            data: data,
            options: [
                .documentType: NSAttributedString.DocumentType.html,
                .characterEncoding: String.Encoding.utf8.rawValue
            ],
            documentAttributes: nil)
    }

    private static func isBold(_ font: UIFont?) -> Bool {
        guard let f = font else { return false }
        if f.fontDescriptor.symbolicTraits.contains(.traitBold) { return true }
        return f.fontName.lowercased().contains("bold")
    }

    /// 解常用 HTML 实体（快路径用；带标签的块交给 `NSAttributedString`，那边自己解）。
    private static func decodeEntities(_ text: String) -> String {
        var s = text
        let table: [(String, String)] = [
            ("&nbsp;", " "), ("&emsp;", " "), ("&ensp;", " "),
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&ldquo;", "“"), ("&rdquo;", "”"), ("&mdash;", "—"), ("&hellip;", "…")
        ]
        for (k, v) in table { s = s.replacingOccurrences(of: k, with: v) }
        return s
    }

    /// HTML 里连续空白（含源码换行/缩进）等价于一个空格，别原样打进 `Text` 里。
    private static func normalizeSpace(_ text: String) -> String {
        text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" })
            .joined(separator: " ")
    }

    // MARK: 预处理

    /// `<script>` / `<style>` 连同内容整体删掉，顺带清掉 HTML 注释。
    /// 这一步不做，`<style>` 里的 CSS 文本会被当正文切成一段段乱码。
    private static func stripNoise(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "\r\n", with: "\n")
        for tag in ["script", "style"] {
            let pattern = "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)\\s*>"
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            else { continue }
            s = re.stringByReplacingMatches(
                in: s,
                range: NSRange(location: 0, length: (s as NSString).length),
                withTemplate: "")
        }
        if let re = try? NSRegularExpression(pattern: "<!--[\\s\\S]*?-->") {
            s = re.stringByReplacingMatches(
                in: s,
                range: NSRange(location: 0, length: (s as NSString).length),
                withTemplate: "")
        }
        return s
    }

    /// 表格一行 → 一行文字：单元格之间用「｜」隔开，行尾/行首多余的分隔符去掉。
    private static func cellText(_ row: String) -> String {
        var s = row
        for tag in ["td", "th"] {
            s = s.replacingOccurrences(of: "</\(tag)>", with: "｜", options: .caseInsensitive)
        }
        if let re = try? NSRegularExpression(pattern: "<\\s*/?\\s*t[dh]\\b[^>]*>",
                                             options: [.caseInsensitive]) {
            s = re.stringByReplacingMatches(
                in: s,
                range: NSRange(location: 0, length: (s as NSString).length),
                withTemplate: "")
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("｜") { s.removeLast() }
        return s
    }

    /// 这段 HTML 里有没有块级子标签（`<p>` / 嵌套 `<div>` / 列表 / 表格 / 标题）。
    /// 用来判断一个 `<div>` 是「叶子容器」还是「外层包装」。
    private static func containsBlockTag(_ html: String) -> Bool {
        let lower = html.lowercased()
        for tag in ["<p", "<div", "<ul", "<ol", "<table", "<h1", "<h2", "<h3", "<h4"] {
            if lower.contains(tag) { return true }
        }
        return false
    }

    /// 这个 `<li>` 属于 `<ul>`（`•`）还是 `<ol>`（`1.` `2.` `3.`）。
    ///
    /// 判法：往上看最近的 `<ul` / `<ol` 开标签，谁更近听谁的；
    /// 有序列表再数一遍该 `<ol` 之后已经有几个 `<li>`，序号 = 已有数 + 1。
    /// （嵌套列表会算错序号，但协议正文里几乎不出现，值这个简化。）
    private static func listMarker(at loc: Int, in ns: NSString) -> String {
        let prefix = ns.substring(to: min(loc, ns.length)).lowercased() as NSString
        let ol = prefix.range(of: "<ol", options: .backwards)
        if ol.location == NSNotFound { return "•" }
        let ul = prefix.range(of: "<ul", options: .backwards)
        if ul.location != NSNotFound && ul.location > ol.location { return "•" }

        let from = prefix.substring(from: ol.location)
        let ordinal = from.components(separatedBy: "<li").count
        return "\(max(ordinal, 1))."
    }
}

// MARK: - 视图

/// 协议正文的**结构化**阅读页：标题、段落、项目符号、分隔线各按各的样式排，
/// 不再是「一整坨平文字」。
///
/// - 字体：全部走 `.font(.ae(size:weight:))`（全 App 唯一字体入口，跟着用户换字体走）
/// - 颜色：统一 `AE.textPrimary` / `AE.textSecondary`，**不吃服务端内联色**，暗色模式才看得见
/// - 背景 / 返回 / 关闭：由外层（`AgreementWebView`）管，这里只负责正文
struct RichAgreementView: View {
    let html: String

    /// 解析一次就固化：`body` 每次求值都重新切块会卡（NSAttributedString 的 HTML 解析挺贵）
    private let blocks: [RichBlock]

    init(html: String) {
        self.html = html
        self.blocks = RichBlock.parse(html)
    }

    var body: some View {
        ScrollView(showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                if blocks.isEmpty {
                    Text("内容准备中，点右上角可以刷新")
                        .font(.ae(size: 13))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 60)
                } else {
                    ForEach(blocks) { block in
                        row(block)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 40)
            .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func row(_ block: RichBlock) -> some View {
        switch block.kind {
        case .h1:
            block.content
                .foregroundStyle(AE.textPrimary)
                .padding(.top, 8)
                .padding(.bottom, 10)

        case .h2:
            block.content
                .foregroundStyle(AE.textPrimary)
                .padding(.top, 18)
                .padding(.bottom, 8)

        case .h3:
            block.content
                .foregroundStyle(AE.textPrimary)
                .padding(.top, 12)
                .padding(.bottom, 6)

        case .paragraph:
            block.content
                .foregroundStyle(AE.textPrimary)
                .lineSpacing(5)
                .padding(.bottom, 8)

        case .listItem(let marker):
            // 悬挂缩进：符号占一列，正文换行后仍对齐到正文列（不是回到行首）
            HStack(alignment: .top, spacing: 0) {
                Text(marker)
                    .font(.ae(size: 13.5))
                    .foregroundStyle(AE.textPrimary)
                    .frame(minWidth: 14, alignment: .leading)
                block.content
                    .foregroundStyle(AE.textPrimary)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.bottom, 4)

        case .rule:
            Rectangle()
                .fill(AE.textSecondary.opacity(0.15))
                .frame(height: 1)
                .padding(.vertical, 12)

        case .meta:
            block.content
                .foregroundStyle(AE.textSecondary)
                .lineSpacing(3)
                .padding(.bottom, 12)

        case .tableRow(let isHeader):
            block.content
                .foregroundStyle(isHeader ? AE.textSecondary : AE.textPrimary)
                .lineSpacing(3)
                .padding(.bottom, isHeader ? 6 : 5)
        }
    }
}
