import SwiftUI

/// 主界面 TabBar（3 tab：主页 / 聊天 / 设置）。
///
/// Dock 完全用苹果原生的，不自己画：
/// - iOS 26+：系统自动给 Liquid Glass 玻璃 Dock；
/// - iOS 16–18：标准 tab bar（`.tint` 跟随品牌墨靛蓝）。
///
/// 背景只在**这一层**挂一次（`AppBackground()` 放在 ZStack 最底层）：
/// 以前各 tab 页各挂一份，切 tab / 关 sheet / 回前台时会有一块重绘空窗（用户看到「背景没了/闪白」）。
/// 现在 TabView 叠在同一个背景上，各 tab 页内部**不再铺不透明底色**。
/// 16–18 还要把 tab bar 自带的系统不透明底去掉，否则底部会是一条盖住背景的灰白色；
/// iOS 26 的玻璃 Dock 是系统视觉，不动它。
///
/// 二级页面收起 Dock：由被 push 的目的页自己声明 `.toolbar(.hidden, for: .tabBar)`
/// （聊天详情在 `ChatView` 里声明）。在外层加会把列表根页的 Dock 一起藏掉。
/// 商城走 `fullScreenCover`，本来就整屏盖住 Dock。
struct MainTabView: View {
    @EnvironmentObject private var session: Session
    /// 功能开关（2026-12-01）：服务端一改，这一层要**立刻**重绘。
    /// `AevisHosts` 是纯 static 没有 `objectWillChange`，靠 `featuresTick` 这个信号驱动。
    @ObservedObject private var gate = AppGate.shared

    @State private var selected: Int = 0
    @State private var showShop = false
    /// 商城初始 tab：主页「按次计费」进来时直接落到按次 tab（index 2）
    @State private var shopInitialTab = 0
    /// 会员独立页（2026-11-23 拆页）：与商城各自一张 fullScreenCover，返回层级不串。
    @State private var showMember = false
    /// 广场（2.8）：改成从右往左滑出的**全屏二级菜单**，不用上下滑 sheet。
    /// 用同层 ZStack 覆盖，连底部 Dock 一起盖住；转场统一走 AEMotion.pageTransition。
    @State private var showPlaza = false
    @State private var plazaTab = 0

    var body: some View {
        ZStack {
        // 背景已上移到 `AevisApp.root` 的 `AppBackgroundHost`（2026-11-25）：
        // 全 App 只有一份背景，登录页 / 全屏页也统一。这里不再自铺，避免同一张图解码两次。
        TabView(selection: $selected) {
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
                .modifier(ClearTabBarBackground())
                .tabItem { Label("主页", systemImage: "house.fill") }
                .tag(0)

            // 聊天 tab 受 `features.chat` 管（2026-12-01「开关即时生效」）。
            // TabView 的 tag 不要求连续：关掉中间这个后，剩下 0 / 2 仍然正常工作。
            // 开关变化时 `onChange(gate.featuresTick)` 会把 `selected` 从已隐藏的 1 拨回 0。
            if AevisHosts.featureEnabled("chat") {
                ChatListView()
                    .modifier(ClearTabBarBackground())
                    .tabItem { Label("聊天", systemImage: "bubble.left.and.bubble.right.fill") }
                    .tag(1)
            }

            SettingsView()
                .modifier(ClearTabBarBackground())
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(2)
        }
        // 2026-12-06 用户要求：iOS 18/26/27 都要「胶囊 Dock」。
        // 系统 tab bar 只有 iOS 26+ 才是 Liquid Glass 胶囊，18 及以前是平板一条；
        // 所以这里把系统 bar 整个藏掉，自绘一个浮动胶囊，全版本一致。
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom, spacing: 0) { capsuleDock }
        .tint(AE.accent)   // 选中项跟随品牌墨靛蓝（深色模式自动提亮，不用固定 accentDeep）
        // 2026-12-05 用户报「往上滑顶部变透明」：导航栏同样强制可见 + 纸色底。
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(Color.paper.opacity(0.97), for: .navigationBar)
        .fullScreenCover(isPresented: $showShop) { ShopView(initialTab: shopInitialTab) }
        .fullScreenCover(isPresented: $showMember) { MemberView() }

        if showPlaza {
            PlazaView(initialTab: plazaTab, onClose: {
                withAnimation(AEMotion.pageAnimation) { showPlaza = false }
            })
            .environmentObject(session)
            .transition(AEMotion.pageTransition)
            .zIndex(1)
        }
        }
        .animation(AEMotion.pageAnimation, value: showPlaza)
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
        }
        // 聊天加号面板里「去表情包 tab 下载」：直接右滑打开广场表情包页。
        .onReceive(NotificationCenter.default.publisher(for: CharacterSettingsView.openStickerPlaza)) { _ in
            // 聊天加号面板的「去表情包 tab」同样受开关约束，关掉后这条通知不再拉起广场。
            guard AevisHosts.featureEnabled("stickers") || AevisHosts.featureEnabled("plaza") else { return }
            plazaTab = 1
            withAnimation(AEMotion.pageAnimation) { showPlaza = true }
        }
    }
}

/// Dock 背景（2026-11-24 修「底部框怪怪的」）：iOS 16–18 原来把 tab bar 背景强行
/// `.hidden`，自定义背景从底下透上来但系统分隔线/边框还在，看起来像一条突兀的框。
/// 改成原生 `Material.regular` 磨砂底：明暗自动适配、边框自然消失，与全局
/// `AppBackground()` 同一质感；iOS 26+ 保留系统 Liquid Glass Dock 不动。

    // MARK: - 自绘胶囊 Dock（2026-12-06）

    private struct DockItem: Identifiable {
        let id: Int
        let title: String
        let icon: String
    }

    private var dockItems: [DockItem] {
        var items: [DockItem] = [DockItem(id: 0, title: "主页", icon: "house.fill")]
        if AevisHosts.featureEnabled("chat") {
            items.append(DockItem(id: 1, title: "聊天", icon: "bubble.left.and.bubble.right.fill"))
        }
        items.append(DockItem(id: 2, title: "设置", icon: "gearshape.fill"))
        return items
    }

    /// 浮动胶囊：选中项展开成实底胶囊，未选中只有图标。
    /// 材质用 `.ultraThinMaterial`，背景图再花也能透出一点，但不会像系统 tab bar 那样整条变透明。
    private var capsuleDock: some View {
        HStack(spacing: 4) {
            ForEach(dockItems) { item in
                let on = selected == item.id
                Button {
                    guard !on else { return }
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        selected = item.id
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.icon)
                            .font(.system(size: 16, weight: .semibold))
                        if on {
                            Text(item.title)
                                .font(.system(size: 13, weight: .semibold))
                                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        }
                    }
                    .foregroundStyle(on ? Color.white : AE.textSecondary)
                    .padding(.horizontal, on ? 16 : 18)
                    .frame(height: 44)
                    .background(
                        Capsule(style: .continuous)
                            .fill(on ? AE.accentDeep : Color.clear)
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(Color.white.opacity(0.30), lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 14, y: 6)
        .padding(.horizontal, 52)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

private struct ClearTabBarBackground: ViewModifier {
    func body(content: Content) -> some View {
        // 2026-12-05 用户报「滑到底 Dock 变透明 / 变浅」：
        // 之前只给 iOS<26 设材质，iOS 26 的 Liquid Glass 在滚动到底时会自动变清透。
        // 现在**所有版本**都强制 visible + 一层接近不透明的纸色底，
        // 背景图再花也不会透上来，滚动到底颜色也不再跳。
        content
            .toolbarBackground(.visible, for: .tabBar)
            .toolbarBackground(Color.paper.opacity(0.97), for: .tabBar)
    }
}
