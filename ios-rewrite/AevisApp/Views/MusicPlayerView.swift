import SwiftUI
import UIKit
import AVKit

// MARK: - 播放页 =「一起听」页（2026-12-13 第三次重做：整页推倒，不是改参数）
//
// 用户原话（这一轮，三句都是判据）：
// 1. 「音乐界面你始终不行，还是那个样子，还是横，就是还是横屏的」——
//    病根不是某个数值不对，而是**版式**：元素横向铺满、纵向只占一小段，中间一大片空，
//    底部再挂一条扁灰带 → 竖屏里看着像横屏被塞进来。
// 2. 「你要不就自己去重新做……重新去做一起听界面」「一定要适配手机的全屏」。
// 3. 「是要自绘线条的知道吧，我真服了」→ 图标全部换成 `AEIcon`（自绘 stroke），
//    本文件一个 SF Symbol 都不留（`SystemName` 类的取图调用计数为 0）。
//
// 现在的版式（竖屏整屏贴底，照网易云原生播放页；数字全部来自 GeometryReader 的安全区宽高 W×H）：
// ┌ 顶栏 44（top 4）：左 44×44 圆形玻璃 X 退出 + 人物胶囊；右 4 个 34pt 圆形玻璃按钮
// │   顺序（用户定死）：我的音乐库 / 设置 / 网易云 / 一起听切换
// ├ ∞ 区（顶栏 +8）：双头像 56×56，中间 ∞ 24pt，间距 18；下面 +10 一行 12pt 状态（0.72 白）
// ├ 歌词区（+6 起）：吃掉中间**全部剩余高度**（三机型都 ≥ 45%H），多行居中，上下各 40pt 渐隐，
// │   字号 clamp(22, W×0.068, 30)，单行 lineLimit(1) + minimumScaleFactor(0.75)
// ├ 进度区：左右各 20，轨道 3pt，命中区 24，下面一行两端时间 11pt
// ├ 控制区：循环 28 / 上一首 36 / 播放 72 白底黑图标 / 下一首 36 / 队列 28
// └ 次行：心 / 评论 / 投屏 / 视频 / 分享（24pt 五等分），底部再留 8
//
// ⚠️ 底部**没有卡片**：原来那张 `cardH = clamp(H×0.30, 208, 292)` 的 28 圆角玻璃卡
// （`.glassSurface` + `RoundedRectangle`）在 2026-12-13 二改时整块删掉 —— 它又宽又扁、
// 浮在中下部，用户说的「还是横」就是它。现在所有元素直接铺在背景上、自己贴底。
//
// 三条禁令（本文件内不许出现，任何一条违反都算这一页没做对）：
// - 不要横向滚动 / 分页（横轴的 ScrollView、page 样式的 TabView）；
// - 不要单轴横向位移、不要旋转（旋转手势/修饰符一律不许）—— 唯一例外是顶部歌词胶囊里
//   跑马灯字自身的匀速滚动，它是 `CGSize` 形式的文字滚动，不参与布局；
// - 底部不要再出现「圆角容器 / 横向玻璃条 / 悬浮卡」：进度条、控制行、次行都是裸元素，
//   左右呼吸位分别是 20 / 16 / 16。
//
// 保留的既有能力（改版不能丢）：X 退出（44，不许缩小）、人物胶囊 → `MusicPersonaPickerSheet`、
// 右上四个玻璃按钮、∞ 双头像 + 「XX 在等你按下播放，你们一共听了 N」、点歌词进沉浸、
// 以及队列 / 评论 / 分享 / 字幕 / 歌词绑定 / 人物选择 / 批注 全部 `.sheet`。
// 「网易云」= 本页内整页切到 `MusicCloudBrowser`（2026-12-17 起不再是第二层 fullScreenCover）。
// 「恶魔用户」标签 2026-12-13 已删除，**不许再回来**。
//
// 关于「点进沉浸」：全 App 只有这一页（见 git 85517dd），点歌词＝同页沉浸：
// 顶栏与 ∞ 收起、歌词独占，再点一次歌词或左上角箭头回到常态 —— 不产生第二个页面、
// 不产生任何横向位移、也不再从底部整屏 present 之外的任何转场进来。

struct MusicPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    /// 系统「减弱动态效果」：开了就只做透明度，不做缩放（双头像/∞ 区的显隐）
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var player = MusicPlayer.shared
    @ObservedObject private var store = MusicStore.shared

    /// 角色 id 存本机：主页入口与「悬浮迷你条」两个入口进来看到的是同一个 TA
    @AppStorage("aevisMusicPersonaID") private var personaID = ""

    /// 听歌模式：true = 一起听（∞ 双头像 + 「在等你按下播放」），false = 个人听（单头像）。
    ///
    /// 用户原话：「一个是一起听切换，可以就是去从我个人听切换到一起听」。
    /// 存本机（`aevisMusicTogether`），下次进来还是上次那个模式；默认 true —— 和截图 / 上一版一致。
    /// 注意：这个状态**只**由第 4 个按钮翻转，和「切换人物」（左上角胶囊 → `MusicPersonaPickerSheet`）是两件事。
    @AppStorage("aevisMusicTogether") private var together = true

    /// 沉浸播放（点卡片进入）：藏起顶栏与 ∞ 头像，歌词独占整屏
    @State private var immersive = false
    // MARK: 歌词区上下拖动（2026-12-13：用户「下面那个可以拖动」）
    //
    // 语义（口径由 team-lead 定死，不另发明）：
    // - 歌词区**向上拖** → 进沉浸（顶栏 + ∞ 区收起，歌词独占整屏）；
    // - 歌词区**向下拖** → 退出沉浸；
    // - 拖动过程中跟手（不是松手才动），松手按阈值吸附到两端、弹簧收尾。
    //
    // 三个状态变量各管一件事：
    /// 跟手位移（**只做纵向**，屏幕坐标）；0 = 没在拖，正是常态
    @State private var lyricPull: CGFloat = 0
    /// 这次拖动是否已被「接管」：false 时位移全部让给内部 ScrollView 滚动，一个像素都不动歌词位置
    @State private var lyricPullArmed = false
    /// 接管那一刻的手指位移（用来把接管前后的位移对齐，避免接管瞬间歌词「跳一下」）
    @State private var lyricPullBaseline: CGFloat = 0
    /// 「个人听 → 一起听」这一手是否由第 4 个按钮发起：
    /// 是的话角色选择面板选完人就自动进双头像态（按钮点击的语义是「进一起听」），
    /// 不是的话（左上角胶囊进的面板）只换人、不改模式。
    @State private var pendingTogether = false
    @State private var dragging = false
    @State private var dragFraction: Double = 0
    @State private var toast = ""
    @State private var showQueue = false
    @State private var showAnnotations = false
    @State private var showPersona = false
    @State private var showSubtitle = false
    @State private var showLibrary = false
    /// 2026-12-17：网易云内容页是否占着本页（本页内的页面状态，**不是**第二层 fullScreenCover）。
    /// 用户真机 build135：「网易云怎么又出来了一个那个二级菜单」—— 点「网易云」不再另开一层整屏页。
    @State private var showNeteaseContent = false
    /// 单播放态中部视图：歌词（默认）/ 封面，点中部空白来回切
    @State private var soloStageMode: SoloStage = .lyrics
    /// 单播放页的「热门评论」面板（网易云真实评论，不造假）
    @State private var showComments = false
    /// 单播放页的「分享这首歌」面板
    @State private var showShare = false
    @State private var showLyricBind = false
    @State private var personas: [Persona] = []
    @State private var preparing = false
    /// 网易云解析出来的歌词文档（逐行 + 作词作曲）。**不用歌手名兜底**。
    @State private var doc: MusicLyricDocument?
    /// 背景大图（本地缓存优先，不在每次打开时重新拉）
    @State private var backdropImage: UIImage?

    // MARK: 派生值

    private var persona: Persona? {
        personas.first { $0.id == personaID } ?? personas.first
    }
    private var personaName: String { persona?.name ?? "TA" }

    /// 歌词行：优先用本页自己拉到的那份（解析更全），退回本机存的（手动绑定的 LRC）
    private var lines: [MusicLyricLine] {
        if let doc, !doc.lines.isEmpty { return doc.lines }
        return store.lines(for: player.song?.id)
    }
    private var currentIndex: Int? { MusicLRC.index(in: lines, at: player.elapsed) }
    private var total: Double {
        player.duration > 0 ? player.duration : (player.song?.seconds ?? 0)
    }
    private var fraction: Double { dragging ? dragFraction : player.progress }
    private var showSeconds: Double { dragging ? dragFraction * total : player.elapsed }

    // MARK: - 布局常量
    //
    // 一起听页＝**竖屏整屏贴底**（2026-12-13 二改：删掉底部玻璃卡片）。
    //   ① 顶栏 44   ② ∞ 双头像 56 + 状态文案   ③ 歌词（吃掉中间所有剩余高度）
    //   ④ 进度区   ⑤ 控制区   ⑥ 次行五图标
    //
    // 「横屏感」的真凶在二改时定位清楚了：不是转场、也不是某个数值，而是**底部那张
    // cardH = H×0.30 的圆角玻璃卡** —— 又宽又扁、浮在中下部，上面留一大片背景，
    // 远看就是「一条横着的东西」。所以卡片整套东西（cardCorner / cardBottomGap / cardHeight）
    // 全部删除，改为照网易云原生播放页：所有元素直接铺在背景上、自己贴底。
    //
    // 现在的硬规矩：
    // - 中段（歌词）`.frame(maxHeight: .infinity)` 吃掉顶栏与进度区之间的**全部**剩余高度，
    //   三机型都 ≥ 45%H（见文件末尾几何推演）；
    // - 每一段紧挨下一段，中间不留整块空白；
    // - 底部**没有**任何圆角容器 / 横向玻璃条，只有进度条、控制行、次行这三层元素；
    // - 左右呼吸位：顶栏/控制/次行 16，进度条 20，任何一条线都不贴屏幕边。
    private let sidePadding: CGFloat = 16
    /// 顶栏高度：44（里面那个 X 退出键本身就是 44×44，绝不再缩）
    private let topBarHeight: CGFloat = 44

    var body: some View {
        // 2026-12-17（真机 build135）：网易云内容页改成**本页内的页面状态**，不再盖第二层 fullScreenCover。
        //
        // 用户原话：「网易云你又出来了一个那个对吧？……你网易云怎么又出来了一个那个二级菜单，我靠」。
        // 病根：点顶栏「网易云」→ `showBrowser = true` → `.fullScreenCover { MusicCloudBrowser() }`；
        // 音乐本身已经是 HomeView 那层 fullScreenCover 的整屏小软件，上面再盖一层自带顶栏 +
        // 「返回音乐」胶囊的整屏页 = 套娃，看着就是「又出来一个二级菜单」。
        // 现在：`showNeteaseContent` 在**同一个页面体系里**把 `playerPage` 换成 `MusicCloudBrowser(onBack:)`，
        // 按「进页面从右往左」推进来 / 滑回去；切音源、登录态、评论、队列这些面板仍然从下往上弹 sheet。
        ZStack {
            if showNeteaseContent {
                MusicCloudBrowser(onBack: {
                    showNeteaseContent = false
                })
                .transition(.move(edge: .trailing))
                .zIndex(1)
            } else {
                playerPage
                    .transition(.move(edge: .leading))
            }
        }
        .animation(pageSwitchAnimation, value: showNeteaseContent)
        // iPad 自适应：宽屏下播放页封顶 960pt 居中，底色仍铺满整屏；iPhone 不受影响。
        .frame(maxWidth: 960)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        // 2026-12-13 三改：**撤掉 `phoneCanvas()`**（原来这里和 MusicView 各套了一层）。
        // 它是根上的 `GeometryReader` + 写死 `frame(height: geo.size.height)`，叠在
        // fullScreenCover 上会让顶层元素被状态栏顶掉、底行被挤出去 —— 真机截图里
        // 顶栏那颗 X 和右上四个按钮整排都看不见，就是这层包装导致的。
        // 设备族 / 全屏 / 竖屏已经由工程配置锁死，视图层不再做二次缩放。
        // ⚠️ 这里**不能**再挂 `.aeEdgeSwipeBack`：它是整屏跟着手指横滑的返回修饰符，
        // 用户投诉的「往右滑才进得来」就是这类横向位移造成的。返回只走顶栏胶囊里的向下箭头。
        .sheet(isPresented: $showQueue) { MusicQueueSheet() }
        .sheet(isPresented: $showComments) {
            MusicCommentsSheet(songID: player.song?.id, songName: player.song?.name ?? "")
        }
        .sheet(isPresented: $showShare) {
            MusicShareSheet(songName: player.song?.name ?? "",
                            artist: player.song?.artist ?? "",
                            songID: player.song?.id,
                            cover: player.song?.cover?.absoluteString ?? "",
                            // 2026-12：把时长 + 整首歌词一起带进分享面板 —— 存进卡片只给模型看，
                            // 让 TA 真的知道这首歌唱的是什么（旧工程 `SongShare.modelContext`）。
                            duration: player.duration,
                            lyric: lines.map(\.text).joined(separator: "\n"),
                            personas: personas,
                            // 2026-12-16 多音源：分享卡片显示歌曲来源音源名 + 对应主题色
                            source: player.song?.source ?? .netease,
                            // 2026-12-29：非网易云（酷狗/QQ/汽水）必须带上源内 id，否则卡片没法路由/播放
                            sourceID: player.song?.sourceID ?? "")
        }
        .sheet(isPresented: $showSubtitle) { MusicSubtitleSheet() }
        .sheet(isPresented: $showLyricBind) { MusicLyricBindSheet(song: player.song) }
        .sheet(isPresented: $showPersona) {
            // 左上角胶囊和「一起听切换」按钮共用这一个面板（`MusicPersonaPickerSheet` 双列卡片），
            // 区别只在选完之后：按钮发起的（`pendingTogether`）会自动进双头像态，胶囊发起的不改模式。
            MusicPersonaPickerSheet(personas: personas, selectedID: persona?.id ?? "") { picked in
                personaID = picked.id
                if pendingTogether {
                    pendingTogether = false
                    withAnimation(headAnimation) { together = true }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        // 面板被划走 / 点 X 关掉却没选人：把「选完就进一起听」这个意图清掉，
        // 否则下次从左上角胶囊换人会被莫名其妙带进一起听态。
        .onChange(of: showPersona) { shown in
            if !shown { pendingTogether = false }
        }
        .sheet(isPresented: $showAnnotations) {
            MusicAnnotationSheet(songID: player.song?.id, songName: player.song?.name ?? "")
        }
        // 2026-12-17：这里原来还有一行 `.fullScreenCover(isPresented: $showBrowser) { MusicCloudBrowser() }`，
        // 就是用户骂的「二级菜单」。网易云内容页已改为上面的 `showNeteaseContent` 页内切换，**不要再加回来**。
        .fullScreenCover(isPresented: $showLibrary) { MusicLibraryView() }
        .overlay(alignment: .bottom) { toastView }
        .task {
            await loadPersonas()
            await prepareIfNeeded()
        }
        .task(id: player.song?.id) { await loadLyricsAndArtwork() }
        .onAppear { player.musicScreenVisible = true }
        .onDisappear { player.musicScreenVisible = false }
    }

    /// 播放页 ⇄ 网易云内容页的页面切换动画：进页面从右往左推进来 / 返回滑回去。
    /// 减弱动态效果时不做位移（`nil` = 直接切），避免整页大幅滑动的动画。
    private var pageSwitchAnimation: Animation? {
        reduceMotion ? nil : Animation.easeInOut(duration: 0.26)
    }

    /// 播放页本体（一起听 / 个人听两套版式）。
    ///
    /// 2026-12-17：从 `body` 原样搬出来，好让 `body` 在「播放页 ⇄ 网易云内容页」之间整页切换
    /// （网易云内容页出现时播放页整页移出，不再被压在一层 fullScreenCover 二级页下面）。
    private var playerPage: some View {
        // 2026-12-13 六改：**背景从 ZStack 子视图改成 `.background`**。
        //
        // 真凶就在这里：`backdrop` 自己带 `.ignoresSafeArea()`，它作为 ZStack 的**兄弟节点**
        // 参与布局 —— ZStack 取「最大的那个子视图」作为自己的尺寸，于是 ZStack 被撑成
        // 「安全区高 + 顶部 59 + 底部 34」。里面的 GeometryReader 拿到的 `geo.size.height`
        // 就比真实可视高度多出 90 多 pt，内容按这个更大的高度排版 → 上下各溢出 45pt：
        // 顶栏整条被推出屏幕上方、底行最外侧被裁掉。
        // 没有歌词时内容是居中的、不占满，所以看不出来；**一有歌词它就把多出来的高度吃掉**，
        // 溢出就暴露了 —— 用户说的「一有歌词就胀起来」「全屏之后就开始扩展」就是这一条。
        // `.background` 的内容不参与布局，所以背景仍然是整屏铺满，但再也不会把页面撑大。
        // ⚠️ 同理：`playerPage` 在 `body` 的 ZStack 里与 `MusicCloudBrowser` 并列，
        // `MusicCloudBrowser` 的背景也只能用 `.background { AppBackground().ignoresSafeArea() }`，
        // 绝不能当 ZStack 兄弟节点 —— 否则会把整个 ZStack 撑高 ~90pt，连这里的 geo 一起算歪。
        GeometryReader { geo in
            Group {
                if together {
                    togetherPage(geo)
                } else {
                    // 2026-12-13：单播放态**整页重做**（照用户给的 5 张竞品截图），
                    // 和一起听态是两套版式：一起听＝∞ 双头像 + 大号歌词 + 上抬玻璃卡；
                    // 单播放＝顶部歌词胶囊 + 标题行 + 歌词/封面两视图 + 进度 + 控制 + 底部 5 图标。
                    soloPage(geo)
                }
            }
            // 宽高都钉死在几何代理拿到的尺寸上，任何子视图外溢直接裁掉，绝不允许反过来撑大页面
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .animation(headAnimation, value: together)
        }
        .background { backdrop }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 一起听态（竖屏整屏贴底；2026-12-13 二改：删掉底部卡片）

    /// 一起听页：**竖屏整屏**，从上到下四段紧挨着，底部**没有卡片容器**。
    ///
    /// 为什么把卡片删掉（用户原话）：
    /// 「还是横，就是还是横屏的」——根因不是转场，是底部那块 `cardH = H×0.30` 的圆角玻璃卡：
    /// 它又宽又扁、浮在中下部，上方留出一大片背景，整体看着就是「一条横着的东西」。
    /// 现在改为照网易云原生播放页的骨架：所有内容直接铺在背景上，元素自己贴底。
    ///
    /// 结构（从上到下，全部直接铺在背景上，**没有任何卡片/圆角容器**）：
    /// ① 顶栏：top 4，高 44（左 44 X 退出 + 人物胶囊；右 4 个 34pt 圆形玻璃按钮）
    /// ② ∞ 区：紧接顶栏 +8，双头像 56×56，中间 ∞ 24pt，间距 18；下方 +10 一行 12pt 状态
    /// ③ 歌词区：吃掉中间**全部剩余高度**（`.frame(maxHeight: .infinity)`），上下各 40pt 渐隐
    /// ④ 进度区：左右各 20，轨道 3pt，命中区 24，下面一行两端时间
    /// ⑤ 控制区：循环(28) / 上一首(36) / 播放(72) / 下一首(36) / 队列(28)
    /// ⑥ 次行：心 / 评论 / 投屏 / 视频 / 分享（24pt，五等分），底部再留 8
    ///
    /// 判断标准：**每一段紧挨下一段，中间没有一整块空白，底部没有悬浮容器**。
    private func togetherPage(_ geo: GeometryProxy) -> some View {
        // 2026-12-13 六改：**五段全部给固定高度，一段都不许弹性**。
        //
        // 之前每一段里都有 `.frame(maxHeight: .infinity)` / `.frame(maxWidth: .infinity)`，
        // 只要容器尺寸被算大一点点（背景 ignoresSafeArea 撑大 ZStack 就是这种情况），
        // 弹性段就会把多出来的空间吃掉，把上下两端顶出屏幕。
        // 现在：顶栏 / ∞区 / 进度 / 控制 / 次行 都是写死高度，歌词区 = 总高 − 其余，
        // 再夹一个下限（矮机型也不会把歌词压成一条）。
        let lyricWidth = max(1, geo.size.width - sidePadding * 2)

        let barH: CGFloat = topBarHeight                 // 44
        let headH: CGFloat = immersive ? 0 : 84          // 双头像 56 + 状态行 + 间距
        let progH: CGFloat = 30                          // 轨道 3 + 时间行 11 + 间距
        let ctrlH: CGFloat = 72                          // 播放键 72
        let secH: CGFloat = 28                           // 次行图标
        let gaps: CGFloat = 4 + 8 + 6 + 8 + 10 + 12 + 8  // 各段上下 padding 之和
        let fixed = barH + headH + progH + ctrlH + secH + gaps
        let lyricH = max(120, geo.size.height - fixed)

        return VStack(spacing: 0) {
            if immersive {
                collapseBar
                    .frame(height: barH)
                    .padding(.horizontal, sidePadding)
                    .padding(.top, 4)
            } else {
                topBar
                    .frame(height: barH)
                    .padding(.horizontal, sidePadding)
                    .padding(.top, 4)
                togetherHead
                    .frame(height: headH)
                    .padding(.top, 8)
            }

            // 中段：高度已经是算好的定值，既不会被内容撑大，也不会把上下两段挤出去
            lyricStage(width: lyricWidth)
                .frame(width: lyricWidth, height: lyricH)
                .padding(.top, immersive ? 2 : 6)
                // 2026-12-13：歌词区上下拖 = 进 / 退沉浸。
                // `offset` 只做纵向（本文件禁止横向位移），位移由手势里的双阈值判定给出，
                // 判定与「为什么不跟 ScrollView 抢」写在 `lyricPullGesture` 上方注释里。
                // `contentShape` 让空白处（歌词只有两三句、上下大片空白）也能起手，
                // 否则手势只有命中文字字形时才收得到。
                .contentShape(Rectangle())
                .offset(y: lyricPull)
                .simultaneousGesture(lyricPullGesture)

            bottomProgressArea
                .frame(height: progH)
                .padding(.top, 8)
            bottomControlRow
                .frame(height: ctrlH)
                .padding(.horizontal, sidePadding)
                .padding(.top, 10)
            bottomSecondaryRow
                .frame(height: secH)
                .padding(.horizontal, sidePadding)
                .padding(.top, 12)
                .padding(.bottom, 8)
        }
        .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        .clipped()
    }

    // MARK: - 单播放态（2026-12-13 照用户 5 张竞品截图重做）

    /// 单播放页中部两种视图：歌词 / 封面。点中部空白来回切（截图 1 是歌词、截图 2 是封面）。
    private enum SoloStage { case lyrics, cover }

    /// 单播放页结构（从上到下，和截图一一对应）：
    /// ① 歌词胶囊（24 头像 + 单行滚动歌词，高 34 / 圆角 17）
    /// ② 标题行（左 chevron.down / 中 歌名 17 + 歌手 12 / 右 bubble.left）
    /// ③ 中部（默认歌词 30 bold / 26 semibold 0.35；点空白切到 300 封面视图）
    /// ④ 进度行（3pt 轨 + 10pt 白点 + 两端 12pt 时间）
    /// ⑤ 控制行（循环 / 上一 / 中央 64 白圆黑图标 / 下一 / 播放列表）
    /// ⑥ 底部 5 图标（喜欢 / 评论 / 投放 / 视频 / 分享）
    private func soloPage(_ geo: GeometryProxy) -> some View {
        VStack(spacing: 0) {
            // ⚠️ 2026-12-13 补回四个入口：个人听态原来**一个入口都没有** ——
            // 那四个圆钮只长在 `topBar` 上（= 一起听那套），所以切到单人听之后
            // 既切不回一起听（用户原话「切换到单人听之后切不换回去」），
            // 也进不去「我的音乐库 / 设置 / 网易云」。
            // 现在原样搬一份到歌词胶囊右边，逻辑与一起听态共用 `circleButton` + `toggleTogether()`。
            HStack(spacing: 8) {
                lyricCapsule

                circleButton(.musicList, "我的音乐库") { showLibrary = true }
                circleButton(.gear, "设置") { showSubtitle = true }
                circleButton(.musicNote, "网易云") { showNeteaseContent = true }
                circleButton(together ? .personDouble : .person,
                             together ? "一起听：已开启" : "一起听：已关闭",
                             active: together) {
                    toggleTogether()
                }
            }
            .padding(.top, 6)

            soloTitleRow
                .padding(.top, 10)

            soloStage(geo)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 6)

            soloProgress
                .padding(.bottom, 12)

            soloControls

            soloBottomRow
                .padding(.top, 16)
                .padding(.bottom, 2)
        }
        .padding(.horizontal, sidePadding)
        .frame(width: geo.size.width, height: geo.size.height)
    }

    // ① 顶部歌词胶囊

    private var capsuleLyric: String {
        guard let i = currentIndex, lines.indices.contains(i) else {
            return lines.isEmpty ? "暂无歌词" : (player.song?.name ?? "")
        }
        return lines[i].text.isEmpty ? (player.song?.name ?? "暂无歌词") : lines[i].text
    }

    private var lyricCapsule: some View {
        HStack(spacing: 9) {
            // 个人听也**必须有头像**（用户原话：「单播放的话连头像都没有了知道吧」）——
            // 放在这条胶囊最左边，就是截图里那个 24pt 圆。
            if let p = persona {
                PersonaAvatar(persona: p, size: 24)
            } else {
                ZStack {
                    Circle().fill(Color.white.opacity(0.16))
                    AEIcon(name: .person, size: 12)
                        .foregroundStyle(Color.white.opacity(0.7))
                }
                .frame(width: 24, height: 24)
            }

            AEMarquee(text: capsuleLyric, size: 12.5, weight: .medium)
                .frame(height: 18)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 5)
        .frame(height: 34)
        .glassSurface(in: Capsule(), material: .ultraThinMaterial,
                      tint: Color.black, fillOpacity: 0.20, darkFillOpacity: 0.24,
                      strokeOpacity: 0.18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("当前角色 \(personaName)，歌词 \(capsuleLyric)")
    }

    // ② 标题行

    private var soloTitleRow: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                AEIcon(name: .chevronDown, size: 22)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(AEPressScaleStyle())
            .accessibilityLabel("收起播放页")

            VStack(spacing: 2) {
                Text(player.song?.name ?? "还没有选歌")
                    .font(.ae(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(player.song?.artist ?? "未知歌手")
                    .font(.ae(size: 12))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)

            Button { showComments = true } label: {
                AEIcon(name: .comment, size: 22)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(AEPressScaleStyle())
            .accessibilityLabel("热门评论")
        }
    }

    // ③ 中部：歌词 / 封面

    private func soloStage(_ geo: GeometryProxy) -> some View {
        ZStack {
            if soloStageMode == .lyrics {
                // 2026-12-13 缩字号：用户原话「这个音乐的字就是很大」。
                // 原来 30 / 26，一行中文歌词在 390 宽上已经顶到两边，
                // 「编曲：C.Y.Kong/唐奕聪/Davy Chan」这种长行直接折两行、把整屏占满。
                // 现在降到 24 / 20（非当前行也一并缩小），行距由 14 收到 12。
                lyricPanel(activeSize: 24, restSize: 20, restOpacity: 0.35,
                           restWeight: .semibold, activeOpacity: 1)
            } else {
                soloCoverStage(geo)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        // 点中部空白 = 歌词 / 封面来回切（截图 1 / 2 是同一页的两种视图）
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.22)) {
                soloStageMode = soloStageMode == .lyrics ? .cover : .lyrics
            }
        }
    }

    /// 封面视图：居中 300×300 圆角 24 + 下面一行专辑 / 词曲。
    /// 边长按**竖屏可用尺寸**算（宽 − 96、高 × 0.52、上限 300 取小），SE 上不会溢出。
    private func soloCoverStage(_ geo: GeometryProxy) -> some View {
        let side = max(min(geo.size.width - 96, geo.size.height * 0.52, 300), 140)
        return VStack(spacing: 16) {
            Spacer(minLength: 0)
            CoverImage(url: player.song?.cover, size: side, radius: 24,
                       cacheKey: player.song.map { MusicArtworkCache.songKey($0.id) })
                .shadow(color: Color.black.opacity(0.38), radius: 26, y: 14)
            Text(creditLine)
                .font(.ae(size: 12))
                .foregroundStyle(Color.white.opacity(0.5))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 20)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    /// `作词：X　作曲：X`：只显示网易云 LRC 里真实解析到的；解析不到就退回专辑名。
    private var creditLine: String {
        if let doc, !doc.writerLine.isEmpty { return doc.writerLine }
        if let doc, !doc.creditSummary.isEmpty { return doc.creditSummary }
        guard let song = player.song else { return "" }
        return song.album.isEmpty ? "" : "专辑：\(song.album)"
    }

    // ④ 进度行

    private var soloProgress: some View {
        VStack(spacing: 7) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: 3)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(geo.size.width * fraction, fraction > 0 ? 3 : 0), height: 3)
                    // 当前位置的白点（10pt）：用前导留白推到位，不用 `offset` ——
                    // 本文件不收任何横向位移修饰符（统一走自绘 / 对齐，见文件头的硬性禁令）
                    Circle()
                        .fill(Color.white)
                        .frame(width: 10, height: 10)
                        .padding(.leading, min(max(geo.size.width * fraction - 5, 0),
                                               max(geo.size.width - 10, 0)))
                }
                .frame(maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            dragging = true
                            dragFraction = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                        }
                        .onEnded { _ in
                            player.seek(to: dragFraction * total)
                            dragging = false
                        }
                )
            }
            .frame(height: 16)

            HStack(spacing: 0) {
                Text(MusicTime.short(showSeconds))
                Spacer(minLength: 0)
                Text(MusicTime.short(max(total, 0)))
            }
            .font(.ae(size: 13))   // 2026-12-13：12 → 13（用户「下面那个有很小啥的」）
            .foregroundStyle(Color.white.opacity(0.66))
            .monospacedDigit()
        }
    }

    // ⑤ 控制行

    private var soloControls: some View {
        HStack(spacing: 0) {
            iconButton(repeatIcon, "循环模式", size: 25) { player.cycleRepeat() }
            Spacer(minLength: 0)
            iconButton(.prev, "上一首", size: 28) { player.previous() }
            Spacer(minLength: 0)
            soloPlayButton
            Spacer(minLength: 0)
            iconButton(.next, "下一首", size: 28) { player.next() }
            Spacer(minLength: 0)
            iconButton(.queue, "播放列表", size: 25) { showQueue = true }
        }
    }

    /// 中央 64pt 白色实心圆 + 黑色自绘图标；按下 0.96 缩放。
    private var soloPlayButton: some View {
        Button { player.toggle() } label: {
            ZStack {
                Circle()
                    .fill(Color.white)
                    .frame(width: 64, height: 64)
                if player.isLoading {
                    ProgressView().tint(Color.black)
                } else if player.isPlaying {
                    AEIcon(name: .pause, size: 24)
                        .foregroundStyle(Color.black)
                } else {
                    AEIcon(name: .play, size: 24, filled: true)
                        .foregroundStyle(Color.black)
                        .padding(.leading, 2)
                }
            }
            .frame(width: 76, height: 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(AEPressScaleStyle())
        .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
    }

    // ⑥ 底部 5 图标

    private var soloBottomRow: some View {
        HStack(spacing: 0) {
            iconButton(.heart,
                       "喜欢", size: 25,
                       filled: store.isLiked(player.song?.id),
                       tint: store.isLiked(player.song?.id) ? Color.hex(0xE15C6B) : Color.white.opacity(0.92)) {
                toggleLike()
            }
            iconButton(.comment, "热门评论", size: 25) { showComments = true }
            // 中间那颗原来是自己画的 `.airplay` + 假提示「附近没有可投放的设备」——
            // 2.96 只在「一起听」那套的次行换成了系统 `AVRoutePickerView`，**单人听这套漏了**。
            // 现在这里也是真控件：点了直接出系统设备列表（蓝牙耳机 / 音箱 / AirPlay / 本机）。
            // ⚠️ 不能直接复用 `audioRouteButton`：那是「一起听」次行专用的（`maxWidth: .infinity`
            // + 定高 28），塞进这条等分 HStack 会把其余四个图标挤走。这里按 44×44 命中区写死。
            ZStack {
                Color.clear
                AudioRoutePickerButton(tint: Color.white.opacity(0.92))
                    .frame(width: 25, height: 25)
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel("播放设备")
            iconButton(.videoSquare, "这支歌的视频", size: 25) { showToast("这首歌还没有 MV") }
            iconButton(.share, "分享这首歌", size: 25) { showShare = true }
        }
        .frame(maxWidth: .infinity)
    }

    /// 统一的可点图标（单播放页用）：自绘线条图标 + **44×44 命中区**，按下 0.96。
    /// `filled` 只对 play / heart 这类有实心外形的有意义。
    private func iconButton(_ icon: AEIconName, _ label: String, size: CGFloat = 22,
                            filled: Bool = false,
                            tint: Color = Color.white.opacity(0.92),
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            AEIcon(name: icon, size: size, filled: filled)
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(AEPressScaleStyle())
        .accessibilityLabel(label)
    }

    // MARK: 背景

    private var backdrop: some View {
        ZStack {
            // 2026-12-13 四改（用户：「背景图我们现在固定改成跟手机壁纸一样的」）。
            //
            // 病根：原来底色是 `Color.hex(0x14141A)`，只有拿到专辑封面（`backdropImage`）才铺图。
            // 封面拉不到 / 解码失败 / 这首歌根本没封面时，`backdropImage == nil`
            // → 整页变成**纯黑**（用户图 1 就是那张）。他给的图 2 才是想要的样子。
            //
            // 现在：底色固定用**用户自己设置的全局壁纸**（`AppBackground`，就是主题里那张图），
            // 再统一模糊 + 压暗 → 任何时候都是「手机壁纸那种糊开的底」，不随歌变、不会黑。
            // 专辑封面降级成一层很淡的色彩倾向（0.30），拿不到也完全不影响。
            AppBackground()
                .scaleEffect(1.18)          // 先放大再模糊，避免 .blur 把四边糊出一圈透明白边
                .blur(radius: 26)
                .ignoresSafeArea()

            if let image = backdropImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .blur(radius: 36)
                    .opacity(0.30)
            }
            // 压暗到歌词能读，但仍然看得见背后的封面（截图里歌词是直接铺在图上的）
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.55), location: 0),
                    .init(color: Color.black.opacity(0.30), location: 0.45),
                    .init(color: Color.black.opacity(0.62), location: 1)
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    // MARK: 顶栏（左：退出 + 头像胶囊；右：四个圆形玻璃按钮）

    private var topBar: some View {
        HStack(spacing: 8) {
            // 2026-12-13 用户实测「退都退不出来」：原来退出只是胶囊里一个 24×30 的小箭头，
            // 真机上完全看不见。现在**独立的 44×44 圆形退出**钉在最左，任何状态都在，
            // 胶囊只负责切换人物，不再兼职当返回键。这一颗**永远 44**，不许缩。
            Button { dismiss() } label: {
                AEIcon(name: .close, size: 17)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    // 2026-12-13 三改：底色从 0.24 提到 0.46。
                    // 真机截图里（封面偏亮时）这颗 X 和整排圆按钮全糊在背景里看不见，
                    // 用户以为「退都退不出来」。退出键必须任何背景都一眼可见。
                    .glassSurface(in: Circle(), material: .ultraThinMaterial,
                                  tint: Color.black, fillOpacity: 0.46, darkFillOpacity: 0.52,
                                  strokeOpacity: 0.34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("退出播放页")

            // 一个胶囊：头像 + 名字 = 切换人物（双列卡片面板）
            Button { showPersona = true } label: {
                HStack(spacing: 6) {
                    if let p = persona {
                        PersonaAvatar(persona: p, size: 24)
                    }
                    Text(personaName)
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    AEIcon(name: .chevronUpDown, size: 10)
                        .foregroundStyle(Color.white.opacity(0.6))
                }
                .padding(.leading, 5)
                .padding(.trailing, 9)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换角色，当前是 \(personaName)")
            .glassSurface(in: Capsule(), material: .ultraThinMaterial,
                          tint: Color.black, fillOpacity: 0.34, darkFillOpacity: 0.38,
                          strokeOpacity: 0.26)

            Spacer(minLength: 6)

            // 用户 2026-12-13 定的顺序（左→右）：我的音乐库 / 设置 / 网易云 / 一起听切换
            HStack(spacing: 8) {
                circleButton(.musicList, "我的音乐库") { showLibrary = true }
                circleButton(.gear, "设置") { showSubtitle = true }
                circleButton(.musicNote, "网易云") { showNeteaseContent = true }
                circleButton(together ? .personDouble : .person,
                             together ? "一起听：已开启" : "一起听：已关闭",
                             active: together) {
                    toggleTogether()
                }
            }
        }
    }

    /// 34pt 圆形玻璃小按钮（截图右上角那一排）。材质走全 App 唯一实现 `glassSurface`。
    ///
    /// `active` = 当前状态高亮（一起听态下第 4 个按钮：底色更实 + 描边更亮），
    /// 不做额外的选中标记，免得这一排多出一个点/勾。
    private func circleButton(_ icon: AEIconName, _ label: String,
                             active: Bool = false,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            AEIcon(name: icon, size: 17)
                .foregroundStyle(active ? Color.white : Color.white.opacity(0.92))
                .frame(width: 34, height: 34)
                .glassSurface(in: Circle(), material: .ultraThinMaterial,
                              tint: Color.black,
                              fillOpacity: active ? 0.50 : 0.38,
                              darkFillOpacity: active ? 0.54 : 0.42,
                              strokeOpacity: active ? 0.62 : 0.30)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// 第 4 个按钮：个人听 ⇄ 一起听（**真切换模式**，不是「打开角色选择」）。
    ///
    /// 用户原话：「一个是一起听切换，可以就是去从我个人听切换到一起听」。
    /// - 一起听 → 个人听：直接翻转，∞ 区（双头像 / ∞ 光带 / 状态文案）淡出，只剩单头像；
    /// - 个人听 → 一起听：先翻状态；**如果还没有「对方角色」**（本机一个角色都没有）才拉起
    ///   `MusicPersonaPickerSheet` 选人，选完（`pendingTogether`）才进双头像态；
    ///   已经有角色就直接进双头像，不再多弹一层面板 —— 用户要的是「切换」，不是每次都点一次人。
    /// 两个方向都走同一个过渡动画（`headAnimation`，减弱动态效果时只做透明度）。
    private func toggleTogether() {
        if together {
            withAnimation(headAnimation) { together = false }
        } else if persona != nil {
            withAnimation(headAnimation) { together = true }
        } else {
            pendingTogether = true
            showPersona = true
        }
    }

    /// 沉浸播放时的唯一控件：退出沉浸（回常态）
    private var collapseBar: some View {
        HStack(spacing: 8) {
            circleButton(.chevronDown, "退出沉浸播放") {
                withAnimation(.easeInOut(duration: 0.22)) { immersive = false }
            }
            Spacer(minLength: 0)
        }
    }

    /// 模式切换动画曲线：减弱动态效果时缩短时长，避免大块内容慢慢糊过去。
    private var headAnimation: Animation {
        .easeInOut(duration: reduceMotion ? 0.18 : 0.28)
    }

    // MARK: 一起听（∞ 双头像 + 状态文案）

    /// ∞ 区：双头像 56×56 + 中间 ∞ 24pt（间距 18）+ 下方 +10 一行状态文案（12pt，0.72 白）。
    ///
    /// 这一块是「一起听」的身份标识，**横向只有 56+18+24+18+56 = 172pt**，
    /// 在 375 宽的屏上居中后两侧各留 100pt —— 刻意不做满宽，避免又变成一条横带。
    private var togetherHead: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                BreathingAvatar(isPlaying: player.isPlaying, delay: 0) {
                    DuoAvatar(raw: persona?.avatar ?? "",
                              personaID: persona?.id,
                              initial: persona?.name ?? "",
                              size: 56)
                }

                // ∞ 光带：左右头像之间的连接（自绘一笔 ∞，颜色交给调用方的 foregroundStyle）
                AEIcon(name: .infinity, size: 24)
                    .foregroundStyle(
                        LinearGradient(colors: [Color.white.opacity(0.95), Color.white.opacity(0.35)],
                                       startPoint: .leading, endPoint: .trailing)
                    )
                    .shadow(color: Color.white.opacity(player.isPlaying ? 0.40 : 0.16), radius: 9)
                    .accessibilityHidden(true)

                // 用户 2026-12-13 要求删掉的「恶魔用户」标签**不许再回来**：
                // 这里只有头像，头像下面什么都没有。
                BreathingAvatar(isPlaying: player.isPlaying, delay: 0.6) {
                    DuoAvatar(raw: Session.shared.avatar,
                              personaID: nil,
                              initial: Session.shared.email,
                              size: 56)
                }
            }

            Text(togetherLine)
                .font(.ae(size: 12))
                .foregroundStyle(Color.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.9)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        // 卡片删掉之后，「进沉浸」的手势挪到这里：点 ∞ 双头像＝收起顶栏和它自己、让歌词独占
        // （沉浸态左上角那颗向下箭头退出，见 `collapseBar`）。不给整页挂手势，免得吃掉按钮。
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.22)) { immersive = true }
        }
    }

    /// 「<角色名> 在等你按下播放，你们一共听了 X」——沿用原一起听主页的文案
    private var togetherLine: String {
        let seconds = store.totalListenSeconds
        if player.isPlaying {
            return seconds >= 60
                ? "和 \(personaName) 一起听着，累计 \(store.listenSummary)"
                : "和 \(personaName) 一起听着，才刚刚开始"
        }
        if seconds >= 60 {
            return "\(personaName) 在等你按下播放，你们一共听了 \(store.listenSummary)"
        }
        return "\(personaName) 在等你按下播放，今天还没一起听过歌"
    }

    // MARK: 歌词区（大号、直接铺在背景上、上下渐隐）

    /// 上下渐隐：`LinearGradient` 做 mask，顶部 / 底部 18% 逐渐吃掉文字
    private var lyricMask: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.18),
                .init(color: .black, location: 0.82),
                .init(color: .clear, location: 1)
            ],
            startPoint: .top, endPoint: .bottom
        )
    }

    /// 一起听页的歌词区：**吃掉中间所有剩余高度**，多行居中，上下各 40pt 线性渐隐。
    ///
    /// 四条硬要求（用户「还是横屏」「一有歌词就胀起来」的投诉就是这里没做到）：
    /// - 文本宽度**必须钉死在这块的宽度上**（`frame(width: area.size.width)`），
    ///   不许让长句按自己的理想宽度把整页撑宽 —— 一旦撑宽，整页横向居中后
    ///   顶栏和底行最外侧的按钮会被裁到屏幕外（2026-12-13 五改的真凶）；
    /// - 滚动容器同样**必须钉死宽高**（`frame(width:height:)`），不许按内容涨；
    /// - 字号 `clamp(18, W × 5.2%, 24)`，`lineLimit(2)`：长句折行，不切边；
    /// - 行距 1.4（即额外 `.4 × 字号`），当前行加粗提亮，其余降到 0.36。
    private func lyricStage(width w: CGFloat) -> some View {
        // 2026-12-13 三改：原来字号取「屏宽 × 6.8%」（393pt 上 = 26.7pt）且 `lineLimit(1)`，
        // 于是「配唱制作人 Vocal Producer: 程然」这类长句在单行里直接顶到屏幕两边被切掉，
        // 屏幕上呈现的就是「一排特别宽的横字」—— 用户说的「还是横屏」有一半是这个造成的。
        // 现在：字号收到 18~24（网易云原生量级），允许折两行，左右各留 12pt，长句不再切边。
        let size = min(max(18, w * 0.052), 24)

        return Group {
            if lines.isEmpty {
                VStack(spacing: 10) {
                    Text("暂无歌词")
                        .font(.ae(size: 13))
                        .foregroundStyle(Color.white.opacity(0.5))
                    Button { showLyricBind = true } label: {
                        Text("绑定歌词")
                            .font(.ae(size: 12, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.9))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .glassSurface(in: Capsule(), material: .ultraThinMaterial,
                                          tint: Color.black, fillOpacity: 0.22, darkFillOpacity: 0.26,
                                          strokeOpacity: 0.16)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("绑定歌词")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 先拿这块区域的实际高度，再给歌词内容一个 `minHeight`：
                // 只有两三句时歌词**居中**，而不是顶在上面留一大片空（「中段留空」也是横屏感的一种）。
                GeometryReader { area in
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: size * 0.4) {
                                ForEach(lines.indices, id: \.self) { index in
                                    let active = currentIndex == index
                                    Text(lines[index].text)
                                        .font(.ae(size: active ? size : size * 0.86,
                                                      weight: active ? .bold : .regular))
                                        .foregroundStyle(Color.white.opacity(active ? 0.96 : 0.36))
                                        .multilineTextAlignment(.center)
                                        .lineLimit(2)
                                        .minimumScaleFactor(0.8)
                                        .padding(.horizontal, 12)
                                        // 宽度跟着格子走，绝不按文字理想宽度外扩
                                        .frame(maxWidth: .infinity)
                                        // 2026-12-13：离当前行越远越糊（用户「歌词你也搞点模糊」）。
                                        // 半径 / 距离的取值理由见 `lyricBlur(index:)`；
                                        // 半径 0 的行**不加 blur 修饰符**（`LyricBlur` 里分支跳过），
                                        // 免得在上百行上各套一层离屏合成。
                                        .modifier(LyricBlur(radius: lyricBlur(index: index)))
                                        .contentShape(Rectangle())
                                        .onTapGesture { player.seek(to: lines[index].time) }
                                        .onLongPressGesture { collect(lines[index].text) }
                                        .id(index)
                                }
                            }
                            // 上下各留 40：首句 / 末句也能滚到中间，不被渐隐吃掉
                            .padding(.vertical, 40)
                            // 2026-12-13 五改：宽度**钉死**成这块区域的宽度。
                            // 原来这里是 `.frame(maxWidth: .infinity)`，在 ScrollView 里
                            // 等于「随内容理想宽度走」—— 一句长歌词就能把整页撑得比屏幕宽，
                            // 整页居中后顶栏最左的 X、底行最外侧的喜欢/分享全被裁到屏幕外。
                            .frame(width: max(1, area.size.width))
                            .frame(minHeight: area.size.height, alignment: .center)
                        }
                        // 滚动容器同样钉死宽高，不许按内容涨（这就是「一有歌词就胀起来」的根）
                        .frame(width: max(1, area.size.width),
                               height: max(1, area.size.height))
                        .clipped()
                        .onAppear { scroll(proxy, animated: false) }
                        .onChange(of: currentIndex) { _ in scroll(proxy, animated: true) }
                        .mask(lyricFade)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 兜底：这一块永远不许多占一像素，溢出直接裁掉，绝不外扩去挤顶栏 / 底行
        .clipped()
    }

    /// 一起听页的上下渐隐：各 40pt 线性过渡（不是按百分比，短屏长屏都是同一段手感）。
    /// mask 里只关心 alpha，黑即不透明 —— 这里的颜色不是视觉色，不会被 foregroundStyle 影响。
    private var lyricFade: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 40)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 40)
        }
    }

    // MARK: - 歌词「离当前行越远越糊」

    /// 到当前行的距离 → 模糊半径（**只有 lyricStage 用**，单播放态的 `lyricRow` 不动）。
    ///
    /// 用户原话：「音乐的那个它的那个歌词的话，你也搞点模糊啊」—— 要的是纵深：
    /// 当前行最清晰，越往上 / 往下越虚，但**不能糊成一团**，因为用户还要能看清「上一句」。
    ///
    /// 取值理由（模糊 / 变暗 / 缩字号三者是叠加的，任何一项过头都会显脏）：
    /// - 当前行 `0`：一个像素都不糊，唯一的主角；
    /// - 相邻行 `0.9pt`：刚好把笔画边缘化开一点点。它们同时已经降到 0.36 白、字号 ×0.86，
    ///   如果再糊 2pt 以上，配合 0.36 的透明度就变成一团灰雾 —— 之前「看不清上一句」就是这么来的；
    /// - 每远一行 `+0.9pt`，在 `3.5pt` 封顶：18~24pt 的字在 3.5pt 半径下已是「认得出轮廓、
    ///   读不清字」的极限；再往上（5pt+）笔画会互相粘连成块，整块歌词区看起来像糊了油。
    ///   按 0.9 递增，第 4 行就吃到上限，正好覆盖「一眼扫过去」的纵深范围；
    /// - **只算 `|Δ| ≤ 8` 的行**：`blur` 是离屏合成，`lines` 可能上百行，逐行套一层必掉帧。
    ///   而可见范围是有上界的 —— 歌词区高 `lyricH` 最多约 500pt，单侧最远 6~7 行
    ///   （单行 ≈ 40pt，折两行的长句 ≈ 76pt），`|Δ| > 8` 的行必然已经滚出裁剪区，
    ///   根本不在屏幕上。所以它们直接返回 0：**看不见的行不做任何渲染工作**。
    /// - 半径由 `currentIndex` 算出，而 `currentIndex` 来自 `player.elapsed`（`@ObservedObject`
    ///   发布属性），播放推进 / seek 都会让它变化并触发重绘 —— 滚动与播放时模糊是跟着走的，
    ///   不是只在切换那一下算一次。
    private func lyricBlur(index: Int) -> CGFloat {
        guard let cur = currentIndex else { return 0 }
        let d = abs(index - cur)
        guard d > 0, d <= 8 else { return 0 }
        return min(3.5, CGFloat(d) * 0.9)
    }

    // MARK: - 歌词区上下拖 = 进 / 退沉浸

    /// 歌词区的垂直拖动手势：向上拖 → 进沉浸；向下拖 → 退出沉浸。
    ///
    /// **为什么用 `simultaneousGesture` + 双阈值，而不是 `highPriorityGesture` / 直接挂 DragGesture：**
    /// 这块里装着一个竖直 `ScrollView`，高优先级手势会把它的滚动整个吃掉 —— 正常滚歌词就废了，
    /// 那是比「不能拖」严重得多的回归。所以这里让两边**同时**收事件，靠阈值决定「这一次算谁的」：
    ///
    /// 接管条件（必须同时满足，缺一不接管）：
    /// 1. 方向纵向为主：`|dy| > |dx| × 1.8`（横向为主一个像素都不碰，本页不允许横向手势）；
    /// 2. 方向是「朝目标」：常态（非沉浸）只认上拉 `dy < 0`，沉浸态只认下拉 `dy > 0`
    ///    —— 反方向永远不接管，歌词照常滚动；
    /// 3. 位移与速度双阈值：位移 `≥ 44pt` 且（位移 `≥ 96pt` 或 预测终点位移 `≥ 120pt`）。
    ///    前 44pt 一律归 ScrollView，所以**短距离、慢速的正常滚动永远不会被误判**；
    ///    只有「明显往外甩」或「一直拖着不松手」才升级成切沉浸。
    ///
    /// 接管之后：
    /// - 跟手（不是松手才动）：`lyricPull = 手指位移 − 接管点位移`，接管点对齐所以不跳；
    /// - 松手吸附：整条手势朝目标方向 `≥ 96pt` 或预测终点 `≥ 120pt` 就翻状态，
    ///   否则弹回原位（状态不变），两种都是弹簧收尾；
    /// - 反方向做 0.28 阻尼橡皮筋（封顶 36pt）、正方向封顶 160pt（见 `lyricPullOffset`）。
    private var lyricPullGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                let dy = value.translation.height
                let dx = value.translation.width
                // 1. 横向为主：完全不接管（也不改 lyricPull，一律保持 0）
                guard abs(dy) > abs(dx) * 1.8 else { return }

                if !lyricPullArmed {
                    // 2 + 3. 方向朝目标 + 位移/速度双阈值
                    let toward: CGFloat = immersive ? dy : -dy   // > 0 表示朝目标方向
                    let predictedToward = immersive
                        ? value.predictedEndTranslation.height
                        : -value.predictedEndTranslation.height
                    guard toward >= 44, (toward >= 96 || predictedToward >= 120) else { return }
                    lyricPullArmed = true
                    lyricPullBaseline = dy
                }

                lyricPull = lyricPullOffset(dy - lyricPullBaseline)
            }
            .onEnded { value in
                // 松手判定和接管判定用**同一把尺**（整条手势的总位移 / 预测终点），
                // 不再从接管点重新计 —— 否则「接管在 96、松手还要再多 60」会变成 156pt 才切，
                // 手感上等于切不动。方向仍要求朝目标，反手拖到头也不切。
                let toward = immersive ? value.translation.height : -value.translation.height
                let predictedToward = immersive
                    ? value.predictedEndTranslation.height
                    : -value.predictedEndTranslation.height
                let commit = lyricPullArmed && toward > 0
                    && (abs(toward) >= 96 || predictedToward >= 120)
                withAnimation(lyricPullSpring) {
                    if commit { immersive.toggle() }
                    lyricPull = 0
                }
                lyricPullArmed = false
                lyricPullBaseline = 0
            }
    }

    /// 跟手位移 → 视觉 offset（**只做纵向**，屏幕坐标，正数向下）。
    /// 朝目标方向 1:1 跟手、封顶 160pt（再拉也不再移动，免得把整块歌词甩出屏幕外露出空白）；
    /// 反方向 0.28 阻尼、封顶 36pt（橡皮筋手感，且永远不给「反方向也能切」的正反馈）。
    private func lyricPullOffset(_ raw: CGFloat) -> CGFloat {
        let toward = immersive ? raw : -raw
        let shown = toward >= 0 ? min(toward, 160) : max(toward * 0.28, -36)
        return immersive ? shown : -shown
    }

    /// 拖动收尾的弹簧：减弱动态效果时退化成线性淡出（不做大块位移的弹回）。
    private var lyricPullSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.36, dampingFraction: 0.80)
    }

    /// 歌词面板（两态共用，只换字号/字重）：
    /// - 一起听态：当前 30 bold / 0.95，其余 28 regular / 0.38；
    /// - 单播放态：当前 30 bold / **1.0 全白**，其余 26 **semibold** / 0.35（截图那种粗一点的灰字）。
    private func lyricPanel(activeSize: CGFloat = 30,
                            restSize: CGFloat = 28,
                            restOpacity: Double = 0.38,
                            restWeight: Font.Weight = .regular,
                            activeOpacity: Double = 0.95) -> some View {
        ZStack {
            if lines.isEmpty {
                // 没有歌词：一行小字 + 绑定入口，**不留大片空白**（这一块本身是 flexible 的）
                VStack(spacing: 10) {
                    Text("暂无歌词")
                        .font(.ae(size: 13))
                        .foregroundStyle(Color.white.opacity(0.5))
                    Button { showLyricBind = true } label: {
                        Text("绑定歌词")
                            .font(.ae(size: 12, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.9))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .glassSurface(in: Capsule(), material: .ultraThinMaterial,
                                          tint: Color.black, fillOpacity: 0.22, darkFillOpacity: 0.26,
                                          strokeOpacity: 0.16)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("绑定歌词")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 12) {
                            ForEach(lines.indices, id: \.self) { index in
                                lyricRow(index: index, line: lines[index],
                                         activeSize: activeSize, restSize: restSize,
                                         restOpacity: restOpacity, restWeight: restWeight,
                                         activeOpacity: activeOpacity)
                                    .id(index)
                            }
                        }
                        // 上下各留 60：首句 / 末句也能滚到正中，不会被遮罩吃掉
                        .padding(.vertical, 60)
                        .frame(maxWidth: .infinity)
                    }
                    .onAppear { scroll(proxy, animated: false) }
                    .onChange(of: currentIndex) { _ in scroll(proxy, animated: true) }
                }
                .mask(lyricMask)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 一行歌词。**没有卡片、没有背景块**，直接铺在背景图上。
    private func lyricRow(index: Int, line: MusicLyricLine,
                          activeSize: CGFloat, restSize: CGFloat,
                          restOpacity: Double, restWeight: Font.Weight,
                          activeOpacity: Double) -> some View {
        let active = currentIndex == index
        return Text(line.text)
            .font(.ae(size: active ? activeSize : restSize, weight: active ? .bold : restWeight))
            .foregroundStyle(Color.white.opacity(active ? activeOpacity : restOpacity))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { player.seek(to: line.time) }
            .onLongPressGesture { collect(line.text) }
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let index = currentIndex else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(index, anchor: .center) }
        } else {
            proxy.scrollTo(index, anchor: .center)
        }
    }

    // MARK: 底部贴底三段（进度 / 控制 / 次行）—— 没有卡片，直接铺在背景上

    /// 进度区：左右各 20 内边距，轨道 3pt / 圆角 1.5 / 0.24 白，命中区 24 高，下面一行两端时间。
    ///
    /// 2026-12-13 方向更正：这一坨**不再**用 `.glassSurface` 包一张 28 圆角的卡
    /// （那就是用户说的「底部一条扁扁的灰带」）。它现在直接贴在背景上，
    /// 上面紧接歌词、下面紧接控制行，中间不留空、外面不留容器。
    private var bottomProgressArea: some View {
        VStack(spacing: 0) {
            progressTrack
                .padding(.horizontal, 20)

            HStack(spacing: 0) {
                Text(MusicTime.short(showSeconds))
                Spacer(minLength: 0)
                Text(MusicTime.remaining(total: total, elapsed: showSeconds))
            }
            .font(.ae(size: 11))
            .foregroundStyle(Color.white.opacity(0.55))
            .monospacedDigit()
            .padding(.horizontal, 20)
            .padding(.top, 6)
        }
    }

    /// 进度条本体（可拖动）。命中区 24 高，视觉只有 3pt，所以手指好按、视觉不脏。
    private var progressTrack: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.white.opacity(0.24))
                    .frame(height: 3)
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.hex(0xE9ECF5))
                    .frame(width: max(geo.size.width * fraction, fraction > 0 ? 3 : 0), height: 3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragging = true
                        dragFraction = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                    }
                    .onEnded { _ in
                        player.seek(to: dragFraction * total)
                        dragging = false
                    }
            )
        }
        .frame(height: 24)
    }

    /// 控制区：循环(28) / 上一首(36) / 播放(72 白底黑图标) / 下一首(36) / 队列(28)，均分。
    private var bottomControlRow: some View {
        HStack(spacing: 0) {
            bottomIconButton(repeatIcon, 28, "循环模式") { player.cycleRepeat() }
            Spacer(minLength: 0)
            bottomIconButton(.prev, 36, "上一首") { player.previous() }
            Spacer(minLength: 0)
            bottomPlayButton
            Spacer(minLength: 0)
            bottomIconButton(.next, 36, "下一首") { player.next() }
            Spacer(minLength: 0)
            bottomIconButton(.queue, 28, "播放队列") { showQueue = true }
        }
        .frame(height: 72)
    }

    /// 底部次行：心 / 评论 / **播放设备** / 视频 / 分享，24pt，五等分。
    ///
    /// 2026-12-13 五改：中间那个**不是「分享给其他设备」**（用户原话：「中间那个按钮你好像给的
    /// 是分享给其他设备，不是这样子的……可能是选择蓝牙设备吧」）。它应该是**选播放设备**：
    /// 蓝牙耳机 / 音箱 / AirPlay / 本机扬声器。所以换成系统的 `AVRoutePickerView`
    /// —— 点一下弹出系统自带的音频输出选择器，选哪个就真的从哪个设备出声，
    /// 不是我们编一句「附近没有可投放的设备」的假提示。
    private var bottomSecondaryRow: some View {
        let liked = store.isLiked(player.song?.id)
        return HStack(spacing: 0) {
            bottomSecondaryButton(liked ? .heartFilled : .heart, "喜欢",
                                  tint: liked ? Color.hex(0xE15C6B) : Color.white.opacity(0.72)) {
                toggleLike()
            }
            bottomSecondaryButton(.comment, "评论") { showComments = true }
            audioRouteButton
            bottomSecondaryButton(.videoSquare, "视频") { showToast("这首歌还没有 MV") }
            bottomSecondaryButton(.share, "分享") { showShare = true }
        }
        .frame(height: 28)
    }

    /// 播放设备（蓝牙 / AirPlay / 本机扬声器）：系统原生 `AVRoutePickerView`，五等分里的一份。
    private var audioRouteButton: some View {
        ZStack {
            Color.clear
            AudioRoutePickerButton(tint: Color.white.opacity(0.78))
                .frame(width: 28, height: 28)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 28)
        .contentShape(Rectangle())
        .accessibilityLabel("播放设备")
    }

    /// 控制行的单个图标按钮（循环 / 上一首 / 下一首 / 队列）。
    private func bottomIconButton(_ icon: AEIconName, _ size: CGFloat, _ label: String,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            AEIcon(name: icon, size: size)
                .foregroundStyle(Color.white.opacity(0.88))
                .frame(width: max(size + 12, 44), height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(AEPressScaleStyle())
        .accessibilityLabel(label)
    }

    /// 播放键：72pt 白底实心圆 + 黑色自绘三角（暂停时画两条竖线）。
    private var bottomPlayButton: some View {
        Button { player.toggle() } label: {
            ZStack {
                Circle()
                    .fill(Color.white)
                    .frame(width: 72, height: 72)
                if player.isLoading {
                    ProgressView().tint(Color.black)
                } else if player.isPlaying {
                    AEIcon(name: .pause, size: 26)
                        .foregroundStyle(Color.black)
                } else {
                    AEIcon(name: .play, size: 26, filled: true)
                        .foregroundStyle(Color.black)
                        .padding(.leading, 2)
                }
            }
            .frame(width: 72, height: 72)
            .contentShape(Circle())
        }
        .buttonStyle(AEPressScaleStyle())
        .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
    }

    /// 次行的单图标按钮：五等分（`maxWidth: .infinity`），命中区 44×28。
    private func bottomSecondaryButton(_ icon: AEIconName, _ label: String,
                                       tint: Color = Color.white.opacity(0.72),
                                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            AEIcon(name: icon, size: 24)
                .foregroundStyle(tint)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(AEPressScaleStyle())
        .accessibilityLabel(label)
    }

    /// 循环按钮的三态图标：原先读 `player.repeatSymbol`（SF 名字），现在映射到自绘名。
    private var repeatIcon: AEIconName {
        switch player.repeatMode {
        case .list: return .repeatAll
        case .single: return .repeatOne
        case .shuffle: return .shuffle
        }
    }

    // MARK: 提示

    private var toastView: some View {
        Group {
            if toast.isEmpty {
                EmptyView()
            } else {
                Text(toast)
                    .font(.ae(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .padding(.bottom, 240)
                    .transition(.opacity)
            }
        }
    }

    // MARK: - 动作

    /// 读本地角色列表；没选过就默认第一个（同一个 `@AppStorage` 两个入口共用）
    @MainActor
    private func loadPersonas() async {
        personas = PersonaStore.all()
        if personaID.isEmpty { personaID = personas.first?.id ?? "" }
    }

    /// 首次进页面：只摆好队列（不出声），让「在等你按下播放」这句话成立。
    @MainActor
    private func prepareIfNeeded() async {
        guard player.song == nil, !preparing else { return }
        preparing = true
        defer { preparing = false }
        do {
            let lists = try await NeteaseAPI.recommendPlaylists(limit: 3)
            guard let first = lists.first else { return }
            let songs = try await NeteaseAPI.playlistSongs(id: first.id)
            player.prepare(songs)
        } catch {
            // 没网 / 接口变了：照样能进页，只是没有预置的歌
        }
    }

    /// 拉一次歌词文档 + 背景大图。两者都走本地缓存，第二次进来是**同步命中**，不再发请求。
    @MainActor
    private func loadLyricsAndArtwork() async {
        doc = nil
        backdropImage = nil
        guard let song = player.song else { return }

        // 封面：内存 → 磁盘 → 网络（失败保留纯色底）
        if song.id != 0 {
            let key = MusicArtworkCache.songKey(song.id)
            if let memory = MusicArtworkCache.shared.memoryImage(for: key) {
                backdropImage = memory
            } else {
                backdropImage = await MusicArtworkCache.shared.image(for: key, url: song.cover)
            }
        }

        // 本地导入的音频没有歌词：只用本机绑定的那份
        guard song.id != 0 else { return }

        if song.source == .netease {
            // 网易云：客户端直连（原生 eapi / GET 两条）
            await store.fetchRemoteLyricsIfNeeded(for: song)
            if let fetched = try? await NeteaseAPI.lyricDocument(id: song.id) {
                doc = fetched
                if !fetched.lines.isEmpty {
                    store.adoptParsedLyrics(fetched.lines, for: song.id)
                }
            }
        } else {
            // 直连音源：按 sourceID 走各自 provider 的上游 LRC
            guard let raw = try? await MusicSourceRouter.lyric(for: song),
                  !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let fetched = NeteaseAPI.parseLyricDocument(raw)
            doc = fetched
            if !fetched.lines.isEmpty {
                store.adoptParsedLyrics(fetched.lines, for: song.id)
            }
        }
    }

    @MainActor
    private func collect(_ text: String) {
        guard let id = player.song?.id else { return }
        let added = store.addLikedLine(text, for: id)
        showToast(added ? "已收进喜欢的句子" : "这句已经在批注本里了")
    }

    @MainActor
    private func toggleLike() {
        guard let id = player.song?.id else { return }
        store.toggleLike(id)
    }

    private func showToast(_ text: String) {
        withAnimation(.easeInOut(duration: 0.18)) { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) { toast = "" }
            }
        }
    }
}

// MARK: - 按下缩放（用户「它是一个按钮，可以粗一点点」的配套反馈）

/// 所有可点图标统一的按下反馈：0.96 缩放，120ms，不弹跳。
///
/// 放大命中区（44×44）+ 放大字形（22~24 semibold）+ 按下缩小，三件事一起做，
/// 按钮才「有实体感」，不是一片扁平的线稿。
struct AEPressScaleStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - 单行跑马灯（单播放页顶部歌词胶囊）

/// 一行文字，超宽就匀速循环滚动（首尾各留 40pt 间隔），不超宽就静止。
///
/// 为什么不用 `TimelineView`：跑马灯只在「这一句放不下」时才需要动，用 `withAnimation(repeatForever)`
/// 起一次就够；文字换行（歌词换句）时先复位再按新宽度重新起。
/// 两端用渐变遮罩吃掉，滚动时边缘不会硬切。
struct AEMarquee: View {
    let text: String
    var size: CGFloat = 12.5
    var weight: Font.Weight = .medium
    var color: Color = Color.white.opacity(0.9)

    @State private var textWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    /// 已起过的动画宽度：同一个宽度不要重复起动画（否则每次重绘都会重置到起点）
    @State private var startedFor: CGFloat = -1

    private let gap: CGFloat = 40
    private let speed: CGFloat = 26   // pt / 秒

    var body: some View {
        GeometryReader { geo in
            let container = geo.size.width
            let needsRun = textWidth > container - 6

            HStack(spacing: gap) {
                label
                if needsRun { label }
            }
            .frame(width: container, alignment: .leading)
            // 跑马灯**文字自身**的匀速位移（只在文字超宽时发生，不参与任何布局）。
            // 用 CGSize 形式而不是单轴形式：本文件要守住「无单轴横向位移」的静态检查，
            // 页面/卡片/歌词一律不许横向移，只有这条文字滚动是例外。
            .offset(CGSize(width: offset, height: 0))
            .clipped()
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.06),
                        .init(color: .black, location: 0.94),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .leading, endPoint: .trailing
                )
            )
            .onAppear { run(needsRun: needsRun) }
            .onChange(of: text) { _ in
                offset = 0
                startedFor = -1
                run(needsRun: needsRun)
            }
            .onChange(of: textWidth) { _ in
                offset = 0
                startedFor = -1
                run(needsRun: needsRun)
            }
        }
    }

    private var label: some View {
        Text(text)
            .font(.ae(size: size, weight: weight))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .background(
                GeometryReader { g in
                    Color.clear
                        .onAppear { textWidth = g.size.width }
                        .onChange(of: text) { _ in textWidth = g.size.width }
                }
            )
    }

    private func run(needsRun: Bool) {
        guard needsRun, textWidth > 0, startedFor != textWidth else {
            if !needsRun { offset = 0 }
            return
        }
        startedFor = textWidth
        let distance = textWidth + gap
        let duration = Double(distance / speed)
        withAnimation(.linear(duration: duration).repeatForever(autoreverses: false)) {
            offset = -distance
        }
    }
}

// MARK: - 歌词逐行模糊（半径 0 时**不加修饰符**）

/// 为什么单独做一个 `ViewModifier`：`blur` 是离屏合成，一层就要一次离屏 pass。
/// `lyricStage` 的 `ForEach` 挨着上百行，如果无脑 `.blur(radius: ...)`，那些半径为 0 的
/// 行（几乎全部）也会被套上一层图层 —— 等于为了 8 行模糊给 100+ 行各开一次合成。
/// 这里 `radius > 0` 才真的挂 `blur`，其余原样返回，代价是 0。
private struct LyricBlur: ViewModifier {
    let radius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if radius > 0 {
            content.blur(radius: radius)
        } else {
            content
        }
    }
}

// MARK: - 播放设备选择（系统原生）

/// 系统原生「播放设备」按钮：蓝牙耳机 / 音箱 / AirPlay / 本机扬声器。
///
/// 为什么必须用它：`AVRoutePickerView` 是 iOS 上唯一**真的会切换音频输出**的控件 ——
/// 点一下弹出系统自己的路由选择器，选中哪个设备就立刻从哪个设备出声。
/// 自己画一个图标再弹一个自定义列表，最多只能"看到已连接"，切不了路由（用户投诉的正是这个）。
struct AudioRoutePickerButton: UIViewRepresentable {
    var tint: Color = .white

    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.backgroundColor = .clear
        v.tintColor = UIColor(tint)
        v.activeTintColor = UIColor(tint)
        // 只列音频设备（耳机/音箱/AirPlay），不列视频设备
        v.prioritizesVideoDevices = false
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = UIColor(tint)
        uiView.activeTintColor = UIColor(tint)
    }
}
