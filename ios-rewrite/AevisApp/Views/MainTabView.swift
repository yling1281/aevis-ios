import SwiftUI
import UIKit

/// 主界面 TabBar（3 tab：主页 / 聊天 / 设置）。
///
/// Dock 是**自绘的浮动胶囊**（2026-12-06 起，系统 bar 全部藏掉），不是系统原生 tab bar：
/// - iOS 26+：胶囊底走 `AEGlassSurface` → 系统液态玻璃（`glassEffect`），有折射和高光；
/// - iOS 16–18：同一入口回落静态磨砂（`Material` + 极薄膜 + 细描边 + 内高光）。
/// 2026-12-13：以前 Dock 是手搓材质、注释还写着「CI 没有 glassEffect API」，那条已过期 ——
/// 详见文件末尾「Dock 玻璃底」那段说明。
///
/// 背景只在**这一层**挂一次（`AppBackground()` 放在 ZStack 最底层）：
/// 以前各 tab 页各挂一份，切 tab / 关 sheet / 回前台时会有一块重绘空窗（用户看到「背景没了/闪白」）。
/// 现在 TabView 叠在同一个背景上，各 tab 页内部**不再铺不透明底色**。
/// 16–18 还要把 tab bar 自带的系统不透明底去掉，否则底部会是一条盖住背景的灰白色；
/// iOS 26 的玻璃 Dock 是系统视觉，不动它。
///
/// 二级页面收起 Dock：由被 push 的目的页自己声明 `.toolbar(.hidden, for: .tabBar)`
/// （聊天详情在 `ChatView` 里声明）。在外层加会把列表根页的 Dock 一起藏掉。
/// 商城 / 会员 / 广场都是同层 ZStack 整页覆盖（从右往左），本来就整屏盖住 Dock。
struct MainTabView: View {
    @EnvironmentObject private var session: Session
    /// 2026-12-12 暗色修复：导航栏底色要分模式（深色用磨砂，不再糊 97% 纸色）。
    @Environment(\.colorScheme) private var scheme
    /// iPad 真机适配（2026-12-31）：按**设备惯用法**分支，不用 horizontalSizeClass ——
    /// 避免大屏 iPhone 横屏或 iPad 分屏变成 compact/regular 时误入另一套导航（侧栏 / Dock 错乱）。
    /// iPad（含 11 英寸横竖屏）恒走自绘侧栏 + 详情双栏；iPhone 恒走原 TabView + 胶囊 Dock，一字不动。
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    /// 功能开关（2026-12-01）：服务端一改，这一层要**立刻**重绘。
    /// `AevisHosts` 是纯 static 没有 `objectWillChange`，靠 `featuresTick` 这个信号驱动。
    @ObservedObject private var gate = AppGate.shared
    /// 点通知后要打开的角色（PushCenter 持有；ChatListView 消费）。
    @ObservedObject private var push = PushCenter.shared
    /// 统一深链（2026-12-13）：`aevis://shop|chat|activity|member|me|notice` 都从这里出票，
    /// 本视图只负责「把票落到下面这些既有的 @State 上」，不另造导航栈。
    @ObservedObject private var deepLink = DeepLinkRouter.shared
    /// 语音通话（2026-12-17）
    @ObservedObject private var call = CallSession.shared

    @State private var selected: Int = 0
    @State private var showShop = false
    /// 商城初始 tab：主页「按次计费」进来时直接落到按次 tab（index 2）
    @State private var shopInitialTab = 0
    /// 会员独立页（2026-11-23 拆页）：与商城各自一张整页覆盖，返回层级不串。
    /// 2026-12-12 起改成同层 ZStack + pagePopTransition（从右往左进、返回往右退），不再用 fullScreenCover。
    @State private var showMember = false
    /// 广场（2.8）：改成从右往左滑出的**全屏二级菜单**，不用上下滑 sheet。
    /// 用同层 ZStack 覆盖，连底部 Dock 一起盖住；转场统一走 AEMotion.pagePopTransition。
    @State private var showPlaza = false
    @State private var plazaTab = 0
    /// 活动中心（2026-12-13）：深链 `aevis://activity` 进来时整页覆盖（不依赖主页那个 tab 在不在）。
    @State private var showActivity = false
    /// 二级页是否要求收起 Dock（由被 push 的页面通过 preference 上报）。
    @State private var dockHidden = false
    /// Dock 选中高亮的滑动命名空间：整块高亮在三个位置之间「滑」过去，
    /// 不是每个按钮各亮一下（用户要的「biu 一下」就是这个）。
    @Namespace private var dockNS: Namespace.ID
    /// 每一项的「被点次数」——只当弹跳动画的触发器用。
    /// 用字典而不是单值，是为了让**同一时刻只有被点的那个**弹，别的项不动。
    @State private var dockTaps: [Int: Int] = [:]

    var body: some View {
        ZStack {
        // 背景已上移到 `AevisApp.root` 的 `AppBackgroundHost`（2026-11-25）：
        // 全 App 只有一份背景，登录页 / 全屏页也统一。这里不再自铺，避免同一张图解码两次。
        // iPad 自适应：整页覆盖层（商城 / 会员 / 广场 / 活动 / 通话）留在最外层 ZStack，
        // 与下面的导航分支并列，深链 / 开关拦截 / 推送路径两种尺寸类下完全一致。
        if isPad {
            ipadSplitView
        } else {
            compactTabView
        }

        // MARK: 整页二级页（2026-12-12 转场统一）
        // 口径：**进页面 = 从右往左**，**开面板 = 从下往上**。
        // 商城 / 会员是「更深一层」的页面，以前用 `fullScreenCover`（从下往上全屏），
        // 和广场（同层 ZStack + pageTransition）方向不一致 —— 用户反馈「一会儿左右一会儿上下」。
        // 现在三者统一：同层 ZStack 覆盖 + `AEMotion.pagePopTransition`（新页右侧进、
        // 旧页**也往右**退场 —— 返回是弹栈，不能像前进那样往左走），
        // 连底部胶囊 Dock 一起盖住（与 PlazaView 完全一致的做法）。
        if showShop {
            ShopView(initialTab: shopInitialTab, onClose: {
                withAnimation(AEMotion.pageAnimation) { showShop = false }
            })
            .environmentObject(session)
            .transition(AEMotion.pagePopTransition)
            .zIndex(1)
        }
        if showMember && AevisHosts.featureEnabled("member") {
            MemberView(onClose: {
                withAnimation(AEMotion.pageAnimation) { showMember = false }
            })
            .environmentObject(session)
            .transition(AEMotion.pagePopTransition)
            .zIndex(1)
        }

        if showPlaza {
            PlazaView(initialTab: plazaTab, onClose: {
                withAnimation(AEMotion.pageAnimation) { showPlaza = false }
            })
            .environmentObject(session)
            .transition(AEMotion.pagePopTransition)
            .zIndex(1)
        }

        // 活动中心（2026-12-13）：深链 / 推送进来时整页覆盖。
        //
        // 为什么不复用主页那条 `navigationDestination`：主页 push 依赖 HomeView 在栈里且当前是
        // 第 0 个 tab，用户停在聊天页时深链根本推不出来（「点了没反应」）。这里与商城 / 会员 /
        // 广场同层覆盖，任何 tab 上都能直接盖出来，且 `onClose` 自己管返回。
        if showActivity {
            NavigationStack {
                ActivityCenterView(onClose: {
                    withAnimation(AEMotion.pageAnimation) { showActivity = false }
                })
                // 系统边缘右滑返回（2026-12-14）：活动页自己 push 规则页，整页覆盖时
                // 用的是这一条 stack —— 宿主必须挂在这条 stack 内部才拿得到 navigationController。
.onAppear { AEPopGestureGate.install() }
            }
            .environmentObject(session)
            .transition(AEMotion.pagePopTransition)
            .zIndex(2)
        }
        // 语音通话（2026-12-17）：整页 / 小气泡
        if call.phase != .idle && !call.minimized {
            CallView()
                .transition(.opacity)
                .zIndex(3)
        }
        if call.minimized {
            VStack {
                HStack {
                    Spacer()
                    CallBubbleView()
                }
                Spacer()
            }
            .padding(.top, 60)
            .padding(.trailing, 14)
            .zIndex(4)
        }
        }
        .animation(AEMotion.pageAnimation, value: showPlaza)
        .animation(AEMotion.pageAnimation, value: showShop)
        .animation(AEMotion.pageAnimation, value: showMember)
        .animation(AEMotion.pageAnimation, value: showActivity)
        // 二级页收起 Dock 的偏好由外层统一接收：compact 用来收胶囊，regular 下无 Dock 也保持无副作用。
        .onPreferenceChange(CapsuleDockHiddenKey.self) { hidden in
            if dockHidden != hidden {
                withAnimation(.easeInOut(duration: 0.18)) { dockHidden = hidden }
            }
        }
        // 2026-12-06：上一版出现「两个 Dock」——TabView 上的 toolbar(.hidden) 不生效。
        // 用 UIKit 外观直接把系统 tab bar 藏掉，双 Dock 立刻消失。
        .onAppear {
            UITabBar.appearance().isHidden = true
            // 冷启动点通知：进主界面时直接切到聊天 tab（角色由 ChatListView 消费）。
            if push.pendingPersonaID != nil && AevisHosts.featureEnabled("chat") {
                selected = 1
            }
            // 主界面真的上屏了 → 告诉深链路由「可以执行了」，挂起的目标（冷启动/后台收到、
            // 未登录时收到）在这里被放行一次；随后自己再取一次票，覆盖「上屏前就已出票」的情况。
            deepLink.uiReadyNow()
            consumeDeepLink()
        }
        // 深链出票 → 立刻落到既有状态上（`consume` 取完即清，视图重建不会重复执行）。
        .onChange(of: deepLink.ticket?.id) { _ in consumeDeepLink() }
        // 点通知（App 已在主界面）→ 切到聊天 tab；ChatListView 负责打开角色。
        .onReceive(NotificationCenter.default.publisher(for: .aevisOpenPersonaChat)) { _ in
            guard AevisHosts.featureEnabled("chat") else { return }
            selected = 1
        }
        // 功能开关变化 → 把已经打开、但现在被关掉的东西**立刻**收起来。
        // 只隐藏入口是不够的：用户可能正停在商城里，服务端把 shop 关了之后
        // 他还能继续下单（页面已经在内存里）。这一条才是「页面级拦截」。
        .onChange(of: gate.featuresTick) { _ in
            if !AevisHosts.featureEnabled("chat") && selected == 1 { selected = 0 }
            if showShop && !AevisHosts.featureEnabled("shop") { showShop = false }
            if showMember && !AevisHosts.featureEnabled("member") { showMember = false }
            let plazaOn = AevisHosts.featureEnabled("plaza") || AevisHosts.featureEnabled("stickers")
            if showPlaza && !plazaOn {
                withAnimation(AEMotion.pageAnimation) { showPlaza = false }
            }
            // 活动页：服务端把 `activity` 关掉后，深链已经打开的整页也要立刻收起
            // （只藏入口不拦页面 = 用户还能继续用已经打开的页面）。
            if showActivity && !AevisHosts.featureEnabledOrTrue("activity") {
                withAnimation(AEMotion.pageAnimation) { showActivity = false }
            }
        }
        // 聊天加号面板里「去表情包 tab 下载」：直接右滑打开广场表情包页。
        .onReceive(NotificationCenter.default.publisher(for: CharacterSettingsView.openStickerPlaza)) { _ in
            // 聊天加号面板的「去表情包 tab」同样受开关约束，关掉后这条通知不再拉起广场。
            guard AevisHosts.featureEnabled("stickers") || AevisHosts.featureEnabled("plaza") else { return }
            plazaTab = 1
            withAnimation(AEMotion.pageAnimation) { showPlaza = true }
        }
    }
    // MARK: - 尺寸类分支（2026-12-30 iPad 横竖屏自适应）

    /// 主页内容：compact 的 TabView 与 regular 的侧栏详情共用同一份入口回调，避免两边行为分叉。
    private var homeTab: some View {
        HomeView(
            // 功能入口按服务端开关开放；默认全关是预期行为。
            // 传 nil 后 HomeView 内部的兜底弹层也不会被触发（入口格已隐藏）。
            onShop: AevisHosts.featureEnabled("shop") ? { shopInitialTab = 0; showShop = true } : nil,
            onMember: AevisHosts.featureEnabled("member") ? { showMember = true } : nil,
            // 2026-12-03 用户反对「用量提升」跳会员页：改成跳**商城的额度分类**（tab 3）。
            onBuyQuota: AevisHosts.featureEnabled("shop") ? { shopInitialTab = 0; showShop = true } : nil,
            onPerUse: AevisHosts.featureEnabled("shop") ? { shopInitialTab = 2; showShop = true } : nil,
            onPlaza: (AevisHosts.featureEnabled("plaza") || AevisHosts.featureEnabled("stickers")) ? { tab in
                plazaTab = tab
                withAnimation(AEMotion.pageAnimation) { showPlaza = true }
            } : nil
        )
    }

    /// iPhone 以及小屏 iPad 竖屏：原有 3 tab + 自绘浮动胶囊 Dock，一字不改。
    private var compactTabView: some View {
        TabView(selection: $selected) {
            homeTab
                .toolbar(.hidden, for: .tabBar)
                .modifier(ClearTabBarBackground())
                .tabItem { Label("主页", systemImage: "house.fill") }
                .tag(0)

            // 聊天 tab 受 `features.chat` 管（2026-12-01「开关即时生效」）。
            // TabView 的 tag 不要求连续：关掉中间这个后，剩下 0 / 2 仍然正常工作。
            // 开关变化时 `onChange(gate.featuresTick)` 会把 `selected` 从已隐藏的 1 拨回 0。
            if AevisHosts.featureEnabled("chat") {
                ChatListView()
                    .toolbar(.hidden, for: .tabBar)
                    .modifier(ClearTabBarBackground())
                    .tabItem { Label("聊天", systemImage: "bubble.left.and.bubble.right.fill") }
                    .tag(1)
            }

            SettingsView()
                .toolbar(.hidden, for: .tabBar)
                .modifier(ClearTabBarBackground())
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(2)
        }
        // 2026-12-06 用户要求：iOS 18/26/27 都要「胶囊 Dock」。
        // 系统 tab bar 只有 iOS 26+ 才是 Liquid Glass 胶囊，18 及以前是平板一条；
        // 所以这里把系统 bar 整个藏掉，自绘一个浮动胶囊，全版本一致。
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // 2026-12-06：进二级页/详情页时 Dock 要收起来，不能浮在内容上
            if !dockHidden { capsuleDock.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .tint(AE.accent)   // 选中项跟随品牌墨靛蓝（深色模式自动提亮，不用固定 accentDeep）
        // 2026-12-05 用户报「往上滑顶部变透明」：导航栏同样强制可见 + 纸色底。
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(navigationBarFill, for: .navigationBar)
    }

    /// iPad 11（竖屏 834pt / 横屏 1194pt）：自绘 HStack 双栏，侧栏常驻不折叠。
    /// 不用 `NavigationSplitView`：① 系统 `.balanced` 在 iPad 11 竖屏可能把侧栏折成抽屉，用户看不到导航；
    /// ② `homeTab / ChatListView / SettingsView` 各自自带 `NavigationStack`，不依赖外层 split 导航上下文。
    /// 底部胶囊 Dock 在这一分支**绝不渲染**，避免与侧栏重复；`dockHidden` 偏好仍由外层接收，
    /// 二级页调用 `.hidesCapsuleDock()` 不会因此失效。
    private var ipadSplitView: some View {
        HStack(spacing: 0) {
            ipadSidebar
                .frame(width: 240)
            Divider()
            ipadDetail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(AE.accent)
    }

    /// iPad 侧栏：不用 `List(selection:)`——Xcode 26 下 `List` + `ForEach` + `.tag` +
    /// 条件 `.font/.foregroundStyle/.listRowBackground` 堆叠会让 Swift 类型检查超时
    /// （run 53101864986 实测 `MainTabView.swift:271:9: unable to type-check in reasonable time`）。
    /// 改成逐行 Button，语义和外观一致，编译稳定。
    /// 顶部只保留 Text("AEVIS")，不再叠 `.navigationTitle` 造成双标题。
    private var ipadSidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("AEVIS")
                .font(.ae(size: 12, weight: .semibold))
                .foregroundStyle(AE.textSecondary)
                .padding(.horizontal, 14)
                .padding(.top, 12)
            // 侧栏复用 dockItems：聊天项同样受 AevisHosts.featureEnabled("chat") 管。
            ForEach(dockItems) { item in
                ipadSidebarRow(item)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
        .background(navigationBarFill)
    }

    private func ipadSidebarRow(_ item: DockItem) -> some View {
        let on = (selected == item.id)
        return Button {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                selected = item.id
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.icon)
                    .font(.ae(size: 17, weight: .semibold))
                    .frame(width: 24)
                Text(item.title)
                    .font(.ae(size: 15, weight: on ? .semibold : .medium))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(on ? AE.accent.opacity(0.14) : Color.clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(on ? AE.accent : AE.textPrimary)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    @ViewBuilder
    private var ipadDetail: some View {
        switch selected {
        case 1 where AevisHosts.featureEnabled("chat"):
            ChatListView()
        case 2:
            SettingsView()
        default:
            homeTab
        }
    }

    // MARK: - 导航栏底色（2026-12-12 暗色修复）

    /// 导航栏底：**浅色一字未改**（纸色 0.97，实测与照片落差 1.37:1，看着正常）。
    ///
    /// 深色以前也是这条 `Color.paper.opacity(0.97)` —— 但 `Color.paper` 是 adaptive 的，
    /// 深色值 `#141416` 压 97% 合成 `#1A1A1B`，与下面照片落差 **11.60:1**：
    /// 不是白条，是**一条硬黑边**（滚到图就断）。
    /// 深色改用系统超薄磨砂：模糊跟着下方内容走，不再有硬切；
    /// 估算「模糊 ≈ 背景 + 黑 0.40」时名义落差 ~2.6:1（改前 11.60），
    /// 17pt semibold 标题在其上 ~3.5:1（大字号口径 3.0 ✅）。
    // 2026-12-12：`toolbarBackground(_:for:)` 的第一个参数要的是 **ShapeStyle**，
    // 上一版这里返回 `some View`（@ViewBuilder 分支），xcodebuild 直接报
    // "requires that 'some View' conform to 'ShapeStyle'"（run 177 编译失败）。
    // 改成 AnyShapeStyle：分支取值一字未改，只是包一层类型。
    private var navigationBarFill: AnyShapeStyle {
        if scheme == .dark {
            return AnyShapeStyle(.ultraThinMaterial)
        } else {
            return AnyShapeStyle(Color.paper.opacity(0.97))
        }
    }

    // MARK: - 自绘胶囊 Dock（2026-12-06）

    private struct DockItem: Identifiable {
        let id: Int
        let title: String
        let icon: String
    }

    private var dockItems: [DockItem] {
        // 2026-12-13 照 Telegram（纸飞机）那套重做：**每一项都是「图标 + 文字」，一直显示**，
        // 选中不靠「展开成实心胶囊」，靠颜色 + 一块会滑过去的高亮。
        // 用户原话：「就是一条直接切换过去……直接 biu 一下切换过去，跟纸飞机的那个 Dock 栏一样」。
        var items: [DockItem] = [DockItem(id: 0, title: "主页", icon: "house.fill")]
        if AevisHosts.featureEnabled("chat") {
            items.append(DockItem(id: 1, title: "聊天", icon: "bubble.left.and.bubble.right.fill"))
        }
        items.append(DockItem(id: 2, title: "设置", icon: "gearshape.fill"))
        return items
    }

    /// 浮动胶囊：**一条通栏的玻璃条**（照 Telegram 的比例，左右各留 16，不再是一条窄窄的小胶囊）。
    ///
    /// 2026-12-13（液态玻璃补全）：整条 Dock 是**一块**胶囊，所以背景直接走 `AEGlassSurface`
    /// （`glassSurface(in: Capsule())`）—— iOS 26 上就是系统液态玻璃（折射 / 边缘高光系统自己画），
    /// 老系统仍是原来那套「超薄磨砂 + 薄膜 + 细描边 + 内高光」（同一个 `legacy`，不再有第二份实现）。
    /// ⚠️ 这里**不**包 `AEGlassMerge`：三个图标不是各自独立的玻璃块，没有可融合的相邻玻璃，
    /// 硬包一层只会多一次离屏合成，白掉帧。
    private var capsuleDock: some View {
        HStack(spacing: 4) {
            ForEach(dockItems) { item in
                dockButton(item)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
        .glassSurface(in: Capsule(style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func dockButton(_ item: DockItem) -> some View {
        let on = (selected == item.id)
        Button {
            // 用户口径（2026-12-13）：「点一下这个是肯定动的」——
            // 所以**点当前这项也要弹**，不能因为「已经选中」就什么都不发生。
            dockTaps[item.id, default: 0] += 1
            guard !on else { return }
            // 「biu 一下」：高亮块不是每个按钮自己亮一下，而是用 `matchedGeometryEffect`
            // 从上一个位置**滑**到新位置（同一块视图换坐标），走弹簧曲线。
            // 参数照 Telegram 的手感：起步快、收尾略有回弹，但不过冲。
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                selected = item.id
            }
        } label: {
            dockLabel(item, on: on)
        }
        .buttonStyle(.plain)
    }

    /// 每一项：图标在上、文字在下，**三个都常驻显示**（不再只有选中项带文字）。
    /// 选中态只改颜色（品牌色）+ 底下那块滑动高亮，宽度三项完全等分，切换时不会有任何挤动。
    @ViewBuilder
    private func dockLabel(_ item: DockItem, on: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: item.icon)
                .font(.ae(size: 20, weight: .semibold))
                .frame(height: 22)
            Text(item.title)
                .font(.ae(size: 10, weight: on ? .semibold : .medium))
                .lineLimit(1)
        }
        // 2026-12-12 暗色修复口径不变：未选中在亮照片上要够看得见（深色 0.72 / 浅色 0.52）。
        .foregroundStyle(on ? AE.accent
                            : Color.adaptive(dark: AE.textPrimary.opacity(0.72),
                                             light: AE.textPrimary.opacity(0.52)))
        // 图标 + 文字一起弹（高亮块不参与，所以挂在 `foregroundStyle` 之后、
        // 撑满宽度之前 —— 缩放只作用于这一组内容，不会把底下的高亮一起缩放）
        .modifier(DockBounce(trigger: dockTaps[item.id] ?? 0))
        .frame(maxWidth: .infinity)
        .frame(height: 46)
        .background {
            if on {
                // 2026-12-13 用户：「下面那个都是圆的，为啥这个划过去还是方的」——
                // 外层 Dock 是 Capsule，高亮却是圆角矩形，滑起来就显得棱角。统一成 Capsule，
                // 跟整条 Dock 的轮廓同一形状，滑动时不会在两端透出方角。
                Capsule(style: .continuous)
                    .fill(AE.accent.opacity(0.14))
                    .matchedGeometryEffect(id: "dockHighlight", in: dockNS)
            }
        }
        .contentShape(Rectangle())
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    // MARK: - 深链执行（2026-12-13）

    /// 取一张票并执行。票是一次性的，`consume()` 里已经清空，所以重绘 / 重新上屏都不会重复。
    private func consumeDeepLink() {
        guard let target = deepLink.consume() else { return }
        applyDeepLink(target)
    }

    /// 把深链目标落到**既有**状态上（不另造导航栈、不新开一套页面）。
    ///
    /// 每个分支都先过功能开关：服务端关掉的页面，深链也不能把它硬拉起来。
    /// `pay` / `login` 不在这里处理 —— 它们要查单 / 换 token，仍由 `AevisApp.onOpenURL`
    /// 里现成的 `PayReturnCenter` / `LoginReturnCenter` 负责。
    private func applyDeepLink(_ target: DeepLinkTarget) {
        switch target.page {
        case .shop:
            guard AevisHosts.featureEnabled("shop") else { return }
            closeOverlays(keep: .shop)
            shopInitialTab = target.shopTabIndex
            showShop = true
            NSLog("[DeepLink] 打开商城 tab=\(shopInitialTab)")

        case .chat:
            guard AevisHosts.featureEnabled("chat") else { return }
            let pid = target.personaID
            if pid.isEmpty {
                // 没有指定角色：回聊天列表（用户口径：「点击通知能调用进对应角色的聊天框内」，
                // 但没带角色时至少要到列表，不能什么都不发生）。
                selected = 1
            } else {
                // 复用 PushCenter → ChatListView 现成的「打开某个角色」链路（含冷启动兜底）。
                PushCenter.shared.handleTap(personaID: pid, personaName: target.personaName)
            }

        case .activity:
            closeOverlays(keep: .activity)
            withAnimation(AEMotion.pageAnimation) { showActivity = true }

        case .member:
            guard AevisHosts.featureEnabled("member") else { return }
            closeOverlays(keep: .member)
            showMember = true

        case .me:
            closeOverlays(keep: .me)
            selected = 2

        case .notice:
            // 公告弹层挂在根视图（`NoticeSheetHost`），这里只要让它「再弹一次」。
            Task { await NoticeCenter.shared.reopen() }

        case .web:
            if let url = target.webURL {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }

        case .pay, .login:
            break
        }
    }

    /// 打开一个新整页前，把其它整页收掉：否则深链在「商城已打开」时再打开活动，
    /// 两层都会在 ZStack 里挂着，返回时用户会看到底下还压着一个旧页面。
    private func closeOverlays(keep: DeepLinkPage) {
        if keep != .shop, showShop {
            withAnimation(AEMotion.pageAnimation) { showShop = false }
        }
        if keep != .member, showMember {
            withAnimation(AEMotion.pageAnimation) { showMember = false }
        }
        if keep != .activity, showActivity {
            withAnimation(AEMotion.pageAnimation) { showActivity = false }
        }
    }
}

/// Dock 图标的「点一下弹一下」。
///
/// 为什么自己写：`symbolEffect(.bounce)` 是 **iOS 17+** 的 API，本工程部署目标 iOS 16，
/// 用它会在老系统上直接不可用（而且 `_ios_selfcheck` 里 symbolEffect 是禁用的）。
/// 这里用「先压扁 → 弹簧回弹」两拍模拟，阻尼给到 0.45 才有明显的过冲弹跳感。
///
/// `trigger` 一变就弹一次：所以**点当前已选中的项也会弹**（用户要求「点一下这个是肯定动的」），
/// 切换 tab 时新选中项同时也弹（用户要求「切换过去那个图标有动效」）。
private struct DockBounce: ViewModifier {
    var trigger: Int
    @State private var scale: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .onChange(of: trigger) { _ in
                withAnimation(.easeOut(duration: 0.08)) { scale = 0.84 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.45)) { scale = 1 }
                }
            }
    }
}

/// Dock 背景（2026-11-24）：系统 tab bar 已在本版隐藏（改自绘胶囊），
/// 这里保留给仍挂着 `.modifier(ClearTabBarBackground())` 的页面做兜底，
/// 万一系统 bar 又出现，也不会是一条透明白带。
private struct ClearTabBarBackground: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    // 同 navigationBarFill：需 ShapeStyle，不能给 View（否则 build 报错）。
    private var fill: AnyShapeStyle {
        // 深色下与导航栏同口径：纸色 0.97 在深色里是一块死黑，换磨砂（浅色一字未改）
        if scheme == .dark {
            return AnyShapeStyle(.ultraThinMaterial)
        } else {
            return AnyShapeStyle(Color.paper.opacity(0.97))
        }
    }

    func body(content: Content) -> some View {
        content
            .toolbarBackground(.visible, for: .tabBar)
            .toolbarBackground(fill, for: .tabBar)
    }
}

// MARK: - Dock 玻璃底（2026-12-13 收口到 AEGlassSurface）
//
// 这里原来有一个手搓的 `GlassDockBackground`：`.ultraThinMaterial` + 白膜 + 渐变高光
// + 渐变描边 + 自算阴影，一整套材质自己画。它当时的理由是「CI 的 Xcode 还没有 iOS 26 的
// `.glassEffect` API，编译报 has no member」—— **这条结论已经过期**：
// 2026-12-13 起 CI 改为优先选 Xcode 26（iOS 26 SDK / Swift 6.2），
// 证据就是 `.github/workflows/build-ipa-rewrite.yml` 里的 `Select Xcode 26 (Liquid Glass SDK)`。
//
// 现在 Dock 直接走 `AEGlassSurface`（见 `capsuleDock`）：
// - 工具链是 26 → 自动就是系统液态玻璃，Dock 和系统其他地方一个质感；
// - 哪天真退回老工具链 → `#if compiler(>=6.2)` 把液态玻璃整段剥掉，自动回落静态磨砂，代码不用再动。
// 手搓那套材质已删除：全 App 只允许有一个玻璃实现，否则用户又会看到「只有音乐页是玻璃」。

/// 二级页声明「收起 Dock」的通道（2026-12-06）。
/// 被 push 的页面挂 `.hidesCapsuleDock()`，MainTabView 收到后把胶囊收起来。
struct CapsuleDockHiddenKey: PreferenceKey {
    static var defaultValue: Bool = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

extension View {
    func hidesCapsuleDock() -> some View {
        preference(key: CapsuleDockHiddenKey.self, value: true)
    }
}
