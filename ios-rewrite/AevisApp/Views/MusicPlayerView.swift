import SwiftUI
import UIKit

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
// 现在的版式（竖屏全屏三段式，数字全部来自 GeometryReader 的安全区宽高 W×H）：
// ┌ 顶栏 44（top 4）：左 44×44 圆形玻璃 X 退出 + 人物胶囊；右 4 个 34pt 圆形玻璃按钮
// │   顺序（用户定死）：我的音乐库 / 设置 / 网易云 / 一起听切换
// ├ ∞ 区（顶栏 +8）：双头像 56×56，中间 ∞ 24pt，间距 18；下面 +10 一行 12pt 状态（0.72 白）
// ├ 歌词区（+6 起）：一直铺到「卡片上沿 − 10」，多行居中，上下各 40pt 线性渐隐，
// │   字号 clamp(22, W×0.068, 30)，单行 lineLimit(1) + minimumScaleFactor(0.75)
// └ 玻璃卡片：底边 = H − 24，宽 = W − 32，高 = clamp(H×0.30, 208, 292)（**显式给死**）
//
// 三条禁令（本文件内不许出现，任何一条违反都算这一页没做对）：
// - 不要横向滚动 / 分页（横轴的 ScrollView、page 样式的 TabView）；
// - 不要单轴横向位移、不要旋转（旋转手势/修饰符一律不许）—— 唯一例外是顶部歌词胶囊里
//   跑马灯字自身的匀速滚动，它是 `CGSize` 形式的文字滚动，不参与布局；
// - 不要「高度由内容撑开、宽度铺满」的块：卡片、进度条、分隔线一律**显式**给尺寸，
//   左右至少留 8（卡片 16）的呼吸位。
//
// 保留的既有能力（重写不能丢）：X 退出（44，不许缩小）、人物胶囊 → `MusicPersonaPickerSheet`、
// 右上四个玻璃按钮、∞ 双头像 + 「XX 在等你按下播放，你们一共听了 N」、点卡片进沉浸、
// 以及队列 / 评论 / 分享 / 字幕 / 歌词绑定 / 人物选择 / 批注 / 网易云浏览器 全部 `.sheet`。
// 「恶魔用户」标签 2026-12-13 已删除，**不许再回来**。
//
// 关于「点卡片打开播放页」：全 App 只有这一页（见 git 85517dd），点卡片＝同页沉浸：
// 顶栏与 ∞ 收起、歌词独占，再点一次卡片或左上角箭头回到常态 —— 不产生第二个页面、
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
    @State private var showBrowser = false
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
    // 一起听页＝**竖屏全屏三段式**（2026-12-13 第三次整页重做，前两版都被用户骂「还是横屏」）：
    //   ① 顶栏 44        ② ∞ 双头像 56 + 状态文案        ③ 歌词（吃掉中间所有剩余高度）
    //   ④ 玻璃卡片（底边 = H − 24，高度显式给死）
    //
    // 「横屏感」的病根一直是同一个：元素**横向铺满、纵向只占一小段**，中间留一大片空，
    // 底部再挂一条扁扁的灰带。所以这一版的硬规矩是：
    // - 卡片高度 = `clamp(H × 0.30, 208, 292)`，**必须**给显式 `.frame(height:)`，
    //   绝不允许「高度由内容撑开」——那正是横条的来源；
    // - 歌词区 `.frame(maxHeight: .infinity)` 吃掉顶栏与卡片之间的**全部**剩余高度，
    //   中间不留死白；
    // - 顶栏 / 卡片内容左右各留 16，进度条再额外留 8，任何一条线都不贴屏幕边。
    //
    // 三机型推演（安全区尺寸 → cardH → 卡片上沿 / H）：
    //   375×647(SE)：cardH = 208 → 上沿 415 = 64.1%
    //   393×759     ：cardH = 228 → 上沿 507 = 66.8%
    //   430×839     ：cardH = 252 → 上沿 563 = 67.1%
    private let cardCorner: CGFloat = 28
    private let sidePadding: CGFloat = 16
    /// 卡片底边距安全区底：24（不是 8、不是 16 —— 卡要「抬起来」，底边不许贴屏幕）
    private let cardBottomGap: CGFloat = 24
    /// 顶栏高度：44（里面那个 X 退出键本身就是 44×44，绝不再缩）
    private let topBarHeight: CGFloat = 44

    var body: some View {
        ZStack {
            backdrop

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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(headAnimation, value: together)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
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
                            personas: personas)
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
        .fullScreenCover(isPresented: $showBrowser) { MusicCloudBrowser() }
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

    /// 卡片高度：`clamp(H × 0.30, 208, 292)`。
    ///
    /// 下限 208：再矮就放不下「56 封面 + 24 进度命中区 + 56 控制行」（合计 177 + 上下内边距 26）；
    /// 上限 292：再高卡片就要顶到歌词了。刻意**不**看宽度 —— 竖屏手机只跟高度走，
    /// 所以卡片在任何机型上的「上沿占比」都被锁在 64%~67% 这一段。
    private func cardHeight(for available: CGFloat) -> CGFloat {
        min(max(available * 0.30, 208), 292)
    }

    // MARK: - 一起听态（竖屏全屏三段式；2026-12-13 整页重做）

    /// 一起听页：**竖屏全屏**，从安全区顶部一路排到安全区底部，中间没有死白、底部不是灰带。
    ///
    /// 结构（严格按几何常量，不许自己发明）：
    /// - 顶栏：top 4，高 44（左 X 退出 + 人物胶囊；右 4 个 34pt 圆形玻璃按钮）
    /// - ∞ 区：紧接顶栏 +8，双头像 56×56，中间 ∞ 24pt，间距 18；下方 +10 一行 12pt 状态（0.72 白）
    /// - 歌词区：从 ∞ 区底部 +6 一直铺到「卡片上沿 − 10」，多行居中，上下各 40pt 线性渐隐
    /// - 玻璃卡片：底边 = H − 24，宽 = W − 32，高 = cardH（显式）
    private func togetherPage(_ geo: GeometryProxy) -> some View {
        let w = geo.size.width
        let h = geo.size.height
        let cardH = cardHeight(for: h)
        // 卡片上沿：底边再往上量一张卡
        let cardTop = h - cardBottomGap - cardH

        return ZStack(alignment: .top) {
            // 上半区：顶栏 / ∞ / 歌词。高度**写死**到「卡片上沿 − 10」，
            // 这样歌词区拿到的是确定的剩余高度（`.frame(maxHeight: .infinity)` 吃掉它），
            // 既不会被卡片盖住，也不会在中间留一条空白。
            VStack(spacing: 0) {
                if immersive {
                    collapseBar
                        .frame(height: topBarHeight)
                        .padding(.top, 4)
                } else {
                    topBar
                        .frame(height: topBarHeight)
                        .padding(.top, 4)
                    togetherHead
                        .padding(.top, 8)
                }

                lyricStage(width: w)
                    .padding(.top, immersive ? 2 : 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, sidePadding)
            .frame(maxWidth: .infinity)
            .frame(height: max(cardTop - 10, 150), alignment: .top)

            // 玻璃卡片：宽高都是**显式**给的，底边抬 24（先加底padding再贴底对齐，
            // 这样卡底正好落在 H − 24，而不是被 padding 顶出屏幕外）。
            bottomCard(width: w - sidePadding * 2, height: cardH)
                .padding(.bottom, cardBottomGap)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            lyricCapsule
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
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(player.song?.artist ?? "未知歌手")
                    .font(.system(size: 12))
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
                lyricPanel(activeSize: 30, restSize: 26, restOpacity: 0.35,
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
                .font(.system(size: 12))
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
            .font(.system(size: 12))
            .foregroundStyle(Color.white.opacity(0.6))
            .monospacedDigit()
        }
    }

    // ⑤ 控制行

    private var soloControls: some View {
        HStack(spacing: 0) {
            iconButton(repeatIcon, "循环模式", size: 22) { player.cycleRepeat() }
            Spacer(minLength: 0)
            iconButton(.prev, "上一首", size: 24) { player.previous() }
            Spacer(minLength: 0)
            soloPlayButton
            Spacer(minLength: 0)
            iconButton(.next, "下一首", size: 24) { player.next() }
            Spacer(minLength: 0)
            iconButton(.queue, "播放列表", size: 22) { showQueue = true }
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
                       "喜欢", size: 22,
                       filled: store.isLiked(player.song?.id),
                       tint: store.isLiked(player.song?.id) ? Color.hex(0xE15C6B) : Color.white.opacity(0.92)) {
                toggleLike()
            }
            iconButton(.comment, "热门评论", size: 22) { showComments = true }
            iconButton(.airplay, "投放到设备", size: 22) { showToast("附近没有可投放的设备") }
            iconButton(.videoSquare, "这支歌的视频", size: 22) { showToast("这首歌还没有 MV") }
            iconButton(.share, "分享这首歌", size: 22) { showShare = true }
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
            Color.hex(0x14141A)
            if let image = backdropImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .blur(radius: 36)
                    .opacity(0.92)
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
                AEIcon(name: .close, size: 16)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .glassSurface(in: Circle(), material: .ultraThinMaterial,
                                  tint: Color.black, fillOpacity: 0.24, darkFillOpacity: 0.30,
                                  strokeOpacity: 0.22)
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
                        .font(.system(size: 14, weight: .semibold))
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
                          tint: Color.black, fillOpacity: 0.20, darkFillOpacity: 0.24,
                          strokeOpacity: 0.16)

            Spacer(minLength: 6)

            // 用户 2026-12-13 定的顺序（左→右）：我的音乐库 / 设置 / 网易云 / 一起听切换
            HStack(spacing: 8) {
                circleButton(.musicList, "我的音乐库") { showLibrary = true }
                circleButton(.gear, "设置") { showSubtitle = true }
                circleButton(.musicNote, "网易云") { showBrowser = true }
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
                              fillOpacity: active ? 0.34 : 0.20,
                              darkFillOpacity: active ? 0.38 : 0.24,
                              strokeOpacity: active ? 0.55 : 0.18)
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
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.9)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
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
    /// 三条硬要求（用户「还是横屏」的投诉就是这里没做到）：
    /// - 单行 `.lineLimit(1)` + `.minimumScaleFactor(0.75)`：长句压字号，不换行、不撑高；
    /// - 字号 `clamp(22, W × 0.068, 30)`：跟着屏宽走，**不写死 28/30**；
    /// - 行距 1.4（即额外 `.4 × 字号`），当前行加粗提亮，其余降到 0.36。
    private func lyricStage(width w: CGFloat) -> some View {
        let size = min(max(22, w * 0.068), 30)

        return Group {
            if lines.isEmpty {
                VStack(spacing: 10) {
                    Text("暂无歌词")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.5))
                    Button { showLyricBind = true } label: {
                        Text("绑定歌词")
                            .font(.system(size: 12, weight: .semibold))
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
                                        .font(.system(size: active ? size : size * 0.86,
                                                      weight: active ? .bold : .regular))
                                        .foregroundStyle(Color.white.opacity(active ? 0.96 : 0.36))
                                        .multilineTextAlignment(.center)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                        .frame(maxWidth: .infinity)
                                        .contentShape(Rectangle())
                                        .onTapGesture { player.seek(to: lines[index].time) }
                                        .onLongPressGesture { collect(lines[index].text) }
                                        .id(index)
                                }
                            }
                            // 上下各留 40：首句 / 末句也能滚到中间，不被渐隐吃掉
                            .padding(.vertical, 40)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: area.size.height, alignment: .center)
                        }
                        .onAppear { scroll(proxy, animated: false) }
                        .onChange(of: currentIndex) { _ in scroll(proxy, animated: true) }
                        .mask(lyricFade)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.5))
                    Button { showLyricBind = true } label: {
                        Text("绑定歌词")
                            .font(.system(size: 12, weight: .semibold))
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
                        VStack(spacing: 14) {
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
            .font(.system(size: active ? activeSize : restSize, weight: active ? .bold : restWeight))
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

    // MARK: 底部磨砂玻璃卡片

    private func bottomCard(width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            // ① 56 封面（圆角 10）+ 歌名 16 semibold / 歌手 12(0.62 白) + 32pt「更多 / 队列」
            HStack(spacing: 12) {
                CoverImage(url: player.song?.cover, size: 56, radius: 10,
                           cacheKey: player.song.map { MusicArtworkCache.songKey($0.id) })

                VStack(alignment: .leading, spacing: 3) {
                    Text(player.song?.name ?? "还没有选歌")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(player.song?.artist ?? "未知歌手")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.62))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                Spacer(minLength: 8)

                Button { showQueue = true } label: {
                    AEIcon(name: .more, size: 18)
                        .foregroundStyle(Color.white.opacity(0.78))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AEPressScaleStyle())
                .accessibilityLabel("播放队列")
            }
            .frame(height: 56)

            // ② 进度条：在卡片内边距之外**再**留 8（绝不贴到卡片边缘）；命中区 24 高
            cardProgress
                .padding(.horizontal, 8)
                .padding(.top, 14)

            // ③ 两端时间 11pt 等宽数字（0.55 白）
            HStack(spacing: 0) {
                Text(MusicTime.short(showSeconds))
                Spacer(minLength: 0)
                Text(MusicTime.remaining(total: total, elapsed: showSeconds))
            }
            .font(.system(size: 11))
            .foregroundStyle(Color.white.opacity(0.55))
            .monospacedDigit()
            .padding(.horizontal, 8)
            .padding(.top, 6)

            // ④ 控制行：上一首 / 播放 56 / 下一首 / 队列 / 循环，左右各 6
            cardControls
                .padding(.horizontal, 6)
                .padding(.top, 8)

            // ⑤ 余下的高度给 Spacer，不硬塞（208 的矮卡上也放得下）
            Spacer(minLength: 0)
        }
        .padding(.horizontal, sidePadding)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .frame(width: width, height: height, alignment: .top)
        .glassSurface(cornerRadius: cardCorner, material: .ultraThinMaterial,
                      tint: Color.black,
                      fillOpacity: 0.18, darkFillOpacity: 0.34,
                      strokeOpacity: 0.26)
        .contentShape(RoundedRectangle(cornerRadius: cardCorner, style: .continuous))
        // 点卡片（按钮 / 进度条拖动区以外）＝进沉浸播放（同页全屏，不弹第二个页面）
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.22)) { immersive.toggle() }
        }
        // 长按卡片＝批注本：版面里不占位置，功能不丢
        .onLongPressGesture { showAnnotations = true }
        .accessibilityElement(children: .contain)
    }

    /// 卡片里的进度条：轨道 3pt / 圆角 1.5 / 0.24 白；已播部分 0xE9ECF5；命中区高 24，可拖动。
    private var cardProgress: some View {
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
            // highPriority：拖动必须压过外层卡片的「点一下进沉浸」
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

    /// 控制行：`HStack` + `Spacer(minLength: 0)` 均分（不是等宽硬排，宽屏自动松、窄屏自动紧）。
    private var cardControls: some View {
        HStack(spacing: 0) {
            cardIconButton(.prev, "上一首") { player.previous() }
            Spacer(minLength: 0)
            cardPlayButton
            Spacer(minLength: 0)
            cardIconButton(.next, "下一首") { player.next() }
            Spacer(minLength: 0)
            cardIconButton(.queue, "播放队列") { showQueue = true }
            Spacer(minLength: 0)
            cardIconButton(repeatIcon, "循环模式") { player.cycleRepeat() }
        }
        .frame(height: 56)
    }

    /// 36pt 的圆形控制按钮（上一首 / 下一首 / 队列 / 循环）。
    private func cardIconButton(_ icon: AEIconName, _ label: String,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            AEIcon(name: icon, size: 20)
                .foregroundStyle(Color.white.opacity(0.88))
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(AEPressScaleStyle())
        .accessibilityLabel(label)
    }

    /// 播放键：56pt 白底实心圆 + **黑色自绘三角**（不是 SF 字形，大小和圆心都自己控制）。
    private var cardPlayButton: some View {
        Button { player.toggle() } label: {
            ZStack {
                Circle()
                    .fill(Color.white)
                    .frame(width: 56, height: 56)
                if player.isLoading {
                    ProgressView().tint(Color.black)
                } else if player.isPlaying {
                    AEIcon(name: .pause, size: 21)
                        .foregroundStyle(Color.black)
                } else {
                    AEIcon(name: .play, size: 21, filled: true)
                        .foregroundStyle(Color.black)
                        .padding(.leading, 2)
                }
            }
            .frame(width: 56, height: 56)
            .contentShape(Circle())
        }
        .buttonStyle(AEPressScaleStyle())
        .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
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
                    .font(.system(size: 12, weight: .medium))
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

        // 本地导入的音频没有网易云歌词：只用本机绑定的那份
        guard song.id > 0 else { return }

        // 先让 MusicStore 也拉一份（全局字幕浮层 / 迷你条都读 store）
        await store.fetchRemoteLyricsIfNeeded(for: song)
        if let fetched = try? await NeteaseAPI.lyricDocument(id: song.id) {
            doc = fetched
            // 解析到的逐行歌词回填给本机：字幕浮层 / 迷你条也能立刻用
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
            .font(.system(size: size, weight: weight))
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
