import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

// ============================================================================
// Aevis · 页面外观统一层（2026-12）
//
// 用户给的参考截图（聊天页 / 群设置 / 设置页）里有三件反复出现的东西：
//
//   1. **自绘的磨砂顶栏**：左上「‹ 标题」胶囊、右上两颗圆形磨砂按钮；
//   2. **进页时内容微微上浮 + 淡入**（逐个错开），不是"啪"地出现；
//   3. **一套圆角**：外层卡片 20~24、内部小件 12~16、胶囊 full。
//
// 这个文件就是那三件事的**唯一实现**。改观感只改这里，别在每个页面里
// 各画一遍 —— 之前就是散落着 12/14/16/18/20/22 六种硬编码圆角，
// 加上七八处手写的 `HStack{ chevron + Text }` 返回键，越改越不像一个 App。
//
// ⚠️ 顶栏**不用系统的 `navigationBar`**：本项目的二级页全都是
//    `.toolbar(.hidden, for: .navigationBar)` + 自绘，系统栏只在转场动画里露一下。
// ============================================================================

// MARK: - 圆角

/// 全 App 的圆角档位。**新代码不要再写裸数字**。
///
/// 参考图的比例：大卡片比内部小件更圆，胶囊永远是 full。
/// 这里的值**不含**用户的「圆角」设置（`AppSettings.cornerScale`）——
/// 需要跟随用户设置的走 `AevisRadius.scaled(_:)`，别自己再乘一次。
enum AevisRadius {
    /// 个人主页 / 群资料顶部那张「英雄卡」。
    static let hero: CGFloat = 24
    /// 标准卡片（V2Card 也是这个数）。
    static let card: CGFloat = 22
    /// 卡片里的一行 / 小卡片。
    static let row: CGFloat = 18
    /// 聊天气泡的基础圆角（再乘用户的两层系数）。
    static let bubble: CGFloat = 18
    /// 内部小件：图标块、缩略图、输入框。
    static let tile: CGFloat = 16
    /// 更小的内部件：标签、迷你面板。
    static let inner: CGFloat = 14
    /// 最小的：色块、徽标。
    static let chip: CGFloat = 12

    /// 跟着用户的「圆角」设置缩放。**只给不套 `.aevisGlass` 的形状用** ——
    /// `aevisGlass` 内部已经乘过 `cornerScale`，再乘一次会变成"越调越圆"。
    static func scaled(_ radius: CGFloat) -> CGFloat {
        max(4, radius * CGFloat(AppSettings.shared.cornerScale))
    }
}

// MARK: - 顶栏按钮

/// 顶栏右上角的一颗**圆形**磨砂按钮。图标自绘（`IcChevron` 那套），不用 SF Symbols。
struct AevisCircleButton<Icon: View>: View {
    var label: String
    var action: () -> Void
    var size: CGFloat = 40
    var tint: Color = .primary
    var icon: Icon

    init(label: String,
         size: CGFloat = 40,
         tint: Color = .primary,
         action: @escaping () -> Void,
         @ViewBuilder icon: () -> Icon) {
        self.label = label
        self.size = size
        self.tint = tint
        self.action = action
        self.icon = icon()
    }

    var body: some View {
        Button {
            // 点按钮时如果键盘开着，顺手收掉 —— 跟点空白处一个效果。
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                            to: nil, from: nil, for: nil)
            action()
        } label: {
            icon
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .aevisGlassCircle()
        .accessibilityLabel(label)
    }
}

// MARK: - 顶栏

/// 自绘顶栏。两种形态：
///
/// - **二级页**：传 `backTitle`（文字就是这一页的名字，参考图是「‹ 群设置」），
///   左边一颗磨砂胶囊，点它返回；右边放 0~2 颗圆形按钮。
/// - **一级页**：不传 `backTitle`，左边是大标题 + 一行副标题。
///
/// 顶栏**不属于滚动内容**：页面里把它放在 `ScrollView` 外面（或者用
/// `.aevisFixedTopBar { … }`），所以下滑时它固定在顶部不动、内容从它下面滚过去。
struct AevisTopBar<Trailing: View>: View {
    var title: String
    var subtitle: String?
    /// 非 nil ⇒ 画「‹ backTitle」胶囊，并把它当作返回键。
    var backTitle: String?
    var onBack: (() -> Void)?
    var trailing: Trailing

    init(title: String = "",
         subtitle: String? = nil,
         backTitle: String? = nil,
         onBack: (() -> Void)? = nil,
         @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.backTitle = backTitle
        self.onBack = onBack
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            if let backTitle {
                backCapsule(backTitle)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.aevis(22, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.aevis(11.5))
                            .foregroundStyle(V2.dim(0.42))
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 10) { trailing }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private func backCapsule(_ text: String) -> some View {
        Button {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                            to: nil, from: nil, for: nil)
            onBack?()
        } label: {
            HStack(spacing: 6) {
                IcChevron(color: .primary, size: 12)
                Text(text)
                    .font(.aevis(15.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 15)
            .frame(height: 40)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .aevisGlassCapsule()
        .accessibilityLabel("返回\(text)")
    }
}

extension AevisTopBar where Trailing == EmptyView {
    init(title: String = "",
         subtitle: String? = nil,
         backTitle: String? = nil,
         onBack: (() -> Void)? = nil) {
        self.init(title: title,
                  subtitle: subtitle,
                  backTitle: backTitle,
                  onBack: onBack) { EmptyView() }
    }
}

extension View {
    /// 把顶栏钉在安全区上方（内容滚动时它不动）。
    ///
    /// 用 `safeAreaInset` 而不是 `overlay`：inset 会**真的让出高度**，
    /// 内容不会被顶栏盖住第一行；同时它又不在 `ScrollView` 里，所以不跟着滚。
    func aevisFixedTopBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            bar()
        }
    }
}

// MARK: - 进页动效

/// 「从下方微微上浮 + 淡入」。
///
/// - `index` 决定延迟（每个 20~40ms），同一屏里按视觉顺序传 0、1、2…
/// - 只播**一次**：`shown` 是 `@State`，跑完就 true，重绘不会再动；
///   页面被销毁重建（真的重新进页）时才会再播一遍 —— 那正是"进页动效"。
/// - 尊重「减弱动态效果」：开了就直接显示，不做位移。
struct AevisStagger: ViewModifier {
    var index: Int
    /// 位移距离（参考图那种"微微上浮"是 12~16）。
    var rise: CGFloat = 14
    /// 单个节点的延迟，默认 30ms。
    var step: Double = 0.03

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : rise)
            .onAppear {
                guard !shown else { return }
                guard !reduceMotion else {
                    shown = true
                    return
                }
                let delay = min(Double(max(index, 0)) * step, 0.45)
                // 小阻尼（0.76）＝ 到位时有一点点回弹，但不至于弹三下。
                withAnimation(.spring(response: 0.46, dampingFraction: 0.76).delay(delay)) {
                    shown = true
                }
            }
    }
}

extension View {
    /// 进页动效（逐个错开）。**所有二级页都该给内容块套上**，别只做一页。
    func aevisStagger(_ index: Int, rise: CGFloat = 14, step: Double = 0.03) -> some View {
        modifier(AevisStagger(index: index, rise: rise, step: step))
    }

    /// 整页级的进页动效：只上浮 6、不逐个错开。给"页头 / 大块"
    /// 这种本来就不需要排队的元素用。
    func aevisPageEnter() -> some View {
        modifier(AevisStagger(index: 0, rise: 6, step: 0))
    }
}

// MARK: - 开关行（含「服务器常开」）

/// 设置里的一行开关。**唯一**的开关行实现 —— 别再各卡片里各写一份
/// （现在 `AIToolsCard` / `ProactiveSettingsCard` / `CompanionCard` 里
/// 各有一份长得几乎一样的私有 `toggleRow`）。
///
/// ⭐ `forcedByServer == true` 时：
///   · 开关置灰、`disabled`、整行 `allowsHitTesting(false)`（点了没有任何反应）；
///   · 副标题**强制**显示「服务器常开」，不再显示调用方给的那句 ——
///     用户点不动，就必须当场知道"为什么点不动"，否则会被当成坏了；
///   · 值恒为 on（服务端说了算，本地不存这个状态）。
struct AevisSwitchRow: View {
    var title: String
    var subtitle: String?
    var isOn: Binding<Bool>
    /// 这一项由服务端强制开启（如「适时不回」这类策略开关）。
    var forcedByServer: Bool = false
    /// 置灰时的说明。默认就是那句「服务器常开」。
    var forcedNote: String = "服务器常开"

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.aevis(14.5))
                    .foregroundStyle(forcedByServer ? V2.dim(0.45) : Color.primary)
                if forcedByServer {
                    Text(forcedNote)
                        .font(.aevis(11.5))
                        .foregroundStyle(V2.dim(0.38))
                } else if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.aevis(11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            Toggle("", isOn: forcedByServer ? .constant(true) : isOn)
                .labelsHidden()
                .disabled(forcedByServer)
                .tint(forcedByServer ? Color.gray.opacity(0.5) : AppSettings.shared.accentColor)
                .opacity(forcedByServer ? 0.55 : 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
        // ⚠️ 整行关掉命中测试：**开关本体和这一行的说明文字都不响应点击**。
        //    只 `disabled` 那个 Toggle 是不够的 —— 用户点文字那一侧时，
        //    `Toggle` 所在的整行会把 hit 转给开关，看起来"点了有反应"。
        .allowsHitTesting(!forcedByServer)
        .accessibilityElement(children: .combine)
        .accessibilityValue(forcedByServer ? "服务器常开，不可更改" : "")
    }
}

// MARK: - 卡片里那条分隔线

/// 设置卡片里的分隔线（左边让出内容宽度）。
///
/// 全 App 现在有二十多处手写的 `Rectangle().fill(Color.primary.opacity(0.07))
/// .frame(height: 0.5)`，统一到这里，顺手让 `V2.stroke` 成为唯一色值。
struct AevisRule: View {
    var leading: CGFloat = 16

    var body: some View {
        Rectangle()
            .fill(V2.stroke)
            .frame(height: 0.5)
            .padding(.leading, leading)
            .allowsHitTesting(false)
    }
}
