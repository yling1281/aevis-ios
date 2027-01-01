import SwiftUI
import UIKit

// MARK: - 材质 Token（2026-11-25 定妆；2026-12-12 透明度下调 + 分 iOS 版本）
//
// 两类玻璃，按系统版本分流（由 `AEGlassSurface` 统一实现，页面别自己写）：
//
// 1. **iOS 26+：Liquid Glass（液态玻璃）** —— `glassEffect(_:in:)`。
//    默认形状就是 Capsule，能跟背景实时贴合、随滚动流动，就是用户说的「果冻胶囊玻璃」。
//    可用性：iOS 26.0+；编译它还需要 Swift 6.2+（Xcode 26）。
//
// 2. **iOS 15–18：静态磨砂** —— `Material`（`.ultraThinMaterial`）做模糊，
//    上面只压**很薄**一层同色膜提亮。模糊来自 Material，提亮膜只是个色调，**不是纯色板**。
//
// ⚠️ 2026-12-12 用户第三次纠正：「IOS 15到18 就是我们现在用的这种静态磨砂，
//    但是要你那个透明度没有降下来知道吗？你是纯色，你没有降透明度。」
//    根因就是 `cardFillOpacity` 被写成了 **0.62**（62% 白盖在磨砂上）—— 观感等于实心白板。
//    现在改成 0.10 / 深色 0.32（深色走黑膜）：膜只负责偏色，透光全靠 Material。
//    ⚠️ 2026-12-12 二次修正：`legacy()` 里两层 `.background` 的顺序反了，
//    Material 采样到的是纯白膜 → 模糊形同虚设、卡片就是一块白。已改成同一个 ZStack。
//
// 所有数值集中在这里：以后用户再调质感，只改这个 enum，不动页面。
enum AEGlass {
    /// 卡片圆角（参考图 28pt 连续圆角）。`AE.cardRadius`（20）仍用于历史页面，互不影响。
    static let cardRadius: CGFloat = 28
    /// 卡片提亮层不透明度：浅色模式。
    ///
    /// 2026-11-25 定的是 0.62（当时按参考图「有点透但不是特别透」）；
    /// 2026-12-12 用户明确说「你是纯色，没有降透明度」→ 降到 **0.16**。
    /// 2026-12-12 再降：0.16 → **0.10**。修好堆叠顺序后，材质能真正采样到背景图，
    /// 薄膜只剩「把冷白调成自家暖白」的职责，0.16 在浅底上仍然发白。
    /// 这层不能承担遮罩职责（遮罩靠模糊 + 阴影）。
    static let cardFillOpacity: Double = 0.10
    /// 卡片**压暗**层不透明度：深色模式（深色下用**黑**罩，避免整片发灰）。
    ///
    /// 2026-12-12 暗色修复：以前 `GlassCard` 把浅色的 `tintOpacity` 直接当深色值传进来，
    /// 于是深色下每张卡盖的是 14%~22% **白**膜 → 实测卡面 `#4E4E4F`，`textSecondary` 只剩 3.27:1。
    /// 现在深色一律走这条：`tint = 黑` + 本值。
    /// 0.22 → **0.32**：黑膜 0.32 压 Material(#2C2C2E) 合成 `#1E1E1F`，
    /// `textPrimary` 15.6 / `textSecondary` 6.9 / `accent` 8.8，且与页面底 `#141416` 只差 1.09（有层次不糊）。
    static let cardDarkFillOpacity: Double = 0.32
    /// 卡片描边不透明度。
    ///
    /// 2026-11-25：参考图**无描边**，当时是 0。
    /// 2026-12-12 用户：「你的磨砂玻璃呢？你就新的音乐做的磨砂玻璃，其他都没做磨砂玻璃」——
    /// 没有描边 + 极薄膜 = 一块灰白实板，看不出是玻璃。现在补**极细**一道白描边（0.20），
    /// 只在边缘勾一圈亮线，不构成「白框」。要彻底不要描边就再改回 0（全局生效）。
    static let strokeOpacity: Double = 0.10
    /// 深色模式描边（仅在 strokeOpacity > 0 时有意义）
    static let strokeDarkOpacity: Double = 0.10
    /// 「厚底」阈值（2026-12-12 四修）：**只按浅色膜浓度判**，深色膜不参与。
    /// 见 `AEGlassSurface.legacy` 里的说明 —— 深色膜天生是 0.32，之前拿它当判据，
    /// 结果深色下全 App 的卡都退回了调用方的 `.regular`（厚实板），也就是用户说的「灰砖」。
    static let denseThreshold: Double = 0.30
    /// 卡片**内高光**不透明度（2026-12-12）：玻璃的「厚度」全靠它。
    ///
    /// 做法：形状内填一层 `白(highlightOpacity) → 透明` 的竖直渐变，只覆盖上半部分，
    /// 视觉上等价于「顶部有一道柔和的灯照过来」。这是磨砂玻璃和「半透明色块」的分水岭。
    /// 浅色 0.22 / 深色由 `highlightDarkOpacity` 压到 0.10（深色上白高光会发光）。
    /// 2026-12-13 用户：「那个玻璃的光效有点怪怪的，像很古老的那个版本，那种拟物风」——
    /// 那层「白 22% → 透明」的竖直渐变就是拟物玻璃的标志（模拟上沿受光、玻璃有厚度）。
    /// iOS 26 的液态玻璃不画这道高光（边缘折射由系统自己处理），所以这里**直接关掉**：
    /// 浅色 0 / 深色 0。只留 `.ultraThinMaterial` 的真模糊 + 极细描边（0.10）。
    /// 要恢复拟物感就把这两个值调回 0.22 / 0.10 —— 但先问用户。
    static let highlightOpacity: Double = 0.0
    static let highlightDarkOpacity: Double = 0.0
    /// 列表**行卡**的填充（轻量玻璃，不带 `UIVisualEffectView`，见 `glassRow()`）。
    /// 行卡数量多，逐行再挂一份系统材质会掉帧；用「半透填充 + 描边 + 内高光」模拟。
    /// 2026-12-12：0.16 → **0.22**。行卡下面是用户自己的照片，16% 白几乎等于没铺底，
    /// 会话列表的正文（`textSecondary`）在花照片上读不清；22% 仍然能看见图在动。
    static let rowFillOpacity: Double = 0.22
    static let rowDarkFillOpacity: Double = 0.34
    static let rowRadius: CGFloat = 16
    /// 阴影：几乎看不见，只做分离感
    static let shadowOpacity: Double = 0.05
    static let shadowRadius: CGFloat = 22
    static let shadowY: CGFloat = 9

    /// 气泡圆角（参考图 20pt 连续圆角）
    static let bubbleRadius: CGFloat = 20
    /// 气泡底色：浅色 / 深色。
    ///
    /// 气泡上直接坐正文，不能跟着卡片一起降到 0.16，否则花背景上读不了。
    /// 0.70 → **0.52**：肉眼能看出背后图在动，字还站得住。
    static let bubbleFillOpacity: Double = 0.52
    /// 2026-12-12 暗色修复：0.50 → **0.80**。气泡 0.50 压在亮照片上合成 `#7E7C7C`，
    /// 其上 `textPrimary` 只有 **3.67:1**（要求 4.5）；0.80 时合成 `#47484E` → 8.01:1。
    static let bubbleDarkFillOpacity: Double = 0.80

    /// 背景薄膜：首页。
    /// 2026-12-11（用户第 2 次纠正）：「透透的一张图就相当于原图」→ 默认 **0（不盖膜，原图直出）**。
    /// 可读性靠卡片 / 气泡自己的半透明底承担，不靠给背景盖膜。
    static let veilHome: Double = 0.0
    /// 背景薄膜：聊天页。同上，默认 0 = 原图。
    static let veilChat: Double = 0.0
    /// 背景薄膜：其余页面。同上，默认 0 = 原图。
    static let veilDefault: Double = 0.0
}

// MARK: - 玻璃底座（全 App 唯一实现）
//
// 2026-12-12：把「磨砂 + 提亮膜」收成一个 modifier，`GlassCard` / `UsageCardGlass` 都走它。
// 这样 iOS 26 上一换就是一整套液态玻璃，不用逐个页面改。
//
// 分流规则：
// - **iOS 26+（且编译工具链 Swift ≥ 6.2）** → `.glassEffect(.regular, in: shape)`
//   `Glass.regular` 是系统标准档；形状传进去是什么就是什么，默认 `DefaultGlassEffectShape` 是 Capsule。
//   ⚠️ 这一支被 `#if compiler(>=6.2)` 包着 —— 用 Xcode 16（Swift 6.1）编译时整段会被**剥掉**，
//   不会因为「找不到 glassEffect 符号」而编译失败；等 CI 换成 Xcode 26 自动生效，不用再改代码。
// - **其他版本** → `Material` 做模糊 + 极薄同色膜提亮（`AEGlass.cardFillOpacity`，已降到 0.10）。
//
// 2026-12-13（液态玻璃补全）：iOS 26 分支不再写死 `.regular`，改由 `liquidGlass` 逐级构造：
// `.regular` →（可选）`.tint(glassTint)` 着色 →（可选）`.interactive(true)` 按压反馈。
// 两个新参数都有默认值，**现有几十个调用点一个字都不用改**，行为与上一版完全一致。
struct AEGlassSurface<S: Shape>: ViewModifier {
    /// 玻璃形状。传 `RoundedRectangle(cornerRadius:style:)` 就是圆角卡，传 `Capsule()` 就是果冻胶囊。
    var shape: S
    /// 静态磨砂用的材质档位；iOS 26 忽略（液态玻璃只有 `.regular` / `.clear`）
    var material: Material = .ultraThinMaterial
    /// 提亮膜颜色（静态磨砂用）。默认跟明暗模式走：浅色白、深色黑。
    var tint: Color? = nil
    /// 提亮膜不透明度：浅色 / 深色。传 nil 用 `AEGlass` 的全局值。
    var fillOpacity: Double? = nil
    var darkFillOpacity: Double? = nil
    var strokeOpacity: Double = AEGlass.strokeOpacity
    var strokeDarkOpacity: Double = AEGlass.strokeDarkOpacity
    /// 描边色。默认白（玻璃边缘反光）；选中态可以传品牌色（商品卡的高亮圈）。
    ///
    /// 2026-12-12：以前这个参数在 `GlassCard` 里声明了却**从来没往下传**，
    /// 于是「选中的商品卡描边变紫」这个交互在真机上完全看不出来（一直画白边）。
    var strokeColor: Color = .white
    var shadowOpacity: Double = AEGlass.shadowOpacity
    /// 2026-12-13 **液态玻璃着色**：iOS 26 分支传给 `Glass.tint(_:)`。
    ///
    /// 为什么单独开一个参数、不复用上面的 `tint`：`tint` 是**静态磨砂**那套的「提亮膜颜色」，
    /// 传进去会按 `fillOpacity` 铺一层纯色膜；而 `Glass.tint` 是系统接口，只给玻璃**染色**
    /// （保留折射和高光）。两者语义不同，混用会让老系统上一个参数变出两种观感。
    /// `nil` = 不上色，就是系统标准 `.regular` 玻璃（绝大多数卡片都该是 nil）。
    var glassTint: Color? = nil
    /// 2026-12-13 **可交互玻璃**：iOS 26 分支传 `Glass.interactive(_:)`。
    ///
    /// 要开这个的是「本身能点、且要按压反馈」的玻璃（胶囊按钮、选中态），
    /// 系统会在按下时做缩放/高光响应；纯展示用的卡片必须留 `false`，
    /// 否则整张卡片会跟着手势抖动，看起来像是可点的。
    var interactive: Bool = false
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // 液态玻璃：系统自己处理模糊、折射、边缘高光，**不要再叠任何白膜**，
            // 叠了就成了用户说的「纯色」。阴影留着做分离。
            content
                .glassEffect(liquidGlass, in: shape)
                .clipShape(shape)
                .shadow(color: Color.black.opacity(shadowOpacity),
                        radius: AEGlass.shadowRadius, x: 0, y: AEGlass.shadowY)
        } else {
            legacy(content)
        }
        #else
        legacy(content)
        #endif
    }

    #if compiler(>=6.2)
    /// 2026-12-13：把「着色 / 可交互」两个开关合成一个 `Glass` 值。
    ///
    /// 逐级赋值而不是写成 `.regular.tint(t).interactive(i)` 的一长串：
    /// 着色参数是可选的，`nil` 时那一档根本不该参与构造；用 var 逐级覆盖，
    /// 既不会因为「给 nil 传进 tint」把系统默认玻璃染成透明色，也不依赖可选链的求值顺序。
    @available(iOS 26.0, *)
    private var liquidGlass: Glass {
        var g: Glass = .regular
        if let glassTint = glassTint { g = g.tint(glassTint) }
        if interactive { g = g.interactive(true) }
        return g
    }
    #endif

    /// iOS 15–18：模糊靠 Material，颜色只靠一层很薄的膜。
    ///
    /// ⚠️ 2026-12-12 修「浅色卡片是一块纯白」：
    /// 原来是 `.background(材质)` 再 `.background(膜)` —— SwiftUI 的 `.background` **越靠后越在下面**，
    /// 实际堆叠成了「膜 → 材质 → 内容」，Material 采样到的是那层纯白膜而不是页面背景，
    /// 于是模糊完全失效、卡片变成一块白板（用户原话：「你是一个纯白的一个卡片」）。
    /// 现在两层放进**同一个** `background { ZStack }`：材质在最底（采样真正的页面背景），膜在它之上、内容之下。
    ///
    /// ⚠️ 2026-12-12 第二次修「只有音乐页是磨砂玻璃，其他页都是灰白实块」：
    /// 根因是**材质档位**。全工程几十个调用点传的是 `.regular`（甚至 `.thin`），
    /// `.regularMaterial` 在浅色下本来就是「模糊 + 约七成白」——不管薄膜降到多薄，
    /// 卡面都是一块灰白实心板，背景图一丝都透不出来。用户看到的设置页 / 会话列表 /
    /// 商品卡全是这个样子。
    ///
    /// 现在的规则（**只在这一个地方判**，页面代码一个字不用改）：
    /// - 调用方传的 `fillOpacity`（= `tintOpacity`）**≥ 0.30** 才算「需要厚底」的面板
    ///   （目前只有支付弹层 PayQRView 传 0.42 —— 它上面是白字二维码，必须压得住），
    ///   这种才保留调用方给的 `material`；
    /// - 其余一律用 `.ultraThinMaterial`，也就是音乐页那套真正的磨砂：
    ///   模糊来自系统材质、颜色只靠 0.10 的膜，照片从卡片底下透出来。
    /// 描边（`strokeOpacity` 0.20）+ 内高光（`highlightOpacity` 0.22）负责「玻璃厚度」，
    /// 不再靠加厚白膜。
    private func legacy(_ content: Content) -> some View {
        let light = fillOpacity ?? AEGlass.cardFillOpacity
        let dark = darkFillOpacity ?? AEGlass.cardDarkFillOpacity
        let fill = tint ?? (scheme == .dark ? Color.black : Color.white)
        let amount = scheme == .dark ? dark : light
        let stroke = scheme == .dark ? strokeDarkOpacity : strokeOpacity
        // 厚底面板（白字压在玻璃上，例如支付二维码）保留调用方材质；其余统一走超薄磨砂。
        //
        // ⚠️ 2026-12-12 四修：判据**只能看浅色膜**。以前判的是 `amount` = 当前模式的膜，
        // 而深色膜 `cardDarkFillOpacity` 天生就是 0.32 ≥ 0.30 —— 于是**深色模式下每一张卡**
        // 都退回调用方传的 `.regular` / `.thin`，卡面立刻变成一块厚实板（用户第三次投诉的
        // 「其它都没做磨砂玻璃」在暗色下最明显）。现在深色也统一走 `.ultraThinMaterial`，
        // 只有真正要压住内容的厚底面板（`fillOpacity ≥ 0.30`，如 PayQRView 的 0.42）才例外。
        let mat: Material = light >= AEGlass.denseThreshold ? material : .ultraThinMaterial
        return content
            .background {
                ZStack {
                    shape.fill(mat)                      // 最底：材质，采样页面背景
                    shape.fill(fill.opacity(amount))     // 其上：薄膜，只压亮度
                }
            }
            .overlay {
                if stroke > 0 {
                    shape.stroke(strokeColor.opacity(stroke), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .overlay { innerHighlight.allowsHitTesting(false) }
            .clipShape(shape)
            .shadow(color: Color.black.opacity(shadowOpacity),
                    radius: AEGlass.shadowRadius, x: 0, y: AEGlass.shadowY)
    }

    /// 内高光：形状内一层「白 → 透明」的竖直渐变，只覆盖上半，模拟玻璃上沿受光。
    /// 没有它，半透明卡片看起来就是一片平涂色块（用户说的「纯色」）。
    private var innerHighlight: some View {
        let strong = scheme == .dark ? AEGlass.highlightDarkOpacity : AEGlass.highlightOpacity
        return shape.fill(
            LinearGradient(
                colors: [Color.white.opacity(strong), Color.white.opacity(0)],
                startPoint: .top, endPoint: .center
            )
        )
    }
}

// MARK: - 轻量行卡（列表用，不带 UIVisualEffectView）
//
// 2026-12-12：用户要求「聊天列表的行卡也要玻璃」，但列表一屏二三十行，
// 逐行挂 `Material` 就是二三十个 `UIVisualEffectView` —— 滚动会肉。
// 所以行卡用**轻量版**：半透填充（`rowFillOpacity`）+ 细描边 + 内高光，
// 模糊交给「页面背后那唯一一张背景图 + 全局背景」本身，视觉上仍然是玻璃，
// 但每行只是一次纯色/渐变绘制，没有离屏模糊。
//
// 用法：`.glassRow()`（行卡、菜单项底、小按钮底）——别在列表里用 `.glassCard()`。
struct AEGlassRow<S: Shape>: ViewModifier {
    var shape: S
    /// 覆盖填充：默认按明暗取 `AEGlass.rowFillOpacity` / `rowDarkFillOpacity`
    var fillOpacity: Double? = nil

    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let amount = fillOpacity ?? (scheme == .dark ? AEGlass.rowDarkFillOpacity : AEGlass.rowFillOpacity)
        let fill = scheme == .dark ? Color.black : Color.white
        // 行卡是「无材质的轻量玻璃」（只有半透填充），完全不画高光会变成一块平涂色；
        // 所以这里单独留 6%（不跟全局 `highlightOpacity` 走，那个已经按液态玻璃关到 0）。
        let highlight = scheme == .dark ? 0.05 : 0.06
        return content
            .background(shape.fill(fill.opacity(amount)))
            .overlay {
                shape.stroke(Color.white.opacity(scheme == .dark
                                                 ? AEGlass.strokeDarkOpacity
                                                 : AEGlass.strokeOpacity),
                             lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .overlay {
                shape.fill(
                    LinearGradient(colors: [Color.white.opacity(highlight), Color.white.opacity(0)],
                                   startPoint: .top, endPoint: .center)
                )
                .allowsHitTesting(false)
            }
            .clipShape(shape)
    }
}

extension View {
    /// 轻量玻璃行卡（列表专用，无系统材质）。圆角默认 `AEGlass.rowRadius`(16)。
    func glassRow(cornerRadius: CGFloat = AEGlass.rowRadius, fillOpacity: Double? = nil) -> some View {
        modifier(AEGlassRow(
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            fillOpacity: fillOpacity))
    }

    /// 轻量玻璃行卡（任意形状，胶囊 / 圆形用这个）。
    func glassRow<S: Shape>(in shape: S, fillOpacity: Double? = nil) -> some View {
        modifier(AEGlassRow(shape: shape, fillOpacity: fillOpacity))
    }
}

extension View {
    /// 玻璃底座。`corner` 传 `nil` 且想要胶囊就自己传 `Capsule()`（用 `glassSurface(in:)`）。
    ///
    /// 2026-12-13：新增 `glassTint` / `interactive`（都带默认值，老调用点不受影响）——
    /// 只有 iOS 26 的液态玻璃会用到它们，老系统继续走静态磨砂。
    func glassSurface(
        cornerRadius: CGFloat = AEGlass.cardRadius,
        material: Material = .ultraThinMaterial,
        tint: Color? = nil,
        fillOpacity: Double? = nil,
        darkFillOpacity: Double? = nil,
        strokeOpacity: Double = AEGlass.strokeOpacity,
        strokeColor: Color = .white,
        glassTint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(AEGlassSurface(
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            material: material,
            tint: tint,
            fillOpacity: fillOpacity,
            darkFillOpacity: darkFillOpacity,
            strokeOpacity: strokeOpacity,
            strokeColor: strokeColor,
            glassTint: glassTint,
            interactive: interactive))
    }

    /// 任意形状的玻璃底座（胶囊、圆形都用它）。
    func glassSurface<S: Shape>(
        in shape: S,
        material: Material = .ultraThinMaterial,
        tint: Color? = nil,
        fillOpacity: Double? = nil,
        darkFillOpacity: Double? = nil,
        strokeOpacity: Double = AEGlass.strokeOpacity,
        strokeColor: Color = .white,
        glassTint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(AEGlassSurface(
            shape: shape,
            material: material,
            tint: tint,
            fillOpacity: fillOpacity,
            darkFillOpacity: darkFillOpacity,
            strokeOpacity: strokeOpacity,
            strokeColor: strokeColor,
            glassTint: glassTint,
            interactive: interactive))
    }
}

// MARK: - 液态玻璃「合并容器」（2026-12-13）
//
// iOS 26 的液态玻璃有个老材质没有的特性：**相邻的玻璃会互相吸附、融合**（像水珠并在一起）。
// 但这个效果不是自动的 —— 必须把彼此靠近的那几块玻璃放进 `GlassEffectContainer`，
// 系统才知道「它们是一个组」，才会在拖拽/滚动时算融合形状。
// 不包的话，每块玻璃各自采样背景，边贴边的时候会看到一条硬缝。
//
// 用法（**只包真正相邻的那几块**，不要整页包一层，包太大反而丢性能）：
// ```swift
// AEGlassMerge(spacing: 8) {
//     chip("全部"); chip("会员"); chip("按次")
// }
// ```
// - 老系统 / 老工具链：直接 `content()`，布局一模一样，只是没有融合（本来就是静态磨砂）。
// - `spacing` 是系统算融合的距离阈值（点），不是布局间距 —— 布局间距仍由你自己的 HStack 决定。
struct AEGlassMerge<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
        #else
        // 老工具链（Swift < 6.2）：`GlassEffectContainer` 这个符号根本不存在，
        // 整段被剥掉后必须还能编过 —— 所以这里一定要有 else 分支兜底。
        content()
        #endif
    }
}

// MARK: - 圆形玻璃图标按钮（2026-12-13）
//
// 背景：顶栏那些返回 / 更多 / 关闭按钮以前是各页面手搓的
// `Circle().fill(.ultraThinMaterial)` + 一道细描边 —— 几十处复制，质感还对不齐。
// 这里收敛成**唯一入口**：
// - iOS 26：真液态玻璃 + `.interactive(true)`（按下有系统级的缩放/高光响应）；
// - 老系统：`AEGlassSurface.legacy` 那套「超薄磨砂 + 薄膜 + 细描边 + 内高光」，与原手搓版本同源。
//
// `active == true`（选中/开启态）时给玻璃**染色**（品牌墨靛蓝）并把图标转白，
// 这样「亮着的按钮」和「普通按钮」一眼能分开，不用额外画描边。
struct AEGlassCircleButton: View {
    let systemName: String
    /// 直径（点）。图标字号按 0.42 倍自动推，改尺寸不用再调字号。
    var size: CGFloat = 40
    /// 选中 / 开启态：玻璃染色 + 图标转白。
    var active: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.ae(size: size * 0.42, weight: .semibold))
                .foregroundStyle(active
                                 ? Color.white
                                 : Color.adaptive(dark: AE.textPrimary.opacity(0.92),
                                                  light: AE.textPrimary.opacity(0.86)))
                .frame(width: size, height: size)
                // 染色只走 iOS 26 的 `glassTint`；老系统靠 accent 厚膜（0.88）做出同样的「亮着」观感。
                .glassSurface(
                    in: Circle(),
                    tint: active ? AE.accent : nil,
                    fillOpacity: active ? 0.88 : nil,
                    darkFillOpacity: active ? 0.88 : nil,
                    glassTint: active ? AE.accent : nil,
                    interactive: true)
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
    }
}

// MARK: - 磨砂玻璃通用组件
//
// 2026-11-24：用户希望更新弹窗（及未来的支付半弹窗）统一做成「磨砂玻璃」质感。
// 这里把玻璃材质收敛成可复用组件：层次靠材质与透明度区分，不靠边框。
// 半屏 sheet 统一用 `.glassSheetBackground()`（原生磨砂背板，不再透明）；
// 需要更厚遮罩时在 sheet 内容里垫一层 `GlassBackdrop()`。

/// 磨砂玻璃卡片：半透明材质 + 轻填充 + 圆角，内容由调用方提供。
///
/// 用法：
/// ```swift
/// GlassCard(cornerRadius: 16) {
///     Text("更新说明").foregroundStyle(AE.accent)
/// }
/// // 或视图扩展：
/// Text("说明").glassCard()
/// ```
/// `Material`（`.ultraThin` / `.thin` / `.regular`）为 iOS 15+ API，本工程最低 iOS 16 可用；
/// 材质本身随深浅模式自适应。
///
/// ⚠️ 2026-12-12 暗色修复（P0）：
/// - `tint` 默认从 `.white` 改成 `nil` → 由 `AEGlassSurface` 按模式取色（**浅色白 / 深色黑**）。
///   深色下再盖白膜，卡面会从 `#2C2C2E` 被打成 `#4E4E4F`，`textSecondary` 掉到 3.27:1（要求 4.5）。
/// - 深色填充量不再复用 `tintOpacity`（那是浅色值），统一用 `AEGlass.cardDarkFillOpacity`。
/// - 浅色这边**只动了两处数值/顺序**：`cardFillOpacity` 0.16 → 0.10、默认材质 `.thin` → `.ultraThinMaterial`，
///   以及 `legacy()` 的堆叠顺序修正（膜原来压在材质下面，把模糊挡死了）。页面调用点一个字没改。
struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 16
    /// 2026-12-12：`.thin` → **`.ultraThinMaterial`**。`.thin` 本身偏白偏厚，
    /// 盖上去就是「一块白卡片」；`.ultraThin` 才是能看见底下图的磨砂。
    /// 怕读不清的调用点自己传 `.regular`（不受影响）。
    var material: Material = .ultraThinMaterial
    /// 覆盖在材质上的膜色：`nil` = 跟模式走（浅色白 / 深色黑，推荐）；
    /// 传了固定色就两个模式都用它（历史调用点兼容）。
    var tint: Color? = nil
    /// **浅色**膜的不透明度。深色不看它，看 `AEGlass.cardDarkFillOpacity`。
    var tintOpacity: CGFloat = 0.16
    var strokeColor: Color = .white
    /// 参考图卡片无描边 → 默认 0（`AEGlass.strokeOpacity`）。传 >0 才画。
    var strokeOpacity: CGFloat = CGFloat(AEGlass.strokeOpacity)
    @ViewBuilder var content: () -> Content

    var body: some View {
        // 2026-12-12：内部改成走 `AEGlassSurface` —— iOS 26 自动换成液态玻璃，
        // 其它版本仍是「Material 模糊 + 极薄提亮膜」。页面调用方式一个字没变。
        content()
            .glassSurface(
                cornerRadius: cornerRadius,
                material: material,
                tint: tint,
                fillOpacity: Double(tintOpacity),
                // 深色留 nil → 落到 `AEGlass.cardDarkFillOpacity`（黑膜 0.32）。
                darkFillOpacity: nil,
                strokeOpacity: Double(strokeOpacity),
                // 2026-12-12：`strokeColor` 之前被吞了（选中的商品卡一直画白边，看不出选中）。
                strokeColor: strokeColor)
    }
}

/// 视图扩展：给任意视图套一层磨砂玻璃卡片，方便行内组合。
extension View {
    func glassCard(
        cornerRadius: CGFloat = 16,
        /// 默认 `.ultraThinMaterial`，与 `GlassCard` 保持一致（原来是 `.thin`，偏白偏厚）。
        material: Material = .ultraThinMaterial,
        /// `nil` = 浅色白 / 深色黑（见 `GlassCard` 的暗色修复说明）。
        tint: Color? = nil,
        tintOpacity: CGFloat = 0.16,
        strokeColor: Color = .white,
        strokeOpacity: CGFloat = CGFloat(AEGlass.strokeOpacity)
    ) -> some View {
        GlassCard(
            cornerRadius: cornerRadius,
            material: material,
            tint: tint,
            tintOpacity: tintOpacity,
            strokeColor: strokeColor,
            strokeOpacity: strokeOpacity,
            content: { self }
        )
    }
}

/// 磨砂玻璃全屏背板：放在 ZStack 最底层，让其后（sheet 背后）的界面透出模糊感。
///
/// 2026-12-12 用户：「你是纯色，你没有降透明度」—— 原来压的是 `0.55` 白 + `.regular`，
/// 观感接近一块实心板。现在：`.thin` + 白 `0.34` / 黑 `0.44`，背后的图能看出轮廓，
/// 正文靠自身颜色对比读，不再靠挡住背景。
struct GlassBackdrop: View {
    var material: Material = .thin

    var body: some View {
        ZStack {
            // 明色偏白、暗色偏暗；与系统材质叠加后仍是磨砂，不是纯色挡板
            Color.adaptive(
                dark: Color.hex(0x141416).opacity(0.44),
                light: Color.white.opacity(0.34)
            )
            Rectangle().fill(material)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

// MARK: - 用量卡专用玻璃

/// 用量额度卡的玻璃材质。
///
/// 2026-11-25 定妆时是「`ultraThinMaterial` + 白 0.62」—— 用户 2026-12-12 指出
/// 「你是纯色，你没有降透明度」，所以填充降到 `AEGlass.cardFillOpacity`（0.16）。
/// 现在这个 modifier 只是 `AEGlassSurface` 的别名，**不要再往这里加第二层膜**。
struct UsageCardGlass: ViewModifier {
    var cornerRadius: CGFloat = AEGlass.cardRadius

    func body(content: Content) -> some View {
        content.glassSurface(cornerRadius: cornerRadius, material: .ultraThinMaterial)
    }
}

extension View {
    /// 用量额度卡质感：`usageCard` 用的就是这个，别在页面里再手写一遍材质。
    func usageCardGlass(cornerRadius: CGFloat = AEGlass.cardRadius) -> some View {
        modifier(UsageCardGlass(cornerRadius: cornerRadius))
    }
}

// MARK: - 版本兼容

extension View {
    /// 半屏弹窗背板（2026-11-24 修「背后透明」）：iOS 16.4+ 用系统原生材质做背景，
    /// 明色偏白、暗色偏暗且随深浅模式自动切换；不再 `.clear` 成透明。
    /// `.presentationBackground` 是 iOS 16.4+ API，16.0–16.3 保持系统默认磨砂底。
    @ViewBuilder
    func glassSheetBackground() -> some View {
        if #available(iOS 16.4, *) {
            self.presentationBackground(.regularMaterial)
        } else {
            self
        }
    }

    /// 同上的「清底」版本：sheet 背景设成透明，让自绘的 `GlassBackdrop()` 透出后面的真实页面
    /// （聊天加号半屏面板用）。同样 `.presentationBackground` 是 iOS 16.4+，
    /// **禁止裸调用** —— 部署目标是 16.0，裸调用会 `error: only available in iOS 16.4 or newer`
    /// （run 173 就是这么挂的：ChatView.swift:559）。
    @ViewBuilder
    func sheetClearBackground() -> some View {
        if #available(iOS 16.4, *) {
            self.presentationBackground(Color.clear)
        } else {
            self
        }
    }
}

// MARK: - 墨点图标

/// 墨点小图标（2026-12-11 用户要求：「小鱼干改成墨点，自己画一个很可爱的小标识」）。
///
/// 图由设计侧产出，放 `Resources/inkdot.png`（本视图只负责按尺寸渲染）：
/// - 统一「余额 / 墨点数字」旁的标识都用它，别再各页用 emoji 或 `fish`/`drop` 这类 SF Symbol；
/// - 图没打包进工程时 `Image` 会渲染成空白，不会崩 —— 但**上线前必须确认资源在 bundle 里**。
struct InkIcon: View {
    var size: CGFloat = 18
    var body: some View {
        Image("inkdot").resizable().scaledToFit().frame(width: size, height: size)
            .accessibilityLabel("墨点")
    }
}

// MARK: - 强制手机画布（2026-12-13）

/// 把内容强制锁进「手机形状」，任何比 iPhone 更宽的容器都不许把内容拉宽。
///
/// 用户原话（这一轮的判据）：「我们这个不适配平板，只适配手机，你看一下是不是比例的问题，
/// 能不能强制性把它这个比例，就是放到一个顶，就是把适配到这个苹果手机。」
///
/// 病根是两层，两层都要治：
/// 1. `AevisApp.xcodeproj/project.pbxproj` 里 `TARGETED_DEVICE_FAMILY = "1,2"` ——
///    App 自己声明支持 iPad，于是 iPad 上按 iPad 原生尺寸跑（还能分屏 / 横屏），
///    `maxWidth: .infinity` 把每一层都拉满，音乐页就成了又宽又扁的样子 ——
///    用户反复说的「还是横的」「像平板」就是它。已改回 `1`（只 iPhone）。
/// 2. 代码层再兜一道：容器宽超过手机上限时，把内容装进 440×950 的画布居中，四周留黑。
///    这样即使将来又把设备族改回去、或者 iPad 上跑分屏，版式也只会是手机比例。
///
/// **iPhone 全系（最宽 16 Pro Max 440pt）都走原样分支，版式一个像素都不变。**
private struct PhoneCanvasModifier: ViewModifier {
    /// 手机画布的基准尺寸：iPhone 15/16 Pro 的屏幕点尺寸（含安全区）。
    /// iPad 上按这个尺寸排版，再**整体等比缩放**放进去 —— 比例永远是手机的，不裁切。
    let designWidth: CGFloat
    let designHeight: CGFloat

    private var isPhone: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }

    func body(content: Content) -> some View {
        GeometryReader { geo in
            // iPad 自适应：宽度一律取容器（GeometryReader），不再按整块屏幕算。
            let screen = geo.size

            if isPhone {
                // iPhone：宽度硬封顶到屏幕物理宽。
                // 容器可能被某个子视图撑到 700+（截图里顶栏右侧 4 个圆按钮、
                // 控制行「下一首 / 队列」全被挤出屏幕），这里用 frame 重新向
                // 子视图提议屏幕宽度，里面的 `.infinity` / Spacer 会跟着重算。
                // 高度用安全区高，不硬拉满，免得被状态栏 / 小白条压住。
                content
                    .frame(width: min(geo.size.width, screen.width),
                           height: geo.size.height)
            } else {
                // iPad / 宽容器：先按手机尺寸排版，再整体等比缩放到放得下。
                // 用 min 而不是 max —— 宁可四周留一点边，也**不许裁切内容**，
                // 更不会出现「右边一半被切掉」。
                let scale = min(geo.size.width / designWidth,
                                geo.size.height / designHeight)
                content
                    .frame(width: designWidth, height: designHeight)
                    .scaleEffect(scale, anchor: .center)
                    .frame(width: designWidth * scale, height: designHeight * scale)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
            }
        }
    }
}

extension View {
    /// 把内容锁进手机比例：
    /// - iPhone：宽度硬封顶到屏幕物理宽，高度取安全区；
    /// - iPad：按 393×852 排版后等比缩放，比例永远是手机，不裁切。
    func phoneCanvas(design: CGSize = CGSize(width: 393, height: 852)) -> some View {
        modifier(PhoneCanvasModifier(designWidth: design.width, designHeight: design.height))
    }
}

// MARK: - 二级页磨砂返回胶囊（2026-12-14 用户指定）
//
// 用户给了一张竞品二级页截图，左上角是一颗**磨砂玻璃胶囊**：能透出后面的背景、全圆角、
// 里面是「‹ 页面标题」。原话：「二级菜单模拟人家这个返回在左上角是拿磨砂玻璃那个做的」。
//
// 之前全工程每个二级页各写一套 `chevron.left + Text`（PromotionView / ActivityRulesView /
// InviteView …），图标粗细、内边距、有没有底全不一样 —— 所以收敛成这**唯一一个**组件，
// 以后调样式只改这里。
//
// 规格（2026-12-14 定，别自己发挥）：
// - 高 38，左右内边距 14，箭头与文字间距 5；
// - 箭头 13pt semibold，文字 15pt medium + 单行截断（最长 屏宽 × 0.6）；
// - 底：`Capsule` + `.ultraThinMaterial`，其上再压一层白膜（浅 0.45 / 深 0.10）——
//   ⚠️ 顺序与 `AEGlassSurface.legacy` 一致：材质在最底（采样真实背景），膜在它之上。
//   反了就不是玻璃（Material 采样到纯白膜，模糊形同虚设 —— 2026-12-12 踩过这个坑）；
// - 描边白 1pt（浅 0.55 / 深 0.18），阴影 black 6% / radius 8 / y 2；
// - 前景色走 `AE.textPrimary`（不硬编码 hex），暗色下自动提亮；
// - 按压：复用工程现成的 `AEPressScaleStyle`（0.96 缩放 + 0.9 透明度 + 120ms），不另造数字。
//
// 用法（页面自己负责放进安全区，别让内容顶到状态栏）：
// ```swift
// HStack {
//     AEBackPill(title: "工具") { dismiss() }
//     Spacer(minLength: 0)
// }
// .padding(.horizontal, 16)
// ```
struct AEBackPill: View {
    /// 箭头右边显示的文字，一般是当前页标题。
    let title: String
    var action: () -> Void

    @Environment(\.colorScheme) private var scheme

    private var isDark: Bool { scheme == .dark }

    /// 文字最长宽度：iPhone 维持原「屏宽 × 0.6」（全系 ≤ 264pt，不受 280 上限影响）；
    /// iPad 上封顶 280pt，避免返回胶囊跟着宽容器拉到半屏长。
    private var maxTextWidth: CGFloat { min(UIScreen.main.bounds.width * 0.6, 280) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                // 2026-12-14：箭头改自绘（`AEIcon.chevronLeft`）。SF Symbol 的字形随 iOS 版本变，
                // `chevronDown` 同源的一笔才和全站图标同一套笔画。
                //
                // 为什么 `size` 是 19 而不是 13：`AEIcon` 的 `size` 是**画布边长**，chevron 在
                // 24 画布里只占 5.5 宽 × 10 高 —— size 13 时真实笔画只有 3.0×5.4pt（比原来那颗
                // SF 13pt semibold 小了近一半）。按 10/24 反推：19 × 10/24 = 7.9pt 高、4.4pt 宽、
                // 线宽 2.5×19/24 ≈ 2.0pt，正好对上原来的视觉重量。
                //
                // 为什么再锁一层 `frame(width: 13)`：`AEIcon` 的**布局宽**等于 size，不锁回 13
                // 会把右边文字整体顶开 6pt（箭头 19 + 间距 5 = 24 起排 vs 原来 18）。
                // 锁 13×13 之后：文字起排位置不变，19pt 的字形在框内居中溢出（View 不裁切）。
                // 2026-12-14：用户反馈「左上角箭头太粗了」—— 线宽从默认 2.5 单位（19pt 画布上 ≈1.98pt）
                // 收到 1.6pt。只动笔画重量，size 19 / 13×13 占位 / 与文字的间距全不变。
                AEIcon(name: .chevronLeft, size: 19, lineWidth: 1.6)
                    .frame(width: 13, height: 13)
                Text(title)
                    .font(.ae(size: 15, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // `maxWidth` 只封顶、不撑满：短标题（「工具」）保持紧凑宽度，
                    // 长标题才吃到 60% 屏宽并在尾部截断。
                    .frame(maxWidth: maxTextWidth, alignment: .leading)
            }
            // 让 HStack 按内容取宽，`frame(maxWidth:)` 才会「短则跟随、长则封顶」。
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(AE.textPrimary)
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background {
                ZStack {
                    Capsule().fill(.ultraThinMaterial)          // 最底：真模糊
                    Capsule().fill(Color.white.opacity(isDark ? 0.10 : 0.45))  // 其上：薄膜只压亮度
                }
            }
            .overlay {
                Capsule().stroke(Color.white.opacity(isDark ? 0.18 : 0.55), lineWidth: 1)
            }
            .clipShape(Capsule())
            .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 2)
        }
        // 按压反馈走工程现成的 `AEPressScaleStyle`（0.96 缩放 + 0.9 透明度 + 120ms，
        // MusicPlayerView 里全 App 可点图标都用它）—— 不在这里另写一套时长。
        .buttonStyle(AEPressScaleStyle())
        .contentShape(Capsule())
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - 两行版磨砂返回胶囊（2026-12-14 聊天页顶栏）
//
// 用户给了一张聊天页参考图：左上角是一颗**两行**的磨砂玻璃胶囊 ——
// 第一行「‹ 角色名」，第二行是角色状态/签名，小一号、次级灰，**缩进对齐到名字的左边缘**。
// 原话：「左边是一颗磨砂玻璃胶囊，里面两行」。
//
// 为什么新建而不是改 `AEBackPill`：工具页 / 角色设置 / 聊天配置三页刚按单行版上线，
// 那些页面的签名一个参数都不能动。这里只**追加**，玻璃数值全部沿用 `AEBackPill`：
// - 底：`Capsule` + `.ultraThinMaterial`，其上再压白膜（浅 0.45 / 深 0.10）——
//   ⚠️ 顺序不能反：材质必须在最底采样真实背景，膜只负责压亮度（2026-12-12 踩过）；
// - 描边白 1pt（浅 0.55 / 深 0.18），阴影 black 6% / radius 8 / y 2；
// - 前景 `AE.textPrimary` / 副标题 `AE.textSecondary`，按压 `AEPressScaleStyle`。
//
// 与单行版的差异只有三处（参考图口径）：
// - 高度 38 → **46**（2026-12-14 收小：56 在顶栏里偏高、显得笨；两行行距同时压到 0）；
// - 主标题 15 medium → **15.5 semibold**；副标题 **11**、单行截断；
// - 副标题左缩进 = 箭头占位宽 + 箭头文字间距，正好对齐主标题的文字左边缘。
//
// `subtitle` 为空只出单行（不占那一行、不留空白），调用方不需要自己判断。
struct AEBackPillTwoLine: View {
    /// 第一行主标题（聊天页是角色名）。
    let title: String
    /// 第二行副标题（角色状态 / 一句话签名）。`trim` 后为空 = 整行不渲染。
    var subtitle: String = ""
    /// 无障碍朗读文本。视觉文字仍是 `title`。
    var accessibilityText: String = "返回"
    var action: () -> Void

    @Environment(\.colorScheme) private var scheme

    private var isDark: Bool { scheme == .dark }

    /// 文字最长宽度：屏宽 55%。
    /// 2026-12-14：顶栏右侧从**两颗**按钮减到一颗（狗头已删），横向多出 48pt，
    /// 0.46 → 0.55 —— 名字能多显示两三个字，320pt 的 SE 上也仍然塞得下
    /// （胶囊约 0.55×320 + 箭头/边距 ≈ 204，按钮区 40 + 左右 28 < 320）。
    /// iPhone 维持原「屏宽 × 0.55」（全系 ≤ 242pt，不受 260 上限影响）；iPad 封顶 260pt。
    private var maxTextWidth: CGFloat { min(UIScreen.main.bounds.width * 0.55, 260) }

    /// 箭头占位宽度 / 箭头与文字间距 —— 副标题的缩进直接由这两个数算，
    /// 不靠字面量猜，改了这里两行永远对齐。
    /// 2026-12-14：字形 19 → 17、占位 11 → 10、间距 5 → 4（胶囊随之从 56 收到 46）。
    private static let arrowBox: CGFloat = 10
    private static let arrowGap: CGFloat = 4

    /// `trim` 后为空就不出这一行（不编默认文案，宁可只剩名字）。
    private var shownSubtitle: String {
        subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Self.arrowGap) {
                    // 同 `AEBackPill`：自绘 chevronLeft，size 17（画布边长；字形实际 3.9×7.1pt）。
                    // 10pt 占位框**必须保留**：副标题的缩进靠 `arrowBox + arrowGap` 算，
                    // 字形在框内居中溢出（不裁切），文字起排位置不会被顶开。
                    // 2026-12-14：与 `AEBackPill` 同步把线宽收到 1.6pt（用户：太粗）。
                    // 高度锁 15 = 主标题那一行的高度 → 箭头在 46 高的胶囊里随 HStack 垂直居中，
                    // 不用 offset 硬怼（offset 换个字号/机型就歪）。
                    AEIcon(name: .chevronLeft, size: 17, lineWidth: 1.6)
                        .frame(width: Self.arrowBox, height: 15, alignment: .center)
                    Text(title)
                        .font(.ae(size: 15.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        // 只封顶、不撑满：短名字保持紧凑，长名字吃到 55% 屏宽再截断。
                        .frame(maxWidth: maxTextWidth, alignment: .leading)
                }
                if !shownSubtitle.isEmpty {
                    Text(shownSubtitle)
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: maxTextWidth, alignment: .leading)
                        // 缩进到主标题的文字左缘（箭头占位 + 间距），不是缩进到箭头左缘。
                        .padding(.leading, Self.arrowBox + Self.arrowGap)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(AE.textPrimary)
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background {
                ZStack {
                    Capsule().fill(.ultraThinMaterial)                      // 最底：真模糊
                    Capsule().fill(Color.white.opacity(isDark ? 0.10 : 0.45))  // 其上：薄膜只压亮度
                }
            }
            .overlay {
                Capsule().stroke(Color.white.opacity(isDark ? 0.18 : 0.55), lineWidth: 1)
            }
            .clipShape(Capsule())
            .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 2)
        }
        .buttonStyle(AEPressScaleStyle())
        .contentShape(Capsule())
        .accessibilityLabel(accessibilityText)
        .accessibilityValue(shownSubtitle.isEmpty ? title : "\(title)，\(shownSubtitle)")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - 二级页统一顶栏（2026-12-30，用户口径：返回胶囊固定在左上角挖孔区，样式与聊天页两行胶囊一致）
//
// 用法：
// ```swift
// ScrollView { ... }
//     .appBackground()
//     .aetopBackPill(title: "健康数据", subtitle: "本机 · 健康摘要")
// ```
//
// 关键点（抄 ChatView 的 `topBar` 做法）：
// - 用 `.safeAreaInset(edge: .top)` 把胶囊**固定在安全区里**，不是 ScrollView 内容的一部分 ——
//   列表怎么滚，胶囊都停在左上角机身挖孔下方；
// - 整条系统导航栏藏掉（否则会留一条 44pt 空白并盖住胶囊），保留 interactivePopGesture；
// - 间距与聊天页 `topBar` 完全一致：横向 14 / 上 3 / 下 5。
struct AETopPillChrome: ViewModifier {
    let title: String
    var subtitle: String = ""
    var accessibilityText: String = "返回"

    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 8) {
                    AEBackPillTwoLine(title: title, subtitle: subtitle,
                                      accessibilityText: accessibilityText) { dismiss() }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.top, 3)
                .padding(.bottom, 5)
            }
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
    }
}

extension View {
    /// 二级页统一顶栏：左上角固定两行磨砂返回胶囊（主标题 = 页面名，副标题 = 真实状态，可为空）。
    func aetopBackPill(title: String, subtitle: String = "",
                       accessibilityText: String = "返回") -> some View {
        modifier(AETopPillChrome(title: title, subtitle: subtitle,
                                 accessibilityText: accessibilityText))
    }
}
