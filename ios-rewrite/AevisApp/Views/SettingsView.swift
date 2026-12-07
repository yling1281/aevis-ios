import SwiftUI
import UniformTypeIdentifiers

/// 设置 /「我的」（2026-11-29 按安卓对齐：账号 / 功能 / 聊天记录 / 其他 四组卡片）。
///
/// 只放**真实生效**的功能（用户要求：没实现的先不要放按钮）：
/// - 顶部用户卡片（头像 + 昵称 + 账号/会员状态，点击进账号中心）
/// - 外观：跟随系统 / 浅色 / 深色 —— 写 `themeMode`，由 `AevisApp` 根视图统一读取生效
/// - 配置：服务器状态（真实探测四条线路 + `/v1/models/status`）、主题配置（背景图/位置/模糊）
/// - 消息大小：小 / 标准 / 大（`msgSize`，ChatView 里 `AE.chatFont(msgSize)` 在用）
/// - 聊天记录：云端同步 + 从云端恢复 + 导出 / 导入 JSON 备份（`LocalStore`）
/// - 其他：退出登录 + 常驻版本号
///
/// 存储键保持不变：themeMode / msgSize / aevisBgStyle / aevisBgBlur / aevisBgImagePath。
/// 页面铺 `AppBackground()`，卡片统一磨砂玻璃 + 18 圆角，组标题在卡外，层次靠材质和留白。
struct SettingsView: View {
    @EnvironmentObject private var session: Session

    /// 云端备份状态（`CloudBackup.shared` 的 lastSyncText / restoreNow 都是真实实现）
    @ObservedObject private var backup = CloudBackup.shared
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

    @AppStorage("themeMode") private var themeMode = 0   // 0 跟随系统 / 1 浅色 / 2 深色
    @AppStorage("msgSize") private var msgSize = 1
    // 2026-12-05: 输出风格由用户自己选（微信短句 / 括号叙事）
    @AppStorage("chatOutputStyle") private var outputStyle = "chat"

    /// 背景（第 3 轮）：预设索引与 AppBackground.Preset 的 rawValue 对齐。
    /// 详细调节都移到「主题配置」页，这里只读出来显示当前用的是哪套。
    @AppStorage("aevisBgStyle") private var bgStyle = 0
    @AppStorage("aevisBgImagePath") private var bgImagePath = ""

    /// 账号中心：点顶部用户卡片打开（sheet）。
    @State private var showAccount = false

    /// 手动云端恢复的进行中 / 结果提示。
    @State private var restoring = false
    @State private var restoreMessage = ""
    @State private var showRestoreAlert = false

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

    /// 4 个背景预设的名字（顺序 / rawValue 必须与 AppBackground.Preset 一致）。
    private let bgNames = ["奶油", "柔紫", "海盐", "深空"]

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: AE.groupGap) {
                    // MARK: 账号
                    groupTitle("账号")
                    userCard

                    // MARK: 设置（二级菜单，2026-12-07 用户要求收纳）
                    groupTitle("设置")
                    settingsNavList
                    // 「退出登录 / 版本号」已移进「关于」二级页，首页不再重复。
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                // 原生 TabView 已把底栏安全区让出来，这里只留一点呼吸感
                .padding(.bottom, 40)
            }
            // 铺 AppBackground：ScrollView 自身透明，卡片都是玻璃材质，背景能透上来
            .background(Color.clear)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: SettingsSection.self) { sec in
                sectionDetail(sec)
            }
            .task { await loadProfile() }
            .onAppear {
                // 不冷启动弹：只有第一次进设置页才请求通知权限。
                PushCenter.shared.requestAuthorizationIfNeeded()
                Task { await loadBark() }
            }
            .onChange(of: keepAlive) { on in
                // 关掉开关立刻停静音音频；下次进后台就不会再保活。
                if !on { BackgroundKeepAlive.shared.stop() }
            }
            .sheet(isPresented: $showAccount) {
                AccountCenterView()
                    .environmentObject(session)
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
            .alert("从云端恢复", isPresented: $showRestoreAlert) {
                Button("好", role: .cancel) { }
            } message: {
                Text(restoreMessage)
            }
            .alert("聊天记录", isPresented: $showImportAlert) {
                Button("好", role: .cancel) { }
            } message: {
                Text(importMessage)
            }
        }
    }

    // MARK: - 二级页（2026-12-07 收纳：主列表只留导航行）

    private enum SettingsSection: String, CaseIterable, Identifiable {
        case security, appearance, notify, chat, data, benefit, about
        var id: String { rawValue }
        var title: String {
            switch self {
            case .security:   return "账号与安全"
            case .appearance: return "外观与显示"
            case .notify:     return "通知与推送"
            case .chat:       return "聊天与服务器"
            case .data:       return "数据与备份"
            case .benefit:    return "福利与记录"
            case .about:      return "关于"
            }
        }
        var icon: String {
            switch self {
            case .security:   return "person.badge.key"
            case .appearance: return "paintbrush"
            case .notify:     return "bell"
            case .chat:       return "slider.horizontal.3"
            case .data:       return "icloud"
            case .benefit:    return "gift"
            case .about:      return "info.circle"
            }
        }
        var subtitle: String {
            switch self {
            case .security:   return "绑定、会员、账号"
            case .appearance: return "主题、字号、背景"
            case .notify:     return "系统通知、Bark、后台在线"
            case .chat:       return "线路、服务器状态、主题配置"
            case .data:       return "同步、导入导出"
            case .benefit:    return "QQ 接入、活动、日志"
            case .about:      return "版本、退出登录"
            }
        }
    }

    private var settingsNavList: some View {
        sectionCard(title: "设置", icon: "slider.horizontal.3") {
            ForEach(SettingsSection.allCases) { sec in
                NavigationLink(value: sec) {
                    HStack(spacing: 12) {
                        Image(systemName: sec.icon)
                            .font(.system(size: 16))
                            .foregroundStyle(AE.accent)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sec.title)
                                .font(.system(size: 15))
                                .foregroundStyle(AE.textPrimary)
                            Text(sec.subtitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(AE.textSecondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AE.textSecondary.opacity(0.55))
                    }
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if sec != SettingsSection.allCases.last { innerDivider }
            }
        }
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
                    sectionCard(title: "外观", icon: "paintbrush") {
                    SettingsSegment(items: ["跟随系统", "浅色", "深色"], index: $themeMode)
                    hint("跟随系统会适配设备的深浅模式。")
                    }

                    sectionCard(title: "消息大小", icon: "textformat.size") {
                    SettingsSegment(items: ["小", "标准", "大"], index: $msgSize)
                    }


                case .notify:
                    sectionCard(title: "通知", icon: "bell") {
                    HStack(spacing: 8) {
                    Image(systemName: push.authorized ? "checkmark.circle.fill" : "bell.slash")
                    .font(.system(size: 14))
                    .foregroundStyle(push.authorized ? LK.ok : AE.textSecondary)
                    Text(push.authorized ? "系统通知已开启" : "系统通知未开启（首次进入本页会请求权限）")
                    .font(.system(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                    }
                    innerDivider

                    HStack(spacing: 12) {
                    Image(systemName: "waveform")
                    .font(.system(size: 18))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                    Text("后台保持在线")
                    .font(.system(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                    Text("App 退到后台也能收到 TA 的消息。会略增耗电。")
                    .font(.system(size: 11.5))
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
                    .font(.system(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                    TextField("粘贴 Bark 地址（https://api.day.app/xxxx）或 key", text: $barkKey)
                    .font(.system(size: 14))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .frame(height: 42)
                    .background(AE.brandWell, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(LK.hairline, lineWidth: 1)
                    )
                    if !barkMasked.isEmpty {
                    Text("当前：\(barkMasked)（\(barkServer)）")
                    .font(.system(size: 11.5))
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
                    .font(.system(size: 13, weight: .semibold))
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
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AE.brandInk)
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(AE.brandCard,
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(LK.hairline, lineWidth: 1)
                    )
                    }
                    .buttonStyle(.plain)
                    .disabled(barkSaving || barkTesting)
                    }
                    if !barkTip.isEmpty {
                    Text(barkTip)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    }
                    hint("App 关闭时也能收到 TA 的消息。在 App Store 装 Bark，把推送地址或 key 粘到这里。账号级保存，所有角色共用。")
                    }
                    .padding(.vertical, 4)
                    .onChange(of: barkKey) { _ in barkTip = "" }
                    }


                case .chat:
                    sectionCard(title: "配置", icon: "slider.horizontal.3") {
                    // 线路状态基础展示：永远可见、不跳转。开关配错也不能把用户锁死。
                    lineStatusBaseRow
                    innerDivider
                    if AevisHosts.featureEnabled("serverStatus") {
                    navRow(icon: "server.rack", title: "服务器状态", value: currentLineText) {
                    ServerStatusView()
                    }
                    innerDivider
                    }
                    navRow(icon: "paintbrush", title: "主题配置", value: themeText) {
                    ThemeSettingsView()
                    }
                    hint("服务器状态会实测各条线路延迟，并展示 DeepSeek / 双子星 / Claude 的模型可用率；主题配置可换相册背景图、调位置和模糊。")
                    }


                case .data:
                    sectionCard(title: "数据", icon: "icloud") {
                    HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(AE.accent)
                    Text(backup.lastSyncText.isEmpty ? "尚未同步" : backup.lastSyncText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(2)
                    Spacer(minLength: 0)
                    }
                    innerDivider
                    actionRow(icon: "square.and.arrow.up", title: "导出聊天记录") {
                    exportChats()
                    }
                    innerDivider
                    actionRow(icon: "square.and.arrow.down", title: "导入聊天记录") {
                    showImporter = true
                    }
                    hint("导出为 JSON 备份；导入只补本机缺少的会话，不覆盖现有记录。")
                    }


                case .benefit:
                    sectionCard(title: "福利与记录", icon: "gift") {
                    // 2026-11-28：QQ 接入（扫码 + 会话内发六位码确认绑定）
                    navRow(icon: "bubble.left.and.bubble.right", title: "QQ 接入", value: "") {
                    QQBindView()
                    }
                    innerDivider
                    // 2026-12-06：公众号绑定状态（发「支付」直接给订单二维码）
                    navRow(icon: "qrcode", title: "公众号绑定", value: "") {
                    MPBindView()
                    }
                    innerDivider
                    if AevisHosts.featureEnabled("growth") {
                    navRow(icon: "person.2", title: "创作者与活动", value: "") {
                    GrowthView()
                    }
                    innerDivider
                    }
                    navRow(icon: "doc.text.magnifyingglass", title: "对话日志", value: "") {
                    ChatLogsView()
                    }
                    innerDivider
                    // 2026-12-01：更新日志改成**接口驱动**（`/v1/app/changelog`），
                    // 服务端加一条就能看到，不用发版。
                    navRow(icon: "list.bullet.rectangle", title: "更新日志", value: "") {
                    ChangelogView()
                    }
                    hint("入口链接与数据来自服务端，接口未开放时显示「暂无数据」。")
                    }


                case .about:
                    groupTitle("版本")
                    sectionCard(title: "更新", icon: "arrow.down.circle") {
                        navRow(icon: "list.bullet.rectangle", title: "更新日志", value: "") {
                            ChangelogView()
                        }
                    }
                    groupTitle("其他")
                    logoutCard
                    versionFooter
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 40)
        }
        .background(Color.clear)
        .navigationTitle(sec.title)
        .navigationBarTitleDisplayMode(.inline)
        // 2026-12-07：进设置二级页要收起底部 Dock，不能让它浮在列表上
        .hidesCapsuleDock()
    }

    // MARK: - 顶部用户卡片（点击进账号中心）

    /// 用户卡片：头像 + 昵称 + 「账号 xxx」/ 会员徽章 + 「账号中心 ›」。
    /// 头像走 `Session.avatar`（登录/冷启动从 `/v1/me` 取），昵称与会员状态在本页拉一次 `/v1/me`。
    /// 底色用品牌主色系（accentDeep → accentLift），深浅模式都是深底白字，对比度稳定。
    private var userCard: some View {
        Button { showAccount = true } label: {
            HStack(spacing: 14) {
                userAvatar

                VStack(alignment: .leading, spacing: 6) {
                    Text(displayName)
                        .font(.system(size: 19, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)

                    HStack(spacing: 6) {
                        if profileLoaded {
                            memberBadge
                        }
                        Text(accountLine)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.white.opacity(0.72))
                            .lineLimit(1)
                            // 邮箱长了从中间截断，保留域名，别把 @ 后面切没
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    Text("账号中心")
                        .font(.system(size: 11.5, weight: .medium))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Color.white.opacity(0.62))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(userCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: AE.accentDeep.opacity(0.26), radius: 12, y: 6)
        }
        .buttonStyle(AevisPressStyle(scale: 0.985))
    }

    /// 卡片底色：品牌主色渐变 + 右上一点白色柔光（不靠边框分层）。
    /// ⚠️ 浅色模式下 `AE.accent` 与 `AE.accentDeep` 是同一个 #2F3A56，渐变会没有层次，
    /// 所以另一端固定用同色系的 `AE.accentLift`（#4A5676），深色模式也不会变成浅蓝底白字。
    private var userCardBackground: some View {
        ZStack {
            LinearGradient(
                colors: [AE.accentLift, AE.accentDeep],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            RadialGradient(
                gradient: Gradient(colors: [Color.white.opacity(0.12), Color.white.opacity(0)]),
                center: UnitPoint(x: 0.82, y: 0.12),
                startRadius: 0, endRadius: 190
            )
        }
    }

    /// 头像 56pt：硬缓存（磁盘 + 条件请求 304），AsyncImage 会每次重新下载且断网就没了。
    /// 空/失败回落「渐变圆底 + 昵称首字」（与 ChatView 同一套视觉）。
    private var userAvatar: some View {
        Group {
            if let url = myAvatarURL {
                CachedRemoteImage(url: url, scope: "user:\(session.email)") {
                    avatarPlaceholder
                }
            } else {
                avatarPlaceholder
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.white.opacity(0.55), lineWidth: 1.2))
        .shadow(color: Color.black.opacity(0.18), radius: 4, y: 2)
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
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(width: 56, height: 56)
    }

    /// 会员徽章：半透明白胶囊（深底白字，不用 accentSoft，避免深色模式下糊在卡里）。
    private var memberBadge: some View {
        Text(badgeText)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(Color.white.opacity(0.18), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.22), lineWidth: 0.6))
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

    /// 头像地址：`Session.avatar` 可能是相对路径，补成当前线路的绝对地址。
    private var myAvatarURL: URL? {
        let s = session.avatar.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("http") { return URL(string: s) }
        let joined = s.hasPrefix("/") ? APIClient.base + s : APIClient.base + "/" + s
        return URL(string: joined)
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

    // MARK: - 组件

    /// 组标题：卡片外的小字（与安卓 HubGroup 一致，11.5pt 次要色）。
    private func groupTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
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
                    .font(.system(size: 24, weight: .regular))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                Text(title)
                    .font(.system(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11.5, weight: .semibold))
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
            .font(.system(size: 11.5))
            .foregroundStyle(AE.textSecondary.opacity(0.7))
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 2)
    }

    private var versionText: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.19"
    }

    /// 导出：生成归档 JSON 并交给系统分享面板。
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
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(AE.accent)
                Text(title)
                    .font(.system(size: AE.sectionTitle, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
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
                    .font(.system(size: 24, weight: .regular))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                Text(title)
                    .font(.system(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Text(value)
                    .font(.system(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.45))
            }
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 当前生效线路（自动回落时显示自动选中的那条）。真实值取自 APIClient，不写死。
    private var currentLineText: String {
        APIClient.activeLine.name
    }

    /// 线路状态基础行：只读展示当前线路，不依赖任何功能开关。
    /// 「服务器状态」详情页可以随 flag 隐藏，但这一行始终在，避免开关配错把基础状态也藏掉。
    private var lineStatusBaseRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 24, weight: .regular))
                .foregroundStyle(AE.accent)
                .frame(width: 24, alignment: .center)
            Text("当前线路")
                .font(.system(size: 14.5))
                .foregroundStyle(AE.textPrimary)
            Spacer(minLength: 8)
            Text(currentLineText)
                .font(.system(size: 12.5))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
        }
        .frame(height: 48)
    }

    /// 当前背景：有自定义图显示「自定义」，否则显示预设名（详细调节在主题配置页）
    private var themeText: String {
        if !bgImagePath.isEmpty { return "自定义" }
        let idx = min(max(bgStyle, 0), bgNames.count - 1)
        return bgNames[idx]
    }

    /// 真实入口：从云端把已备份的聊天记录合并回本机（只补本地没有的）。
    /// 未登录（拿不到 token）时置灰禁用。
    private var restoreRow: some View {
        let available = !(session.token ?? "").isEmpty
        return Button {
            restoreFromCloud()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 24, weight: .regular))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                Text(restoring ? "正在从云端恢复…" : "从云端恢复聊天记录")
                    .font(.system(size: 14.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 6)
                if restoring {
                    ProgressView().scaleEffect(0.7)
                }
            }
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!available || restoring)
        .opacity(available ? 1 : 0.4)
    }

    private func restoreFromCloud() {
        guard let token = session.token, !token.isEmpty, !restoring else { return }
        restoring = true
        Task {
            await CloudBackup.shared.restoreNow(token: token, email: session.email)
            await MainActor.run {
                restoring = false
                restoreMessage = backup.lastSyncText.isEmpty ? "已完成云端恢复。" : backup.lastSyncText
                showRestoreAlert = true
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var innerDivider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.14))
            .frame(height: 0.7)
    }

    private var logoutCard: some View {
        Button {
            session.signOut()
        } label: {
            Text("退出登录")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(AE.accent)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(AE.accentSoft)
                .clipShape(RoundedRectangle(cornerRadius: AE.buttonRadius, style: .continuous))
        }
        .buttonStyle(AevisPressStyle(scale: 0.97))
        .padding(14)
        .frame(maxWidth: .infinity)
        // 磨砂玻璃卡；内部「退出登录」按钮背景 AE.accentSoft 保持实心，保留按钮对比度
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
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
                        .font(.system(size: 13.5, weight: on ? .semibold : .regular))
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
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AE.accentSoft.opacity(0.85))
        )
    }
}


/// 公众号绑定状态（2026-12-06）。
/// 数据来自网关 `GET /v1/mp/bind/status`（带 App 登录态），只读展示 + 去绑定指引。
struct MPBindView: View {
    @EnvironmentObject private var session: Session
    @State private var bound = false
    @State private var loading = true
    @State private var failed = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: bound ? "checkmark.seal.fill" : "qrcode")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(bound ? AE.accent : AE.textSecondary)
                    Text(bound ? "已绑定公众号" : "未绑定公众号")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    Spacer()
                    if loading { ProgressView().controlSize(.small) }
                }
                .padding(16)
                .glassCard(cornerRadius: AE.cardRadius, material: .thin)

                VStack(alignment: .leading, spacing: 10) {
                    Text(bound
                         ? "在公众号「aevis恋」里发「支付」，会直接把订单二维码发给你。"
                         : "绑定后，在公众号里发「支付」就能收到订单二维码，不用来回切 App。")
                        .font(.system(size: 13.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineSpacing(2)

                    if failed {
                        Text("状态读取失败，请检查网络后下拉重试。")
                            .font(.system(size: 12))
                            .foregroundStyle(AE.warm)
                    }

                    if !bound {
                        Text("怎么绑定")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                            .padding(.top, 4)
                        ForEach(["1. 微信搜索并关注公众号「aevis恋」",
                                 "2. 给它发「登录」",
                                 "3. 点回来的链接，用本账号邮箱登录，即完成绑定"], id: \.self) { line in
                            Text(line)
                                .font(.system(size: 13))
                                .foregroundStyle(AE.textSecondary)
                        }
                        Text("要换绑：在公众号里发「解绑」，再重新发「登录」。")
                            .font(.system(size: 12))
                            .foregroundStyle(AE.textSecondary)
                            .padding(.top, 4)
                    }
                }
                .padding(16)
                .glassCard(cornerRadius: AE.cardRadius, material: .thin)
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 30)
        }
        .background(Color.paper)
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
