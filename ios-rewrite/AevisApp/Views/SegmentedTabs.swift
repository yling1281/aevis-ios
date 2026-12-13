import SwiftUI

/// 通用分段控件（SwiftUI 版安卓 `SegmentedTabs.kt`）。
///
/// 三层：① 浅色底槽（2026-12-06 用户要求更圆：13 → 19，等于高度一半，成胶囊）；② 选中态深藏青胶囊，spring 平滑平移；
/// ③ 每层文字（选中白色粗体、未选中灰色）。平移时胶囊做 squash & stretch：
/// 用「目标位置」与「动画插值位置」之差（lag）算 scaleX/scaleY，停下 spring 回弹。
///
/// 高度/字号/底槽透明度都可配（`height` / `fontSize` / `trackOpacity`，默认 38 / 13 / 0.055）：
/// 广场顶部主 tab 用 46 + 15，广场二级胶囊用 40，其它老调用点不传参保持原样。
///
/// 严格固定高度 —— 安卓踩过「指示块 fillMaxHeight 撑满全屏」的坑，
/// 这里 `.frame(height: height)` 约束，指示块只按段宽绘制，绝不撑破。
///
/// 用法：`SegmentedTabs(tabs: ["畅聊","墨点"], selected: $tab).frame(width: 300)`
struct SegmentedTabs: View {
    let tabs: [String]
    @Binding var selected: Int

    /// 控件总高度（底槽高）。圆角 = height / 2，永远是胶囊。
    var height: CGFloat = 38
    /// 文字字号。
    var fontSize: CGFloat = 13
    /// 未选中态字重（2026-12-11 用户要求「上面那个变粗一点」）。
    /// **默认 `.regular` = 改造前的观感**（老调用点不传参 = 外观零变化）：
    /// 改造前是「选中 `.semibold` / 未选中 `.regular`」，这里的 `selectedWeight` 正好推出 `.semibold`。
    /// 商城要整体更粗，传 `.semibold` → 未选中 `.semibold`、选中 `.bold`。
    var fontWeight: Font.Weight = .regular
    /// 底槽透明度（`Color.primary.opacity(...)`）。
    var trackOpacity: Double = 0.055

    private let pad: CGFloat = 4

    /// 文字层 / 滑块的圆角：跟着高度走，不留死数。
    private var trackRadius: CGFloat { height / 2 }
    private var pillRadius: CGFloat { height / 2 - pad }

    /// 选中态字重：在 `fontWeight` 上再加重一档（`.regular`→`.semibold`…）。
    /// 只加一档而不是跳到 `.bold`，是为了让「默认值」和改造前的「选中 `.semibold`」完全一致。
    private var selectedWeight: Font.Weight {
        switch fontWeight {
        case .ultraLight: return .thin
        case .thin: return .light
        case .light: return .regular
        case .regular: return .semibold
        case .medium: return .semibold
        case .semibold: return .bold
        case .bold: return .heavy
        default: return fontWeight
        }
    }

    var body: some View {
        GeometryReader { geo in
            if !tabs.isEmpty {
                let itemW = max(0, (geo.size.width - pad * 2) / CGFloat(tabs.count))
                let pos = CGFloat(min(max(selected, 0), tabs.count - 1))

                ZStack(alignment: .leading) {
                    // ① 底槽
                    //
                    // 2026-12-13（液态玻璃补全）：原来是 `Color.primary.opacity(trackOpacity)`
                    // 一块半透明纯色圆角块 —— 全 App 二十多处分段控件（广场顶部 46 / 二级 40 /
                    // 商城 / 会员…）都是这种扁平观感，与已经做了玻璃的卡片不一致。
                    // 改成统一玻璃底座后：iOS 26 走系统液态玻璃（能跟背景图贴合），
                    // 老系统走超薄磨砂 + 0.10 薄膜。**形状 / 圆角 / 高度一个都没动**，
                    // 只有材质换了；`trackOpacity` 参数保留但不再参与绘制（历史调用点不传即可）。
                    // 选中态的深藏青胶囊仍是实色 `AE.accentDeep`（白字压在上面必须压得住，
                    // 且它是「选中指示器」而不是面板），这一层不动。
                    RoundedRectangle(cornerRadius: trackRadius, style: .continuous)
                        .fill(Color.clear)
                        .glassSurface(in: RoundedRectangle(cornerRadius: trackRadius, style: .continuous))

                    // ② 滑动胶囊：target 立即跳新值、pos 由 spring 插值，两者之差驱动形变
                    SlidingPill(
                        target: pos, pos: pos,
                        itemW: itemW, pad: pad, height: height,
                        radius: pillRadius
                    )

                    // ③ 文字层
                    HStack(spacing: 0) {
                        ForEach(Array(tabs.enumerated()), id: \.offset) { i, name in
                            Text(name)
                                .font(.system(size: fontSize,
                                              weight: selected == i ? selectedWeight : fontWeight))
                                .foregroundStyle(selected == i ? .white : Color.primary.opacity(0.5))
                                .lineLimit(1)
                                .frame(width: itemW, height: height - pad * 2)
                                .contentShape(Rectangle())
                                .onTapGesture { if selected != i { selected = i } }
                        }
                    }
                    .padding(.leading, pad)
                }
                .padding(pad)
                .clipShape(RoundedRectangle(cornerRadius: trackRadius, style: .continuous))
            }
        }
        .frame(height: height)
    }
}

/// 滑动胶囊：遵循 `Animatable`，SwiftUI 在事务动画中对 `animatableData`（pos）
/// 从旧值插值到新值并逐帧重绘 body；`target` 是普通存储属性，立即跳到新值。
/// lag = |target - pos|，对齐安卓 sx=1+lag*0.10 / sy=1-lag*0.06。
private struct SlidingPill: View, Animatable {
    let target: CGFloat
    var pos: CGFloat
    let itemW: CGFloat
    let pad: CGFloat
    let height: CGFloat
    let radius: CGFloat

    var animatableData: CGFloat {
        get { pos }
        set { pos = newValue }
    }

    var body: some View {
        let lag = min(abs(target - pos), 1)
        let sx = 1 + lag * 0.10
        let sy = 1 - lag * 0.06
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(AE.accentDeep)
            .frame(width: itemW, height: height - pad * 2)
            .scaleEffect(x: sx, y: sy)
            .offset(x: pad + itemW * pos)
            .animation(.spring(response: 0.35, dampingFraction: 0.75), value: target)
    }
}
