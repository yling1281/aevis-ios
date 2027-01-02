import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 设置 /「我的」（2026-12-11 按用户给的竞品截图重组：账号 / 配置 / 系统 三组卡片）。
///
/// 结构（顺序与截图一致）:
/// - 顶部用户卡（圆头像 + 昵称 + 「账号 xxx」+ 会员小标签 + 右箭头）→ 账号中心（全屏）
/// - 分组「账号」：个人信息（账号信息页 `AccountInfoView`）/ 个人资料（`ProfileEditView`）/ 我的墨点（右值真实余额）/ 账号与安全
/// - 分组「配置」：聊天配置（整页 ChatConfigView）/ 存储配置 / 主题配置 / 通知与推送 / 外观与显示
/// - 分组「系统」：服务器（右值「主服务器」）/ 关于（右值版本号）/ 记录
/// - 底部红色「退出登录」（居中，无卡片底）
///
/// **一条功能都没删**：原来的 8 个二级页全部还在，只是按新分组重新入口——
/// 账号与安全 → 账号组；存储配置 = 原「数据与备份」；通知与推送 → 配置组；
/// 记录（原「福利与记录」，2026-12：只剩日志 + 公众号绑定）→ 系统组；
/// 「上下文与记忆」收进 `ChatConfigView` 的「更多上下文设置」；
/// 「外观与显示」（主题深浅 + 字号）与「聊天与服务器」里的主题配置都保留为行入口。
///
/// 视觉照截图：组标题小灰字、卡片白底圆角 16、行高 52、行间发丝线、右侧淡灰 `chevron.right`；
/// 整页透明（`Color.clear`），背景由全局 `AppBackground` 透上来。
struct SettingsView: View {
    @EnvironmentObject private var session: Session
    // 2026-12-14：**留作整页关闭用**，当前没有任何调用点 —— 别再用它做二级页返回。
    // 原因：`SettingsView` 本身就是 `NavigationStack` 的根，它身上的 `dismiss` 指向「设置这一层」
    // 的呈现上下文，压根没有可 pop 的页面；二级页（账号与安全 / 存储配置 / 通知与推送 …）的
    // 返回一律由 `AESettingsPushedChrome` 自己的 `@Environment(\.dismiss)` 负责。
    @Environment(\.dismiss) private var dismiss

    /// 只为了「货币名热更新 → 重绘」：`HotConfig.texts()` 是同步读快照，需要订阅源才刷新。
    @ObservedObject private var bootstrap = AppBootstrap.shared

    /// 2026-12-13 用户：「云端同步的后端和数据那些全部砍掉，接口都不留」——
    /// 设置页不再订阅备份/人设上云单例，也不再有任何「上云 / 立即同步」入口。
    /// 相关类本身留着（另一个 worker 会把它改成空实现），只是本页一行都不再碰它们。
    @ObservedObject private var push = PushCenter.shared

    /// Bark 是账号级：输入原文交给服务端 `/v1/proactive/bark` 规范化；
    /// 本地只存服务端返回的纯 key（打码展示）+ server，输入框保存后清空。
    @AppStorage("aevisBarkKey") private var barkKey = ""
    @AppStorage("aevisBarkServer") private var barkServer = "https://api.day.app"
    // 2026-12-07 用户确认「我知道代价」→ 默认开启后台保活。
    // 注意：@AppStorage 的默认值只在 key 不存在时生效，老用户已经存过 false 的不会被覆盖。
    @AppStorage("aevisKeepAlive") private var keepAlive = true
    @State private var barkSaving = false
    @State private var barkTesting = false
    @State private var barkTip = ""
    @State private var barkMasked = ""

    // 2026-12-12：暗色模式掐掉，`themeMode` 不再有 UI/判定引用，这里的 @AppStorage 一并删掉
    // （键名本身仍留在 `LocalStoreExt` 的备份键清单里，老备份照样能还原）。
    @AppStorage("msgSize") private var msgSize = 1
    // 2.71：输出风格不再有全局开关，只按角色存 `aevisStyle_<pid>`（见 CharacterSettingsView）。
    // 旧的 chatOutputStyle 仅作为老用户没设过角色风格时的兜底，保留在 APIClient 读取，不在设置页暴露。

    /// 背景（第 3 轮）：预设索引与 AppBackground.Preset 的 rawValue 对齐。
    /// 详细调节都移到「主题配置」页，这里只读出来显示当前用的是哪套。
    @AppStorage("aevisBgStyle") private var bgStyle = 0
    @AppStorage("aevisBgImagePath") private var bgImagePath = ""

    /// 账号中心：点顶部用户卡片 / 个人信息 / 个人资料 打开（**全屏**，2026-12-11 用户要求）。
    @State private var showAccount = false
    /// 我的墨点：**push 进会员页**（2026-12 修转场）——
    /// 以前这里是 `showMember` + ZStack 覆盖 + `pageTransition`：进页从右往左、
    /// 返回却往**左**滑走（`pageTransition` 的 removal 是 leading），看着像「biu 一下闪没」，
    /// 而且没有返回手势。现在改成 `NavigationLink` push（见 `accountCard`），
    /// 系统转场 + 系统 interactive pop 手势，和其它二级页一模一样。
    /// 关于：整页全屏（用户：「关于也是全屏，它不是一个这种二级页面」）。
    @State private var showAbout = false

    // 2.71：手动云端恢复已移除，聊天记录不再从云端回灌。

    /// 聊天记录导出：复用 LocalStore.exportChatArchive()，结果走系统分享面板。
    @State private var shareURL: URL?
    /// 聊天记录导入：fileImporter + 结果提示（复用 LocalStore.importChatArchive）。
    @State private var showImporter = false
    @State private var importMessage = ""
    @State private var showImportAlert = false

    /// 顶部用户卡片：昵称 / 会员状态来自 `/v1/me`（Session 上只有 avatar，没有昵称）。
    @State private var nickname = ""
    @State private var memberActive = false
    @State private var memberDays = 0
    @State private var profileLoaded = false
    /// 墨点余额（`/v1/points`）；nil = 还没取到，右值显示「—」而不是编个 0。
    @State private var points: Int?

    /// 4 个背景预设的名字（顺序 / rawValue 必须与 AppBackground.Preset 一致）。
    private let bgNames = ["奶油", "柔紫", "海盐", "深空"]
    /// 退出登录的红色（与账号中心同一支）。
    private let dangerRed = Color.hex(0xE5484D)

    var body: some View {
        // 2026-12-12 转场统一（口径：**进页面从右往左 / 开面板从下往上**）：
        // 「账号中心 / 关于 / 会员」都是整页二级页，以前用 `fullScreenCover`（从下往上全屏），
        // 跟本页其它二级页（NavigationLink push，从右往左）方向相反 —— 用户觉得「一会儿上下
        // 一会儿左右」。现在统一成同层 ZStack + `AEMotion.pageTransition`（新页右侧进、旧页左侧出），
        // 与主页的广场/商城同一套做法；页面本身一行没动，仍各自带自己的导航栏和背景。
        ZStack {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: AE.groupGap) {
                    // MARK: 账号
                    groupTitle("账号")
                    userCard
                    accountCard

                    // MARK: 配置
                    groupTitle("配置")
                    configCard

                    // MARK: 连接器（2026-12-31，build 182）：统一管理权限与外部账号
                    groupTitle("连接器")
                    connectorCard

                    // MARK: AI 能力（2026-12-30，build 176）：健康数据 / 蓝牙设备 / 米家设备
                    groupTitle("AI 能力")
                    aiAbilityCard

                    // MARK: 系统
                    groupTitle("系统")
                    systemCard

                    // 底部红色「退出登录」：截图里是纯文字居中，没有卡片底
                    logoutPlain
                        .padding(.top, 6)
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                // 原生 TabView 已把底栏安全区让出来，这里只留一点呼吸感
                .padding(.bottom, 56)
                // iPad 自适应：宽屏下设置分组封顶 820pt 居中；iPhone 不受影响。
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            // 铺 AppBackground：ScrollView 自身透明，卡片都是玻璃材质，背景能透上来
            .background(Color.clear)
            // 2026-12-12：NavigationStack 的宿主底色会挡住根层那张图，这里自己再垫一份
            .appBackground()
            // 顶栏也做磨砂：`MainTabView` 给导航栏铺的是 `Color.paper.opacity(0.97)`
            // （几乎不透明），等于把背景图在顶部**切断一条**——用户看着就是「设置页没有背景」。
            // 内层用 `.thinMaterial` 覆盖掉：模糊跟着下面的内容走，照片在标题后面透出来。
            // 用 `.thin` 而不是 `.ultraThin`：这里坐的是 15pt 标题和返回键，不能太透。
            .toolbarBackground(.thinMaterial, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            // 系统边缘右滑返回（2026-12-14）：挂在 `NavigationStack` 内部，靠 parent 链拿
            // UINavigationController；1×1 零尺寸宿主，不参与布局、不吃点击。
.onAppear { AEPopGestureGate.install() }
            .navigationDestination(for: SettingsSection.self) { sec in
                sectionDetail(sec)
            }
            .task {
                await loadProfile()
                await loadPoints()
            }
            .onAppear {
                // 不冷启动弹：只有第一次进设置页才请求通知权限。
                PushCenter.shared.requestAuthorizationIfNeeded()
                Task { await loadBark() }
            }
            .onChange(of: keepAlive) { on in
                // 关掉开关立刻停静音音频；下次进后台就不会再保活。
                if !on { BackgroundKeepAlive.shared.stop() }
            }
            // 导出 → 系统分享面板（与会话列表同一套 ActivityView）
            .sheet(isPresented: Binding(
                get: { shareURL != nil },
                set: { if !$0 { shareURL = nil } }
            )) {
                if let url = shareURL { ActivityView(items: [url]) }
            }
            // 导入 → 系统文件选择，复用 LocalStore 的真实合并实现
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.json],
                          allowsMultipleSelection: false) { result in
                handleImport(result)
            }
            .alert("聊天记录", isPresented: $showImportAlert) {
                Button("好", role: .cancel) { }
            } message: {
                Text(importMessage)
            }
        }

        // MARK: 两个整页二级页（从右往左，和广场/商城同一套 pageTransition）
        // 2026-12-11 用户要求「账号要全屏、不是二级页」—— 这里是**整页盖住**，不是半屏卡片；
        // 只是把「从下往上」换成「从右往左」，页面内部结构一行没改。
        //
        // ⚠️「我的墨点」**不在这一层了**（2026-12 修转场）：它改成 `NavigationLink` push，
        //    系统转场天生「右进左退 + 返回向右滑出」，还自带跟手的 interactive pop。
        //    留在这层只会又变成「返回往左闪」——`pageTransition` 的 removal 是 leading。
        if showAccount {
            AccountCenterView(onClose: {
                withAnimation(AEMotion.pageAnimation) { showAccount = false }
            })
            .environmentObject(session)
            .hidesCapsuleDock()
            .transition(AEMotion.pageTransition)
            .zIndex(2)
        }
        if showAbout {
            NavigationStack {
                // 2026-12-13：换成重做版 `SettingsAboutView`（品牌 logo + 点击动效 + 检查更新 + SDK 清单读热更）。
                // 老的 `AboutView` 定义在 `AccountCenterView.swift`（它自己那条「关于」入口还在用），本文件不动它。
                SettingsAboutView(onClose: {
                    withAnimation(AEMotion.pageAnimation) { showAbout = false }
                })
            }
            // 2026-12-14：这条 `NavigationStack` 里没有 `navigationDestination`（关于页是整页覆盖，
            // 不是 push），系统导航栏只会多出一条空顶栏/一颗孤立返回键 → 整条藏掉，
            // 顶栏交给 `SettingsAboutView` 自己的 `AEBackPill`（全页只有一套）。
            .toolbar(.hidden, for: .navigationBar)
            .environmentObject(session)
            .hidesCapsuleDock()
            .transition(AEMotion.pageTransition)
            .zIndex(2)
        }
        }
        .animation(AEMotion.pageAnimation, value: showAccount)
        .animation(AEMotion.pageAnimation, value: showAbout)
    }

    // MARK: - 二级页（2026-12-07 收纳：主列表只留导航行）

    private enum SettingsSection: String, CaseIterable, Identifiable {
        case security, appearance, notify, contextMemory, data, records, about
        var id: String { rawValue }
        var title: String {
            switch self {
            case .security:   return "账号与安全"
            case .appearance: return "外观与显示"
            case .notify:     return "通知与推送"
            case .contextMemory: return "上下文与记忆"
            case .data:       return "数据与备份"
            // 2026-12：原「福利与记录」→「记录」。福利（签到 / 邀请）搬到主页的福利卡，
            // 这一页只留「记录」语义的两个条目：日志 / 公众号绑定。
            case .records:    return "记录"
            case .about:      return "关于"
            }
        }
        var icon: String {
            switch self {
            case .security:   return "person.badge.key"
            case .appearance: return "circle.lefthalf.filled"
            case .notify:     return "bell"
            case .contextMemory: return "brain"
            case .data:       return "externaldrive"
            case .records:    return "clock.arrow.circlepath"
            case .about:      return "info.circle"
            }
        }
        var subtitle: String {
            switch self {
            case .security:   return "绑定、会员、账号"
            case .appearance: return "主题、字号、背景"
            case .notify:     return "系统通知、Bark、后台在线"
            case .contextMemory: return "记忆方式、档位、前提摘要"
            case .data:       return "缓存、导入导出"
            case .records:    return "日志、公众号绑定"
            case .about:      return "版本、退出登录"
            }
        }
    }

    // MARK: - 分组卡片（照截图：白底圆角 16 / 行高 52 / 发丝线）

    /// 账号组：个人信息 / 个人资料 / 我的墨点 / 账号与安全
    ///
    /// 2026-12-12 拆页（用户：「个人信息，它其实弹出都是一个账号那个账号内容」）：
    /// - 「个人信息」→ `AccountInfoView`（账号信息：用户名 / 用户 ID / 邮箱 / 第三方绑定数 / 退出·注销）
    /// - 「个人资料」→ `ProfileEditView`（头像 / 名称 / 我的人设 / 用户状态，与点头像同一个页面）
    /// 两行**必须是两个不同的页面**，且都用 NavigationLink push（从右往左），不再走 sheet。
    private var accountCard: some View {
        listCard {
            NavigationLink {
                AccountInfoView()
                    .environmentObject(session)
            } label: {
                rowLabel(icon: "cat.fill", title: "个人信息")
            }
            .buttonStyle(.plain)
            hairline
            NavigationLink {
                ProfileEditView()
                    .environmentObject(session)
            } label: {
                rowLabel(icon: "square.and.pencil", title: "个人资料")
            }
            .buttonStyle(.plain)
            hairline
            // 我的墨点 → 会员页。**必须是 NavigationLink（push）**，不是全屏覆盖：
            // 用户 2026-12 报「打开从右往左、返回却往左 biu 一下滑掉，很怪」——
            // 根因是外层 ZStack + `pageTransition`（removal 往 leading），而且没有返回手势。
            // push 之后：进 → 系统右进左退；返回 → 向右滑出；跟手返回交给系统 interactive pop。
            // `showsOwnHeader: false`：顶栏交给系统导航栏，否则页内自绘的那颗 chevron 会和
            // 系统返回键叠成两个（`MemberView` 默认仍自绘，商城/主页那条覆盖链不受影响）。
            // 2026-12-18：审核期关充值 —— shop 开关关了就连「我的墨点」入口一起藏掉
            if AevisHosts.featureEnabled("shop") {
                NavigationLink {
                    MemberView(showsOwnHeader: false)
                        .environmentObject(session)
                        .hidesCapsuleDock()
                        .toolbar(.hidden, for: .tabBar)
                } label: {
                    rowLabel(icon: "drop.fill", title: "我的\(HotConfig.pointsName())", value: pointsText)
                }
                .buttonStyle(.plain)
                hairline
            }
            NavigationLink(value: SettingsSection.security) {
                rowLabel(icon: "person.badge.key", title: "账号与安全")
            }
            .buttonStyle(.plain)
        }
    }

    /// 配置组：聊天配置（整页）/ 存储配置 / 主题配置 / 通知与推送 / 外观与显示
    private var configCard: some View {
        listCard {
            NavigationLink {
                ChatConfigView()
                    .environmentObject(session)
            } label: {
                rowLabel(icon: "slider.horizontal.3", title: "聊天配置")
            }
            .buttonStyle(.plain)
            hairline
            NavigationLink {
                MiniMaxVoiceSettingsView()
            } label: {
                rowLabel(icon: "phone.badge.waveform", title: "语音通话 · MiniMax")
            }
            .buttonStyle(.plain)
            hairline
            NavigationLink(value: SettingsSection.data) {
                rowLabel(icon: "externaldrive", title: "存储配置")
            }
            .buttonStyle(.plain)
            hairline
            NavigationLink {
                ThemeSettingsView()
            } label: {
                rowLabel(icon: "paintbrush", title: "主题与背景", value: themeText)
            }
            .buttonStyle(.plain)
            hairline
            NavigationLink(value: SettingsSection.notify) {
                rowLabel(icon: "bell", title: "通知与推送")
            }
            .buttonStyle(.plain)
            hairline
            NavigationLink(value: SettingsSection.appearance) {
                rowLabel(icon: "circle.lefthalf.filled", title: "外观与显示", value: appearanceText)
            }
            .buttonStyle(.plain)
        }
    }

    /// 连接器组（2026-12-31，build 182）：健康、蓝牙、米家、网易云、红果与系统权限的统一入口。
    private var connectorCard: some View {
        listCard {
            NavigationLink {
                ConnectorView()
            } label: {
                rowLabel(icon: "dot.radiowaves.left.and.right", title: "连接器", value: "米家 · 运动健康")
            }
            .buttonStyle(.plain)
            hairline
            NavigationLink {
                ConnectorCenterView()
            } label: {
                rowLabel(icon: "link", title: "连接器中心", value: "权限 · 账号 · 设备")
            }
            .buttonStyle(.plain)
        }
    }

    /// AI 能力组（2026-12-30，build 176）：健康数据（本机 HealthKit）/ 蓝牙设备（CoreBluetooth）/ 米家设备（本机局域网直连）。
    private var aiAbilityCard: some View {
        listCard {
            NavigationLink {
                HealthDataView()
            } label: {
                rowLabel(icon: "heart.text.square", title: "健康数据")
            }
            .buttonStyle(.plain)
            hairline
            NavigationLink {
                BluetoothDevicesView()
            } label: {
                rowLabel(icon: "antenna.radiowaves.left.and.right", title: "蓝牙设备")
            }
            .buttonStyle(.plain)
            hairline
            NavigationLink {
                MijiaDevicesView()
            } label: {
                rowLabel(icon: "house", title: "米家设备")
            }
            .buttonStyle(.plain)
        }
    }

    /// 系统组：服务器 / 关于 / 记录
    private var systemCard: some View {
        listCard {
            NavigationLink {
                ServerStatusView()
            } label: {
                rowLabel(icon: "server.rack", title: "服务器", value: "主服务器")
            }
            .buttonStyle(.plain)
            hairline
            Button {
                // 2026-12-15 修「有新版本时点关于闪退」：
                // 更新弹窗（根视图 .sheet + UpdateWebView）和「关于」（同一层 ZStack 整页覆盖）
                // 是两套呈现机制，同时在场上时 SwiftUI 会在渲染层打断言。
                // 关于页自己就有「检查更新」入口，所以这里先让更新弹窗退场再开关于页。
                AppUpdateCenter.shared.dismissed = true
                showAbout = true
            } label: {
                rowLabel(icon: "info.circle", title: "关于", value: versionBuildText)
            }
            .buttonStyle(.plain)
            hairline
            // 主动升级入口（2026-12-13）：门禁没弹窗时用户也能自己更新。
            // 2026-12-13：改成和更新弹窗同一套 —— 直接浏览器下载 IPA（全能签链路已按用户要求撤掉）。
            Button {
                QualifiedSignLauncher.download(updateIPAURL)
            } label: {
                rowLabel(icon: "shippingbox", title: "下载最新安装包", value: "IPA")
            }
            .buttonStyle(.plain)
            hairline
            NavigationLink(value: SettingsSection.records) {
                rowLabel(icon: "clock.arrow.circlepath", title: "记录")
            }
            .buttonStyle(.plain)
        }
    }

    /// 单行外观：图标 + 标题 + 右值 + 淡灰箭头，行高 52（截图值）。
    private func rowLabel(icon: String, title: String, value: String = "") -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.ae(size: 17, weight: .regular))
                .foregroundStyle(AE.accent)
                .frame(width: 24, alignment: .leading)
            Text(title)
                .font(.ae(size: 15))
                .foregroundStyle(AE.textPrimary)
            Spacer(minLength: 8)
            if !value.isEmpty {
                Text(value)
                    .font(.ae(size: 13))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
            Image(systemName: "chevron.right")
                .font(.ae(size: 12, weight: .semibold))
                .foregroundStyle(AE.textSecondary.opacity(0.42))
                .padding(.leading, 2)
        }
        .frame(height: 52)
        .contentShape(Rectangle())
    }

    /// 分组卡：真磨砂玻璃 + 圆角 16，行与行之间由调用方插 `hairline`。
    ///
    /// 2026-12-12 用户：「你的磨砂玻璃呢？就新的音乐做了磨砂玻璃，其他都没做」——
    /// 这张卡原来是 `material: .regular` + 白 0.20，浅色下就是一块**灰白实心板**（截图原样）。
    /// 现在去掉 `.regular`（走 `AEGlass` 默认的超薄磨砂：模糊来自系统材质）、
    /// 薄膜 0.20 → **0.12**，照片能从卡面下面透出来；「玻璃厚度」由 `AEGlassSurface`
    /// 统一补的 1px 描边 + 内高光负责，不再靠加厚白膜。
    private func listCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .glassCard(cornerRadius: 16, tintOpacity: 0.12)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    /// 行间发丝线（缩到文字起始位置，跟截图一样不从卡片最左画起）。
    private var hairline: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.14))
            .frame(height: 0.7)
            .padding(.leading, 36)
    }

    /// 外观与显示右值：主题 + 字号，一眼看出当前设置。
    /// 2026-12-12：暗色模式整个掐掉，主题固定「浅色」（不再读 `themeMode`，避免显示「深色」但实际是浅色）。
    private var appearanceText: String {
        let size = ["小", "标准", "大"][min(max(msgSize, 0), 2)]
        return "浅色 · \(size)"
    }

    /// 「关于」右值：版本 + build（截图里是 1.0.69 (69)）。
    private var versionBuildText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.69"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "69"
        return "\(short) (\(build))"
    }

    /// 「在全能签中打开更新」用的 IPA 直链：优先用门禁返回的最新包，没有就用兜底直链。
    private var updateIPAURL: String {
        let fromGate = AppUpdateCenter.shared.latest?.ipaURL ?? ""
        return fromGate.isEmpty ? QualifiedSignLauncher.fallbackIPAURL : fromGate
    }

    /// 我的墨点右值：真实 `/v1/points` 余额，千分位；没取到显示「—」。
    private var pointsText: String {
        guard let p = points else { return "—" }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: p)) ?? "\(p)"
    }

    @ViewBuilder
    private func sectionDetail(_ sec: SettingsSection) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: AE.groupGap) {
                switch sec {
                case .security:
                    groupTitle("账号")
                    userCard
                    groupTitle("绑定")
                    sectionCard(title: "接入", icon: "link") {
                        navRow(icon: "bubble.left.and.bubble.right", title: "QQ 接入", value: "") {
                            QQBindView()
                        }
                        innerDivider
                        navRow(icon: "qrcode", title: "公众号绑定", value: "") {
                            MPBindView()
                        }
                    }

                case .appearance:
                    // 2026-12-12 用户拍板：暗色模式整个掐掉，App 只跑浅色。
                    // 原来的三档 `SettingsSegment(["跟随系统","浅色","深色"], index: $themeMode)`
                    // 已摘掉 —— 留一个能选深色却没有任何效果的开关，是用户最恨的假功能。
                    // 现在只留一行静态说明（不可点）。
                    sectionCard(title: "外观", icon: "paintbrush") {
                    HStack(spacing: 8) {
                        Image(systemName: "sun.max.fill")
                            .font(.ae(size: 13))
                            .foregroundStyle(AE.warm)
                        Text("浅色")
                            .font(.ae(size: 14.5))
                            .foregroundStyle(AE.textPrimary)
                        Spacer(minLength: 0)
                        Text("固定")
                            .font(.ae(size: 12.5))
                            .foregroundStyle(AE.textSecondary)
                    }
                    .frame(height: 44)
                    hint("当前版本固定浅色显示。")
                    }

                    sectionCard(title: "消息大小", icon: "textformat.size") {
                    SettingsSegment(items: ["小", "标准", "大"], index: $msgSize)
                    }


                case .notify:
                    sectionCard(title: "通知", icon: "bell") {
                    HStack(spacing: 8) {
                    Image(systemName: push.authorized ? "checkmark.circle.fill" : "bell.slash")
                    .font(.ae(size: 14))
                    .foregroundStyle(push.authorized ? LK.ok : AE.textSecondary)
                    Text(push.authorized ? "系统通知已开启" : "系统通知未开启（首次进入本页会请求权限）")
                    .font(.ae(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                    }
                    innerDivider

                    HStack(spacing: 12) {
                    Image(systemName: "waveform")
                    .font(.ae(size: 18))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                    Text("后台保持在线")
                    .font(.ae(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                    Text("App 退到后台也能收到 TA 的消息。会略增耗电。")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: $keepAlive)
                    .labelsHidden()
                    .tint(AE.accent)
                    }
                    .padding(.vertical, 4)
                    innerDivider

                    VStack(alignment: .leading, spacing: 10) {
                    Text("Bark 推送")
                    .font(.ae(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                    TextField("粘贴 Bark 地址（https://api.day.app/xxxx）或 key", text: $barkKey)
                    .font(.ae(size: 14))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .frame(height: 42)
                    // 2026-12-13（液态玻璃补全）：输入框原来是实色 `AE.brandWell`（米白砖）。
                    // 换成玻璃底（品牌米色只做 tint，薄膜 0.55 保住「暖白输入井」的观感），
                    // 外面那道 `LK.hairline` 细描边保留 —— 输入区需要一个明确的边界。
                    .glassSurface(cornerRadius: 10, tint: AE.brandWell,
                                  fillOpacity: 0.55, darkFillOpacity: 0.55)
                    .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(LK.hairline, lineWidth: 1)
                    )
                    if !barkMasked.isEmpty {
                    Text("当前：\(barkMasked)（\(barkServer)）")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
                    }
                    HStack(spacing: 8) {
                    Button {
                    Task { await testBark() }
                    } label: {
                    HStack(spacing: 5) {
                    if barkTesting { ProgressView().scaleEffect(0.65).tint(.white) }
                    Text(barkTesting ? "发送中…" : "测试推送")
                    }
                    .font(.ae(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(AE.accentDeep.opacity(barkTesting ? 0.6 : 1),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(barkTesting || barkSaving)

                    Spacer(minLength: 4)
                    Button {
                    Task { await saveBark() }
                    } label: {
                    Text(barkSaving ? "保存中…" : "保存")
                    .font(.ae(size: 13, weight: .semibold))
                    .foregroundStyle(AE.brandInk)
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    // 2026-12-13：次要按钮（保存）原来是实色 `AE.brandCard` + 一道 hairline，
                    // 就是一块扁平米白块。换成玻璃（品牌米色只做 tint），文字色不变。
                    .glassSurface(cornerRadius: 9, tint: AE.brandCard,
                                  fillOpacity: 0.5, darkFillOpacity: 0.5, interactive: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(barkSaving || barkTesting)
                    }
                    if !barkTip.isEmpty {
                    Text(barkTip)
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    }
                    hint("App 关闭时也能收到 TA 的消息。在 App Store 装 Bark，把推送地址或 key 粘到这里。账号级保存，所有角色共用。")
                    }
                    .padding(.vertical, 4)
                    .onChange(of: barkKey) { _ in barkTip = "" }
                    }


                case .contextMemory:
                    // 2026-12-11 新增：上下文与记忆（配置 / 摘要 / 压缩 / 这次带了什么）
                    ContextMemoryView()
                        .environmentObject(session)

                case .data:
                    // 2026-12-13 用户：「云端同步的后端和数据那些全部砍掉，接口都不留」——
                    // 这一卡只剩**本机**数据（导出 / 导入 / 本机用量统计），
                    // 原来的「上次同步 / 已同步人设 / 已同步消息 / 上次失败」四行与「立即同步」按钮已整块删除。
                    sectionCard(title: "数据", icon: "internaldrive") {
                    actionRow(icon: "square.and.arrow.up", title: "导出聊天记录") {
                    exportChats()
                    }
                    innerDivider
                    actionRow(icon: "square.and.arrow.down", title: "导入聊天记录") {
                    showImporter = true
                    }
                    hint("导出为 JSON 备份；导入只补本机缺少的会话，不覆盖现有记录。")
                    }

                    // 2026-12-12 用户要求：存储设置里除了导出/导入，还要能看到
                    // 本机人设 / 本机媒体文件 / 一共聊了多少条消息 / 记忆文件。
                    // 这一块是**只读统计**，数字全部真读本机文件（`LocalUsageStats`），
                    // 每行点进去是真列表；读不到的项显示「—」+ 原因，不写死 0。
                    LocalStorageUsageCard()


                case .records:
                    // 「记录」（2026-12 由「福利与记录」改名）：只放**记录**语义的两个条目 ——
                    // 日志 / 公众号绑定。福利（签到、邀请好友）已经搬到主页的两张福利卡上，
                    // 这里不再叫「福利与记录」，也不再把 QQ 接入摆第二遍（账号与安全里已有）。
                    sectionCard(title: "记录", icon: "clock.arrow.circlepath") {
                    navRow(icon: "doc.text.magnifyingglass", title: "日志", value: "") {
                    ChatLogsView()
                    }
                    innerDivider
                    // 2026-12-06：公众号绑定状态（发「支付」直接给订单二维码）
                    navRow(icon: "qrcode", title: "公众号绑定", value: "") {
                    MPBindView()
                    }
                    }

                    // ⚠️ 原来「福利与记录」里还有「创作者与活动」（`GrowthView`，growth 开关控制）。
                    //    改名后不能把它弄丢 —— 单独一张卡摆在这页下面，开关语义保持原样。
                    if AevisHosts.featureEnabled("growth") {
                    sectionCard(title: "创作者", icon: "person.2") {
                    navRow(icon: "person.2", title: "创作者与活动", value: "") {
                    GrowthView()
                    }
                    }
                    }


                case .about:
                    // 2026-12-11：「关于」已改成 `fullScreenCover`（`AboutView(showsCloseButton:)`），
                    // 这里只剩兜底（正常路径不会走到）。退出登录已随 AboutView 一起搬过去。
                    groupTitle("其他")
                    logoutCard
                    versionFooter
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            // 2026-12-14：底部多留一段安全区（用户：「可以再往下滑，留点安全区」）——
            // 滚到最底时最后一行不会贴死在 Dock / 屏幕底边上，单手也点得到。
            .padding(.bottom, 48)
        }
        // 2026-12-14：「通知与推送」里的 Bark 输入框是这五个二级页里唯一的 `TextField`。
        // 键盘弹起时整页会被顶上去，用户说「消息推送这个返回到也是怪怪的」——
        // 根因是键盘没收就点顶栏胶囊，这一页被顶在半空里往回弹。
        // `.scrollDismissesKeyboard(.interactively)`（iOS 16+，工程 target 16.0）让手指往下拖列表时
        // 键盘就跟着收，返回前不会再留一块键盘占位。对没有输入框的另外四页是完全空操作。
        .scrollDismissesKeyboard(.interactively)
        .background(Color.clear)
        // 2026-12-12：push 进来的设置二级页同样要自己垫一张背景
        .appBackground()
        // 2026-12-14 修「左上角返回点不了」：
        // 原来这里直接 `.toolbar(.hidden)` + `AEBackPill { dismiss() }`，但这个 `dismiss`
        // 是 **SettingsView 自己**的环境值（它是 `NavigationStack` 的根，没有可 dismiss 的层级）
        // → 点下去毫无反应。现在整页交给 `AESettingsPushedChrome` 包一层：那颗胶囊的 dismiss
        // 属于「真正被 push 出来的这一页」，点了才会 pop。
        // 必须挂在 ScrollView 链的**最外层**（`.appBackground()` 之后、`.hidesCapsuleDock()` 之前）——
        // 挂到 VStack 上只会内缩内容区，顶栏不跟着这条 `NavigationStack` 走，dismiss 又会指回根。
        // 这里**不允许**再出现任何裸 `dismiss()` 调用（全文件只剩 `AESettingsPushedChrome` 与
        // `SettingsAboutView.close()` 两处合法调用点）。
        .modifier(AESettingsPushedChrome(title: sec.title))
        // 2026-12-07：进设置二级页要收起底部 Dock，不能让它浮在列表上
        .hidesCapsuleDock()
    }

    // MARK: - 顶部用户卡片（点击进账号中心）

    /// 用户卡（2026-12-11 照截图）：白底圆角 16 + 圆形头像 + 昵称 + 「账号 xxx」+ 右侧箭头。
    /// 头像下角的小标签只放**真实字段**（会员剩余天数）；截图里的「恶魔用户」这类身份标签
    /// 后端没有对应字段，按用户要求**不硬编、不显示**。
    private var userCard: some View {
        HStack(spacing: 14) {
            // 头像 → 个人资料（用户原话：「默认我们点开我们的头像应该是个人资料」）。
            // 与「个人信息」分开：头像是「我怎么被看见」，账号信息是「我是谁、绑了什么」。
            NavigationLink {
                ProfileEditView()
                    .environmentObject(session)
            } label: {
                ZStack(alignment: .bottom) {
                    userAvatar
                    if memberActive {
                        memberTag.offset(y: 5)
                    }
                }
                .padding(.bottom, memberActive ? 4 : 0)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开个人资料")

            // 昵称 / 账号 → 账号中心（绑定邮箱、修改密码都还在这页，别断入口）
            Button { showAccount = true } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayName)
                            .font(.ae(size: 17, weight: .semibold, design: .rounded))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)

                        Text(accountLine)
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                            // 邮箱长了从中间截断，保留域名，别把 @ 后面切没
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 6)

                    Image(systemName: "chevron.right")
                        .font(.ae(size: 13, weight: .semibold))
                        .foregroundStyle(AE.textSecondary.opacity(0.42))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(AevisPressStyle(scale: 0.985))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 2026-12-12：与 `listCard` 同口径 —— 真磨砂 + 0.12 薄膜（原来 `.regular` + 0.20 是灰白实块）
        .glassCard(cornerRadius: 16, tintOpacity: 0.12)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    /// 头像 52pt：本机选的（`local://`）直接读文件；老服务端路径走硬缓存（磁盘 + 304），
    /// 断网也有图。空/失败回落「渐变圆底 + 昵称首字」（与 ChatView 同一套视觉）。
    private var userAvatar: some View {
        UserAvatarImage(raw: session.avatar, scope: "user:\(session.email)") {
            avatarPlaceholder
        }
        .frame(width: 52, height: 52)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1.2))
        .shadow(color: Color.black.opacity(0.14), radius: 4, y: 2)
    }

    private var avatarPlaceholder: some View {
        ZStack {
            Circle().fill(
                LinearGradient(
                    colors: [AE.accentLift, AE.accentDeep],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
            Text(initialChar)
                .font(.ae(size: 20, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(width: 52, height: 52)
    }

    /// 头像下角身份小标签：只显示真实会员状态（深墨底白字，白卡上也清楚）。
    private var memberTag: some View {
        Text(badgeText)
            .font(.ae(size: 9, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(AE.accentDeep, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.7), lineWidth: 0.8))
    }

    // MARK: - 用户卡片的文案 / 头像地址

    /// 昵称：`/v1/me` 的 nickname → 邮箱前缀 → 「Aevis 用户」。
    private var displayName: String {
        if !nickname.isEmpty { return nickname }
        if !emailPrefix.isEmpty { return emailPrefix }
        return "Aevis 用户"
    }

    private var initialChar: String {
        for ch in displayName where !ch.isWhitespace {
            return String(ch)
        }
        return "A"
    }

    /// 邮箱 @ 前的部分，用作昵称兜底。
    private var emailPrefix: String {
        let e = session.email
        guard !e.isEmpty else { return "" }
        return String(e.split(separator: "@").first ?? "")
    }

    private var accountLine: String {
        session.email.isEmpty ? "账号 —" : "账号 \(session.email)"
    }

    private var badgeText: String {
        guard memberActive else { return "普通用户" }
        return memberDays > 0 ? "会员 · \(memberDays) 天" : "会员"
    }

    // MARK: - Bark（账号级）

    /// 进设置页拉一次服务端配置，显示打码后的 key + server。
    private func loadBark() async {
        guard let token = session.token, !token.isEmpty else { return }
        guard let cfg = try? await APIClient.proactiveBark(token: token) else { return }
        barkServer = cfg.server
        barkMasked = Self.maskBarkKey(cfg.key)
        if !cfg.key.isEmpty { barkKey = "" }
    }

    /// 保存用户原文（完整链接或纯 key），服务端负责拆 server+key。
    @discardableResult
    private func saveBark() async -> Bool {
        guard let token = session.token, !token.isEmpty else {
            barkTip = "请先登录后再保存 Bark 地址"
            return false
        }
        let raw = barkKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            barkTip = barkMasked.isEmpty ? "先粘贴 Bark 地址或 key" : "已保存：\(barkMasked)"
            return false
        }
        barkSaving = true
        barkTip = ""
        defer { barkSaving = false }
        do {
            let cfg = try await APIClient.saveProactiveBark(raw, token: token)
            barkServer = cfg.server
            barkMasked = Self.maskBarkKey(cfg.key)
            barkKey = ""
            barkTip = "已保存，App 关闭时也能收到消息"
            return true
        } catch {
            barkTip = error.localizedDescription
            return false
        }
    }

    /// 测试推送：输入框有内容先保存，再让服务端立刻推一条（App 关着也能测 Bark 链路）。
    private func testBark() async {
        guard let token = session.token, !token.isEmpty else {
            barkTip = "请先登录后再测试"
            return
        }
        if !barkKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard await saveBark() else { return }
        } else if barkMasked.isEmpty {
            barkTip = "先粘贴 Bark 地址或 key"
            return
        }
        barkTesting = true
        barkTip = ""
        defer { barkTesting = false }
        do {
            barkTip = try await APIClient.testProactiveBark(token: token)
        } catch {
            // 429/400 的 msg 已经由 APIError 透出，原样显示。
            barkTip = error.localizedDescription
        }
    }

    private static func maskBarkKey(_ key: String) -> String {
        guard key.count > 12 else { return key }
        return String(key.prefix(4)) + "…" + String(key.suffix(4))
    }

    /// 拉一次 `/v1/me`：昵称 + 会员剩余天数。失败不写任何状态（下次进设置页再试），不阻塞 UI。
    private func loadProfile() async {
        // 2.8：先用硬缓存把昵称 / 会员状态填上没有网络等待，再拉新的覆盖。
        if !profileLoaded, let cached = APIClient.cachedJSON(.memberState, scope: APIClient.cacheScope) {
            await applyProfile(cached)
        }
        guard let token = session.token, !token.isEmpty else { return }
        guard let json = try? await APIClient.me(token: token) else { return }
        await applyProfile(json)
    }

    private func applyProfile(_ json: [String: Any]) async {
        var nick = (json["nickname"] as? String) ?? ""
        if nick.isEmpty {
            let d = (json["data"] as? [String: Any]) ?? json
            nick = (d["nickname"] as? String) ?? ""
        }
        var active = false
        var days = 0
        if let mm = json["membership"] as? [String: Any] {
            active = (mm["active"] as? Bool) ?? false
            days = (mm["days_left"] as? NSNumber)?.intValue ?? 0
        }
        await MainActor.run {
            nickname = nick
            memberActive = active
            memberDays = days
            profileLoaded = true
        }
    }

    /// 拉一次墨点余额（`GET /v1/points`）。失败保持 nil → 右值显示「—」，不编数字。
    private func loadPoints() async {
        // 有本地硬缓存先显示，别让右值空着等网络
        if points == nil, let cached = APIClient.cachedJSON(.pointsHome, scope: APIClient.cacheScope) {
            let p = APIClient.parsePointsHome(cached).points
            await MainActor.run { points = p }
        }
        guard let token = session.token, !token.isEmpty else { return }
        guard let v = try? await APIClient.pointsBalance(token: token) else { return }
        await MainActor.run { points = v }
    }

    // MARK: - 组件

    /// 组标题：卡片外的小字（与安卓 HubGroup 一致，11.5pt 次要色）。
    private func groupTitle(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 11.5, weight: .medium))
            .foregroundStyle(AE.textSecondary.opacity(0.75))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 4)
            .padding(.top, 4)
    }

    /// 普通动作行（导出/导入）：24pt 线性图标 + 标题 + 右箭头。
    private func actionRow(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.ae(size: 24, weight: .regular))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                Text(title)
                    .font(.ae(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 11.5, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.45))
            }
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 底部版本号：常驻，读不到时兜底 2.19。
    private var versionFooter: some View {
        Text("版本 \(versionText)")
            .font(.ae(size: 11.5))
            .foregroundStyle(AE.textSecondary.opacity(0.7))
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 2)
    }

    private var versionText: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.19"
    }

    /// 导出：生成归档 JSON 并交给系统分享面板。
    ///
    /// 2026-12-14：只写本机（`Documents/exports/`）—— 服务端 `/v1/chat/share` 已 410 下线，
    /// 这里不产生也不展示任何 http 分享链接。
    private func exportChats() {
        if let url = LocalStore.exportChatArchive() {
            shareURL = url
        } else {
            importMessage = "导出失败，请重试"
            showImportAlert = true
        }
    }

    /// 导入：用 LocalStore 的合并实现（只补不覆盖），结果用弹窗告知。
    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                let r = try LocalStore.importChatArchive(from: url)
                importMessage = "已导入 \(r.convs) 个会话，新增 \(r.msgs) 条消息"
            } catch {
                importMessage = "导入失败：\(error.localizedDescription)"
            }
        case .failure(let e):
            importMessage = "导入失败：\(e.localizedDescription)"
        }
        showImportAlert = true
    }

    /// 分组卡：标题行（图标 + 标题）+ 内容，整卡磨砂玻璃。
    @ViewBuilder
    private func sectionCard<Content: View>(
        title: String, icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.ae(size: 15, weight: .regular))
                    .foregroundStyle(AE.accent)
                Text(title)
                    .font(.ae(size: AE.sectionTitle, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        // 2026-12-12：二级页分组卡同样走真磨砂（原来 `.regular` + 0.20 → 灰白实块）
        .glassCard(cornerRadius: 18, tintOpacity: 0.12)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    /// 设置行 → 子页面。右侧显示当前状态，样式与其它设置行一致（磨砂卡内一行）。
    private func navRow<Destination: View>(
        icon: String, title: String, value: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.ae(size: 24, weight: .regular))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                Text(title)
                    .font(.ae(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Text(value)
                    .font(.ae(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 11.5, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.45))
            }
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 当前背景：有自定义图显示「自定义背景」，否则显示预设名（详细调节在「主题与背景」页）
    private var themeText: String {
        // 2026-12-12：老键 `aevisBgImagePath` 只在迁移前有值，新图落在 `BackgroundKeys.imageName`；
        // 只读老键会出现「设了图却显示预设名」，所以两个都看。
        let customName = UserDefaults.standard.string(forKey: BackgroundKeys.imageName) ?? ""
        if !customName.isEmpty || !bgImagePath.isEmpty { return "自定义背景" }
        let idx = min(max(bgStyle, 0), bgNames.count - 1)
        return bgNames[idx]
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 11.5))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var innerDivider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.14))
            .frame(height: 0.7)
    }

    /// 主页底部「退出登录」：截图里是纯文字居中、**没有卡片底**，红色。
    private var logoutPlain: some View {
        Button {
            session.signOut()
        } label: {
            Text("退出登录")
                .font(.ae(size: 15, weight: .medium))
                .foregroundStyle(dangerRed)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(AevisPressStyle(scale: 0.97))
    }

    private var logoutCard: some View {
        Button {
            session.signOut()
        } label: {
            Text("退出登录")
                .font(.ae(size: 15, weight: .medium))
                .foregroundStyle(AE.accent)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                // 2026-12-13（液态玻璃补全）：原来是实心 `AE.accentSoft` 胶囊块。
                // 这是**卡片里的次要动作**，改成品牌色薄染玻璃（0.16），字色 accent 不变，
                // 与外面同一套材质；只换底，圆角（AE.buttonRadius）/ 热区 / 高度没动。
                .glassSurface(in: RoundedRectangle(cornerRadius: AE.buttonRadius, style: .continuous),
                              tint: AE.accent, fillOpacity: 0.16,
                              darkFillOpacity: 0.22, glassTint: AE.accent, interactive: true)
        }
        .buttonStyle(AevisPressStyle(scale: 0.97))
        .padding(14)
        .frame(maxWidth: .infinity)
        // 2026-12-12：外层换成真磨砂（0.12 薄膜），背景能透上来。
        // 2026-12-13：内部按钮也从实心 accentSoft 改成玻璃（见上面的 `.glassSurface`）。
        .glassCard(cornerRadius: 18, tintOpacity: 0.12)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }
}

// MARK: - 三段选择器（选中项白底加粗，照参考图）

/// 私有组件：只在设置页用。选中项是白色圆角块 + 阴影 + semibold，
/// 未选中是次要文字；整条轨道用 accentSoft 淡底。
private struct SettingsSegment: View {
    let items: [String]
    @Binding var index: Int

    private var selectedFill: Color {
        Color.adaptive(dark: Color.hex(0x3C4256), light: .white)
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                let on = index == i
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { index = i }
                } label: {
                    Text(items[i])
                        .font(.ae(size: 13.5, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? AE.textPrimary : AE.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(selectedFill)
                                    .shadow(color: Color.black.opacity(0.07), radius: 3, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        // 2026-12-13（液态玻璃补全）：整条轨道原来是 `AE.accentSoft.opacity(0.85)` 的扁平淡紫块，
        // 跟它下面那些玻璃卡片格格不入。换成玻璃槽（品牌色做 tint，0.16 的薄染），
        // 圆角 12 / 内边距 3 / 高度 34 全都没动；选中项的白色滑块保持实色（它是指示器）。
        .glassSurface(cornerRadius: 12, tint: AE.accent, fillOpacity: 0.16,
                      darkFillOpacity: 0.22)
    }
}


/// 设置二级页的顶栏 + 系统导航栏隐藏（2026-12-14 修「返回点不了」）。
///
/// 为什么必须是 `ViewModifier` 而不是在 `SettingsView` 里直接写 `AEBackPill { dismiss() }`：
/// `SettingsView` 自己是 `NavigationStack` 的根，它身上的 `@Environment(\.dismiss)` 指向的是
/// 「设置这一层」的呈现上下文，**没有可 pop 的页面** —— 点下去毫无反应，用户看到的就是
/// 「左上角返回返回不了」。`ViewModifier` 的 `@Environment` 是从**被修饰的那个视图**
/// （也就是真正被 push 出来的二级页）解析的，这里的 `dismiss()` 才是「弹出本页」。
private struct AESettingsPushedChrome: ViewModifier {
    /// 胶囊里的标题（就是这一页的名字）。
    let title: String
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            // 顶栏不占布局行：起手时内容从胶囊下方开始，往上滑时从胶囊底下穿过去（无蒙版）。
            // 2026-12-30：胶囊换成聊天页同款两行磨砂胶囊（主标题 = 页面名，副标题 = 「设置」）。
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 8) {
                    AEBackPillTwoLine(title: title, subtitle: "设置",
                                      accessibilityText: "返回设置") { dismiss() }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.top, 3)
                .padding(.bottom, 5)
            }
            .navigationBarBackButtonHidden(true)
            // 系统导航栏整条藏掉：否则会和自绘胶囊叠成两条顶栏。
            // 边缘右滑返回由 `AEPopGestureGate` 保着（见 `Views/Motion.swift`）。
            .toolbar(.hidden, for: .navigationBar)
            // 底部安全区保险（2026-12-14 用户：「下面的安全区你也没有给我留」）：
            // 五个二级页（账号与安全 / 存储配置 / 通知与推送 / 外观与显示 / 记录）共用这一层。
            // 各页自己已经留了 48pt 的滚动余量，这里再垫 8pt **真实安全区**——
            // 即使某页内容很短、根本不滚动（撑不满一屏），最后一行也不会贴死在 home indicator 上。
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: 8)
            }
    }
}

/// 公众号绑定状态（2026-12-06）。
/// 数据来自网关 `GET /v1/mp/bind/status`（带 App 登录态），只读展示 + 去绑定指引。
struct MPBindView: View {
    @EnvironmentObject private var session: Session
    /// 2026-12-14：本页是从 `.security` / `.records` 两个分区**再 push 一层**进来的，
    /// 而父页 `sectionDetail` 已经 `.toolbar(.hidden, for: .navigationBar)`（见 `AESettingsPushedChrome`）——
    /// 整条栈的系统导航栏都是藏着的，所以它既没有系统返回键、也没有自绘胶囊：进得去、退不出来。
    /// 这里的 `dismiss` 属于「被 push 出来的这一页」，点了才是 pop。
    @Environment(\.dismiss) private var dismiss
    @State private var bound = false
    @State private var loading = true
    @State private var failed = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: bound ? "checkmark.seal.fill" : "qrcode")
                        .font(.ae(size: 20, weight: .semibold))
                        .foregroundStyle(bound ? AE.accent : AE.textSecondary)
                    Text(bound ? "已绑定公众号" : "未绑定公众号")
                        .font(.ae(size: 17, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    Spacer()
                    if loading { ProgressView().controlSize(.small) }
                }
                .padding(16)
                .glassCard(cornerRadius: AE.cardRadius)

                VStack(alignment: .leading, spacing: 10) {
                    Text(bound
                         ? "在公众号「aevis恋」里发「支付」，会直接把订单二维码发给你。"
                         : "绑定后，在公众号里发「支付」就能收到订单二维码，不用来回切 App。")
                        .font(.ae(size: 13.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineSpacing(2)

                    if failed {
                        Text("状态读取失败，请检查网络后下拉重试。")
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.warm)
                    }

                    if !bound {
                        Text("怎么绑定")
                            .font(.ae(size: 13, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                            .padding(.top, 4)
                        ForEach(["1. 微信搜索并关注公众号「aevis恋」",
                                 "2. 给它发「登录」",
                                 "3. 点回来的链接，用本账号邮箱登录，即完成绑定"], id: \.self) { line in
                            Text(line)
                                .font(.ae(size: 13))
                                .foregroundStyle(AE.textSecondary)
                        }
                        Text("要换绑：在公众号里发「解绑」，再重新发「登录」。")
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .padding(.top, 4)
                    }
                }
                .padding(16)
                .glassCard(cornerRadius: AE.cardRadius)
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            // 2026-12-14：30 → 48。30pt 比 home 指示条（34pt）还窄，滚到底最后一行是压着的。
            .padding(.bottom, 48)
        }
        // 整页透明：背景由 AppBackground 提供
        .background(Color.clear)
        // 顶栏和五个分区页同一套：自绘 `AEBackPill` 胶囊 + 系统导航栏整条藏掉（全页只有一套）。
        // 不会和父页的胶囊叠成两条：父页（`sectionDetail`）被 push 出去后就整页离屏了，
        // 同一时刻屏上只有本页这一条 inset 顶栏。
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 8) {
                AEBackPillTwoLine(title: "公众号绑定", subtitle: "设置",
                                  accessibilityText: "返回") { dismiss() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 3)
            .padding(.bottom, 5)
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        // 栏已藏，这两行留着只为「万一以后改成 sheet 呈现」时有个标题，屏幕上一行都不显示。
        .navigationTitle("公众号绑定")
        .navigationBarTitleDisplayMode(.inline)
        .hidesCapsuleDock()
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        defer { Task { @MainActor in loading = false } }
        guard let tok = session.token, !tok.isEmpty else { failed = true; return }
        var req = URLRequest(url: URL(string: "https://api.lingyan.cyou/v1/mp/bind/status")!)
        req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 12
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let b = (obj?["bound"] as? Bool) ?? false
            await MainActor.run { bound = b; failed = false }
        } catch {
            await MainActor.run { failed = true }
        }
    }
}

// MARK: - 关于页（2026-12-13 重做：品牌 logo 动效 / 检查更新 / SDK 清单读热更）

/// 「设置 → 关于」整页。
///
/// 用户 2026-12-13 原话：「关于里面的那个 logo 你也没有去搞好它，你要应该是直接搞我们 APP 的那个 logo，
/// 点击这个 logo 的话，它应该会有一种左右摇晃的动效，或者是一个 3D 旋转的动效……然后应该有检查更新这些」。
///
/// 这一版四件事：
/// 1. 顶部就是 App 自己的 logo —— 复用 `AevisMascotMark`（`Views/AevisMascotMark.swift:19`，画的就是
///    官网那颗狗头），**没有新画一套图**；底板颜色走热更 `aboutUi.colors.logoBg`，没配就用 `AE.brandCream`。
/// 2. 点 logo：奇数次「左右摇晃」（-12 → +12 → -8 → +5 → 0 五步关键帧，工程最低 iOS 16、
///    没有 `keyframeAnimator`，所以用串行 `asyncAfter` + `interpolatingSpring`）；偶数次「3D 绕 Y 轴转一圈」
///    （`rotation3DEffect` 360°，0.8s `easeInOut`）。开「减弱动效」时只做一次轻微缩放。
/// 3. 「检查更新」打 `/v1/app/update`（`APIClient.request`，同一套线路回落），三态：
///    已是最新 / 有新版本（写回 `AppUpdateCenter.latest`，由既有 `UpdateSheet` 弹出）/ 失败（行内真实原因）。
/// 4. 「第三方 SDK 清单」读热更 `hotcfg.aboutUi.sdk`，读不到就用下面那份本地兜底（不会变成空白页）。
///
/// 注意：老的 `AboutView` 定义在 `AccountCenterView.swift`（账号中心那条「关于」入口还在用它），本文件不碰它。
struct SettingsAboutView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 设置页整页覆盖呈现时注入的关闭动作；账号中心 push 进来时用系统返回。
    var onClose: (() -> Void)? = nil

    @State private var memberDays: Int? = nil
    @State private var doc: AgreementContentStore.Name? = nil
    @State private var showSDK = false
    /// SDK 清单也走云端（`aevis_app_doc` 的 kind=sdk）。以前这里只读 `hotcfg.aboutUi.sdk`，
    /// 后台在「协议与文案」页改的那份永远看不到 —— 同一个 App 两个入口两套文案。
    @StateObject private var agreementStore = AgreementContentStore.shared

    // 品牌 logo 动效：tapCount 奇数 → 摇晃，偶数 → 3D 旋转
    @State private var tapCount: Int = 0
    @State private var tiltDeg: Double = 0
    @State private var spinDeg: Double = 0
    @State private var logoScale: CGFloat = 1

    /// 检查更新：四态（含「检查中」）。
    enum UpdateState: Equatable {
        case idle
        case checking
        case upToDate(String)
        case available(String)
        case failed(String)
    }

    @State private var updateState: UpdateState = .idle

    /// 退出登录的淡出（2026-12-14 用户：「关于那里……就是退出的那个动效也是那个没有去改的」）。
    /// 原来是 `session.signOut()` 硬切：点下去整页瞬间消失，看起来像 App 崩了。
    /// 现在先把「其他」卡淡到 0.2、停 0.22s 再真正登出，`Session` 本身一行没动。
    @State private var signingOut = false

    private let dangerRed = Color.hex(0xE5484D)

    // MARK: 本机信息

    private var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "—"
    }
    private var build: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "—"
    }
    /// 与设置首页「关于」右值同一个写法：`2.85 (92)`。
    private var versionBuildText: String { "\(version) (\(build))" }

    private var systemText: String {
        "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    }
    private var deviceText: String {
        let d = UIDevice.current
        let w = UIScreen.main.nativeBounds.width / UIScreen.main.nativeScale
        return "\(d.model)（宽 \(Int(w))pt）"
    }
    private var lineText: String {
        let l = APIClient.activeLine
        return l.base.isEmpty ? "—" : l.name
    }
    private var memberText: String {
        guard let d = memberDays else { return "—" }
        return d > 0 ? "会员 · 剩余 \(d) 天" : "非会员"
    }

    var body: some View {
        let cfg = AboutHotConfig.load()
        let accent = cfg?.accent ?? AE.accent
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                logoHeader(cfg: cfg)

                card("关于本机", accent: accent, tint: cfg?.cardTint) {
                    infoRow("App 版本", versionBuildText)
                    divider
                    infoRow("系统版本", systemText)
                    divider
                    infoRow("设备型号", deviceText)
                    divider
                    infoRow("当前线路", lineText)
                    divider
                    infoRow("会员状态", memberText)
                }

                card("更新", accent: accent, tint: cfg?.cardTint) {
                    checkUpdateRow(accent: accent)
                    if let detail = updateDetail {
                        divider
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: isUpdateFailed
                                  ? "exclamationmark.triangle.fill"
                                  : "checkmark.circle.fill")
                                .font(.ae(size: 12))
                                .foregroundStyle(isUpdateFailed ? dangerRed : accent)
                                .padding(.top, 1)
                            Text(detail)
                                .font(.ae(size: 12))
                                .foregroundStyle(isUpdateFailed ? dangerRed : AE.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }

                card("法律", accent: accent, tint: cfg?.cardTint) {
                    docRow("隐私政策", "lock.shield", accent: accent) { doc = .privacy }
                    divider
                    docRow("用户协议", "doc.text", accent: accent) { doc = .terms }
                    divider
                    docRow("第三方 SDK 清单", "shippingbox", accent: accent) { showSDK = true }
                }

                Text("Aevis \(version) · build \(build)")
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 2)

                card("联系我们", accent: accent, tint: cfg?.cardTint) {
                    Link(destination: URL(string: "https://aevis.cn")!) {
                        HStack(spacing: 10) {
                            Image(systemName: "globe")
                                .font(.ae(size: 14))
                                .foregroundStyle(accent)
                                .frame(width: 24)
                            Text("官网 aevis.cn")
                                .font(.ae(size: 14))
                                .foregroundStyle(AE.textPrimary)
                            Spacer(minLength: 8)
                            Image(systemName: "arrow.up.right")
                                .font(.ae(size: 11))
                                .foregroundStyle(AE.textSecondary)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    divider
                    infoRow("客服 QQ", "3951214172")
                }

                card("其他", accent: accent, tint: cfg?.cardTint) {
                    Button {
                        guard !signingOut else { return }
                        // 先淡出再登出：0.22s 的 easeInOut，正好和 `AEMotion.pageAnimation` 的
                        // 时长同一档，视觉上像「这一页自己退场」而不是被硬切掉。
                        withAnimation(.easeInOut(duration: 0.22)) { signingOut = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                            session.signOut()
                            close()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "power")
                                .font(.ae(size: 14, weight: .semibold))
                                .foregroundStyle(dangerRed)
                                .frame(width: 24)
                            Text(signingOut ? "正在退出…" : "退出登录")
                                .font(.ae(size: 14))
                                .foregroundStyle(dangerRed)
                            Spacer(minLength: 8)
                            if signingOut {
                                ProgressView().scaleEffect(0.7)
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(signingOut)
                    // 淡出挂在这一行身上（连同红字、图标一起退），避免「图标先没了、字还在」。
                    .opacity(signingOut ? 0.2 : 1)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            // 2026-12-14：40 → 48，和设置二级页同一口径（最后一张「其他」卡不贴 home indicator）。
            .padding(.bottom, 48)
        }
        .background(Color.clear)
        .appBackground()
        .hidesCapsuleDock()
        // 2026-12-14 修「关于打不开 / 退不出去 / 两套顶栏」：
        // 本页是被 `SettingsView` 用同层 ZStack 整页盖出来的，外面那条 `NavigationStack` 里
        // **没有任何 push 层级** → 系统返回键根本不存在，原来只剩导航栏左上角一颗小小的 `×`
        // （`ToolbarItem(.navigationBarLeading)`），和最外层 top bar 还是两套东西。
        // 现在：系统导航栏整条藏掉，改用全站统一的 `AEBackPill` 玻璃胶囊（点击面积大、
        // 和账号与安全 / 存储配置 / 通知与推送完全一套），全页只有这一条顶栏。
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 8) {
                AEBackPillTwoLine(title: "关于", subtitle: "设置",
                                  accessibilityText: "返回设置") { close() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 3)
            .padding(.bottom, 5)
        }
        .toolbar(.hidden, for: .navigationBar)
        // 底部安全区保险：这一页不长，iPhone SE 上也就两屏多一点，
        // 垫 8pt 是为了「最后一张卡滚到底不沾 home indicator」。
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: 8)
        }
        .task {
            if let d = try? await APIClient.membershipDays(token: session.token ?? "") {
                memberDays = d
            }
        }
        .sheet(item: $doc) { n in
            AgreementWebView(name: n)
        }
        .sheet(isPresented: $showSDK) { sdkSheet }
    }

    /// 关闭：外层给了 `onClose` 就交给它（整页覆盖），否则系统模态 dismiss。
    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    // MARK: 品牌 logo + 点击动效

    private func logoHeader(cfg: AboutHotConfig?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                logoBadge(cfg: cfg)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Aevis")
                        .font(.ae(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(AE.textPrimary)
                    Text("AI 角色聊天 · \(versionBuildText)")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                }
                Spacer(minLength: 0)
            }
            Text(logoHint)
                .font(.ae(size: 11))
                .foregroundStyle(AE.textSecondary.opacity(0.85))
                .padding(.leading, 2)
        }
    }

    private var logoHint: String {
        reduceMotion ? "已按「减弱动效」设置：点一下只轻微缩放"
                     : "点一下 logo 摇一摇，再点一下转一圈"
    }

    /// App logo：直接复用现有的自绘狗头（官网那颗），不是新画的图。
    private func logoBadge(cfg: AboutHotConfig?) -> some View {
        AevisMascotMark(pose: .front, size: 56)
            .scaleEffect(logoScale)
            .rotationEffect(.degrees(tiltDeg))
            .rotation3DEffect(.degrees(spinDeg), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .padding(10)
            // 2026-12-13（液态玻璃补全）：logo 底板原来是实色圆角块（云端 `logoBg` 或米色 0.9）
            // + 一道自制描边 + 自制阴影。改成统一玻璃底座：云端底色仍作为 tint 保留（0.75 薄膜，
            // 观感几乎不变），描边/阴影交给 `AEGlassSurface` 统一画，不再手搓。
            // 这块是**可点**的（点一下摇、长按转一圈），所以 interactive: true。
            .glassSurface(cornerRadius: 18,
                          tint: cfg?.logoBg ?? AE.brandCream,
                          fillOpacity: 0.75,
                          darkFillOpacity: 0.75,
                          interactive: true)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .onTapGesture { tapLogo() }
            .onLongPressGesture(minimumDuration: 0.4) { spinLogo() }
            .accessibilityLabel("Aevis 标志")
            .accessibilityHint("点一下会摇晃，再点一下会 3D 旋转")
    }

    /// 点击：奇数次摇晃、偶数次 3D 旋转 —— 用户两种动效都能看到。
    private func tapLogo() {
        guard !reduceMotion else {
            // 减弱动效：只做一次轻微缩放，既不摇晃也不旋转
            withAnimation(.easeOut(duration: 0.16)) { logoScale = 0.94 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                withAnimation(.easeOut(duration: 0.2)) { logoScale = 1 }
            }
            return
        }
        tapCount += 1
        if tapCount % 2 == 1 { shakeLogo() } else { spinLogo() }
    }

    /// 左右摇晃：五步关键帧 -12 → +12 → -8 → +5 → 0。
    /// 工程最低 iOS 16（`IPHONEOS_DEPLOYMENT_TARGET = 16.0`），没有 `keyframeAnimator`，
    /// 所以用串行 `asyncAfter` 串五步，每步都走 `interpolatingSpring(stiffness: 180, damping: 9)`。
    private func shakeLogo() {
        let steps: [(deg: Double, hold: Double)] = [(-12, 0.13), (12, 0.16), (-8, 0.14), (5, 0.13), (0, 0.16)]
        var delay = 0.0
        for step in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                withAnimation(.interpolatingSpring(stiffness: 180, damping: 9)) {
                    tiltDeg = step.deg
                }
            }
            delay += step.hold
        }
    }

    /// 3D 旋转：绕 Y 轴转一圈，0.8s easeInOut。
    private func spinLogo() {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 0.8)) { spinDeg += 360 }
    }

    // MARK: 检查更新（三态）

    private var isUpdateFailed: Bool {
        if case .failed = updateState { return true }
        return false
    }

    /// 行下那句补充说明：只在有结果时出现（检查中 / 初始态不占位）。
    private var updateDetail: String? {
        switch updateState {
        case .idle, .checking:
            return nil
        case .upToDate(let v):
            return "已是最新 \(v)，服务端没有更高版本。"
        case .available(let v):
            // 2026-12-15：不再「已为你打开更新面板」——关于页盖在最上层时不再弹更新弹窗
            //（那正是闪退的根因），改为引导用户点上面的「下载最新安装包」。
            return "发现新版本 \(v)，可点上方「下载最新安装包」安装。"
        case .failed(let reason):
            return "检查失败：\(reason)"
        }
    }

    private func checkUpdateRow(accent: Color) -> some View {
        Button { checkUpdate() } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.ae(size: 14))
                    .foregroundStyle(accent)
                    .frame(width: 24)
                Text("检查更新")
                    .font(.ae(size: 14))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                switch updateState {
                case .checking:
                    ProgressView().scaleEffect(0.7)
                case .upToDate(let v):
                    statusText("已是最新 \(v)")
                case .available(let v):
                    statusText("有新版本 \(v)")
                case .failed:
                    statusText("检查失败", color: dangerRed)
                case .idle:
                    statusText(versionBuildText)
                }
                Image(systemName: "chevron.right")
                    .font(.ae(size: 11, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.7))
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            .contentShape(Rectangle())
            .opacity(updateState == .checking ? 0.6 : 1)
        }
        .buttonStyle(.plain)
        .disabled(updateState == .checking)
    }

    private func statusText(_ s: String, color: Color = AE.textSecondary) -> some View {
        Text(s)
            .font(.ae(size: 12.5))
            .foregroundStyle(color)
            .lineLimit(1)
    }

    /// 检查更新：复用 `/v1/app/update` 这条既有链路与 `AppUpdateCenter` 的模型 / 布尔解析 /
    /// 既有 `UpdateSheet`（`AevisApp.swift:364`，由 `AppUpdateCenter.shouldPrompt` 驱动）。
    ///
    /// 为什么不直接 `AppUpdateCenter.shared.check()`：它内部 `catch` 是**静默**的，
    /// 「已是最新」和「请求失败」都会得到 `latest == nil`，没法做用户要的三态。
    /// 所以这里用同一个 `APIClient.request`（线路回落 / pinning / 业务码解包全在它里面）
    /// 只补一层「结果 → 三态」，拿到新版本后把结果写回 `AppUpdateCenter.latest` 让既有弹窗接管。
    private func checkUpdate() {
        guard updateState != .checking else { return }
        updateState = .checking
        Task { @MainActor in
            let ver = AppGate.appVersion
            let q = ver.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ver
            // 2026-12-17：带上 build（1.0 之后服务端按 build 判定，缺 build 会退回 1.0<1.0 恒 false）
            let b = AppGate.appBuild.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? AppGate.appBuild
            do {
                let json = try await APIClient.request("/v1/app/update?platform=ios&version=" + q + "&build=" + b + "&channel=beta", token: Session.shared.token)
                let payload = (json["data"] as? [String: Any]) ?? json
                guard AppUpdateCenter.boolValue(payload["update"]) else {
                    updateState = .upToDate(ver)
                    return
                }
                let latest = (payload["latest"] as? String) ?? ""
                // 2026-12-15：这里**不再**把 dismissed 置回 false。
                // 之前是「拿到新版本就让根视图的更新弹窗接管」，可是关于页此刻正整页盖在上面，
                // 两层呈现同时在场 → SwiftUI 断言崩溃（用户报的「有新版本时点关于闪退」）。
                // 现在只更新 latest（供本页文案/下载按钮用），弹窗留到用户退出关于页后由根视图自己弹。
                AppUpdateCenter.shared.dismissed = true
                AppUpdateCenter.shared.latest = AppUpdateCenter.UpdateInfo(
                    current: (payload["current"] as? String) ?? ver,
                    latest: latest.isEmpty ? ver : latest,
                    force: AppUpdateCenter.boolValue(payload["force"]),
                    notes: (payload["notes"] as? String) ?? "",
                    ipaURL: (payload["ipaUrl"] as? String) ?? "",
                    otaURL: (payload["otaUrl"] as? String) ?? "",
                    installHint: (payload["installHint"] as? String) ?? "ipa_manual"
                )
                updateState = .available(latest.isEmpty ? ver : latest)
            } catch {
                updateState = .failed(Self.failReason(error))
            }
        }
    }

    /// 真实失败原因（用户明确不许糊成「网络不稳定」）：URLError 给中文 + 错误码，其余直接透出。
    private static func failReason(_ error: Error) -> String {
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet:
                return "没有网络连接（\(u.code.rawValue)）"
            case .networkConnectionLost:
                return "网络中断（\(u.code.rawValue)）"
            case .timedOut:
                return "请求超时（\(u.code.rawValue)）"
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return "连不上服务器（\(u.code.rawValue)）"
            default:
                return "网络错误 \(u.code.rawValue)：\(u.localizedDescription)"
            }
        }
        return error.localizedDescription
    }

    // MARK: 第三方 SDK 清单（热更优先，本地兜底）

    private var sdkSheet: some View {
        NavigationView {
            Group {
                if !agreementStore.html(.sdk).isEmpty {
                    // 后台「协议与文案 → 第三方 SDK 清单」改的就是这一份，
                    // 与账号中心里点开的是同一个数据源（`aevis_app_doc` kind=sdk）。
                    RichAgreementView(html: agreementStore.html(.sdk))
                } else {
                    hotOrFallbackSDKList
                }
            }
            .background(Color.clear)
            .appBackground()
            .navigationTitle("第三方 SDK 清单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showSDK = false }
                }
            }
        }
    }

    /// 云端 sdk 文档还没拉到时的旧链路：先看 `hotcfg.aboutUi.sdk`，再退写死的说明。
    private var hotOrFallbackSDKList: some View {
        ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let sdk = AboutHotConfig.load()?.sdk, !sdk.isEmpty {
                        Text("清单来自云端配置，可以随时更新。")
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                        ForEach(sdk) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(item.name)
                                        .font(.ae(size: 14, weight: .semibold))
                                        .foregroundStyle(AE.textPrimary)
                                    if !item.provider.isEmpty {
                                        Text("· \(item.provider)")
                                            .font(.ae(size: 12))
                                            .foregroundStyle(AE.textSecondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                if !item.purpose.isEmpty {
                                    Text(item.purpose)
                                        .font(.ae(size: 12.5))
                                        .foregroundStyle(AE.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if let u = privacyURL(item.privacy) {
                                    Link("隐私政策", destination: u)
                                        .font(.ae(size: 12))
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .glassCard(cornerRadius: 14, tintOpacity: 0.12)
                        }
                    } else {
                        fallbackSDKList
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
        }
    }

    private func privacyURL(_ raw: String) -> URL? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("http") else { return nil }
        return URL(string: t)
    }

    /// 云端没配 / 读不到时的兜底：就是原来那份写死的说明，**不会变成空白页**。
    private var fallbackSDKList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("本 App 只使用 Apple 系统框架，不接入第三方广告、统计、社交 SDK，也不采集 IDFA。")
                .font(.ae(size: 13.5))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text("使用到的系统框架")
                .font(.ae(size: 12.5, weight: .semibold))
                .foregroundStyle(AE.textSecondary)
            ForEach(["SwiftUI / UIKit（界面与协议正文排版）",
                     "PhotosUI（选头像）",
                     "AVFoundation / Speech（语音输入）",
                     "CoreImage（生成二维码）",
                     "CoreLocation（天气定位，可拒绝）",
                     "CryptoKit（本地缓存完整性校验）",
                     "UserNotifications（消息提醒，可关闭）"], id: \.self) { s in
                Text("· " + s)
                    .font(.ae(size: 13))
                    .foregroundStyle(AE.textPrimary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 小部件

    private func card<C: View>(_ title: String, accent: Color, tint: Color?,
                               @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(accent)
                    .frame(width: 3, height: 11)
                Text(title)
                    .font(.ae(size: 11.5, weight: .medium))
                    .foregroundStyle(AE.textSecondary.opacity(0.85))
            }
            .padding(.leading, 4)
            VStack(spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard(cornerRadius: 18, tint: tint, tintOpacity: 0.18)
                .shadow(color: AE.shadowColor, radius: 8, y: 3)
        }
    }

    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack(spacing: 12) {
            Text(k).font(.ae(size: 14)).foregroundStyle(AE.textSecondary)
            Spacer(minLength: 8)
            Text(v)
                .font(.ae(size: 13.5))
                .foregroundStyle(AE.textPrimary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
    }

    private func docRow(_ title: String, _ symbol: String, accent: Color,
                        _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.ae(size: 14))
                    .foregroundStyle(accent)
                    .frame(width: 24)
                Text(title).font(.ae(size: 14)).foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 11, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.7))
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var divider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.12))
            .frame(height: 0.7)
            .padding(.leading, 14)
    }
}

// MARK: - 关于页热更配置（`hotcfg.aboutUi`）

/// 关于页的云端配置：`hotcfg.aboutUi: { sdk: [{name,purpose,provider,privacy}], colors: {logoBg,cardTint,accent} }`。
///
/// 后端由另一个 worker 在 `assets` / `aboutUi` 段加这个字段，所以这里**只读、缺省不崩**：
/// 读不到 / 只写了一半 / 类型不对 → `load()` 返回 nil，页面用本地兜底文案与 `AE` 默认色；
/// 颜色串只认 `#RRGGBB` / `RRGGBB` / `0xRRGGBB`（8 位取前 6 位），解析不出来就当没配。
struct AboutHotConfig {
    struct SDKItem: Identifiable {
        let name: String
        let purpose: String
        let provider: String
        let privacy: String

        var id: String { name + "|" + provider }
    }

    let sdk: [SDKItem]
    let logoBg: Color?
    let cardTint: Color?
    let accent: Color?

    static func load() -> AboutHotConfig? {
        guard let sec = rawSection() else { return nil }

        var items: [SDKItem] = []
        if let arr = sec["sdk"] as? [[String: Any]] {
            items = arr.compactMap { d in
                let name = text(d["name"])
                guard !name.isEmpty else { return nil }
                return SDKItem(name: name,
                               purpose: text(d["purpose"]),
                               provider: text(d["provider"]),
                               privacy: text(d["privacy"]))
            }
        }

        let colors = sec["colors"] as? [String: Any] ?? [:]
        let cfg = AboutHotConfig(sdk: items,
                                 logoBg: color(colors["logoBg"]),
                                 cardTint: color(colors["cardTint"]),
                                 accent: color(colors["accent"]))
        // 全空（后台只发了 `{}`）= 没配：返回 nil 让页面走本地兜底，而不是当成「清空配置」。
        if cfg.sdk.isEmpty && cfg.logoBg == nil && cfg.cardTint == nil && cfg.accent == nil { return nil }
        return cfg
    }

    /// 数据源顺序与 `HotConfig` 其它段一致：① bootstrap 全量快照的 `hotcfg.aboutUi`；
    /// ② `/v1/app/hotcfg` 落盘的硬缓存（冷启动第一帧快照还没到时的兜底）。
    private static func rawSection() -> [String: Any]? {
        if let live = BootstrapStore.snapshot?.hotcfg["aboutUi"] as? [String: Any] { return live }
        guard let cached = HardCache.cachedJSON(.hotcfg) else { return nil }
        let data = (cached["data"] as? [String: Any]) ?? cached
        if let hot = data["hotcfg"] as? [String: Any],
           let s = hot["aboutUi"] as? [String: Any] { return s }
        return data["aboutUi"] as? [String: Any]
    }

    private static func text(_ any: Any?) -> String {
        if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = any as? NSNumber { return n.stringValue }
        return ""
    }

    private static func color(_ any: Any?) -> Color? {
        var raw = text(any).lowercased()
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("#") { raw.removeFirst() }
        if raw.hasPrefix("0x") { raw.removeFirst(2) }
        if raw.count == 8 { raw = String(raw.prefix(6)) }
        guard raw.count == 6, let v = UInt32(raw, radix: 16) else { return nil }
        return Color.hex(v)
    }
}
