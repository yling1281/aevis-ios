import SwiftUI
import UIKit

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
/// 商城 / 会员 / 广场都是同层 ZStack 整页覆盖（从右往左），本来就整屏盖住 Dock。
struct MainTabView: View {
    @EnvironmentObject private var session: Session
    /// 2026-12-12 暗色修复：导航栏底色要分模式（深色用磨砂，不再糊 97% 纸色）。
    @Environment(\.colorScheme) private var scheme
    /// 功能开关（2026-12-01）：服务端一改，这一层要**立刻**重绘。
    /// `AevisHosts` 是纯 static 没有 `objectWillChange`，靠 `featuresTick` 这个信号驱动。
    @ObservedObject private var gate = AppGate.shared
    /// 点通知后要打开的角色（PushCenter 持有；ChatListView 消费）。
    @ObservedObject private var push = PushCenter.shared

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
    /// 二级页是否要求收起 Dock（由被 push 的页面通过 preference 上报）。
    @State private var dockHidden = false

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
        .onPreferenceChange(CapsuleDockHiddenKey.self) { hidden in
            if dockHidden != hidden {
                withAnimation(.easeInOut(duration: 0.18)) { dockHidden = hidden }
            }
        }
        .tint(AE.accent)   // 选中项跟随品牌墨靛蓝（深色模式自动提亮，不用固定 accentDeep）
        // 2026-12-05 用户报「往上滑顶部变透明」：导航栏同样强制可见 + 纸色底。
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(navigationBarFill, for: .navigationBar)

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
        if showMember {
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
        }
        .animation(AEMotion.pageAnimation, value: showPlaza)
        .animation(AEMotion.pageAnimation, value: showShop)
        .animation(AEMotion.pageAnimation, value: showMember)
        // 2026-12-06：上一版出现「两个 Dock」——TabView 上的 toolbar(.hidden) 不生效。
        // 用 UIKit 外观直接把系统 tab bar 藏掉，双 Dock 立刻消失。
        .onAppear {
            UITabBar.appearance().isHidden = true
            // 冷启动点通知：进主界面时直接切到聊天 tab（角色由 ChatListView 消费）。
            if push.pendingPersonaID != nil && AevisHosts.featureEnabled("chat") {
                selected = 1
            }
        }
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
        }
        // 聊天加号面板里「去表情包 tab 下载」：直接右滑打开广场表情包页。
        .onReceive(NotificationCenter.default.publisher(for: CharacterSettingsView.openStickerPlaza)) { _ in
            // 聊天加号面板的「去表情包 tab」同样受开关约束，关掉后这条通知不再拉起广场。
            guard AevisHosts.featureEnabled("stickers") || AevisHosts.featureEnabled("plaza") else { return }
            plazaTab = 1
            withAnimation(AEMotion.pageAnimation) { showPlaza = true }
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
        HStack(spacing: 12) {
            ForEach(dockItems) { item in
                dockButton(item)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .modifier(GlassDockBackground())
        .padding(.horizontal, 34)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func dockButton(_ item: DockItem) -> some View {
        let on = (selected == item.id)
        Button {
            if !on {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
                    selected = item.id
                }
            }
        } label: {
            dockLabel(item, on: on)
        }
        .buttonStyle(.plain)
    }

    /// 固定宽度（选中 96 / 未选 60）：靠 `frame` 而不是 padding 撑开，
    /// 这样切换 tab 时其它项不会被推着走（用户说的「撞掉」就是宽度变化导致的挤动）。
    @ViewBuilder
    private func dockLabel(_ item: DockItem, on: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: item.icon)
                .font(.system(size: 17, weight: .semibold))
            if on {
                Text(item.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
            }
        }
        // 2026-12-12 暗色修复：未选中图标 0.55 压在亮照片上的 Dock 上只剩 **2.51:1**（<3）。
        // 深色提到 0.78（3.44:1）；浅色仍是 0.55，一个像素没动。
        .foregroundStyle(on ? Color.white
                            : Color.adaptive(dark: AE.textPrimary.opacity(0.78),
                                             light: AE.textPrimary.opacity(0.55)))
        .frame(width: on ? 96 : 60, height: 46)
        .background(
            Group {
                if on {
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [AE.accentLift, AE.accentDeep],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(Color.white.opacity(0.28), lineWidth: 0.7)
                        )
                        .shadow(color: AE.accentDeep.opacity(0.35), radius: 8, y: 3)
                }
            }
        )
        .contentShape(Capsule())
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

/// Dock 玻璃底（2026-12-06 用户要「iOS 26 那种玻璃型」）。
/// - iOS 26+：直接用系统的 Liquid Glass（`.glassEffect`），有折射和高光；
/// - iOS 16–18：用超薄材质 + 顶部高光 + 细描边模拟，视觉尽量靠近。
private struct GlassDockBackground: ViewModifier {
    // 2026-12-06：当前 CI 的 Xcode 还没有 iOS 26 的 .glassEffect API
    // （编译报 "has no member 'glassEffect'"），所以全版本统一用
    // 「超薄材质 + 顶部高光 + 渐变描边」模拟玻璃，视觉上接近 Liquid Glass。
    // 等 SDK 支持后再加 `#available(iOS 26.0, *)` 分支换系统实现。
    //
    // ⚠️ 2026-12-12 暗色修复：高光/描边原本是写死的白（0.55 / 0.70），深色下
    // 描边 vs Dock 底 **5.96:1** —— 像在深色胶囊上贴了一圈白胶带。现在按模式分开：
    // 深色 高光 0.28/0.06、描边 0.34/0.08（实测描边落差 5.96 → 2.65）；浅色数值一字未改。
    private var highlightTop: Color {
        Color.adaptive(dark: Color.white.opacity(0.28), light: Color.white.opacity(0.55))
    }
    private var highlightMid: Color {
        Color.adaptive(dark: Color.white.opacity(0.06), light: Color.white.opacity(0.10))
    }
    private var strokeTop: Color {
        Color.adaptive(dark: Color.white.opacity(0.34), light: Color.white.opacity(0.70))
    }
    private var strokeBottom: Color {
        Color.adaptive(dark: Color.white.opacity(0.08), light: Color.white.opacity(0.15))
    }

    func body(content: Content) -> some View {
        content
            .background(
                ZStack {
                    Capsule(style: .continuous).fill(.ultraThinMaterial)
                    Capsule(style: .continuous).fill(Color.white.opacity(0.10))
                }
            )
            .overlay(
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [highlightTop,
                                     highlightMid,
                                     Color.clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .allowsHitTesting(false)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [strokeTop, strokeBottom],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: Color.black.opacity(0.18), radius: 16, y: 6)
    }
}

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
