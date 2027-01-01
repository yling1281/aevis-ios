import SwiftUI
import CoreLocation
import UIKit

/// 主页：用量额度卡 + 服务入口（商城 → ShopView、会员 → MemberView、
/// 人设广场 / 表情包广场 → PlazaView，均为独立页面，不串返回层级）。
/// 2.70：广场仍是在线**可下载目录**（点一下导入本地），自家角色卡创建 / 编辑 / 头像全在本地。
/// 用量卡是真实数据：本周额度百分比来自 `GET /v1/quota/state`，
/// 墨点余额 / 还能聊多少条来自 `GET /v1/points`；未登录或请求失败一律显示「—」，不写死数字。
/// 整体可滚动（主页允许滚，登录页才禁止）；底部留 TabBar 高度 padding。
/// 卡片全部磨砂（复用 GlassComponents），入口用彩色圆角图标底（按用户截图）。
/// 没做的功能不加按钮 —— 用户明确要求「目前没有的功能先不加按钮」。
struct HomeView: View {
    @EnvironmentObject private var session: Session

    /// 只为了「热配置变了 → 重绘」：`hotcfg.homeUi` / `hotcfg.texts` 是同步读的，
    /// 没有订阅源就不刷新（`revision` 每次成功应用新快照 +1）。
    @ObservedObject private var bootstrap = AppBootstrap.shared

    /// 主页公告关掉的那一句（本次运行有效）：后台换了新公告 → 文字不同 → 重新弹出来。
    @State private var dismissedNotice = ""

    /// 商城 / 会员入口回调：由 MainTabView 注入以全屏拉起对应页面；单独预览时为 nil 用内部占位。
    var onShop: (() -> Void)? = nil
    var onMember: (() -> Void)? = nil
    /// 「用量提升」入口：由 MainTabView 注入，跳套餐页 MemberView
    var onBuyQuota: (() -> Void)? = nil
    /// 「按次计费」入口：由 MainTabView 注入，跳商城按次 tab
    var onPerUse: (() -> Void)? = nil
    /// 广场入口：由 MainTabView 注入，用右滑全屏二级菜单承载（2.8）；nil 时用本页 sheet 兜底。
    var onPlaza: ((Int) -> Void)? = nil
    /// 用量卡是否展开（标题旁 chevron 可折叠）
    @State private var usageExpanded = true
    @State private var showShop = false        // 仅在 onShop == nil 时用的占位
    @State private var showMember = false      // 仅在 onMember == nil 时用的占位
    @State private var showPlaza = false       // 人设/表情包广场（本页内 sheet 即可）
    @State private var plazaTab = 0
    @State private var showCheckIn = false     // 每日签到（2.8）
    @State private var qqGroup = ""            // QQ 群邀请链接（后台一条配置，直接跳群）
    @State private var tip = ""
    @State private var serviceExpanded = true
    /// 「工具」二级页（2026-12-11 用户要求：工具是全局的，主页单独一个入口）
    @State private var showTools = false
    /// 插件专区（云端下载插件 / H5 插件容器）。受 `featureEnabled("plugins")` 门禁。
    @State private var showPlugins = false
    /// 服务宫格新增的四个二级页（2026-12-11）：本轮都是占位页，但必须真能 push / 返回
    @State private var showEmojiPack = false
    @State private var showInvite = false
    /// 活动中心（2026-12-13 独立页）：邀请好友 / 我的邀请码 / 活动规则 / 更多活动 都收在里面。
    @State private var showActivity = false
    @State private var showPromotion = false
    @State private var showImportDeepSeek = false
    /// 音乐（2026-12-12 用户要求「网易云的那个你也要做一下」）：**从底部整屏 present** `MusicView`
    /// （2026-12-13 之前是 push，用户投诉「往右滑才进得来 / 比例像横屏」，见下面 `fullScreenCover` 那段注释），
    /// 数据由客户端自己直连 music.163.com，不经过我们后端。
    @State private var showMusic = false

    /// 红果短剧（2026-12-29 用户：「iOS 的红果现在也赶紧做一下」）：从主页服务宫格整屏进入。
    @State private var showHongguo = false

    /// 真实用量（2026-11-24）：本周额度百分比 + 墨点余额 / 可聊条数。
    /// 取不到就是 nil，卡片显示「—」—— **不写死 92%、不按 /35 估算**。
    @State private var quota: APIClient.QuotaState? = nil
    // 2026-12-14：`mascotProgress`（进度条上小狗徽章的滑动进度）随蓝色条 + 滑动徽章一起去掉了，
    // 现在圆环弧长直接由 `quota.leftPct` 决定，没有额外的动画中间态。
    @State private var points: APIClient.PointsHome? = nil

    /// 问候区（2026-11-24）：昵称 / 头像来自 `/v1/me`，天气来自 wttr.in（定位优先，南昌兜底）。
    /// 全部默认为空 —— 拿不到就不显示，不用狗 logo 冒充用户头像。
    @State private var nickname = ""
    @State private var avatarPath = ""
    @State private var weather: APIClient.WeatherNow? = nil
    /// 天气的获取时间（持久化），用于「更新于 X 分钟前」
    @State private var weatherAt: Date? = nil

    var body: some View {
        // 2026-12-11：主页自己本来没有导航栏（要干净），但「工具」是 push 进去的二级页
        // （用户明确要求主页单独一个入口，不是弹窗），所以外面套一层 NavigationStack，
        // 本页导航栏继续藏起来 —— 主页看起来和以前完全一样。
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    // 开屏元素依次轻微上跳（用户要求）：0.05s 递进，不是整块一起淡入
                    greeting.staggerIn(0)
                    usageCard.staggerIn(1)
                    // 2026-12：主页两张**福利卡**（用户要求「首页要放两个福利入口」）。
                    // 位置放在用量卡下面、服务宫格上面 —— 福利是「顺手点一下」的东西，
                    // 不该压过用量/余额那种每天要看的信息。
                    benefitCards.staggerIn(2)
                    // 主页公告（2026-12-12：`hotcfg.homeUi.notice`，后台配了就显示，可关）
                    if let notice = serviceNotice {
                        serviceNoticeBanner(notice).staggerIn(1)
                    }
                    sectionHeader("服务", expanded: $serviceExpanded).staggerIn(2)
                    if serviceExpanded { serviceGrid.staggerIn(3) }
                    if !tip.isEmpty { tipBanner }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                // 底部留 TabBar 高度 + 安全区
                .padding(.bottom, 96)
                // iPad 自适应：宽屏下内容封顶 820pt 居中，背景仍铺满整屏；
                // iPhone 宽度远小于 820，这一行不改变任何数值。
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            // 铺 AppBackground：ScrollView 自身透明，卡片都是玻璃材质，背景能透上来
            //
            // 2026-12-12 用户：「主页直接连背景都那个都被你弄了」—— 主页原来**只**指望根视图
            // `AppBackgroundHost` 那张图透下来，自己没有垫背景。但根层跟 TabView 页之间还隔着
            // 一层系统宿主（NavigationStack / UIHostingController），它有自己的底，
            // 根层那张照片经常透不上来 —— 证据就是同一个工程里 **除主页外的每一页都自己垫了一份**：
            // ChatListView.swift:64、SettingsView.swift:119、ShopView / MemberView / PlazaView /
            // MusicView / EmojiPackView / CheckInView 都是 `.appBackground()`。
            // 所以「商城有背景、主页没有」，与 `AppBackground.swift:398` 记的那个
            // 「点工具没有背景、点商城有」是同一类问题。
            // 图片走 `BackgroundImageStore` 的进程内缓存（按 文件名#revision 命中），不重复解码。
            .background(Color.clear)
            .appBackground()
            // 首页白膜强度：`AEGlass.veilHome` 现在是 0（原图直出，不盖膜），
            // 可读性交给上面的玻璃卡自己承担。
            .appBackgroundIntensity(AEGlass.veilHome)
            .onAppear {
                // 2.8 冷启动首帧：先同步读硬缓存，用量 / 余额 / 头像不转圈。
                // 读不到就保持占位，随后 Task 走网络；失败时也还有上次的值。
                if let raw = APIClient.cachedJSON(.quotaState, scope: APIClient.cacheScope) {
                    quota = APIClient.parseQuotaState(raw)
                }
                if let raw = APIClient.cachedJSON(.pointsHome, scope: APIClient.cacheScope) {
                    points = APIClient.parsePointsHome(raw)
                }
                if let raw = APIClient.cachedJSON(.memberState, scope: APIClient.cacheScope) {
                    let d = (raw["data"] as? [String: Any]) ?? raw
                    let nick = (d["nickname"] as? String) ?? (raw["nickname"] as? String) ?? ""
                    let pic = (d["avatar"] as? String) ?? (raw["avatar"] as? String) ?? ""
                    if !nick.isEmpty { nickname = nick }
                    if !pic.isEmpty { avatarPath = pic }
                }
                // 冷启动先显示上次的天气（不等定位/网络），再拉最新数据
                restoreLastWeather()
                // 用量额度优先级最高，必须独立 Task。
                // 之前是 `await loadGreeting(); await loadUsage()` 串行——loadGreeting 内含
                // 1.5s 延迟 + 最长 5s 定位 + 两次天气请求（最坏 10s+），
                // 导致进主页好几秒用量卡都是「—」，用户以为"卡住 / 啥都没有"。
                // 拆成两个独立 Task 后额度 ~0.3s 就显示，不被问候/天气链路拖住。
                Task { await loadUsage() }
                Task { await loadGreeting() }
                Task { await loadQQGroup() }
            }
            .refreshable {
                // 下拉刷新：额度与问候/天气并发，谁先回来谁先显示，不让天气拖住额度
                async let usage: Void = loadUsage()
                async let greeting: Void = loadGreeting(refreshWeather: true)
                _ = await (usage, greeting)
            }
            .navigationDestination(isPresented: $showTools) {
                ToolsView().environmentObject(session)
            }
            .navigationDestination(isPresented: $showPlugins) {
                PluginStoreView()
            }
            .navigationDestination(isPresented: $showEmojiPack) {
                EmojiPackView()
            }
            .navigationDestination(isPresented: $showActivity) {
                ActivityCenterView()
            }
            .navigationDestination(isPresented: $showInvite) {
                InviteView()
            }
            .navigationDestination(isPresented: $showPromotion) {
                PromotionView()
            }
            .navigationDestination(isPresented: $showImportDeepSeek) {
                ImportDeepSeekView()
            }
            // 音乐页：**从底部整屏 present**。
            //
            // 2026-12-13 用户：「点击下面的话，这个播放页它是往右滑知道吧，它现在是要往右滑才能到这个的，
            // 就是你做的比例有点差，做成横屏的比例了」。
            // 根因：这一行原来是 `navigationDestination` —— NavigationStack 的 push 转场天生是**横向**的
            // （新页从右边缘滑入、旧页往左退，还自带系统右滑返回手势），整页看起来就是「一块横着推进来的
            // 面板」，配合竖屏又宽又扁的构图就成了「横屏的比例」。
            // 音乐模块是整屏播放态（和迷你条那条入口 `MusicMiniPlayerBar` 的 fullScreenCover 一致），
            // 必须走从底部整屏 present，不能有横向位移。
            .fullScreenCover(isPresented: $showMusic) {
                MusicView()
            }
            // 红果短剧（2026-12-29）：和音乐一样从底部整屏 present（竖屏全屏，不做横向 push）。
            .fullScreenCover(isPresented: $showHongguo) {
                HongguoHomeView()
            }
            // 系统边缘右滑返回（2026-12-14）：必须在 `NavigationStack` **内部**挂，
            // 靠 parent 链才找得到 UINavigationController，挂在 stack 外面等于没挂。
            // 只放一个 1×1 的零尺寸宿主，不参与布局、不吃点击。
.onAppear { AEPopGestureGate.install() }
            .toolbar(.hidden, for: .navigationBar)
        }
        .sheet(isPresented: $showShop) {
            // 仅预览态（无 MainTabView 注入回调）时用；真机走 fullScreenCover
            VStack(spacing: 14) {
                Image(systemName: "bag").font(.ae(size: 34)).foregroundStyle(AE.accent)
                Text("商城即将上线").font(.ae(size: 18, weight: .semibold))
                Text("第 2 轮接入五大分区").font(.ae(size: 13)).foregroundStyle(AE.textSecondary)
                Button("知道了") { showShop = false }.foregroundStyle(AE.accent)
            }
            .padding(30)
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showMember) {
            VStack(spacing: 14) {
                Image(systemName: "crown").font(.ae(size: 34)).foregroundStyle(AE.accent)
                Text("会员页请在主页入口打开").font(.ae(size: 18, weight: .semibold))
                Button("知道了") { showMember = false }.foregroundStyle(AE.accent)
            }
            .padding(30)
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showPlaza) {
            PlazaView(initialTab: plazaTab)
                .environmentObject(session)
        }
        .sheet(isPresented: $showCheckIn) {
            CheckInView()
                .environmentObject(session)
        }
    }

    // MARK: - 顶部问候

    private var greeting: some View {
        HStack(spacing: 12) {
            // 2026-12-12 用户：「默认我们点开我们的头像应该是个人资料」——头像就是个人资料入口，
            // 与设置页「个人资料」、设置页头像打开的是同一个 `ProfileEditView`（push，从右往左）。
            NavigationLink {
                ProfileEditView()
                    .environmentObject(session)
            } label: {
                avatarView
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开个人资料")

            VStack(alignment: .leading, spacing: 3) {
                Text(greetingTitle)
                    .font(.ae(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text("今天想聊点什么？")
                    .font(.ae(size: 12))
                    .foregroundStyle(AE.textSecondary)
            }

            Spacer(minLength: 4)

            // 天气拿不到就整块不显示（不放假数据）
            if let weather, !weather.descCN.isEmpty {
                weatherChip(weather)
            }

            // 签到入口（2.8）：主页可见，点开是独立页，不占服务宫格的位置。
            Button { showCheckIn = true } label: {
                Image(systemName: "calendar.badge.checkmark")
                    .font(.ae(size: 15, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 30, height: 30)
                    // 2026-12-13（液态玻璃补全）：原来是 `AE.accentSoft` 实心小圆 ——
                    // 顶栏这颗签到按钮是主页上最容易「一眼看出扁平」的地方之一。
                    // 换成玻璃圆钮（品牌色只做 tint 薄染），直径 30 / 图标字号没动。
                    .glassSurface(in: Circle(), tint: AE.accent, fillOpacity: 0.16,
                                  darkFillOpacity: 0.22, glassTint: AE.accent, interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("每日签到")
        }
    }

    /// 时段问候：5–11 早上好 / 11–13 中午好 / 13–18 下午好 / 18–5 晚上好。
    /// 有昵称就拼成「晚上好，阿狸」；没昵称只显示时段问候（不硬塞「你」这种别扭称呼）。
    private var periodGreeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        switch h {
        case 5..<11: return "早上好"
        case 11..<13: return "中午好"
        case 13..<18: return "下午好"
        default: return "晚上好"
        }
    }

    private var greetingTitle: String {
        nickname.isEmpty ? periodGreeting : "\(periodGreeting)，\(nickname)"
    }

    // MARK: - 头像（用户自己的）

    /// 头像：本机选的（`local://`）直接读文件；老服务端路径走 `CachedRemoteImage`
    /// 硬缓存（断网用旧图）；都没有才显示渐变圆底 + 首字占位。
    private var avatarView: some View {
        UserAvatarImage(raw: avatarRaw, scope: "user:\(session.email)") {
            avatarPlaceholder
        }
        .frame(width: 44, height: 44)
        .clipShape(Circle())
        // 2026-12-12 暗色修复：白环 0.9 在深色下 vs 页面底 **14.95:1** = 头像描了一道荧光。
        // 深色降到 0.22（落差 2.0，像正常的一圈浅描边），浅色 0.9 一字未改。
        .overlay(Circle().stroke(
            Color.adaptive(dark: Color.white.opacity(0.22), light: Color.white.opacity(0.9)),
            lineWidth: 2))
        .shadow(color: AE.shadowColor, radius: 4, y: 2)
    }

    private var avatarPlaceholder: some View {
        ZStack {
            Circle().fill(
                LinearGradient(
                    colors: [AE.accentLift, AE.accentDeep],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
            Text(String(placeholderName.prefix(1)))
                .font(.ae(size: 18, weight: .semibold))
                .foregroundStyle(.white)
        }
    }

    /// 占位首字：昵称 → 「我」（和 ChatView「我」的气泡占位一致）
    private var placeholderName: String {
        nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "我" : nickname
    }

    /// 头像原始串：`Session.avatar`（登录/冷启动已同步，可能是 `local://`）优先，
    /// 其次本页 `/v1/me` 取到的那份。怎么显示交给 `UserAvatarImage` 统一解析。
    private var avatarRaw: String {
        let fromSession = session.avatar.trimmingCharacters(in: .whitespacesAndNewlines)
        return fromSession.isEmpty
            ? avatarPath.trimmingCharacters(in: .whitespacesAndNewlines)
            : fromSession
    }

    /// 天气小胶囊：城市名（定位得到的 `nearest_area`，南昌兜底时是「南昌」）/
    /// 「多云 18°」/ 第三行小字「更新于 X 分钟前」（刚刷新完不显示）。
    /// 城市名拿不到就少一行，不留空行。
    private func weatherChip(_ w: APIClient.WeatherNow) -> some View {
        // 展示层归一化：不管上游给英文还是中文，屏幕上只可能是这 10 类中文之一，
        // 认不出来显示「未知」，绝不把 Sunny/Cloudy 原样丢给用户。
        let info = WeatherText.resolve(w.descCN)
        return VStack(alignment: .trailing, spacing: 1) {
            if !w.place.isEmpty {
                Text(w.place)
                    .font(.ae(size: 9.5, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
            HStack(spacing: 4) {
                Image(systemName: info.symbol)
                    .font(.ae(size: 11, weight: .medium))
                Text("\(info.text) \(w.tempC)°")
                    .font(.ae(size: 11.5, weight: .medium))
            }
            .foregroundStyle(AE.accent)

            if let age = weatherAgeText {
                Text(age)
                    .font(.ae(size: 8.5))
                    .foregroundStyle(AE.textSecondary.opacity(0.85))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        // 2026-12-13（液态玻璃补全）：天气小胶囊原来是一块实色 `AE.accentSoft` 圆角块。
        // 换成玻璃（品牌色做 tint 薄染）；圆角 11 / 内外边距 / 三行文字一字未改。
        .glassSurface(cornerRadius: 11, tint: AE.accent, fillOpacity: 0.16,
                      darkFillOpacity: 0.22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(w.place) \(info.text) \(w.tempC) 度" + (weatherAgeText.map { "，\($0)" } ?? ""))
    }

    /// 「更新于 X 分钟前」：<1 分钟不显示（刚刷新完没必要提醒），超过 1 小时按小时/天换算
    private var weatherAgeText: String? {
        guard let weatherAt else { return nil }
        let seconds = Date().timeIntervalSince(weatherAt)
        guard seconds >= 60 else { return nil }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "更新于 \(minutes) 分钟前" }
        let hours = minutes / 60
        return hours < 24 ? "更新于 \(hours) 小时前" : "更新于 \(hours / 24) 天前"
    }

    // 天气图标并入 `WeatherText.symbol(_:)`（展示层统一归一化后再取图标），
    // 这里不再单独维护一份映射表，避免两处映射不一致。

    // MARK: - 用量额度卡（2026-12-14 换成我们自己的设计语言）
    //
    // 用户原话：「主页那个用量额度界面改一下，改成我们自己的，太模拟别人也不好。」
    // 旧版是照竞品截图 1:1 抄的 —— 52pt heavy 大数字 / 两枚黄色胶囊（用量提升、按次计费）/
    // 9pt 蓝色渐变条（#BFD9F5→#7EA8DC）/ 挂在条头会从左滑过来的 26pt 白底猫脸徽章。
    // 辨识度是够，但一眼就是别人家的界面，所以整块重排（数据、折叠、无障碍、材质入口全不动）。
    //
    // 现在的结构（自上而下，只用「墨」+ 磨砂玻璃 + 自绘线条图标，不写死任何数字）：
    //   ① 头部一行：「本周用量」13pt、字距 +0.5（usageGray，点一下折叠）｜
    //      右侧「详情 ›」玻璃小胶囊（`AE.accent` 薄染，仅 member 开关开时出现，点它进套餐页）
    //   ② 主体：96pt 圆环 —— 轨道 usageTrack，进度弧是 accentDeep→accentLift 的**墨色角向渐变**
    //      （线宽 10、圆头、从 -90° 即 12 点起画）；环心 22pt 剩余百分比 + 10.5pt「剩余」；
    //      环右三行：已用 N% ／ 本周额度（复用 `remainingMessagesLine`）／ 重置时间（可能没有）
    //   ③ 底部 4pt 细条：同一组墨色的线性渐变，**不挂任何徽章**
    //   ④ Divider(0.35) + 墨点行（`balanceRow`，独立单位，不参与本周额度）
    // 折叠态只留 ① + ③（一条 4pt 细条），比展开态矮一截。
    // 材质一律走 `usageCardGlass()`，别在这里手写。

    /// 参考图主文字色（近黑，不用纯黑）
    private var usageInk: Color {
        Color.adaptive(dark: AE.textPrimary, light: Color.hex(0x1A1A1C))
    }

    /// 参考图次要文字色 #8A8A8E（深色模式提亮，保持同层级对比）
    private var usageGray: Color {
        Color.adaptive(dark: Color.hex(0xB4B4B9), light: Color.hex(0x8A8A8E))
    }

    /// 进度条轨道 #E6E6E8
    private var usageTrack: Color {
        Color.adaptive(dark: Color.hex(0x3A3A3E), light: Color.hex(0xE6E6E8))
    }

    /// 环 / 细条用同一组墨色（2026-12-14 取代旧的浅蓝 #BFD9F5→#7EA8DC）：
    /// 浅色走品牌 token `accentDeep #2F3A56 → accentLift #4A5676`（深墨 → 中墨）；
    /// 深色整体提亮（#5E6C88 → #93A1BF）—— 深墨在深卡上会直接沉进背景看不见，
    /// 但又不能再回到「发光荧光条」，所以暗端压得比旧蓝更暗一档。
    private var usageSweep: [Color] {
        [Color.adaptive(dark: Color.hex(0x5E6C88), light: AE.accentDeep),
         Color.adaptive(dark: Color.hex(0x93A1BF), light: AE.accentLift)]
    }

    /// 圆环进度弧：角向渐变（配合 `.rotationEffect(-90°)` 让 0 点在 12 点）。
    private var usageRingFill: AngularGradient {
        AngularGradient(gradient: Gradient(colors: usageSweep),
                        center: .center,
                        startAngle: .degrees(0),
                        endAngle: .degrees(360))
    }

    /// 底部 4pt 细条：同一组墨色的线性版本（左深右亮）。
    private var usageBarFill: LinearGradient {
        LinearGradient(gradient: Gradient(colors: usageSweep),
                       startPoint: .leading, endPoint: .trailing)
    }

    /// 用量卡：只用服务端 quota 的真实值（剩余百分比 / 已用百分比 / token 当量 / 重置时间），
    /// 拿不到就显示「—」，不写死任何数字。
    private var usageCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            usageCardHeader

            if usageExpanded {
                HStack(alignment: .center, spacing: 18) {
                    usageRing
                    usageFacts
                    Spacer(minLength: 0)
                }
                usageThinBar
                Divider().opacity(0.35)
                // 墨点是独立单位，单独一行，不参与本周额度计算
                balanceRow
            } else {
                // 折叠态：只有标题行 + 一条 4pt 细条，不显示圆环
                usageThinBar
            }
        }
        .padding(16)
        // 「有点透但不是特别透」：ultraThinMaterial + 白 0.62（暗色 黑 0.34），无描边 + 极淡阴影。
        // 见 `GlassComponents.UsageCardGlass`，别在这里手写材质。
        .usageCardGlass()
    }

    /// ① 头部一行：「本周用量」（13pt、+0.5 字距、usageGray）+ 折叠箭头 ｜ 右侧「详情 ›」。
    /// 「详情」只在会员开关打开时出现 —— 关掉时这一侧留空，不留死按钮。
    private var usageCardHeader: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { usageExpanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Text("本周用量")
                        .font(.ae(size: 13, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(usageGray)
                    AEIcon(name: .chevronDown, size: 11, lineWidth: 2.2)
                        .rotationEffect(.degrees(usageExpanded ? 180 : 0))
                        .foregroundStyle(usageGray)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(usageExpanded ? "收起用量额度" : "展开用量额度")

            Spacer(minLength: 4)

            // 只在「会员开关开 + 真有回调」时出现：MainTabView 注入的 `onBuyQuota` 受 shop 开关控制，
            // 两个开关不同步时不要留一个点了没反应的胶囊。
            if AevisHosts.featureEnabled("member"), onBuyQuota != nil {
                Button { onBuyQuota?() } label: { usageDetailChip }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看用量套餐")
            }        }
    }

    /// 「详情 ›」小胶囊：品牌墨色薄染的玻璃（**不是**原来那块黄底），高 26。
    /// 箭头复用自绘 `AEIcon.chevronLeft` 转 180° —— 图标库只有左/下两个 chevron，
    /// 为一个箭头去加图形不值得，也不混 SF Symbol 破坏笔画统一。
    private var usageDetailChip: some View {
        HStack(spacing: 3) {
            Text("详情")
                .font(.ae(size: 11.5, weight: .medium))
                .tracking(0.3)
            AEIcon(name: .chevronLeft, size: 9, lineWidth: 2.2)
                .rotationEffect(.degrees(180))
        }
        .foregroundStyle(AE.accent)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .glassSurface(in: Capsule(),
                      tint: AE.accent,
                      fillOpacity: 0.10,
                      darkFillOpacity: 0.16,
                      glassTint: AE.accent,
                      interactive: true)
        .contentShape(Capsule())
    }

    /// ② 96pt 圆环：轨道 + 墨色进度弧，环心是「剩余百分比」。
    private var usageRing: some View {
        let pct = CGFloat(min(max(quota?.leftPct ?? 0, 0), 100))
        return ZStack {
            Circle()
                .stroke(usageTrack, style: StrokeStyle(lineWidth: 10, lineCap: .round))
            if pct > 0 {
                Circle()
                    .trim(from: 0, to: pct / 100)
                    .stroke(usageRingFill, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    // trim 默认从 3 点起画，转 -90° 让它从 12 点（顶部）顺时针走
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 1) {
                if let q = quota {
                    AnimatedNumber(
                        value: q.leftPct,
                        font: .system(size: 22, weight: .semibold, design: .rounded),
                        color: usageInk
                    )
                } else {
                    Text("—")
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .foregroundStyle(usageInk)
                }
                Text("剩余")
                    .font(.ae(size: 10.5))
                    .foregroundStyle(usageGray)
            }
        }
        // 圆环外径 96pt：线宽 10 是**以路径为中线**画的，两侧各溢出 5pt，
        // 所以路径直径取 86 再补 5pt 内边距 —— 否则它会顶进右边那 18pt 的间距里。
        .frame(width: 86, height: 86)
        .padding(5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(quota.map { "本周额度剩余 \($0.leftPct)%" } ?? "本周额度暂时取不到")
    }

    /// 环右侧三行：已用百分比 / 本周额度（token 当量整句，直接用 `remainingMessagesLine`）/
    /// 重置时间（`resetTimeLine` 为 nil 时整行不出现）。
    private var usageFacts: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(quota.map { "已用 \($0.percent)%" } ?? "已用 —")
                .font(.ae(size: 13))
                .foregroundStyle(usageGray)
                .monospacedDigit()
            Text(remainingMessagesLine)
                .font(.ae(size: 13))
                .foregroundStyle(usageInk)
                .fixedSize(horizontal: false, vertical: true)
            if let reset = resetTimeLine {
                Text(reset)
                    .font(.ae(size: 12))
                    .foregroundStyle(usageGray)
                    .lineLimit(1)
            }
        }
    }

    /// ③ 底部 4pt 细条：轨道 + 墨色线性渐变填充，宽度按剩余百分比；不挂任何徽章。
    private var usageThinBar: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let pct = CGFloat(min(max(quota?.leftPct ?? 0, 0), 100))
            ZStack(alignment: .leading) {
                Capsule().fill(usageTrack)
                if quota != nil && pct > 0 {
                    Capsule()
                        .fill(usageBarFill)
                        .frame(width: max(width * pct / 100, 4))
                }
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }

    // 2026-12-14 删掉的三个函数（换成上面「自己的」设计后没人用了，不留死代码）：
    //   `mascotBadge(hasQuota:)` —— 挂在进度条头的 26pt 白底猫脸徽章（竞品特征）
    //   `slideMascot(to:)`       —— 徽章从左滑到当前用量的弹簧动效
    //   `quotaCapsule(_:symbol:showNew:)` —— 「用量提升」/「按次计费」两枚黄胶囊（含 NEW 红标）

    /// 剩余额度文案（2026-11-27 用户：「额度是百分比，按 token 来，和模型」）。
    ///
    /// 主口径换成「剩百分之几 + 约多少万 token」：
    /// - 百分比是唯一的进度真源（服务端 `left_pct`，用完为止，不随模型变）；
    /// - token 是当量参考（服务端按实际均价折算好，端上不自己除），
    ///   同一个百分比在不同模型下对应的条数差很多，讲 token 才不会误导。
    /// 老服务端没有 `tokens_left` 时只显示百分比，绝不瞎编数字。
    private var remainingMessagesLine: String {
        guard let q = quota else { return "本周额度 —" }
        let pct = max(0, min(100, q.leftPct))
        if q.tokensLeft > 0 {
            let wan = Double(q.tokensLeft) / 10000.0
            return String(format: "本周额度剩 %d%% · 约 %.0f 万 token", pct, wan)
        }
        return "本周额度剩 \(pct)%"
    }

    /// 重置时间只认服务端下发字段；没有就不显示这一行，绝不写死日期。
    private var resetTimeLine: String? {
        guard let raw = quota?.resetAt, !raw.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M'月'd'日' HH:mm"
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = iso.date(from: raw)
            ?? ISO8601DateFormatter().date(from: raw)
            ?? Self.plainDateFormatter.date(from: raw)
        guard let d = date else { return nil }
        return f.string(from: d) + " 重置"
    }

    private static let plainDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    /// 墨点余额：独立单位，只讲墨点，不再和本周额度混在一行。
    /// 拿不到就「—」，不显示 0、不用 /35 估算。
    ///
    /// 2026-11-25：余额为 0 时不再显示「约还能聊 0 条」—— 免费用户本来就是 0，
    /// 紧贴着上一行「您大约还有 15 条消息额度」写「约还能聊 0 条」，读起来自相矛盾。
    private var balanceLine: String {
        // 货币名跟云端 `hotcfg.texts.pointsName`（默认「墨点」）
        let unit = HotConfig.pointsName()
        guard let points else { return "\(unit)余额 —（独立单位，不计入本周额度）" }
        guard points.points > 0 else { return "\(unit)余额 0（独立单位，不计入本周额度）" }
        return "\(unit)余额 \(points.points.formatted()) · 约还能聊 \(points.estMessages.formatted()) 条（独立单位）"
    }

    /// 余额行：数值走 `AnimatedNumber`，刷新时逐帧滚动；拿不到 / 为 0 时保留原文案。
    @ViewBuilder
    private var balanceRow: some View {
        if let points, points.points > 0 {
            HStack(spacing: 4) {
                InkIcon(size: 11)
                Text("\(HotConfig.pointsName())余额")
                AnimatedNumber(
                    value: points.points,
                    font: .system(size: 11.5, weight: .semibold, design: .rounded),
                    color: usageGray
                )
                Text("· 约还能聊 \(points.estMessages) 条（独立单位）")
            }
            .font(.ae(size: 11.5))
            .foregroundStyle(usageGray)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        } else {
            Text(balanceLine)
                .font(.ae(size: 11.5))
                .foregroundStyle(usageGray)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    /// 本周额度百分比口径（与墨点彻底分开）
    private var quotaPercentLine: String {
        if let quota {
            return "本周已用 \(quota.percent)% · 剩余 \(quota.leftPct)%"
        }
        if session.token == nil { return "登录后可查看本周额度百分比" }
        return "额度百分比暂时取不到，下拉可重试"
    }

    // MARK: - 真实用量数据

    /// 拉本周额度（只给百分比）+ 墨点余额 / 可聊条数。
    /// 未登录或任一请求失败 → 对应项置 nil，卡片显示「—」；绝不回落到写死的数字。
    private func loadUsage() async {
        guard let token = session.token, !token.isEmpty else {
            await MainActor.run {
                quota = nil
                points = nil
            }
            return
        }
        // 两个接口并发：原来串行时 points 一慢就把 quota 一起拖住。
        async let q: APIClient.QuotaState? = try? APIClient.quotaState(token: token)
        async let p: APIClient.PointsHome? = try? APIClient.pointsHome(token: token)
        let quotaValue = await q
        let pointsValue = await p
        await MainActor.run {
            withAnimation(.easeOut(duration: 0.25)) {
                quota = quotaValue
                points = pointsValue
            }
        }
    }

    // MARK: - QQ 群（一条邀请链接，不做群管理）

    /// 进群：后台配的是 http 链接就直接开；是纯群号就拼 mqqapi 深链。
    /// 没装 QQ / 深链被拦 → 退回浏览器打开群管理页，不弹「即将上线」。
    private func openQQGroup() {
        let s = qqGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else {
            showTip("群里还没配链接")
            return
        }
        let isWeb = s.lowercased().hasPrefix("http")
        let deep = isWeb ? s
            : "mqqapi://card/show_pslcard?src_type=internal&version=1&uin=\(s)&card_type=group&source=qrcode"
        guard let u = URL(string: deep) else {
            showTip("群链接无效")
            return
        }
        UIApplication.shared.open(u, options: [:]) { ok in
            guard !ok else { return }
            let web = isWeb ? s : "https://qun.qq.com/m/qun/qunmanage/index.html?gc=\(s)"
            if let w = URL(string: web) { UIApplication.shared.open(w) }
        }
    }

    /// 群入口来自 `/v1/qqbot/status`：后台「QQ 接入 → 群链接」那一条，
    /// 没单独配时服务端会回退到「增长 → 群邀请链接」，所以通常都有值。
    private func loadQQGroup() async {
        guard let token = session.token, !token.isEmpty else { return }
        guard let j = try? await APIClient.request("/v1/qqbot/status", token: token),
              let d = j["data"] as? [String: Any] else { return }
        var g = (d["qq_group"] as? String) ?? ""
        if g.isEmpty { g = (d["join_url"] as? String) ?? "" }
        await MainActor.run { qqGroup = g }
    }

    // MARK: - 问候区数据
    /// 昵称 / 头像（`/v1/me`）+ 天气（定位坐标查 wttr.in，失败回落南昌）。
    /// 顺序刻意安排成「先人后天气」：昵称/头像先渲染，天气延后 1.5 秒再去定位，
    /// 避免用户一进主页就被权限弹窗吓到；下拉刷新不再延迟。
    private func loadGreeting(refreshWeather: Bool = false) async {
        if let token = session.token, !token.isEmpty,
           let json = try? await APIClient.me(token: token) {
            let d = (json["data"] as? [String: Any]) ?? json
            let nick = (d["nickname"] as? String) ?? (json["nickname"] as? String) ?? ""
            let av = (d["avatar"] as? String) ?? (json["avatar"] as? String) ?? ""
            await MainActor.run {
                nickname = nick
                avatarPath = av
            }
        }

        // 首屏延迟 1.5 秒再请求定位（权限框不要在冷启动瞬间弹）
        if !refreshWeather {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }

        // 2.70：定位 + 天气统一走 EnvContext（全 App 唯一一份 CLLocationManager），
        // 失败回落南昌。主页是用户主动进来的，允许弹定位权限；最多等 8 秒。
        if let snap = await EnvContext.shared.snapshot(
            maxWait: 8, force: refreshWeather, allowPrompt: true),
           !snap.desc.isEmpty {
            let w = APIClient.WeatherNow(
                tempC: snap.tempC,
                descCN: snap.desc,
                place: snap.city.isEmpty ? "南昌" : snap.city)
            await MainActor.run { rememberWeather(w, at: snap.at) }
        }
    }

    // MARK: - 天气持久化（冷启动先显示上次的）

    private static let lastWeatherKey = "aevis.weather.last.v1"

    /// 冷启动/切回主页时先把上次的天气摆上去（含时间戳 → 显示「更新于 X 分钟前」）。
    /// 已经有本次会话拿到的天气就不覆盖（切 tab 回来时内存里那份更新）。
    private func restoreLastWeather() {
        guard weather == nil else { return }
        guard let d = UserDefaults.standard.dictionary(forKey: Self.lastWeatherKey),
              let t = d["temp"] as? Int,
              let desc = d["desc"] as? String, !desc.isEmpty else { return }
        let at = Date(timeIntervalSince1970: (d["at"] as? Double) ?? 0)
        weather = APIClient.WeatherNow(tempC: t, descCN: desc, place: (d["place"] as? String) ?? "")
        // 时间戳坏了就不显示「更新于」，但天气本身仍然摆出来
        weatherAt = at.timeIntervalSince1970 > 0 ? at : nil
    }

    /// 每次成功拿到天气都写盘：`{temp, desc, place, at}`。断网时下次启动仍能显示。
    private func rememberWeather(_ w: APIClient.WeatherNow, at when: Date = Date()) {
        weather = w
        weatherAt = when
        UserDefaults.standard.set(
            ["temp": w.tempC, "desc": w.descCN, "place": w.place, "at": when.timeIntervalSince1970],
            forKey: Self.lastWeatherKey
        )
    }

    private func capsule(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 11, weight: .medium))
            .foregroundStyle(AE.accent)
            .padding(.horizontal, 10).padding(.vertical, 5)
            // 2026-12-13（液态玻璃补全）：同 `quotaCapsule` —— 实色 `AE.accentSoft` 胶囊 → 玻璃胶囊。
            // （本函数目前没有调用点，一起改是为了避免将来用起来又是一块纯色。）
            .glassSurface(in: Capsule(), tint: AE.accent, fillOpacity: 0.16,
                          darkFillOpacity: 0.22, glassTint: AE.accent)
    }

    // MARK: - 分区标题（可折叠）

    private func sectionHeader(_ title: String, expanded: Binding<Bool>) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { expanded.wrappedValue.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.ae(size: 15, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Image(systemName: expanded.wrappedValue ? "chevron.up" : "chevron.down")
                    .font(.ae(size: 11, weight: .semibold))
                    .foregroundStyle(AE.textSecondary)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 九宫格

    private struct HomeEntry: Identifiable {
        /// 业务路由键（`shop`/`member`/...）。**点击分派只认它**，不认 label ——
        /// 后台把「商城」改成「商店」之后跳转不能因此失效。
        let key: String
        /// 显示名（可被 `hotcfg.homeUi.services[].label` 覆盖）
        let label: String
        let color: Color
        /// 用 key 当稳定 id：`serviceItems` 是计算属性，用 UUID 会让每次重绘都重建格子。
        var id: String { key }

        /// 宫格图标：**自绘狗头矢量**（`Views/DogIcons.swift`），每个 key 一个不同变体。
        ///
        /// 2026-12-13 用户原话：「我们主页画的那些都没了」—— 上一轮为了「可区分」把宫格换成了
        /// SF Symbol，狗头只剩在 symbol 缺失时兜底，结果手绘图标全从主页消失。这一轮改回来：
        ///   shop → .shop（购物袋比脸大）      member → .member（皇冠加高）
        ///   plaza → .plaza（两个狗头并排）    qq → .qq（气泡）
        ///   tools → .tools（齿轮）            emojiPack → .emoji（吐舌 + 大星）
        ///   invite → .invite（信封在前）      promo → .promo（礼物盒）
        ///   activity → .promo（礼物盒 / 星星，与 promo 同一类）
        ///   deepseekImport → .importDeepSeek（大下箭头）  music → .music（耳机横跨头顶）
        /// 云端下发的未知 key 走 `DogIcon.variant(forKey:)`：关键词优先，再按 key 的稳定哈希取，
        /// 同一个 key 每次都是同一个图标（不同 key 大概率不同）。
        var dog: DogIcon { DogIcon.variant(forKey: key) }
    }

    /// 服务入口的**固定次序**（2026-12 用户点名）：
    /// 商城 → 人设广场 → 表情包 → 导入 DeepSeek → 音乐（工具）→ 活动页。
    ///
    /// 这一段是「顺序」的唯一真源：
    /// - `defaultServiceItems` 按它 append；
    /// - `serviceItems` 合并云端 `hotcfg.homeUi.services` 之后再按它**重排一次** ——
    ///   后台排序（`sort` 字段）只能决定「名单外的入口」的先后，前六项的次序始终按用户要的来，
    ///   否则后台一改排序，主页又回到「商城跑最后」。
    private static let canonicalServiceOrder: [String] = [
        "shop",          // 商城
        "plaza",         // 人设广场
        "emojiPack",     // 表情包
        "deepseekImport",// 导入 DeepSeek
        "music",         // 音乐（工具）
        "activity",      // 活动页
        "plugins"        // 插件专区
    ]

    /// 次序权重：名单内按位置，名单外一律排在后面（保持它们彼此的相对顺序）。
    private static func canonicalRank(_ key: String) -> Int {
        canonicalServiceOrder.firstIndex(of: key) ?? canonicalServiceOrder.count
    }

    /// 按固定次序稳定重排（同权重的保持传入顺序 —— `sorted` 本身不保证稳定，这里显式带下标）。
    private static func orderedByCanonical(_ items: [HomeEntry]) -> [HomeEntry] {
        items.enumerated()
            .sorted { a, b in
                let ra = canonicalRank(a.element.key), rb = canonicalRank(b.element.key)
                return ra == rb ? a.offset < b.offset : ra < rb
            }
            .map { $0.element }
    }

    /// 只放真正能跳的入口，且逐项受服务端开关约束。
    /// 商城 → shop / 会员 → member / 广场 → plaza|stickers。
    /// 「群聊」看后台有没有配链接、「工具」是全局开关页（服务端没有对应开关，固定显示）。
    /// 默认全关（服务端不下命令），此时服务宫格只剩「工具」—— 这是预期行为。
    private var defaultServiceItems: [HomeEntry] {
        var items: [HomeEntry] = []
        if AevisHosts.featureEnabled("shop") {
            items.append(HomeEntry(key: "shop", label: "商城", color: Color.hex(0xE8913F)))
        }
        if AevisHosts.featureEnabled("member") {
            items.append(HomeEntry(key: "member", label: "会员", color: Color.hex(0xE5484D)))
        }
        // 广场（2026-12-11）：人设广场 + 表情包合并成一个入口，进去顶部胶囊切 tab。
        // 两个开关只要开一个，入口就出现；两个都关才收起来。
        if AevisHosts.featureEnabled("plaza") || AevisHosts.featureEnabled("stickers") {
            // 2026-12：显示名从「广场」改成「人设广场」（用户给的新次序里就叫这个）。
            items.append(HomeEntry(key: "plaza", label: "人设广场", color: Color.hex(0x6C7BC4)))
        }
        // 表情包（独立页）：**紧跟人设广场**（用户次序：商城 → 人设广场 → 表情包 …）。
        if AevisHosts.featureEnabled("stickers") {
            items.append(HomeEntry(key: "emojiPack", label: "表情包", color: Color.hex(0xE8913F)))
        }
        // 导入 DeepSeek：老服务端的开关是 `chat`（导入本质是聊天记录搬家）。
        if AevisHosts.featureEnabled("chat") {
            items.append(HomeEntry(key: "deepseekImport", label: "导入 DeepSeek", color: Color.hex(0x6C7BC4)))
        }
        // 音乐（2026-12-12 用户要求）：网易云模块，客户端直连 music.163.com。
        // **固定显示，不吃 `featureEnabled("music")`** —— 服务端 `features` 里目前没有 music 这个键，
        // 一旦按开关判断，后台下发的 flags 里查不到就等于 false，入口会直接消失（「和工具一样」的处理）。
        // 想隐藏的话，后台在 `hotcfg.homeUi.services` 里不下发 music 这个 key 即可
        // （云端下发列表时是白名单语义，没列的就不显示）。
        // 2026-12-18：音乐也受功能开关控制（审核期要关掉）
        if AevisHosts.featureEnabled("music") {
            items.append(HomeEntry(key: "music", label: "音乐", color: Color.hex(0xE15C6B)))
        }
        // 红果短剧（2026-12-29）：默认显示；云端 homeUi.services 下发 `hongguo` 项也可（后台可改名/关闭），
        // 受 `featureEnabledOrTrue("hongguo")` 门禁（后台没这个开关时默认开；要下架可下发 hongguo=false）。
        if AevisHosts.featureEnabledOrTrue("hongguo") {
            items.append(HomeEntry(key: "hongguo", label: "红果短剧", color: Color.hex(0xE5484D)))
        }
        // 2026-12-13 用户：「专门做了一个东西叫活动」—— 邀请好友收进活动页做子页，
        // 主页只留一个「活动」入口，避免宫格里出现两个意思相近的格子。
        if AevisHosts.featureEnabledOrTrue("activity") {
            items.append(HomeEntry(key: "activity", label: "活动", color: Color.hex(0xE5803F)))
        }
        // 插件专区：服务端 `features.plugins` 关掉时自动收起（新功能默认按 featureEnabled 门禁）。
        if AevisHosts.featureEnabled("plugins") {
            items.append(HomeEntry(key: "plugins", label: "插件", color: Color.hex(0x5B7BC4)))
        }
        // ——— 以下不在用户点名的六项里，按原样排在它们后面 ———
        // 群聊：后台配了邀请链接/群号才出现，点一下直接跳 QQ 进群（不做群管理）
        if !qqGroup.isEmpty {
            items.append(HomeEntry(key: "qq", label: "群聊", color: Color.hex(0x2C9FD8)))
        }
        // 工具（2026-12-11 用户要求）：**全局**开关（对所有角色 + QQ 回复统一生效），
        // 所以单独一个主页入口、push 进二级页。服务端没有对应功能开关，就固定显示。
        items.append(HomeEntry(key: "tools", label: "工具", color: Color.hex(0x8C7BC4)))
        if AevisHosts.featureEnabled("growth") {
            items.append(HomeEntry(key: "promo", label: "宣传活动", color: Color.hex(0xE5484D)))
        }
        return Self.orderedByCanonical(items)
    }

    /// 服务宫格最终列表（2026-12-12：跟随云端 `hotcfg.homeUi.services`）。
    ///
    /// 规则：
    /// - `homeUi` 没下发 / `services` 为空 → **完全**用本地默认列表（不出现空宫格）；
    /// - 下发了 → 按 `sort` 升序排列、`enabled == false` 直接隐藏、`label` 覆盖默认文案；
    /// - 云端给了本地没有的 key → 用中性图标补一项（点进去提示「即将上线」，不白屏）；
    /// - 全都关掉（过滤后 0 项）→ 回落默认列表，避免主页出现一块空卡片。
    private var serviceItems: [HomeEntry] {
        let defaults = defaultServiceItems
        guard let hot = HotConfig.homeUi(), !hot.services.isEmpty else { return defaults }

        // sort 升序；同 sort 保持后台给的顺序（先按原下标排一次，`sorted` 才是稳定的）。
        let ordered = hot.services.enumerated()
            .sorted { a, b in
                if a.element.sort != b.element.sort { return a.element.sort < b.element.sort }
                return a.offset < b.offset
            }
            .map { $0.element }

        var items: [HomeEntry] = []
        var usedKeys = Set<String>()
        for svc in ordered {
            guard svc.enabled else { continue }
            // key 是主口径；后台只写了 label 时按 label 反查本地默认项，别把整项丢掉。
            let base = defaults.first(where: { $0.key == Self.normalizedServiceKey(svc.key) })
                ?? defaults.first(where: { !svc.label.isEmpty && $0.label == svc.label })
            let key = base?.key ?? Self.normalizedServiceKey(svc.key)
            // 2026-12-18：后台 homeUi 白名单里配着也要看功能开关 —— 开关关了入口就藏（审核期间关商城/会员）。
            if !Self.serviceFeatureAllowed(key) { continue }
            // 底栏已有的功能（聊天 / 设置 / 我的…）不进服务宫格：
            // 本地没有这一项、它又是 tab key，就是后台配多了，直接丢掉，不补占位格。
            if base == nil, Self.tabOnlyKeys.contains(key) { continue }
            guard !key.isEmpty, !usedKeys.contains(key) else { continue }
            usedKeys.insert(key)
            guard let styled = base ?? Self.fallbackEntry(for: key) else { continue }
            let label = svc.label.isEmpty ? styled.label : svc.label
            items.append(HomeEntry(key: key, label: label, color: styled.color))
        }
        // 云端排序只对「名单外」的入口有意义：前六项（商城/人设广场/表情包/导入 DeepSeek/
        // 音乐/活动）一律按用户点名的固定次序排，否则后台一改 sort，主页就又乱了。
        return items.isEmpty ? defaults : Self.orderedByCanonical(items)
    }

    /// 后台 key → 客户端 key 的别名表。
    ///
    /// 后台「支付模板 / 首页宫格」里配的 key 是手写的，跟客户端历史 key 不一定一致。
    /// 不做别名就会掉进 `fallbackEntry`，点一下变成「即将上线」——
    /// 2026-12-12 用户就是被后台配的 `chat` / `emoji` / `importDs` 坑到，
    /// 原话：「什么叫聊天即将上线，我做什么聊天了」。
    private static let serviceKeyAliases: [String: String] = [
        "group": "qq",
        "qqgroup": "qq",
        "importds": "deepseekImport",
        "deepseek": "deepseekImport",
        "dsimport": "deepseekImport",
        "import": "deepseekImport",
        "emoji": "emojiPack",
        "emojipack": "emojiPack",
        "sticker": "emojiPack",
        "stickers": "emojiPack",
        "mall": "shop",
        "vip": "member",
        "tool": "tools",
        "growth": "promo",
        // 活动中心（2026-12-13）：后台 `homeUi.services` 白名单里如果还配着老的 `invite`，
        // 必须归到新的「活动」入口 —— 否则会掉进 `fallbackEntry` 变成「即将上线」。
        // （同一个坑 2026-12-12 踩过一次，见上面 chat / emoji / importDs 的注释。）
        "invite": "activity",
        "invitefriend": "activity",
        "activitycenter": "activity",
        // 音乐（2026-12-12）：后台可能配成这几种写法，统一归到 music
        "netease": "music",
        "cloudmusic": "music",
        "wangyiyun": "music",
        // 插件专区
        "plugin": "plugins",
        "plug": "plugins"
    ]

    /// 2026-12-18：服务宫格入口 → 功能开关（关掉后该入口不显示；未列出的 key 默认放行）。
    private static func serviceFeatureAllowed(_ key: String) -> Bool {
        switch key {
        case "shop": return AevisHosts.featureEnabled("shop")
        case "member": return AevisHosts.featureEnabled("member")
        case "plaza": return AevisHosts.featureEnabled("plaza") || AevisHosts.featureEnabled("stickers")
        case "emojiPack": return AevisHosts.featureEnabled("stickers")
        case "deepseekImport": return AevisHosts.featureEnabled("chat")
        case "plugins": return AevisHosts.featureEnabled("plugins")
        case "activity": return AevisHosts.featureEnabled("activity")
        case "promo": return AevisHosts.featureEnabled("growth")
        case "music": return AevisHosts.featureEnabled("music")
        case "hongguo": return AevisHosts.featureEnabledOrTrue("hongguo")
        default: return true
        }
    }

    /// 底栏 tab 专用的 key：这些功能已经在底部胶囊里，不该在「服务」宫格里再出现一遍。
    /// 后台模板下发了也直接跳过 —— 重复一格还点不动，只会让人以为功能丢了。
    private static let tabOnlyKeys: Set<String> = [
        "chat", "conv", "conversation", "session", "im", "message", "messages",
        "home", "index", "main", "settings", "setting", "me", "profile", "mine"
    ]

    /// 后台 key 归一：小写去空格，再走别名表；未收录的原样返回（按未知入口处理）。
    private static func normalizedServiceKey(_ raw: String) -> String {
        let k = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return serviceKeyAliases[k] ?? k
    }

    /// 云端新增、本地还没有的入口：点进去只提示「即将上线」（不写假数据），
    /// 图标/颜色按 key 稳定取一个 —— 同一个 key 每次都是同一格。
    ///
    /// 2026-12-12：原来**所有**未知 key 都发同一个 `square.grid.2x2.fill` + 同一个紫色 ——
    /// 后台一次配两三个新入口，宫格里就又是一排「长得一样的格子」。
    /// 2026-12-13：图标交回给 `DogIcon.variant(forKey:)`（关键词 → 稳定哈希），
    /// 这里只负责挑一个底板色。
    private static func fallbackEntry(for key: String) -> HomeEntry? {
        guard !key.isEmpty else { return nil }
        return HomeEntry(key: key, label: key, color: fallbackColor(for: key))
    }

    /// 未知入口的底板色：关键词优先，哈希兜底（只看 key，纯函数）。
    private static func fallbackColor(for key: String) -> Color {
        let k = key.lowercased()
        let keywords: [(String, UInt32)] = [
            ("voice",   0x2C9FD8),
            ("audio",   0x2C9FD8),
            ("music",   0xE15C6B),
            ("image",   0xE8913F),
            ("photo",   0xE8913F),
            ("wall",    0xE8913F),
            ("persona", 0x6C7BC4),
            ("role",    0x6C7BC4),
            ("chat",    0x2C9FD8),
            ("msg",     0x2C9FD8),
            ("pay",     0xE5484D),
            ("wallet",  0xE5484D),
            ("order",   0x8C7BC4),
            ("stat",    0x2C9FD8),
            ("data",    0x2C9FD8),
            ("task",    0x43A047),
            ("sign",    0x43A047),
            ("invite",  0x2C9FD8),
            ("game",    0xE15C6B),
            ("set",     0x8C7BC4)
        ]
        for (needle, hex) in keywords where k.contains(needle) {
            return Color.hex(hex)
        }
        // 关键词都不中：按 key 的稳定哈希取池子里的一个（不用 hashValue —— 它每次启动都变）
        let pool: [UInt32] = [0x8C7BC4, 0xE8913F, 0xE5484D, 0x43A047, 0x2C9FD8, 0xE15C6B]
        let seed = k.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Color.hex(pool[seed % pool.count])
    }

    /// 服务宫格上方的一行公告（`hotcfg.homeUi.notice`）。关掉后本次运行不再显示；
    /// 后台换了新公告（文字变了）会重新出现。
    private var serviceNotice: String? {
        guard let n = HotConfig.homeUi()?.notice, !n.isEmpty else { return nil }
        return n == dismissedNotice ? nil : n
    }

    /// 服务宫格上方的一行公告（云端 `homeUi.notice`）。右侧 × 关掉，本次运行不再出现。
    private func serviceNoticeBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "megaphone.fill")
                .font(.ae(size: 12, weight: .semibold))
                .foregroundStyle(AE.accent)
                .padding(.top, 1)
            Text(text)
                .font(.ae(size: 12))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { dismissedNotice = text }
            } label: {
                Image(systemName: "xmark")
                    .font(.ae(size: 10, weight: .semibold))
                    .foregroundStyle(AE.textSecondary)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭公告")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 2026-12-13（液态玻璃补全）：公告条原来是实色 `AE.accentSoft` 圆角块。
        // 换成玻璃（品牌色薄染 0.16），圆角 12 / 内外边距没动；右侧 × 仍是独立按钮。
        .glassSurface(cornerRadius: 12, tint: AE.accent, fillOpacity: 0.16,
                      darkFillOpacity: 0.22)
    }

    private var serviceGrid: some View {
        // 入口被功能开关关掉后可能只剩 1~3 项：列数跟着「可见项数」走，自动均分整行，
        // 不留固定 4 列右侧的半行空缺（用户明确要求「关掉后 UI 自动对接、别显得怪」）。
        // 下限 1 防止 serviceItems 为空时 Grid 没有列；上限 4 保留全开时的原始密度。
        // HomeEntry.id 是稳定 key，不做 UUID，避免列数变化时重建格子。
        let items = serviceItems
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 10),
            count: min(max(items.count, 1), 4)
        )
        return LazyVGrid(columns: columns, spacing: 12) {
            ForEach(items) { item in
                gridCell(item)
            }
        }
        .padding(12)
        // 服务宫格底卡：真磨砂玻璃（2026-12-12 原来 `.thin` + 0.16 看着像灰白板）。
        // 不透明白膜会把它压成实心块，照片在格子里要能透出来；点击热区/版式未动。
        .glassCard(cornerRadius: AE.cardRadius, tintOpacity: 0.12)
    }

    private func gridCell(_ item: HomeEntry) -> some View {
        Button {
            // 分派只认 key：后台改显示名（「商城」→「商店」）不影响跳转。
            switch item.key {
            case "shop":
                if let onShop { onShop() } else { showShop = true }
            case "member":
                if let onMember { onMember() } else { showMember = true }
            case "plaza":
                // 合并入口：默认人设；只有表情包功能开着时直接进表情包 tab。
                let start = AevisHosts.featureEnabled("plaza") ? 0 : 1
                plazaTab = start
                if let onPlaza { onPlaza(start) } else { showPlaza = true }
            case "qq":
                openQQGroup()
            case "tools":
                // 全局工具页：push 进二级页（不是弹窗），改完返回主页
                showTools = true
            case "emojiPack":
                showEmojiPack = true
            case "invite":
                showInvite = true
            case "activity":
                // 活动中心（2026-12-13）：独立页，邀请好友 / 我的邀请码 / 活动规则 / 更多活动 都在里面。
                showActivity = true
            case "promo":
                showPromotion = true
            case "deepseekImport":
                showImportDeepSeek = true
            case "music":
                // 音乐：push 进二级页（自己带 AppBackground，别指望根层背景透上来）
                showMusic = true
            case "hongguo":
                // 红果短剧（2026-12-29）：整屏短剧推荐页（数据来自红果短剧官网）
                showHongguo = true
            case "plugins":
                // 插件专区：push 进二级页，受 features.plugins 门禁（关掉时上面不会生成这一格）。
                showPlugins = true
            default:
                showTip("「\(item.label)」即将上线")
            }
        } label: {
            VStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(item.color.opacity(0.16))
                        .frame(width: 46, height: 46)
                    // 2026-12-13 用户：「我们主页画的那些都没了」。
                    // 上一轮因为「九个图案共用同一张狗脸、26pt 下看着一样」把这里换成了 SF Symbol，
                    // 手绘狗头就从主页消失了。这一轮的正确解法不是换图标库，而是**把变体做出轮廓差异**
                    // （见 `DogIcons.swift` 每个 case 的注释：耳机横跨头顶 / 双狗头 / 购物袋放大 /
                    // 皇冠加高 / 齿轮 / 气泡 / 大箭头 / 信封在前 / 礼物盒）。
                    // 底板 46pt、图标 28pt（仍是同一套描边 + 线宽 + 品牌色），宫格里一眼可分。
                    // 分派和配色仍走 `item.key` / `item.color`，这里只画图。
                    DogIconView(icon: item.dog, size: 28)
                }
                Text(item.label)
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(AevisPressStyle(scale: 0.94))
        .accessibilityLabel(item.label)
    }

    // MARK: - 福利（2026-12）

    /// 主页的两张**福利卡**（用户：「首页要放两个福利入口」，做成卡片、圆角与动效跟其它入口统一）。
    ///
    /// 这两项都是从工程里**已有的**福利 / 活动 / 邀请逻辑里挑的真实入口，不是新造功能：
    /// - **邀请好友** → `InviteView`（`/v1/growth/promo` 推广码；主页宫格原本就有这条 push 路由）
    /// - **每日福利** → `CheckInView`（每日签到领墨点、会员双倍；以前只能点顶栏那颗日历小按钮）
    ///
    /// TODO(确认)：后台若还有别的「福利」入口（例如限时礼包），把第二张卡换掉即可 ——
    /// 排版是 2 列等宽，加第三张要改成 3 列或横滑，别硬塞。
    private var benefitCards: some View {
        HStack(spacing: 10) {
            benefitCard(title: "邀请好友",
                        note: "你得墨点，TA 也有见面礼",
                        icon: .invite,
                        tint: Color.hex(0x2C9FD8)) { showInvite = true }

            benefitCard(title: "每日福利",
                        note: "签到领墨点，会员双倍",
                        icon: .promo,
                        tint: Color.hex(0xE5803F)) { showCheckIn = true }
        }
    }

    /// 单张福利卡：圆角 16 磨砂底（与设置页行卡同口径），按下缩到 0.96 ——
    /// 和服务宫格 `gridCell` 的 `AevisPressStyle(scale: 0.94)` 是同一套手感。
    private func benefitCard(title: String,
                             note: String,
                             icon: DogIcon,
                             tint: Color,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(tint.opacity(0.16))
                        .frame(width: 38, height: 38)
                    DogIconView(icon: icon, size: 24)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.ae(size: 13, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                        .lineLimit(1)
                    Text(note)
                        .font(.ae(size: 10.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 16, tintOpacity: 0.12)
            .shadow(color: AE.shadowColor, radius: 8, y: 3)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(AevisPressStyle(scale: 0.96))
        .accessibilityLabel(title)
    }

    private var tipBanner: some View {
        Text(tip)
            .font(.ae(size: 12))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 6)
            .transition(.opacity)
    }

    private func showTip(_ text: String) {
        withAnimation { tip = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run { withAnimation { tip = "" } }
        }
    }
}
