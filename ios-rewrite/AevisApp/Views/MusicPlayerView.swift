import SwiftUI
import UIKit

// MARK: - 播放页 =「一起听」页（2026-12-13 第二次按截图重做）
//
// 用户原话（本轮）：
// 「就是在一起听那个界面的……移到上面两个按钮，就是上面你弄四个按钮吧……上面不是那有个设置页和
//   一个我的音乐库嘛，再加一个网易云。上面那个小按钮，然后的话这的话就是歌词，歌词页面我告诉你，
//   你做成这个样子。下面那个卡片也是这种玻璃的，你要做的往上一点……然后你的那个就是点击下面的
//   那个……你现在点击下面的话，这个播放页它是往右滑知道吧，它现在是要往右滑才能到这个的，
//   就是你做的比例有点差，做成横屏的比例了。」
//
// 所以这一页只有四块，从上到下严格按截图：
// 1. 顶栏：左＝头像胶囊（头像 + 角色名 + 向下箭头；点头像/名字打开角色选择，点箭头收起这一页），
//    右＝**四个** 34pt 圆形玻璃小按钮。用户 2026-12-13 定死的顺序（左→右）：
//    **我的音乐库 / 设置 / 网易云 / 一起听切换**。
//    原来散在页面中部的「网易云 / 我的音乐库」两个大胶囊入口**已删掉**，全页只留这一处入口。
// 2. 头像区：一起听＝∞ 双头像（左右各一个圆头像，中间一道 ∞ 光带；右头像下挂关系小标签）；
//    个人听＝**单头像**，没有 ∞、也没有下面那行文案。第 4 个按钮在两种模式之间切换。
// 3. 小字状态（只有一起听态才有）：`<角色名> 在等你按下播放，你们一共听了 X`。
// 4. 歌词：大号（28pt，当前行 30pt bold）半透明歌词**直接铺在背景图上**，多行纵向排列，
//    没有卡片、没有背景块；上下用渐变遮罩渐隐。没有歌词只有一行「暂无歌词」小字。
// 5. 底部磨砂玻璃卡（圆角 28）：56pt 封面 + 歌名/歌手 + 3pt 进度条 + 两端时间 + 一行控制。
//    卡片**不贴底**：底部留 16pt（安全区之外再抬 8），上沿落在可用高度的 62%~68%。
//
// ⚠️「要往右滑才能进来 / 比例像横屏」的根因（本轮最重要的一条）：
// 这一页原来是从主页经 `navigationDestination` **push** 进来的（HomeView 的 `showMusic`）——
// NavigationStack 的 push 转场天生是**横向**的（新页从右滑入、旧页往左退），还自带系统右滑返回手势，
// 于是整页看起来就是「一块横着推进来的面板」；再加上旧版把封面写成固定 `CoverImage(size: 300)`、
// 歌词区 `.frame(height: 460)`，在竖屏上凑出一个又宽又扁的构图，就成了用户说的「横屏的比例」。
// 本轮改法：
// - 呈现改**从底部整屏 present**（`HomeView` 的 `showMusic` → `.fullScreenCover`，
//   和迷你条那条入口 `MusicSheets.MusicMiniPlayerBar` 一致），不再有任何横向位移；
// - 这一页自己也**去掉**了 `.aeEdgeSwipeBack`（那是整屏 `offset(x:)` 跟手的横滑返回），
//   返回只走顶栏胶囊里那个向下箭头；
// - 所有尺寸全部由 `GeometryReader` 的竖屏可用宽高算，**没有一处写死宽高/aspectRatio**，
//   封面边长恒等于卡片里的 56pt（56 ≤ min(宽, 高×0.42)，任何竖屏手机都成立），
//   所以不可能再出现「宽 > 高」的布局。
//
// 关于「点卡片打开播放页」：上一轮用户已明确要求「一起听页和播放页合并成一页」
// （见 git 85517dd），全 App 只有这一页，再 push/弹第二个播放页就是走回头路。
// 所以这里做成**同页沉浸播放**：点卡片（按钮 / 进度条拖动区除外）把顶栏和 ∞ 双头像收起、
// 歌词铺满整屏，再点一次卡片或左上角向下箭头回到常态——不产生第二个页面、不产生任何横向位移。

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

    /// 右侧头像下的小标签：角色关系；没配过就用截图里的「恶魔用户」
    private var relationTag: String {
        let raw = (persona?.relation ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "恶魔用户" : raw
    }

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
    // 全部是**比例/常量**，没有一处按屏幕绝对值写死：卡片高度由可用高算，卡片上沿由卡片高度反推。
    // 竖屏手机（375×812 / 393×852 / 430×932 / SE 375×667）推演一遍：
    // - 812 高：cardH = clamp(0.30×812=244, 208…292) = 244 → 上沿 = 812−24−244 = 544 = 0.67H ✓
    // - 932 高：cardH = clamp(280, 208…335) = 280 → 上沿 = 932−24−280 = 628 = 0.67H ✓
    // - 667 高：cardH = clamp(200 → 下限 208, …) = 208 → 上沿 = 667−24−208 = 435 = 0.65H ✓
    // 三种尺寸上沿都落在要求的 62%~68% 区间，且宽 375/393/430 恒 > 高的一半，不会出现横屏比例。
    private let cardCorner: CGFloat = 28
    private let sidePadding: CGFloat = 16
    /// 卡片底部留白：安全区内 16 + 再抬 8（用户「往上一点点，居上面这种」）
    private let cardBottomGap: CGFloat = 24

    var body: some View {
        ZStack {
            backdrop

            GeometryReader { geo in
                let h = geo.size.height
                let w = geo.size.width
                let cardH = cardHeight(for: h)
                // 卡片上沿：卡底 = h − cardBottomGap，再往上量一张卡的高度
                let cardTop = h - cardBottomGap - cardH

                ZStack(alignment: .top) {
                    // 上半区（顶栏 / 头像区 / 歌词）严格止于卡片上沿之前，歌词永远压在卡片上面而不是被盖住
                    VStack(spacing: 10) {
                        if immersive {
                            collapseBar
                        } else {
                            topBar
                            listeningHead
                        }
                        lyricPanel
                    }
                    .frame(width: w, height: max(cardTop - 10, 120), alignment: .top)

                    bottomCard(width: w - sidePadding * 2, height: cardH)
                        .padding(.bottom, cardBottomGap)
                        .frame(width: w, height: h, alignment: .bottom)
                }
                .frame(width: w, height: h)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        // ⚠️ 这里**不能**再挂 `.aeEdgeSwipeBack`：它是整屏 `offset(x:)` 跟手的横滑返回，
        // 用户投诉的「往右滑才进得来」就是这类横向位移造成的。返回只走顶栏胶囊里的向下箭头。
        .sheet(isPresented: $showQueue) { MusicQueueSheet() }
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

    /// 卡片高度：可用高 × 30%…36%，下限 208（再矮放不下 56 封面 + 进度 + 控制行）。
    /// 刻意**不**用固定 pt，也不看宽度——竖屏长屏手机上卡片跟着变高，上沿始终在 62%~68%。
    private func cardHeight(for available: CGFloat) -> CGFloat {
        let raw = available * 0.30
        return min(max(raw, 208), available * 0.36)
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

    // MARK: 顶栏（左：头像胶囊；右：四个圆形玻璃按钮）

    private var topBar: some View {
        HStack(spacing: 8) {
            // 一个胶囊、两个点击区：头像+名字＝切换人物（双列卡片面板），箭头＝收起这一页
            HStack(spacing: 2) {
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
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换角色，当前是 \(personaName)")

                Button { dismiss() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.72))
                        .frame(width: 24, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起播放页")
            }
            .padding(.leading, 5)
            .padding(.trailing, 3)
            .padding(.vertical, 3)
            .glassSurface(in: Capsule(), material: .ultraThinMaterial,
                          tint: Color.black, fillOpacity: 0.20, darkFillOpacity: 0.24,
                          strokeOpacity: 0.16)

            Spacer(minLength: 6)

            // 用户 2026-12-13 定的顺序（左→右）：我的音乐库 / 设置 / 网易云 / 一起听切换
            HStack(spacing: 8) {
                circleButton("music.note.list", "我的音乐库") { showLibrary = true }
                circleButton("gearshape", "设置") { showSubtitle = true }
                circleButton("music.note", "网易云") { showBrowser = true }
                circleButton(together ? "person.2.fill" : "person.fill",
                             together ? "一起听：已开启" : "一起听：已关闭",
                             active: together) {
                    toggleTogether()
                }
            }
        }
        .padding(.horizontal, sidePadding)
        .padding(.top, 4)
    }

    /// 34pt 圆形玻璃小按钮（截图右上角那一排）。材质走全 App 唯一实现 `glassSurface`。
    ///
    /// `active` = 当前状态高亮（一起听态下第 4 个按钮：底色更实 + 描边更亮），
    /// 不做额外的选中标记，免得这一排多出一个点/勾。
    private func circleButton(_ icon: String, _ label: String,
                             active: Bool = false,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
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
            circleButton("chevron.down", "退出沉浸播放") {
                withAnimation(.easeInOut(duration: 0.22)) { immersive = false }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, sidePadding)
        .padding(.top, 4)
    }

    // MARK: 头像区（一起听 = ∞ 双头像；个人听 = 单头像）

    /// 两种听歌模式的头像区。切换带过渡：双头像 ↔ 单头像、∞ 光带和状态文案一起淡入淡出。
    ///
    /// `.animation(value: together)` 是必要的：`together` 是 `@AppStorage`，写 UserDefaults 到视图刷新
    /// 之间隔了一拍，只靠按钮里的 `withAnimation` 有时会「硬切」；挂上 value-based 动画两个方向都稳。
    private var listeningHead: some View {
        Group {
            if together {
                togetherHead
                    .transition(headTransition)
            } else {
                soloHead
                    .transition(headTransition)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(headAnimation, value: together)
    }

    /// 显隐过渡：默认「淡入淡出 + 轻微缩放」；开了「减弱动态效果」就只做透明度。
    private var headTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .opacity.combined(with: .scale(scale: 0.92, anchor: .center))
    }

    /// 配套动画曲线：减弱动态效果时缩短时长，避免大块内容慢慢糊过去。
    private var headAnimation: Animation {
        .easeInOut(duration: reduceMotion ? 0.18 : 0.28)
    }

    /// 个人听：只有一个头像（当前角色），不显示 ∞ 光带，也不显示「在等你按下播放」那行
    private var soloHead: some View {
        BreathingAvatar(isPlaying: player.isPlaying, delay: 0) {
            DuoAvatar(raw: persona?.avatar ?? "",
                      personaID: persona?.id,
                      initial: persona?.name ?? "",
                      size: 54)
        }
        .padding(.top, 2)
        .accessibilityLabel("个人听，当前角色 \(personaName)")
    }

    // MARK: 一起听（∞ 双头像 + 状态文案）

    private var togetherHead: some View {
        VStack(spacing: 9) {
            HStack(alignment: .top, spacing: 0) {
                BreathingAvatar(isPlaying: player.isPlaying, delay: 0) {
                    DuoAvatar(raw: persona?.avatar ?? "",
                              personaID: persona?.id,
                              initial: persona?.name ?? "",
                              size: 54)
                }

                // ∞ 光带：左右头像之间的连接（截图里那道发光 ∞）
                Image(systemName: "infinity")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(colors: [Color.white.opacity(0.95), Color.white.opacity(0.35)],
                                       startPoint: .leading, endPoint: .trailing)
                    )
                    .shadow(color: Color.white.opacity(player.isPlaying ? 0.40 : 0.16), radius: 9)
                    .frame(width: 44, height: 30)
                    .padding(.top, 12)
                    .accessibilityHidden(true)

                VStack(spacing: 4) {
                    BreathingAvatar(isPlaying: player.isPlaying, delay: 0.6) {
                        DuoAvatar(raw: Session.shared.avatar,
                                  personaID: nil,
                                  initial: Session.shared.email,
                                  size: 54)
                    }
                    // 右头像下的小标签（截图里的「恶魔用户」）
                    Text(relationTag)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.86))
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .glassSurface(in: Capsule(), material: .ultraThinMaterial,
                                      tint: Color.black, fillOpacity: 0.22, darkFillOpacity: 0.26,
                                      strokeOpacity: 0.16)
                }
            }

            Text(togetherLine)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.white.opacity(0.78))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.9)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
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

    private var lyricPanel: some View {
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
                                lyricRow(index: index, line: lines[index])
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

    /// 一行歌词：当前行 30pt bold / 0.95，其余 28pt / 0.38。**没有卡片、没有背景块**。
    private func lyricRow(index: Int, line: MusicLyricLine) -> some View {
        let active = currentIndex == index
        return Text(line.text)
            .font(.system(size: active ? 30 : 28, weight: active ? .bold : .regular))
            .foregroundStyle(Color.white.opacity(active ? 0.95 : 0.38))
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
        VStack(spacing: 11) {
            // ① 封面 56 + 歌名 / 歌手（右侧一个喜欢，其余按钮都在上面那排）
            HStack(spacing: 12) {
                CoverImage(url: player.song?.cover, size: 56, radius: 14,
                           cacheKey: player.song.map { MusicArtworkCache.songKey($0.id) })

                VStack(alignment: .leading, spacing: 3) {
                    Text(player.song?.name ?? "还没有选歌")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(player.song?.artist ?? "未知歌手")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.60))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                Spacer(minLength: 0)

                Button { toggleLike() } label: {
                    Image(systemName: store.isLiked(player.song?.id) ? "heart.fill" : "heart")
                        .font(.system(size: 17))
                        .foregroundStyle(store.isLiked(player.song?.id)
                                         ? Color.hex(0xE15C6B)
                                         : Color.white.opacity(0.72))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("喜欢")
            }

            // ② 进度条 + 两端时间
            progressBar

            // ③ 控制行：循环 / 上一首 / 播放 44 / 下一首 / 播放列表
            controlsRow
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: width, height: height, alignment: .center)
        .glassSurface(cornerRadius: cardCorner, material: .ultraThinMaterial,
                      tint: Color.black, fillOpacity: 0.22, darkFillOpacity: 0.28,
                      strokeOpacity: 0.22)
        .contentShape(RoundedRectangle(cornerRadius: cardCorner, style: .continuous))
        // 点卡片（按钮 / 进度条拖动区以外）＝进沉浸播放（同页全屏，不弹第二个页面）
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.22)) { immersive.toggle() }
        }
        // 长按卡片＝批注本。截图里卡片上只有「封面 / 歌名 / 唱针 / 进度 / 控制」这几样，
        // 原来那条 heart / 评论 / 分享的次要行被整行删掉了，批注本改成藏在长按里，功能不丢、版面不脏。
        .onLongPressGesture { showAnnotations = true }
        .accessibilityElement(children: .contain)
    }

    private var progressBar: some View {
        VStack(spacing: 5) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.25))
                        .frame(height: 3)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(geo.size.width * fraction, fraction > 0 ? 3 : 0), height: 3)
                }
                .frame(maxHeight: .infinity, alignment: .center)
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
            .frame(height: 14)

            HStack(spacing: 0) {
                Text(MusicTime.short(showSeconds))
                Spacer(minLength: 0)
                Text(MusicTime.remaining(total: total, elapsed: showSeconds))
            }
            .font(.system(size: 11))
            .foregroundStyle(Color.white.opacity(0.62))
            .monospacedDigit()
        }
    }

    private var controlsRow: some View {
        HStack(spacing: 0) {
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatSymbol)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("循环模式")

            Spacer(minLength: 0)

            Button { player.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上一首")

            Spacer(minLength: 0)

            Button { player.toggle() } label: {
                ZStack {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 44, height: 44)
                    if player.isLoading {
                        ProgressView().tint(Color.black)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(Color.black)
                            // play.fill 视觉重心偏左，补 2pt
                            .offset(x: player.isPlaying ? 0 : 2)
                    }
                }
                .frame(width: 48, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

            Spacer(minLength: 0)

            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下一首")

            Spacer(minLength: 0)

            Button { showQueue = true } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放列表")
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
