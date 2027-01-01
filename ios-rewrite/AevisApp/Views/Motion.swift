import SwiftUI
import UIKit

/// 统一的动效约定（2026-11-25）—— 别再各处手写 duration / delay。
///
/// 用户明确要求的三件事：
/// 1. **页面转场从右往左**（不是上下）。上下滑像模态弹窗，右进左出才是"翻页"；
/// 2. **开屏元素依次轻微上跳**（stagger，每项差 0.05s，位移 14pt，不是整块一起淡入）；
/// 3. **数字变化要滚动过渡**（见 `AnimatedNumber`，那边是逐帧插值）。
enum AEMotion {

    /// 页面切换：新页面从右侧滑入 + 淡入，旧页面向左侧滑出 + 淡出。
    ///
    /// 为什么不用 `.opacity` 单淡入：用户要的是"翻页感"，纯淡入会像刷新。
    /// 为什么 removal 往左：与 insertion 同向，视觉上是一条连续的运动轨迹（内容被"推走"）。
    static var pageTransition: AnyTransition {
        .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .opacity)
        )
    }

    /// 页面切换的动画曲线：短、跟手，不做弹跳（弹跳在整屏位移上会晕）。
    static var pageAnimation: Animation { .easeInOut(duration: 0.22) }

    /// 页面**弹栈**（二级页返回 / 关闭）转场：新页从右侧滑入，旧页**也往右**滑走 + 淡出。
    ///
    /// 为什么 removal 也是 trailing：返回是「弹栈」，页面要顺着右滑手势**往右退场**；
    /// `pageTransition`（removal 往左）是「页内 tab 前进」用的，两者不能混：
    /// 混用会让返回像又往前走了一步。现存的页内 tab 切换继续用 `pageTransition`。
    static var pagePopTransition: AnyTransition {
        .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .trailing).combined(with: .opacity)
        )
    }

    /// 反向切页（从第一个 tab 切回前一个）：新页从**左**进、旧页往**右**出。
    /// 不加这个，往回切也会"从右进"，观感像又往前走了一步。
    static var pageTransitionBackward: AnyTransition {
        .asymmetric(
            insertion: .move(edge: .leading).combined(with: .opacity),
            removal: .move(edge: .trailing).combined(with: .opacity)
        )
    }

    /// 开屏 / 列表元素上跳的基准时长
    static var riseAnimation: Animation {
        .spring(response: 0.5, dampingFraction: 0.86)
    }

    /// 第 index 个元素的延迟：0 / 0.05 / 0.10 …
    static func staggerDelay(_ index: Int, step: Double = 0.05) -> Double {
        Double(max(index, 0)) * step
    }
}

/// 元素依次上跳（位移 14pt + 淡入，按 index 递增延迟）。
///
/// 用法：给同一屏里从上到下的卡片依次 `.staggerIn(0)` `.staggerIn(1)` …
/// 注意只加在**首屏可见**的卡片上：滚动列表里加会让"滚动到才出现"变成"滚动到才跳"，
/// 观感反而像卡顿。
struct StaggerIn: ViewModifier {
    let index: Int
    var distance: CGFloat = 14

    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : distance)
            .onAppear {
                guard !shown else { return }
                withAnimation(AEMotion.riseAnimation.delay(AEMotion.staggerDelay(index))) {
                    shown = true
                }
            }
    }
}

extension View {
    /// 依次上跳入口：`card.staggerIn(2)`
    func staggerIn(_ index: Int, distance: CGFloat = 14) -> some View {
        modifier(StaggerIn(index: index, distance: distance))
    }
}

// MARK: - 整屏跟手右滑返回（2026-12-12 重做）

/// 二级页「右滑返回」：**整屏跟着手指走**（不是抬手才判定一次）。
///
/// ⚠️ 2026-12-14 起全站改用系统 pop（见文件末尾 `AEPopGestureRevive`），本修饰符仅备用：
/// 只有「不在 `NavigationStack` 里、纯 ZStack 整页覆盖」的页（商城 / 会员 / 广场）还在用，
/// 它们没有 UINavigationController，系统手势无处可 pop。
///
/// 用户原话：「从右向左滑的话你可以重新录一下，因为现在不是整个界面，容易有时候卡住」。
/// 上一版（PlazaView）只在 `onEnded` 比一次阈值，滑动过程中页面纹丝不动，所以：
///
/// 1. **看起来不像整个界面在走** —— 手指在动、页面不动，只有松手才「啪」地关掉；
/// 2. **容易卡住** —— `abs(h) < abs(w)` 是**抬手时**才比较的。内部 `ScrollView` 一上来就把
///    纵向手势吃掉后，这次滑动要么整个没反应、要么和横向判定打架。
///
/// 这一版必须同时满足两件事，**别改回 onEnded 单次判定**：
/// - **`onChanged` 跟手**：手势进行中就写 `dx` 并 `.offset(x: dx)`，1:1 跟手；
/// - **首帧轴锁（axis lock）**：手势累计 12pt 时判一次方向，判成纵向就本次手势**彻底放弃**，
///   把纵向完全交给内部 ScrollView，绝不抢；判成横向才锁定，之后不再改判。
///   没有轴锁，两套手势会互相打断，就是用户说的「卡住」。
///
/// 手感细节：右滑 1:1（`dx = tx`），左滑给 0.12 的橡皮筋（几乎不动，只是有点跟手阻力）；
/// 松手用 `predictedEndTranslation` 判速度 —— 轻扫（位移小但甩得快）也能关掉；
/// 不关闭就 spring 弹回 0。
struct AEScreenSwipeBack: ViewModifier {
    /// 以后想在某些页面关掉滑返（比如页内有横向分页、或已经由系统 NavigationStack
    /// 提供 interactive pop 的 push 页）时传 false —— 整条手势不挂，不是空转。
    var enabled: Bool = true
    let onClose: () -> Void

    /// 跟手位移：正数 = 往右退场。
    @State private var dx: CGFloat = 0
    /// 本次手势已锁定为横向（可以跟手）。
    @State private var axisLocked = false
    /// 本次手势已做过轴判定（无论锁成横还是放弃）。
    @State private var decided = false

    // iPad 自适应：返回阈值与滑出距离按**当前容器宽度**算，不再取整块屏幕宽。
    // iPhone 全屏页下 geo.size.width == UIScreen.main.bounds.width，数值一字不变。

    /// 跟手阶段**必须无动画**，否则每帧都在插值 → 手指后面拖一条残影（像橡皮筋拖影）。
    private func follow(_ x: CGFloat) {
        var t = Transaction()
        t.animation = nil
        withTransaction(t) { dx = x }
    }

    func body(content: Content) -> some View {
        Group {
            if enabled {
                GeometryReader { geo in
                    content
                        // 整屏位移：这才是「整个界面跟着手指走」。
                        .offset(x: dx)
                        .simultaneousGesture(dragGesture(containerWidth: geo.size.width))
                }
            } else {
                // ⚠️ `enabled == false` 时**这条手势压根不挂**（不是靠 guard 空转）：
                //    NavigationStack push 进来的页面要交给系统 interactive pop，
                //    这边再挂一条全屏横向 DragGesture，两套识别器会互相等/互相取消 ——
                //    表现就是「右滑返回滑一半卡住」。2026-12 修「设置 → 我的墨点」时加的。
                content
            }
        }
    }

    /// 整屏跟手右滑的手势本体（拆出来只为能按 `enabled` 整条挂/不挂）。
    private func dragGesture(containerWidth width: CGFloat) -> some Gesture {
        // `coordinateSpace: .global` 不能省：默认 `.local` 是「跟着位移的这个视图自己的坐标系」，
        // 视图 1:1 跟着手指走时，手指在该坐标系里的位置几乎不变 → 算出来的 translation 会被
        // 自己的位移抵消，实测变成「半速跟手」（页面比手指慢一半，看着还是不像整屏在动）。
        // 用全局坐标取手指真实位移，跟手才是 1:1。
        DragGesture(minimumDistance: 8, coordinateSpace: .global)   // 8pt 起手，轻扫也能触发
            .onChanged { v in
                guard enabled else { return }
                let tx = v.translation.width
                let ty = v.translation.height

                if !decided {
                    // 累计不足 12pt 先不判：太早判容易把「手抖的一点横向」当成横滑。
                    guard abs(tx) + abs(ty) >= 12 else { return }
                    decided = true
                    // 横向要明显压过纵向（1.5 倍）才算横滑，宁可让给 ScrollView。
                    axisLocked = abs(tx) > abs(ty) * 1.5
                    if !axisLocked { return }   // 判成纵向：本次手势彻底放弃
                }
                guard axisLocked else { return }

                // 右滑 1:1 跟手；左滑橡皮筋（0.12），左滑不该把页面向左拖走。
                follow(tx >= 0 ? tx : tx * 0.12)
            }
            .onEnded { v in
                guard enabled else { return }
                let wasHorizontal = axisLocked
                // 复位放在最前面：不管走哪个分支，下一次手势都要重新判定。
                decided = false
                axisLocked = false
                guard wasHorizontal else { return }

                // 用预测终点判速度：轻扫位移不够但甩得快，同样应该关。
                let predicted = v.predictedEndTranslation.width
                let shouldClose = v.translation.width > width * 0.28
                    || predicted > width * 0.45
                if shouldClose {
                    // 顺着手指方向滑出屏幕，再回调。**回调后不把 dx 归零**：
                    // 视图随即被父层移除，归零会先闪回原位一下（`@State` 下次重建自然是 0）。
                    withAnimation(.easeOut(duration: 0.18)) { dx = width }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { onClose() }
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { dx = 0 }
                }
            }
    }
}

extension View {
    /// 二级页整屏跟手右滑返回：`.aeSwipeBack { close() }`
    func aeSwipeBack(enabled: Bool = true, onClose: @escaping () -> Void) -> some View {
        modifier(AEScreenSwipeBack(enabled: enabled, onClose: onClose))
    }
}

// MARK: - 系统边缘右滑返回复活（2026-12-14 / 2.112 重写）
//
// 背景：全站二级页改成自绘磨砂返回胶囊后，每页都调了 `navigationBarBackButtonHidden(true)`，
// 副作用是系统的 `interactivePopGestureRecognizer` 跟着失效，边缘右滑没反应。
//
// 2.110 的第一版用 `UIViewControllerRepresentable` 塞进 `.background()` 来拿 nav，
// **线上必崩**（2.111 一打开就闪退）：崩溃栈是
// `_assertionFailure` ← `UIViewControllerRepresentable._makeView` ← `_BackgroundModifier._makeView`，
// 断言帧上就是 `AEPopGestureRevive`。SwiftUI 在构建 background 层时不吃这种 representable。
// 所以这一版**彻底不用 representable**：改成纯 `NSObject` 门控，由页面 `.onAppear` 调
// `AEPopGestureGate.install()`，从窗口里找到当前可见的 UINavigationController 装 delegate。
//
// 为什么不复用上面的 `aeSwipeBack`（上一轮实测确认，别推翻）：
// 1. 双 pop —— 它是 `.simultaneousGesture` 挂的全屏 DragGesture，吞不掉系统识别器；
// 2. 横向分页误触 —— 广场详情 hero 是横向 TabView，全屏手势一横拖就退页；
// 3. 露底板 —— offset 只移动本页内容，push 场景宿主底板不动，滑动过程露一条底。
//
// 关键点是**换门控 delegate**，而不是老写法 `delegate = nil`：
// 设 nil 的经典 bug 是根页右滑也会触发栈底 pop → 界面卡死不响应。
final class AEPopGestureGate: NSObject, UIGestureRecognizerDelegate {
    static let shared = AEPopGestureGate()

    /// 单例持弱引用，delegate 不悬空（识别器本身对 delegate 是弱引用）。
    private weak var nav: UINavigationController?

    /// SwiftUI 侧唯一入口：页面 `.onAppear` 里调一次即可，重复调无副作用。
    static func install() {
        shared.installCurrent()
    }

    private func installCurrent() {
        // 一键退回开关（不用发版）：UserDefaults 里把 aevisSystemPopGesture 置 false，
        // 系统手势会被关掉，只剩自绘胶囊可点。只在安装时判断，不做逐手势开销。
        let on = (UserDefaults.standard.object(forKey: "aevisSystemPopGesture") as? Bool) ?? true
        guard let host = AEPopGestureGate.visibleTop() else { return }
        guard let n = (host as? UINavigationController) ?? host.navigationController else { return }
        nav = n
        if let g = n.interactivePopGestureRecognizer {
            g.delegate = self
            g.isEnabled = on
        }
    }

    /// 当前可见页面的宿主 VC：顺着 presented / tab 选中 / nav 可见页 / 子控制器往下走。
    private static func visibleTop() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard let scene = scene else { return nil }
        let win = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first
        return top(from: win?.rootViewController)
    }

    private static func top(from vc: UIViewController?) -> UIViewController? {
        guard let vc = vc else { return nil }
        if let p = vc.presentedViewController { return top(from: p) }
        if let t = vc as? UITabBarController, let sel = t.selectedViewController { return top(from: sel) }
        if let n = vc as? UINavigationController { return top(from: n.visibleViewController) ?? n }
        // SwiftUI 的 NavigationStack 宿主是子控制器，倒序取才是视觉最上层那条。
        for c in vc.children.reversed() {
            if let r = top(from: c) { return r }
        }
        return vc
    }

    /// 关键：栈里只剩一层时必须返回 false。
    /// 设成 `delegate = nil` 的经典 bug 是根页右滑触发栈底 pop → 界面卡死不响应。
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let n = nav else { return false }
        return n.viewControllers.count > 1
    }

    /// 别抢走 scrollView / 横滑分页的手势：只在贴左边 20pt 起手时认。
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touch.location(in: g.view).x <= 20
    }
}
