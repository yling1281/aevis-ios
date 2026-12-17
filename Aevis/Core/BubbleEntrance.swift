import SwiftUI

/// 气泡「进场上浮」的**一次性闸门**。
///
/// ## 为什么需要它
/// 2026-12 用户：「新气泡出来的时候弹一下，但翻回去看历史不要又弹一遍」。
///
/// 直觉写法是 `onAppear { withAnimation { … } }` —— **这是错的**：
/// `LazyVStack` 里的行一旦滚出屏幕就会被回收，滚回来时 `onAppear` 会**再响一次**，
/// 于是每往上翻一段、再往下滑，满屏气泡又集体弹一遍（用户看到的就是"聊天页在抖"）。
///
/// 所以这里存一个「已经播过」的 id 集合：
/// - `hasPlayed(id)` 在**视图初始化**时问一次 → 播过的话第一帧就是最终状态，
///   不会出现"先隐身后跳出"的闪烁；
/// - 没播过 ⇒ `markPlayed(id)` 之后播一次，之后无论 `onAppear` 响多少遍都不再播。
///
/// ## 为什么只放内存
/// 重启 App 后所有历史消息都该"安静地在那儿" —— 如果落盘，重启后哪些播哪些不播
/// 取决于上次存盘的时机，反而会出现"昨天那几条今天又弹"的怪现象。
/// 内存版的口径最简单：**本次运行里，每条消息只弹一次**。
///
/// ⚠️ 不标 `@MainActor`：它要被 `View.init` 读（SwiftUI 不保证 init 在主 actor 上），
///    加隔离反而要一路 `MainActor.assumeIsolated`。它只在主线程被读写（渲染路径）。
final class BubbleEntrance {
    static let shared = BubbleEntrance()
    private init() {}

    private var played: Set<UUID> = []

    /// 上限：聊天记录很长时不要让这个集合无限长。
    /// 超了就整体清空 —— 最坏结果是"回到顶部时又弹一遍"，不会崩、不会漏消息。
    private let limit = 4000

    func hasPlayed(_ id: UUID) -> Bool {
        played.contains(id)
    }

    func markPlayed(_ id: UUID) {
        if played.count > limit { played.removeAll(keepingCapacity: true) }
        played.insert(id)
    }
}

/// 套在一条气泡上：首次出现时**从下方微微上浮 + 淡入**，历史消息不再重播。
///
/// 只用在聊天列表的**消息**上，别套到大卡片/整页上（那是 `aevisStagger` 的活）。
struct BubbleEntranceModifier: ViewModifier {
    let id: UUID

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed: Bool

    init(id: UUID) {
        self.id = id
        // ⚠️ 关键：**初始化时**就问闸门，播过的直接从"已显示"开始。
        //    写成 `@State var revealed = false` 再在 onAppear 里判，会先渲染一帧
        //    opacity 0 —— 快速滚动时看起来就是"气泡在闪"。
        _revealed = State(initialValue: BubbleEntrance.shared.hasPlayed(id))
    }

    func body(content: Content) -> some View {
        content
            .opacity(revealed ? 1 : 0)
            .offset(y: revealed || reduceMotion ? 0 : 14)
            .scaleEffect(revealed || reduceMotion ? 1 : 0.97, anchor: .bottom)
            .onAppear {
                guard !revealed else { return }
                guard !reduceMotion else {
                    revealed = true
                    return
                }
                BubbleEntrance.shared.markPlayed(id)
                withAnimation(.spring(response: 0.42, dampingFraction: 0.80)) {
                    revealed = true
                }
            }
    }
}

extension View {
    /// 气泡进场上浮（**只播一次**）。见 `BubbleEntrance`。
    func aevisBubbleEntrance(_ id: UUID) -> some View {
        modifier(BubbleEntranceModifier(id: id))
    }
}
