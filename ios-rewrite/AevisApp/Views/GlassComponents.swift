import SwiftUI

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
    /// 卡片描边不透明度。参考图**无描边**，故为 0；
    /// 若用户回退到「要 1px 高光」，把这里改成 0.45 即可（全局生效）。
    static let strokeOpacity: Double = 0
    /// 深色模式描边（仅在 strokeOpacity > 0 时有意义）
    static let strokeDarkOpacity: Double = 0.18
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
    var shadowOpacity: Double = AEGlass.shadowOpacity
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // 液态玻璃：系统自己处理模糊、折射、边缘高光，**不要再叠任何白膜**，
            // 叠了就成了用户说的「纯色」。阴影留着做分离。
            content
                .glassEffect(.regular, in: shape)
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

    /// iOS 15–18：模糊靠 Material，颜色只靠一层很薄的膜。
    ///
    /// ⚠️ 2026-12-12 修「浅色卡片是一块纯白」：
    /// 原来是 `.background(材质)` 再 `.background(膜)` —— SwiftUI 的 `.background` **越靠后越在下面**，
    /// 实际堆叠成了「膜 → 材质 → 内容」，Material 采样到的是那层纯白膜而不是页面背景，
    /// 于是模糊完全失效、卡片变成一块白板（用户原话：「你是一个纯白的一个卡片」）。
    /// 现在两层放进**同一个** `background { ZStack }`：材质在最底（采样真正的页面背景），膜在它之上、内容之下。
    private func legacy(_ content: Content) -> some View {
        let light = fillOpacity ?? AEGlass.cardFillOpacity
        let dark = darkFillOpacity ?? AEGlass.cardDarkFillOpacity
        let fill = tint ?? (scheme == .dark ? Color.black : Color.white)
        let amount = scheme == .dark ? dark : light
        let stroke = scheme == .dark ? strokeDarkOpacity : strokeOpacity
        return content
            .background {
                ZStack {
                    shape.fill(material)                 // 最底：材质，采样页面背景
                    shape.fill(fill.opacity(amount))     // 其上：薄膜，只压亮度
                }
            }
            .overlay {
                if stroke > 0 {
                    shape.stroke(Color.white.opacity(stroke), lineWidth: 1)
                }
            }
            .clipShape(shape)
            .shadow(color: Color.black.opacity(shadowOpacity),
                    radius: AEGlass.shadowRadius, x: 0, y: AEGlass.shadowY)
    }
}

extension View {
    /// 玻璃底座。`corner` 传 `nil` 且想要胶囊就自己传 `Capsule()`（用 `glassSurface(in:)`）。
    func glassSurface(
        cornerRadius: CGFloat = AEGlass.cardRadius,
        material: Material = .ultraThinMaterial,
        tint: Color? = nil,
        fillOpacity: Double? = nil,
        darkFillOpacity: Double? = nil,
        strokeOpacity: Double = AEGlass.strokeOpacity
    ) -> some View {
        modifier(AEGlassSurface(
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            material: material,
            tint: tint,
            fillOpacity: fillOpacity,
            darkFillOpacity: darkFillOpacity,
            strokeOpacity: strokeOpacity))
    }

    /// 任意形状的玻璃底座（胶囊、圆形都用它）。
    func glassSurface<S: Shape>(
        in shape: S,
        material: Material = .ultraThinMaterial,
        tint: Color? = nil,
        fillOpacity: Double? = nil,
        darkFillOpacity: Double? = nil,
        strokeOpacity: Double = AEGlass.strokeOpacity
    ) -> some View {
        modifier(AEGlassSurface(
            shape: shape,
            material: material,
            tint: tint,
            fillOpacity: fillOpacity,
            darkFillOpacity: darkFillOpacity,
            strokeOpacity: strokeOpacity))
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
                strokeOpacity: Double(strokeOpacity))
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
