import SwiftUI
import PhotosUI
import UIKit
import AuthenticationServices

/// 账号中心（2026-11-22 新增，照「忆伴」账号中心参考图做）。
///
/// 用户要求「目前没有的功能先不加按钮」——这里只放真实可用的内容：
/// - 顶部卡：头像 + 昵称 + 「账号 xxx」+ 会员/普通徽章（全部来自 `/v1/me`）
/// - 系统 · 关于：只读展示版本号（Bundle 读，不需要二级页面）
/// - 底部红色「退出登录」
/// 参考图里的「个人信息 / 个人资料 / 我的猫粮 / 各类配置 / 服务器」页面都还没实现，
/// 一律不出现（也不做灰按钮和「即将上线」占位）。
///
/// 数据：`/v1/me`（昵称 / 头像 / 脱敏邮箱 / membership.days_left）。
/// 取不到一律显示占位（「Aevis 用户」「—」），不空着。
///
/// 入口：`SettingsView` 顶部品牌卡点击（整页覆盖呈现，左上角磨砂胶囊 `AEBackPill` 关闭）。
struct AccountCenterView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

    /// 2026-12-12 转场统一：被设置页以「从右往左」整页覆盖呈现时，由外层注入关闭动作；
    /// 仍走 `fullScreenCover` 时退回系统模态 `dismiss()`。
    var onClose: (() -> Void)? = nil

    /// `/v1/me` 解析结果（字段见 build_user/aevis_auth.py store.me）。
    private struct MeInfo {
        var uid = ""
        var nickname = ""
        var avatar = ""
        var email = ""          // 服务端已脱敏（a***@qq.com）
        var memberActive = false
        var memberDays = 0
    }

    @State private var info = MeInfo()
    /// `/v1/me` 失败时给一行明确提示（占位仍在），可下拉重试；不再静默空白。
    @State private var loadFailed = false

    // MARK: 第三方账号（2026-12-10）
    //
    // 数据来自 `/v1/me/identities`，与上面的 `/v1/me` 是**两个请求**：
    // 邮箱那块继续走自己的流程，这里只负责「微信/QQ/微博/抖音/华为/小米」六行的绑定状态。
    @ObservedObject private var bindCenter = IdentityBindCenter.shared
    @State private var platforms: [APIClient.IdentityPlatform] = []
    @State private var platformsLoading = false
    /// 失败文案（非空时在分组末尾显示一行可点重试的提示，不静默空白）。
    @State private var platformsError = ""
    /// 待确认解绑的平台（`confirmationDialog` 用）。
    @State private var pendingUnbind: APIClient.IdentityPlatform?
    /// 正在跑解绑 / 正在取绑定地址的平台 key（行内按钮做「进行中」文字）。
    @State private var workingKey = ""
    /// `ASWebAuthenticationSession` 必须强引用持有，否则 start() 后立刻释放。
    @State private var webAuth: SocialWebAuth?

    /// 2.71：绑定邮箱 / 修改密码改成 NavigationStack push 二级页；
    /// 2026-12-11：头像 + 昵称合并成一个「个人资料」整页（用户：「不只是修改头像」）。
    /// 只有「选照片」「确认删除」这类小交互才保留系统弹层。
    @State private var showProfileEdit = false
    @State private var showBindEmail = false
    @State private var showBindPhone = false
    @State private var showChangePassword = false

    private let dangerRed = Color.hex(0xE5484D)

    /// 关闭：外层注入了 `onClose`（整页覆盖呈现）就交给它，否则走系统模态 dismiss。
    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    headerCard

                    if loadFailed {
                        Text("账号信息暂时取不到，下拉可重试")
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    // 可点的账号设置：都是完整二级页（push），不再用半屏弹窗。
                    groupBlock("账号") {
                        profileRow
                        rowDivider
                        bindPhoneRow
                        rowDivider
                        bindEmailRow
                        rowDivider
                        changePasswordRow
                    }

                    // 第三方账号：绑定状态 + 解绑 / 去绑定（2026-12-10）
                    thirdPartyBlock

                    groupBlock("系统") {
                        aboutRow
                    }

                    signOutButton
                        .padding(.top, 4)
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                // 2026-12-14：底边留白 40 → 56。这页是整层覆盖（没有底部 Dock 兜底），
                // 最后一行「退出登录」在 40 时会压到 home indicator 上。
                .padding(.bottom, 56)
            }
            .background(Color.clear)
            // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
            .appBackground()
            .navigationTitle("账号中心")
            .navigationBarTitleDisplayMode(.inline)
            // 2026-12-14：与全站二级页统一 —— 藏掉整条系统导航栏，左上角自绘磨砂返回胶囊。
            // 动作复用本页原有的 `close()`（原右上角「完成」就是它）：外层注入了 `onClose`
            // （设置页整页覆盖呈现）就交回外层，否则走系统模态 `dismiss()`，行为与「完成」一致。
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    AEBackPill(title: "账号中心") { close() }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.top, 3)
                .padding(.bottom, 5)
            }
            .toolbar(.hidden, for: .navigationBar)
            // 系统边缘右滑返回（2026-12-14）：本页自己是一条 NavigationStack，sub 页（个人资料 /
            // 绑定邮箱 / 修改密码）都是 push 进来的 —— 宿主挂在 stack 内部才拿得到 navigationController。
.onAppear { AEPopGestureGate.install() }
            .task {
                await load()
                await loadIdentities()
            }
            .refreshable {
                await load()
                await loadIdentities()
            }
            // 绑定成功（`aevis://bind?ok=1`，completion 与根视图 onOpenURL 任一入口）→ 重拉一次列表
            .onChange(of: bindCenter.tick) { _ in
                Task { await loadIdentities() }
            }
            .confirmationDialog(
                pendingUnbind.map { "解绑\($0.name)？" } ?? "解绑？",
                isPresented: Binding(
                    get: { pendingUnbind != nil },
                    set: { if !$0 { pendingUnbind = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingUnbind
            ) { p in
                Button("解绑\(p.name)", role: .destructive) {
                    Task { await unbind(p) }
                }
                Button("取消", role: .cancel) { pendingUnbind = nil }
            } message: { p in
                Text("解绑后就不能再用\(p.name)登录这个账号了，其它已绑定方式不受影响。")
            }
            // 完整二级页：个人资料（头像 + 昵称）/ 绑定邮箱 / 修改密码，全部 push，不用半屏弹窗。
            .navigationDestination(isPresented: $showProfileEdit) {
                ProfileEditView(
                    initialNickname: info.nickname,
                    accountText: accountText,
                    uidText: info.uid,
                    memberText: badgeText,
                    currentAvatarPath: session.avatar
                ) {
                    Task { await load() }
                }
            }
            .navigationDestination(isPresented: $showBindEmail) {
                BindEmailView(
                    token: nil,
                    initialEmail: session.email,
                    requireOldCode: true,
                    onBound: { _ in
                        AppGate.shared.toast = "邮箱已绑定"
                        Task { await load() }
                    }
                )
            }
            .navigationDestination(isPresented: $showBindPhone) { BindPhoneView() }
            .navigationDestination(isPresented: $showChangePassword) {
                ChangePasswordView()
            }
        }
        // 账号中心是全屏盖层（`fullScreenCover`，不在 `AppBackgroundHost` 里），必须自己垫同一张
        // 全局背景；否则二级页改成透明后会露出系统白底（层级断层）。
        .background(AppBackground(intensity: AEGlass.veilDefault))
        .tint(AE.accent)
    }

    // MARK: - 顶部大卡

    private var headerCard: some View {
        HStack(spacing: 14) {
            avatarView
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Button { showProfileEdit = true } label: {
                        HStack(spacing: 3) {
                            Text(displayName)
                                .font(.ae(size: 20, weight: .bold, design: .rounded))
                                .foregroundStyle(AE.textPrimary)
                                .lineLimit(1)
                            Image(systemName: "pencil")
                                .font(.ae(size: 10, weight: .medium))
                                .foregroundStyle(AE.textSecondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("编辑个人资料")
                    badge
                }
                Text("账号 \(accountText)")
                    .font(.ae(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: AE.cardRadius + 2, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 10, y: 4)
    }

    /// 头像：本地选的（`local://`）走本机文件，老服务端路径仍走硬缓存远程图。
    private var avatarView: some View {
        Group {
            UserAvatarImage(raw: avatarRaw, scope: "user:\(session.email)") {
                avatarPlaceholder
            }
        }
        .frame(width: 62, height: 62)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.35), lineWidth: 0.8)
        )
    }

    private var avatarPlaceholder: some View {
        ZStack {
            LinearGradient(
                colors: [AE.accentLift, AE.accentDeep],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            Text(initialChar)
                .font(.ae(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
    }

    private var badge: some View {
        HStack(spacing: 3.5) {
            Image(systemName: info.memberActive ? "crown.fill" : "person.fill")
                .font(.ae(size: 8.5, weight: .bold))
            Text(badgeText)
                .font(.ae(size: 10, weight: .bold))
                .lineLimit(1)
        }
        .foregroundStyle(AE.accent)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(AE.accentSoft, in: Capsule())
    }

    /// 徽章：会员（带剩余天数）/ 普通用户。
    private var badgeText: String {
        guard info.memberActive else { return "普通用户" }
        return info.memberDays > 0 ? "会员 · \(info.memberDays) 天" : "会员"
    }

    /// 「个人资料」行（2026-12-11）：头像 + 昵称合并成一个整页。
    ///
    /// 用户：「个人资料的话，我希望就是不只是修改头像」。以前这里是「修改头像」「个人资料」两行，
    /// 分别只做一件事；现在合成一行进 `ProfileEditView`，头像和昵称在同一页改、一次性保存。
    /// 副标题带上当前昵称，让用户一眼看到现在叫什么。
    private var profileRow: some View {
        Button { showProfileEdit = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.text.rectangle")
                    .font(.ae(size: 16.5, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text("个人资料")
                        .font(.ae(size: 15.5))
                        .foregroundStyle(AE.textPrimary)
                    Text(info.nickname.isEmpty ? "头像、昵称" : "头像、昵称 · \(info.nickname)")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 12, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.45))
            }
            .padding(.horizontal, 16)
            .frame(height: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("个人资料")
    }

    /// 「绑定邮箱」入口：已绑过显示当前邮箱（脱敏），可进二级页换绑。
    private var bindPhoneRow: some View {
        Button { showBindPhone = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "phone.circle")
                    .font(.ae(size: 16.5, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text("绑定手机号")
                        .font(.ae(size: 15.5))
                        .foregroundStyle(AE.textPrimary)
                    Text("手机号仅支持更换，不能解绑")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 12, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.45))
            }
            .padding(.horizontal, 16)
            .frame(height: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("绑定手机号")
    }

    private var bindEmailRow: some View {
        Button { showBindEmail = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "envelope.circle")
                    .font(.ae(size: 16.5, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text("绑定邮箱")
                        .font(.ae(size: 15.5))
                        .foregroundStyle(AE.textPrimary)
                    if !info.email.isEmpty {
                        Text("已绑定 \(maskedEmail(info.email))")
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 12, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.45))
            }
            .padding(.horizontal, 16)
            .frame(height: info.email.isEmpty ? 54 : 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("绑定邮箱")
    }

    private func maskedEmail(_ raw: String) -> String {
        guard let at = raw.firstIndex(of: "@") else { return raw }
        return "\(raw[..<at])***@\(raw[raw.index(after: at)...])"
    }

    /// 分组内两行之间的细分割线（与「关于」页 `divider` 同款，左侧让开图标位）
    private var rowDivider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.12))
            .frame(height: 0.7)
            .padding(.leading, 52)
    }

    /// 「修改密码」行：与「更换头像」同款（图标 24 + 15.5pt 文字 + 右箭头，54pt 行高）。
    /// 点击进 sheet，不在本页内联输入。
    private var changePasswordRow: some View {
        Button { showChangePassword = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "lock.rotation")
                    .font(.ae(size: 16.5, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                Text("修改密码")
                    .font(.ae(size: 15.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.ae(size: 12, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.45))
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("修改密码")
    }

    // MARK: - 第三方账号（微信 / QQ / 微博 / 抖音 / 华为 / 小米）

    /// 六行绑定状态（2026-12-10）。
    ///
    /// **顺序完全按后端 `platforms` 给的顺序**，客户端不重排、不补行：
    /// 老节点只下发 `wechat` / `qq` 时就只显示两行（`APIClient.identities` 已经拼好），
    /// 绝不在客户端编出「没绑过也没法绑」的平台。
    private var thirdPartyBlock: some View {
        groupBlock("第三方账号") {
            if platformsLoading && platforms.isEmpty {
                loadingRow("正在获取绑定状态…")
            } else if platforms.isEmpty {
                platformsProblemRow(
                    platformsError.isEmpty ? "暂时没取到可管理的第三方账号" : platformsError)
            } else {
                ForEach(Array(platforms.enumerated()), id: \.element.id) { index, p in
                    if index > 0 { rowDivider }
                    identityRow(p)
                }
                if !platformsError.isEmpty {
                    rowDivider
                    platformsProblemRow(platformsError)
                }
            }
        }
    }

    private func loadingRow(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.ae(size: 13))
                .foregroundStyle(AE.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    /// 加载失败 / 空结果：整行可点重试（不静默空白，也不假装「都绑着」）。
    private func platformsProblemRow(_ text: String) -> some View {
        Button {
            Task { await loadIdentities() }
        } label: {
            HStack(spacing: 10) {
                Text(text)
                    .font(.ae(size: 13))
                    .foregroundStyle(AE.textSecondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text("重试")
                    .font(.ae(size: 13, weight: .medium))
                    .foregroundStyle(AE.accent)
                Image(systemName: "arrow.clockwise")
                    .font(.ae(size: 11.5, weight: .medium))
                    .foregroundStyle(AE.accent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("重新获取第三方账号绑定状态")
    }

    /// 一行：平台名 + 状态（已绑定带昵称/日期，未绑定写「未绑定」）+ 右侧动作。
    private func identityRow(_ p: APIClient.IdentityPlatform) -> some View {
        HStack(spacing: 12) {
            Image(systemName: identityIcon(p.key))
                .font(.ae(size: 16.5, weight: .medium))
                .foregroundStyle(AE.accent)
                .frame(width: 24, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name)
                    .font(.ae(size: 15.5))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                Text(identitySubtitle(p))
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            identityTrailing(p)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 58)
    }

    private func identitySubtitle(_ p: APIClient.IdentityPlatform) -> String {
        guard p.bound else { return p.canBind ? "未绑定" : "暂不支持绑定" }
        var parts: [String] = ["已绑定"]
        if !p.nickname.isEmpty { parts.append(p.nickname) }
        if !p.boundDate.isEmpty { parts.append(p.boundDate) }
        // 后端 can_unbind = 「登录方式多于一种」；false 就是只剩它了，说清楚免得用户以为按钮坏了
        if !p.canUnbind { parts.append("唯一登录方式") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func identityTrailing(_ p: APIClient.IdentityPlatform) -> some View {
        if p.bound {
            // 已绑定：能解就弹确认（大动作，先问一句），只剩这一种方式就置灰
            Button {
                pendingUnbind = p
            } label: {
                Text(workingKey == p.key ? "解绑中…" : "解绑")
                    .font(.ae(size: 13.5, weight: .medium))
                    .foregroundStyle(p.canUnbind ? dangerRed : AE.textSecondary)
                    .opacity(p.canUnbind ? 1 : 0.45)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!p.canUnbind || !workingKey.isEmpty)
            .accessibilityLabel("解绑\(p.name)")
        } else if p.canBind {
            Button {
                Task { await startBind(p) }
            } label: {
                Text(workingKey == p.key ? "打开中…" : "去绑定")
                    .font(.ae(size: 13.5, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!workingKey.isEmpty)
            .accessibilityLabel("绑定\(p.name)")
        } else {
            Text("不可绑定")
                .font(.ae(size: 12.5))
                .foregroundStyle(AE.textSecondary)
        }
    }

    /// 品牌图标：沿用登录页那套（`LoginView.socialIcon`，不新增图片资源、不冒充品牌），
    /// 这里只补 iOS 端后加的华为 / 小米两个符号。
    private func identityIcon(_ key: String) -> String {
        switch key.lowercased() {
        case "huawei": return "antenna.radiowaves.left.and.right"
        case "xiaomi": return "circle.grid.2x2"
        default:       return LoginView.socialIcon(key)
        }
    }

    // MARK: - 第三方账号：加载 / 解绑 / 绑定

    /// `GET /v1/me/identities`：与 `/v1/me` 分开拉，邮箱那块不受影响。
    /// 失败保留已渲染的行 + 末尾一行可点重试，不把整块打成空白。
    @MainActor
    private func loadIdentities() async {
        guard let token = session.token, !token.isEmpty else { return }
        platformsLoading = true
        do {
            let result = try await APIClient.identities(token: token)
            platforms = result.platforms
            platformsError = result.platforms.isEmpty ? "暂时没取到可管理的第三方账号" : ""
        } catch {
            platformsError = error.localizedDescription
        }
        platformsLoading = false
    }

    /// `POST /v1/auth/unbind`（provider 用 `platforms[].provider` 原值）。
    ///
    /// 4041 / 4044 / 4045 / 4040 都是 **HTTP 200 + body.code**，`APIError` 已把后端那句中文带出来，
    /// 这里原样进 toast —— 尤其是 4045「解绑需要邮箱验证码」，本版没做验证码输入，
    /// 直接告诉用户后端的要求，不硬凑一个假的验证码流程。
    @MainActor
    private func unbind(_ p: APIClient.IdentityPlatform) async {
        pendingUnbind = nil
        guard workingKey.isEmpty else { return }
        guard let token = session.token, !token.isEmpty else {
            AppGate.shared.toast = "登录已过期，请重新登录"
            return
        }
        workingKey = p.key
        defer { workingKey = "" }
        do {
            try await APIClient.unbindIdentity(provider: p.provider, token: token)
            AppGate.shared.toast = "\(p.name)已解绑"
            await loadIdentities()
        } catch {
            AppGate.shared.toast = error.localizedDescription
        }
    }

    @MainActor
    private func startBind(_ p: APIClient.IdentityPlatform) async {
        guard workingKey.isEmpty else { return }
        guard let token = session.token, !token.isEmpty else {
            AppGate.shared.toast = "登录已过期，请重新登录"
            return
        }
        // QQ 走自建入口：后端 `/v1/auth/social/bind/start?type=qq` 直接回 4301，
        // 已登录态加绑 QQ 要用 `/v1/auth/qq/bind-session`，而那条必须有一个 QQ 授权 code，
        // 目前只有「QQ 登录 → 发现没绑 → 绑定账号」这条链路能拿到（服务端 QQ 回调固定做登录）。
        // 所以这一行给明确指引，而不是发一个必然失败的请求。
        if p.key.lowercased() == "qq" {
            workingKey = p.key
            defer { workingKey = "" }
            QQNativeLogin.shared.startBind(token: token) { ok, msg in
                Task { @MainActor in
                    if ok {
                        AppGate.shared.toast = "QQ 已绑定"
                        await loadIdentities()
                    } else {
                        AppGate.shared.toast = "QQ 绑定失败：\(msg)"
                    }
                }
            }
            return
        }
        workingKey = p.key
        defer { workingKey = "" }
        do {
            let start = try await APIClient.socialBindStart(type: p.key, token: token)
            // 授权页地址由服务端下发（uz6 中转），客户端**绝不自己拼**
            let raw = start.url.isEmpty ? start.qrcode : start.url
            guard !raw.isEmpty, let url = URL(string: raw) else {
                AppGate.shared.toast = "\(p.name)绑定地址无效，请稍后重试"
                return
            }
            openBindWeb(url, name: start.name.isEmpty ? p.name : start.name)
        } catch {
            AppGate.shared.toast = "\(p.name)绑定失败：\(error.localizedDescription)"
        }
    }

    /// 系统浏览器打开绑定授权页；回跳 `aevis://bind?…` 交 `IdentityBindCenter`
    /// （它与根视图 `.onOpenURL` 共用去重集合，两边都收到也只处理一次）。
    @MainActor
    private func openBindWeb(_ url: URL, name: String) {
        let auth = webAuth ?? SocialWebAuth()
        webAuth = auth
        let started = auth.open(url: url) { cb, err in
            if let err {
                let ns = err as NSError
                // 用户自己点了「取消」：正常操作，不提示
                if ns.code == ASWebAuthenticationSessionError.canceledLogin.rawValue { return }
                NSLog("[IdentityBind] session error \(ns.domain)#\(ns.code) \(err.localizedDescription)")
                AppGate.shared.toast = "\(name)绑定未完成：\(err.localizedDescription)"
                return
            }
            guard let cb else {
                AppGate.shared.toast = "\(name)绑定回调为空，请重试"
                return
            }
            if !IdentityBindCenter.shared.handle(cb) {
                AppGate.shared.toast = "\(name)绑定回调无法识别，请重试"
            }
        }
        if !started {
            AppGate.shared.toast = "无法打开授权页面，请检查 aevis:// 回调地址是否已注册"
        }
    }

    // MARK: - 分组（只读信息，不带可点感）

    @ViewBuilder
    private func groupBlock<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.ae(size: 12.5, weight: .medium))
                .foregroundStyle(AE.textSecondary)
                .padding(.leading, 4)

            VStack(spacing: 0) { content() }
                .glassCard(cornerRadius: 20, material: .regular, tintOpacity: 0.18)
                .shadow(color: AE.shadowColor, radius: 8, y: 3)
        }
    }

    /// 关于：点整行进二级页（2026-12-03 用户：「点关于看不到应有内容」）。
    /// 以前这里是一行纯文字、没有箭头也没有跳转，等于死行。
    private var aboutRow: some View {
        NavigationLink { AboutView() } label: {
            HStack(spacing: 12) {
                Image(systemName: "info.circle")
                    .font(.ae(size: 16.5, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                Text("关于")
                    .font(.ae(size: 15.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Text(versionText)
                    .font(.ae(size: 13))
                    .foregroundStyle(AE.textSecondary)
                    .monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.ae(size: 12, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.7))
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 退出登录

    private var signOutButton: some View {
        Button {
            session.signOut()
            dismiss()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "power")
                    .font(.ae(size: 15, weight: .semibold))
                Text("退出登录")
                    .font(.ae(size: 15.5, weight: .medium))
            }
            .foregroundStyle(dangerRed)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.14)
        }
        .buttonStyle(AevisPressStyle(scale: 0.98))
    }

    // MARK: - 展示文案

    private var displayName: String {
        info.nickname.isEmpty ? "Aevis 用户" : info.nickname
    }

    private var initialChar: String {
        guard let c = displayName.first else { return "A" }
        return String(c)
    }

    /// 账号：优先服务端脱敏邮箱（隐私友好），其次本地登录邮箱，最后 uid。
    private var accountText: String {
        if !info.email.isEmpty { return info.email }
        if !session.email.isEmpty { return session.email }
        if !info.uid.isEmpty { return "ID \(info.uid)" }
        return "—"
    }

    /// 头像原始串：本机选过的 `local://` 优先，否则用 `/v1/me` 下发的（可能是相对路径）。
    private var avatarRaw: String {
        let local = session.avatar.trimmingCharacters(in: .whitespacesAndNewlines)
        if LocalAvatarStore.isLocal(local) { return local }
        let remote = info.avatar.trimmingCharacters(in: .whitespacesAndNewlines)
        return remote.isEmpty ? local : remote
    }

    private var versionText: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.2"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "5"
        return "\(v) (\(b))"
    }

    // MARK: - 加载

    private func load() async {
        guard let token = session.token, !token.isEmpty else {
            // 未登录：页面靠占位文案显示，不发 /v1/me
            await MainActor.run { loadFailed = false }
            return
        }
        guard let json = await meOrHandleAccountBlocked(token: token) else {
            await MainActor.run { loadFailed = true }
            return
        }

        var m = MeInfo()
        if let n = json["uid"] as? NSNumber { m.uid = n.stringValue }
        else if let s = json["uid"] as? String { m.uid = s }
        m.nickname = (json["nickname"] as? String) ?? ""
        m.avatar = (json["avatar"] as? String) ?? ""
        m.email = (json["email"] as? String) ?? ""
        if let mm = json["membership"] as? [String: Any] {
            m.memberActive = (mm["active"] as? Bool) ?? false
            m.memberDays = (mm["days_left"] as? NSNumber)?.intValue ?? 0
        }
        await MainActor.run {
            info = m
            loadFailed = false
        }
    }

    /// `/v1/me`：失败就返回 nil（页面照旧显示占位 + 提示），但**账号状态类**（4113/4114/4115）
    /// 必须走统一登出流程，让用户回登录页看到真实原因，而不是一句「信息暂时取不到」。
    private func meOrHandleAccountBlocked(token: String) async -> [String: Any]? {
        do {
            return try await APIClient.me(token: token)
        } catch {
            // Session 是主线程持有的 ObservableObject：登出跳回主线程做。
            await MainActor.run { _ = session.signOutIfAccountStatusBlocked(error) }
            return nil
        }
    }
}

// MARK: - 个人资料（2026-12-11 重做：照竞品「个人资料」整页）

/// 个人资料整页（从账号中心 push 进来）。
///
/// 用户给了竞品的「个人资料」页截图，原话：「人家这是编辑他的一个整的一个界面，我们也可以整一个」，
/// 所以这一页按截图 1:1 排：大头像 + 换头像相机按钮、`名称`（0/16）、`介绍你自己`
/// （不限字数 + 五个胶囊插入键）、`形象图`（虚线加号）、`用户状态`（6 小时失效）、
/// 底部悬浮 `保存`。
///
/// 2026-12-12 用户明确：装扮功能先不上，相关代码与页面标识已一并删掉
/// （聊天页里的气泡渲染属于聊天本身，那一侧不动）。旧的 `aevisBubbleTheme` /
/// `aevisAvatarFrame` 键不再读写，留在 UserDefaults 里也不会影响任何页面。
///
/// ## 哪些是真接口，哪些只能存本地（别假装上传成功）
/// 后端真的只有两个可写字段：`POST /v1/me/profile` 的实现是
/// `srv_edit/aevis_auth.py:2911 _profile_set` → `store.update_profile(u, b.get("nickname"), b.get("avatar"))`，
/// 落库走 `aevis_auth.py:1084 update_profile`，只 `UPDATE auth_identity SET nickname=?/avatar=?`；
/// 表里没有 bio / intro / status 这些列。所以：
/// - `名称` → **真接口**（`APIClient.updateProfile` 的 nickname），成功 toast「已保存」。
/// - **头像** → **纯本地**（2026-12-12 用户要求「不上传云端、本地显示」）：
///   选图后只写 `Documents/Personas/user-<ts>.jpg`，`Session.avatar` 存 `local://user-<ts>`，
///   不再调 `uploadImage` / `updateProfile`，断网也能换。
/// - `介绍你自己`、`形象图`、`用户状态` → **本地存**（AppStorage / 沙盒文件），
///   界面文案也照实写「保存在本机」，不做假的「已上传」。
///
/// ## `介绍你自己` 要生效还差一步
/// 这段文字存 `aevisUserProfileNote`。用户说「下面那个是喂给 AI 的他的人设」，
/// 但要让 AI 真的读到，得由 `ChatView` 拼 system prompt 时读这个键 —— **本轮没接 ChatView**
/// （那个文件有别人在做），所以现在只是「存下来了」。
///
/// ## AppStorage 键（全部在本页）
/// `aevisUserProfileNote` / `aevisProfileImages` / `aevisUserStatus` / `aevisUserStatusExp`。
struct ProfileEditView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

    /// 以下来自账号中心的 `/v1/me`（昵称初值 / 脱敏账号 / uid / 会员徽章文案 / 当前头像路径）
    let initialNickname: String
    let accountText: String
    let uidText: String
    let memberText: String
    let currentAvatarPath: String
    let onSaved: () -> Void

    /// 三处入口（首页问候区头像 / 设置页顶部用户卡头像 / 设置「个人资料」）都用这个空参 init。
    ///
    /// 为什么要它（2026-12-12 拆页）：用户要求「点头像 / 点个人资料」打开的是**同一个**个人资料页，
    /// 而不是各入口各写一个包装页。空参打开时昵称 / UID / 账号 / 会员由本页自己拉一次 `/v1/me`
    /// （`loadMeIfNeeded`），头像直接读 `Session.avatar`（纯本地），不新增任何接口。
    init(onSaved: @escaping () -> Void = {}) {
        self.initialNickname = ""
        self.accountText = ""
        self.uidText = ""
        self.memberText = ""
        self.currentAvatarPath = ""
        self.onSaved = onSaved
    }

    /// 账号中心用的完整 init：它已经拉过 `/v1/me`，直接把值带进来，省一次请求。
    init(initialNickname: String, accountText: String, uidText: String,
         memberText: String, currentAvatarPath: String,
         onSaved: @escaping () -> Void) {
        self.initialNickname = initialNickname
        self.accountText = accountText
        self.uidText = uidText
        self.memberText = memberText
        self.currentAvatarPath = currentAvatarPath
        self.onSaved = onSaved
    }

    // MARK: 真接口字段（nickname / avatar）
    @State private var nickname = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var uploading = false
    @State private var saving = false
    @State private var tip = ""
    @State private var avatarPath = ""

    // MARK: 空参打开时自己补的只读字段（有外部传入时以传入为准）
    @State private var liveAccount = ""
    @State private var liveUid = ""
    @State private var liveMember = ""
    @State private var liveNote = ""
    /// 本机已聊消息条数：`LocalStore.exportAll()` 的真实统计；nil = 读不到（显示「—」）
    @State private var localMsgCount: Int? = nil

    // MARK: 本地字段（后端无列，只存本机）
    /// 用户自己的人设长文本（喂给 AI 用，需 ChatView 侧拼 prompt）；**不限字数**，不截断
    @AppStorage("aevisUserProfileNote") private var personaNote = ""
    /// 形象图：沙盒文件名数组的 JSON 串（图片本体在 Documents/AevisProfileImages）
    @AppStorage("aevisProfileImages") private var galleryRaw = "[]"
    /// 用户状态文案 + 失效时间戳（秒）
    @AppStorage("aevisUserStatus") private var statusText = ""
    @AppStorage("aevisUserStatusExp") private var statusExp: Double = 0

    @State private var galleryItems: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var showStatusSheet = false
    @State private var statusDraft = ""

    private let dangerRed = Color.hex(0xE5484D)

    /// 名称上限（截图里是 0/16）
    private static let nameLimit = 16
    /// 用户状态有效期：6 小时
    private static let statusTTL: TimeInterval = 6 * 3600

    // MARK: - 预设

    /// 人设的五个插入键：点了往文本框尾部补一个模板前缀。
    private struct PersonaChip: Identifiable {
        let id: String
        let label: String
        let prefix: String
    }

    /// 前缀一律用「你」：这段写的是用户自己，不是别人的私密设定。
    private static let personaChips: [PersonaChip] = [
        PersonaChip(id: "call",    label: "+ 称呼",   prefix: "希望你叫我："),
        PersonaChip(id: "about",   label: "+ 关于你", prefix: "我是："),
        PersonaChip(id: "like",    label: "+ 喜欢",   prefix: "我喜欢："),
        PersonaChip(id: "trigger", label: "+ 雷区",   prefix: "别对我："),
        PersonaChip(id: "sleep",   label: "+ 作息",   prefix: "你的作息："),
    ]

    // MARK: - 布局

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                avatarBlock
                // 2026-12-12 用户要求「个人资料里要有用户状态」：只读展示区（真实数据，取不到显示「—」）
                statusReadout
                nameBlock
                personaBlock
                galleryBlock
                statusTimeline
                accountFooter
                if !tip.isEmpty {
                    Text(tip)
                        .font(.ae(size: 12))
                        .foregroundStyle(dangerRed)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // 给底部悬浮保存键让位（safeAreaInset 已顶住，这里只留一点呼吸）
                Color.clear.frame(height: 4)
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        // 整页透明：背景由 AppBackground 提供，铺一层就把全局背景盖死了
        .background(Color.clear)
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        .navigationTitle("个人资料")
        .navigationBarTitleDisplayMode(.inline)
        // 2026-12-12：从设置页 push 进来时要收起底部 Dock（首页/账号中心打开时无副作用）
        .hidesCapsuleDock()
        // 2026-12-14 用户实测（线上 2.114）：「个人资料是没有做的」——
        // 原因是本页靠**系统导航栏**的返回键，而设置页其它二级页全是自绘磨砂胶囊，
        // 观感上就被当成「没做」。这里统一成同一套：自绘 `AEBackPill` + 藏掉整条系统导航栏。
        // 三个入口（设置「个人资料」/ 设置顶部用户卡 / 首页问候区头像）都是 push，
        // 胶囊 → `dismiss()` 就是回上一页。
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                AEBackPill(title: "个人资料") { dismiss() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 6)
        }
        .toolbar(.hidden, for: .navigationBar)
        // 底部悬浮「保存」：不随内容滚走，也不铺整条实底（只一条很淡的渐隐）
        .safeAreaInset(edge: .bottom, spacing: 0) { saveBar }
        .onAppear {
            if nickname.isEmpty { nickname = initialNickname }
            if avatarPath.isEmpty { avatarPath = currentAvatarPath }
            // 本机消息条数：直接读 convs.json，不联网
            localMsgCount = LocalUsageStats.totalMessages()
        }
        // 空参入口（首页头像 / 设置头像 / 设置「个人资料」）自己补一次 `/v1/me`
        .task { await loadMeIfNeeded() }
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            Task { await upload(item) }
        }
        .onChange(of: galleryItems) { items in
            guard !items.isEmpty else { return }
            Task { await importImages(items) }
        }
        .onChange(of: nickname) { value in
            let clipped = String(value.prefix(Self.nameLimit))
            if clipped != value { nickname = clipped }
        }
        // 人设正文不做任何截断：写多长都照存（2026-12-12 用户明确要求无上限）
        .sheet(isPresented: $showStatusSheet) { statusSheet }
    }

    // MARK: - 顶部头像 + 小标签

    private var avatarBlock: some View {
        VStack(spacing: 9) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    UserAvatarImage(raw: avatarRaw, scope: "user:\(session.email)") {
                        avatarPlaceholder
                    }
                }
                .frame(width: 120, height: 120)
                .clipShape(Circle())
                .overlay(
                    Circle().strokeBorder(AE.textSecondary.opacity(0.10), lineWidth: 1)
                )

                // 右下角相机 = 换头像（2026-12-12 起只存本机：选完立刻落盘并刷新）
                PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                    ZStack {
                        // 2026-12-13（液态玻璃补全）：原来是 `Circle().fill(AE.card)` 实色小圆
                        // + 自制描边 —— 头像右下角这颗「换头像」按钮是全页唯一还是扁平的圆形钮。
                        // 换成玻璃圆钮（可点），直径 34 / 偏心 -2,-3 完全不变。
                        Color.clear
                        if uploading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "camera.fill")
                                .font(.ae(size: 13, weight: .semibold))
                                .foregroundStyle(AE.accent)
                        }
                    }
                    .frame(width: 34, height: 34)
                    .glassSurface(in: Circle(), interactive: true)
                }
                .buttonStyle(.plain)
                .disabled(uploading || saving)
                .accessibilityLabel("更换头像")
                .offset(x: -2, y: -3)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    /// 头像原始串：本地刚选的（`local://`）优先，其次本页初始化带进来的那个。
    /// 具体怎么显示（本地文件 / 远程 / 占位）交给 `UserAvatarImage`，这里不管。
    private var avatarRaw: String {
        let p = avatarPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return p.isEmpty ? session.avatar : p
    }

    private var avatarPlaceholder: some View {
        ZStack {
            LinearGradient(colors: [AE.accentLift, AE.accentDeep],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(initialChar)
                .font(.ae(size: 44, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
    }

    private var initialChar: String {
        let name = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = name.first else { return "A" }
        return String(c)
    }

    // MARK: - 用户状态（只读展示区，2026-12-12）

    /// 只读的「用户状态」区。
    ///
    /// 拆页背景：以前「个人信息 / 个人资料 / 点头像」三处都是同一个账号页，用户看不到自己
    /// 现在的状态。这里只把**已经存在**的三样东西摆出来，一项都不编：
    /// - 状态标签：本机 `aevisUserStatus`（就是下面那块可编辑的「用户状态」，同一份数据；
    ///   没写 / 已过期 → 「未设置」）
    /// - 已聊消息：`LocalStore.exportAll()` 统计的真实条数（`LocalUsageStats.totalMessages`）
    /// - 会员：`/v1/me` 的 `membership`（不是会员 → 「普通用户」）
    /// 任何一项读不到都显示「—」并在末尾补一句原因，不写死 0 / 不写假人设。
    private var statusReadout: some View {
        cardBlock("用户状态") {
            VStack(spacing: 0) {
                readoutRow("当前状态", statusValue, tint: statusActive ? AE.accent : AE.textSecondary)
                readoutDivider
                readoutRow("已聊消息", msgValue)
                readoutDivider
                readoutRow("会员", memberValue)
                if !liveNote.isEmpty {
                    readoutDivider
                    Text(liveNote)
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                }
            }
        }
    }

    private func readoutRow(_ title: String, _ value: String, tint: Color? = nil) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.ae(size: 14.5))
                .foregroundStyle(AE.textPrimary)
            Spacer(minLength: 8)
            Text(value)
                .font(.ae(size: 13))
                .foregroundStyle(tint ?? AE.textSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
    }

    private var readoutDivider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.12))
            .frame(height: 0.7)
            .padding(.leading, 16)
    }

    /// 状态是否还在有效期内（与下面可编辑块同一个判断口径）
    private var statusActive: Bool {
        !statusText.isEmpty && statusExp > Date().timeIntervalSince1970
    }

    private var statusValue: String {
        guard statusActive else { return "未设置" }
        let left = Int(max(0, statusExp - Date().timeIntervalSince1970))
        let tail = left >= 3600 ? "剩 \(left / 3600) 小时" : "剩 \(max(1, left / 60)) 分"
        return "\(statusText) · \(tail)"
    }

    private var msgValue: String {
        guard let n = localMsgCount else { return "—（读不到本机聊天记录）" }
        return n > 0 ? "\(n) 条" : "还没有聊天记录"
    }

    private var memberValue: String {
        let m = memberText.isEmpty ? liveMember : memberText
        return m.isEmpty ? "—（账号信息没取到）" : m
    }

    // MARK: - 名称（真接口，0/16）

    private var nameBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("名称")
                    .font(.ae(size: 12.5, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
                Spacer(minLength: 8)
                Text("\(nickname.count)/\(Self.nameLimit)")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(nameFull ? dangerRed : AE.textSecondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 4)

            TextField("给自己起个名字", text: $nickname)
                .textFieldStyle(.plain)
                .font(.ae(size: 15))
                .foregroundStyle(AE.textPrimary)
                .submitLabel(.done)
                .padding(.horizontal, 14)
                .frame(height: 46)
                // 2026-12-12：实色 `AE.card` → 统一玻璃底座（背景图能透出来，不再是一块白砖）
                .glassSurface(cornerRadius: 16)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(AE.textSecondary.opacity(0.10), lineWidth: 0.6)
                )
        }
    }

    private var nameFull: Bool { nickname.count >= Self.nameLimit }

    // MARK: - 介绍你自己（本地存，不限字数）

    private var personaBlock: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text("介绍你自己")
                    .font(.ae(size: 12.5, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
                Spacer(minLength: 8)
                // 不显示字数上限：正文无上限，写多长都照存
            }
            .padding(.horizontal, 4)

            // 五个胶囊：点一下往文本里插一个模板前缀，不用手打
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.personaChips) { chip in
                        Button {
                            insertPersona(chip.prefix)
                        } label: {
                            Text(chip.label)
                                .font(.ae(size: 12.5, weight: .medium))
                                .foregroundStyle(AE.accent)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .glassSurface(in: Capsule())
                                .overlay(
                                    Capsule().stroke(AE.accent.opacity(0.22), lineWidth: 0.8)
                                )
                        }
                        .buttonStyle(AevisPressStyle(scale: 0.96))
                        .accessibilityLabel("插入\(chip.label)")
                    }
                }
                .padding(.vertical, 2)
            }
            .padding(.horizontal, 1)

            ZStack(alignment: .topLeading) {
                TextEditor(text: $personaNote)
                    .font(.ae(size: 14))
                    .foregroundStyle(AE.textPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(height: 178)   // ≈ 8 行
                    // 2026-12-12：实色 → 玻璃。`scrollContentBackground(.hidden)` 已经关掉
                    // TextEditor 自带底，换底不影响输入，只是把「白砖」换成能透背景的磨砂。
                    .glassSurface(cornerRadius: 16)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(AE.textSecondary.opacity(0.10), lineWidth: 0.6)
                    )
                if personaNote.isEmpty {
                    Text("介绍一下你自己：怎么称呼你、你的性别、作息、喜欢什么、不喜欢什么……")
                        .font(.ae(size: 14))
                        .foregroundStyle(AE.textSecondary.opacity(0.5))
                        .lineSpacing(3)
                        .padding(.horizontal, 15)
                        .padding(.top, 16)
                        .allowsHitTesting(false)
                }
            }

            Text("这段文字只存在这台手机上，不限字数；发给 AI 前还需要聊天页读取它。")
                .font(.ae(size: 11))
                .foregroundStyle(AE.textSecondary)
                .padding(.horizontal, 4)
        }
    }

    private func insertPersona(_ prefix: String) {
        if personaNote.isEmpty {
            personaNote = prefix
        } else if personaNote.hasSuffix("\n") {
            personaNote += prefix
        } else {
            personaNote += "\n" + prefix
        }
    }

    // MARK: - 形象图（本地文件，不上传）

    private var galleryBlock: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("形象图")
                .font(.ae(size: 12.5, weight: .medium))
                .foregroundStyle(AE.textSecondary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    PhotosPicker(
                        selection: $galleryItems,
                        maxSelectionCount: 9,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(
                                    AE.textSecondary.opacity(0.42),
                                    style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])
                                )
                            if importing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "plus")
                                    .font(.ae(size: 19, weight: .medium))
                                    .foregroundStyle(AE.textSecondary)
                            }
                        }
                        .frame(width: 66, height: 66)
                    }
                    .buttonStyle(.plain)
                    .disabled(importing)
                    .accessibilityLabel("添加形象图")

                    if galleryNames.isEmpty {
                        Text("还没有形象图，点左边加号从相册选")
                            .font(.ae(size: 13.5))
                            .foregroundStyle(AE.textSecondary)
                        Spacer(minLength: 0)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 9) {
                                ForEach(galleryNames, id: \.self) { name in
                                    galleryThumb(name)
                                }
                            }
                            .padding(.trailing, 4)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)

                Text("从相册多选，只存在这台手机上，不会上传服务器。")
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
            .glassSurface(cornerRadius: 16)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(AE.textSecondary.opacity(0.10), lineWidth: 0.6)
            )
        }
    }

    private func galleryThumb(_ name: String) -> some View {
        ZStack(alignment: .topTrailing) {
            LocalFileImage(url: Self.galleryDir().appendingPathComponent(name))
                .frame(width: 66, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button {
                removeImage(name)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.ae(size: 16))
                    .foregroundStyle(.white, Color.black.opacity(0.45))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除这张形象图")
            .offset(x: 6, y: -6)
        }
        .padding(.top, 6)
        .padding(.trailing, 6)
    }

    // MARK: - 用户状态（6 小时失效，本地）

    private var statusTimeline: some View {
        TimelineView(.periodic(from: Date(), by: 60)) { context in
            statusBlock(now: context.date)
        }
    }

    private func statusBlock(now: Date) -> some View {
        let active = isStatusActive(now)
        return cardBlock("用户状态") {
            Button {
                statusDraft = active ? statusText : ""
                showStatusSheet = true
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("用户状态")
                            .font(.ae(size: 15.5))
                            .foregroundStyle(AE.textPrimary)
                        Text("角色们一起记下的你此刻的心情或在做的事，6 小时后自动失效")
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Text(active ? "\(statusText) · \(remainingText(now))" : "现在没有")
                        .font(.ae(size: 13))
                        .foregroundStyle(active ? AE.textPrimary : AE.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.right")
                        .font(.ae(size: 11.5, weight: .semibold))
                        .foregroundStyle(AE.textSecondary.opacity(0.45))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 15)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑用户状态")
        }
    }

    private var statusSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("用户状态")
                    .font(.ae(size: 16.5, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Button("关闭") { showStatusSheet = false }
                    .font(.ae(size: 14))
                    .foregroundStyle(AE.textSecondary)
            }

            Text("写一句你现在的心情或正在做的事，6 小时后自动失效。")
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField("比如：在赶稿，晚点回", text: $statusDraft)
                .textFieldStyle(.plain)
                .font(.ae(size: 15))
                .foregroundStyle(AE.textPrimary)
                .padding(.horizontal, 14)
                .frame(height: 46)
                // 2026-12-13（液态玻璃补全）：原来是实心 `AE.accentSoft` 圆角块。
                // 换成玻璃底（品牌色只做 tint 薄染），高度 / 圆角 12 / 内边距没动。
                .glassSurface(cornerRadius: 12, tint: AE.accent, fillOpacity: 0.16,
                              darkFillOpacity: 0.22)
                .onChange(of: statusDraft) { value in
                    if value.count > 30 { statusDraft = String(value.prefix(30)) }
                }

            HStack(spacing: 10) {
                Button {
                    statusText = ""
                    statusExp = 0
                    showStatusSheet = false
                } label: {
                    Text("清空")
                        .font(.ae(size: 14, weight: .medium))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity).frame(height: 44)
                        // 2026-12-13：实心 `AE.accentSoft` 胶囊 → 品牌色薄染玻璃胶囊。
                        .glassSurface(in: Capsule(), tint: AE.accent, fillOpacity: 0.16,
                                      darkFillOpacity: 0.22, glassTint: AE.accent, interactive: true)
                }
                .buttonStyle(AevisPressStyle(scale: 0.98))

                Button {
                    let text = statusDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    statusText = text
                    statusExp = text.isEmpty ? 0 : Date().timeIntervalSince1970 + Self.statusTTL
                    showStatusSheet = false
                    AppGate.shared.toast = text.isEmpty ? "状态已清空" : "状态已更新"
                } label: {
                    Text("保存")
                        .font(.ae(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .background(AE.accentDeep, in: Capsule())
                }
                .buttonStyle(AevisPressStyle(scale: 0.98))
                .disabled(statusDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Spacer(minLength: 0)
        }
        .padding(20)
        .presentationDetents([.height(280)])
    }

    private func isStatusActive(_ now: Date) -> Bool {
        !statusText.isEmpty && statusExp > now.timeIntervalSince1970
    }

    /// 「剩 5 小时」/「剩 42 分」——不显示秒，省得每分钟跳。
    private func remainingText(_ now: Date) -> String {
        let left = Int(max(0, statusExp - now.timeIntervalSince1970))
        if left >= 3600 { return "剩 \(left / 3600) 小时" }
        return "剩 \(max(1, left / 60)) 分"
    }

    // MARK: - 底部账号尾注（UID / 会员只读，不占主视觉）

    private var accountFooter: some View {
        Text(accountFooterText)
            .font(.ae(size: 11.5))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 2)
    }

    private var accountFooterText: String {
        // 三个字段都可能是空的：账号中心带值进来就用带进来的，空参打开就用本页自己拉的
        let acct = accountText.isEmpty ? liveAccount : accountText
        let uid = uidText.isEmpty ? liveUid : uidText
        let mem = memberText.isEmpty ? liveMember : memberText
        var parts: [String] = []
        if !acct.isEmpty { parts.append(acct) }
        if !uid.isEmpty { parts.append("UID \(uid)") }
        if !mem.isEmpty { parts.append(mem) }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    // MARK: - 空参入口：自己补一次 `/v1/me`

    /// 只有空参打开（三处入口）时才需要：拉一次 `/v1/me` 补昵称 / UID / 脱敏邮箱 / 会员。
    ///
    /// 账号状态类错误（4113 注销 / 4114 封禁 / 4115 冻结）走统一登出，让用户回登录页看到真实原因；
    /// 其它失败只在末尾提示一行「账号信息没取到」，界面照旧可用（头像 / 人设 / 状态全在本机）。
    private func loadMeIfNeeded() async {
        guard initialNickname.isEmpty else { return }
        guard let token = session.token, !token.isEmpty else { return }
        do {
            let json = try await APIClient.me(token: token)
            var nick = (json["nickname"] as? String) ?? ""
            if nick.isEmpty {
                let d = (json["data"] as? [String: Any]) ?? json
                nick = (d["nickname"] as? String) ?? ""
            }
            var uid = ""
            if let n = json["uid"] as? NSNumber { uid = n.stringValue }
            else if let s = json["uid"] as? String { uid = s }
            let mail = (json["email"] as? String) ?? ""
            var member = ""
            if let mm = json["membership"] as? [String: Any] {
                let active = (mm["active"] as? Bool) ?? false
                let days = (mm["days_left"] as? NSNumber)?.intValue ?? 0
                if active { member = days > 0 ? "会员 · \(days) 天" : "会员" }
                else { member = "普通用户" }
            }
            await MainActor.run {
                if nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !nick.isEmpty {
                    nickname = nick
                }
                liveAccount = mail.isEmpty ? AccountMask.email(session.email) : mail
                liveUid = uid
                liveMember = member
                liveNote = ""
            }
        } catch {
            await MainActor.run {
                // 账号状态类先登出（本地邮箱也可能被清），再留一行原因
                _ = session.signOutIfAccountStatusBlocked(error)
                liveNote = "账号信息没取到（\(error.localizedDescription)）；头像、人设、状态都存在这台手机上，仍可编辑。"
            }
        }
    }

    // MARK: - 底部悬浮保存

    private var saveBar: some View {
        Button {
            Task { await save() }
        } label: {
            Text(saving ? "保存中…" : "保存")
                .font(.ae(size: 16, weight: .semibold))
                .foregroundStyle(canSave ? Color.white : Color.white.opacity(0.75))
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(canSave ? AE.accentDeep : AE.accentDeep.opacity(0.55), in: Capsule())
        }
        .buttonStyle(AevisPressStyle(scale: 0.98))
        .disabled(!canSave)
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(
            LinearGradient(
                colors: [Color.clear, AE.card.opacity(0.92)],
                startPoint: .top, endPoint: .bottom
            )
        )
    }

    private var trimmedName: String {
        nickname.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !saving && !uploading && !trimmedName.isEmpty
    }

    // MARK: - 卡片

    /// 白底（深色模式 #1E2028）圆角 16 的卡片块 + 小灰字分组标题。
    private func cardBlock<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.ae(size: 12.5, weight: .medium))
                .foregroundStyle(AE.textSecondary)
                .padding(.leading, 4)
            VStack(spacing: 0) { content() }
                // 2026-12-12：账号中心的「分组卡」原来全是实色 `AE.card`（整页白砖），
                // 统一换成和音乐页同一套玻璃底座；`clipShape` 由 glassSurface 内部完成。
                .glassSurface(cornerRadius: 16)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(AE.textSecondary.opacity(0.10), lineWidth: 0.6)
                )
        }
    }

    // MARK: - 头像上传 / 保存

    /// 头像**只在本地**（2026-12-12 用户要求：不上传云端、本地显示）。
    /// 老的「上传 → 拿服务端路径 → 写库」三段全删：断网 / 登录态失效都能换头像，
    /// 选完立刻落盘并写 `session.avatar = "local://user-<ts>"`，界面当场刷新。
    @MainActor
    private func upload(_ item: PhotosPickerItem) async {
        uploading = true
        tip = ""
        defer { uploading = false; pickerItem = nil }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let raw = UIImage(data: data) else {
            tip = "这张图片读不出来，换一张试试。"
            return
        }
        // 下采样到 512（跟老链路同一套），只写本机文件，不发任何请求
        guard let local = LocalAvatarStore.saveUser(Self.downscaled(raw, maxSide: 512)) else {
            tip = "图片保存失败，换一张试试。"
            return
        }
        avatarPath = local
        session.applyAvatar(local)
        AppGate.shared.toast = "头像已更新"
        onSaved()
    }

    /// 只有 `名称` 走接口（`POST /v1/me/profile` 的 nickname）。本地那几项是绑定在 AppStorage 上
    /// 的，改的时候就已经落在本机了，这里不假装把它们「上传」了。
    @MainActor
    private func save() async {
        let name = trimmedName
        guard !name.isEmpty else {
            tip = "名称不能为空"
            return
        }
        guard name.count <= Self.nameLimit else {
            tip = "名称最多 \(Self.nameLimit) 个字"
            return
        }
        guard let token = session.token, !token.isEmpty else {
            tip = APIError.userFacingMessage(code: 4401)
            return
        }
        saving = true
        tip = ""
        defer { saving = false }
        do {
            _ = try await APIClient.updateProfile(token: token, nickname: name)
            onSaved()
            AppGate.shared.toast = "已保存"
        } catch {
            tip = "名称保存失败：\(error.localizedDescription)"
        }
    }

    private static func downscaled(_ img: UIImage, maxSide: CGFloat) -> UIImage {
        let w = img.size.width, h = img.size.height
        guard w > 0, h > 0 else { return img }
        let scale = min(1, maxSide / max(w, h))
        guard scale < 1 else { return img }
        let size = CGSize(width: floor(w * scale), height: floor(h * scale))
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            img.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    // MARK: - 形象图：沙盒文件

    /// 形象图目录：`Documents/AevisProfileImages`（App 沙盒内，卸载即清）。
    private static func galleryDir() -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("AevisProfileImages", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// 文件名数组（AppStorage 里是 JSON 串，坏数据当空数组，不崩）。
    private var galleryNames: [String] {
        guard let data = galleryRaw.data(using: .utf8),
              let names = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return names
    }

    private func setGalleryNames(_ names: [String]) {
        guard let data = try? JSONEncoder().encode(names),
              let raw = String(data: data, encoding: .utf8) else { return }
        galleryRaw = raw
    }

    @MainActor
    private func importImages(_ items: [PhotosPickerItem]) async {
        importing = true
        defer { importing = false; galleryItems = [] }
        var names = galleryNames
        let dir = Self.galleryDir()
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let raw = UIImage(data: data),
                  let jpg = Self.downscaled(raw, maxSide: 1024)
                    .jpegData(compressionQuality: 0.85) else { continue }
            let file = "img_\(Int(Date().timeIntervalSince1970))_\(names.count).jpg"
            try? jpg.write(to: dir.appendingPathComponent(file), options: .atomic)
            names.append(file)
        }
        if names.count > 9 { names = Array(names.suffix(9)) }
        setGalleryNames(names)
    }

    private func removeImage(_ name: String) {
        try? FileManager.default.removeItem(at: Self.galleryDir().appendingPathComponent(name))
        setGalleryNames(galleryNames.filter { $0 != name })
    }
}

/// 沙盒里的一张本地图片（形象图用）。文件不在就显示一块浅底，不留白洞。
private struct LocalFileImage: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                AE.accentSoft
            }
        }
        .task(id: url?.path ?? "") {
            guard let url else { image = nil; return }
            image = UIImage(contentsOfFile: url.path)
        }
    }
}

// MARK: - 修改密码（2026-12-09）

/// 修改密码（2.71 起为完整二级页，由账号中心 push）：
/// 旧密码 + 新密码 + 确认新密码 → `POST /v1/auth/password/change`。
///
/// 校验顺序（本地先拦，省一次网络往返）：
///   1. 两次新密码不一致 → 「两次输入不一致」（不发请求）
///   2. 新密码 < 8 位 → 「密码太短，至少 8 位」
///   3. 服务端 4107 → 「原密码不对」（文案统一走 `APIError.passwordMessage`）
/// 成功 → toast「密码已修改」并返回；**不强制重新登录**（服务端 token 未失效）。
struct ChangePasswordView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

    @State private var oldPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var tip = ""
    @State private var busy = false
    @FocusState private var focused: Field?

    enum Field: Hashable { case old, new, confirm }

    /// 三个框都填了才亮：比逐条校验更省心，提示交给 submit()
    private var canSubmit: Bool {
        !busy
            && !oldPassword.isEmpty
            && newPassword.count >= 8
            && confirmPassword.count >= 8
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                Text("修改密码后，其它设备上的登录状态不会被退出。")
                    .font(.ae(size: 13))
                    .foregroundStyle(AE.textSecondary)

                VStack(alignment: .leading, spacing: 12) {
                    secureField("当前密码", $oldPassword, .old, "输入现在的密码")
                    secureField("新密码（至少 8 位）", $newPassword, .new, "至少 8 位")
                    secureField("确认新密码", $confirmPassword, .confirm, "再输入一次新密码")
                }

                if !tip.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.circle")
                            .font(.ae(size: 12, weight: .medium))
                        Text(tip)
                            .font(.ae(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Color.hex(0xE5484D))
                }

                Button {
                    Task { await save() }
                } label: {
                    Text(busy ? "提交中…" : "确认修改")
                        .font(.ae(size: 15, weight: .semibold))
                        .foregroundStyle(canSubmit ? Color.white : AE.textSecondary)
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(canSubmit ? AE.accentDeep : AE.accentSoft)
                        )
                }
                .buttonStyle(AevisPressStyle(scale: 0.98))
                // 只按 busy 禁用：条件不满足时由 save() 给出具体提示，而不是让按钮点不动
                .disabled(busy)
            }
            .padding(20)
        }
        // 整页不能铺不透明底：全局背景在 `AppBackground` 那层，铺一层就把图盖死了（层级）。
        .background(Color.clear)
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        .navigationTitle("修改密码")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 一个带标题的密码框（SecureField，不设 textContentType 以免系统强密码气泡遮挡）
    private func secureField(
        _ label: String, _ text: Binding<String>, _ field: Field, _ placeholder: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.ae(size: 12, weight: .medium))
                .foregroundStyle(AE.textSecondary)
            SecureField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.ae(size: 15))
                .foregroundStyle(AE.textPrimary)
                .padding(.horizontal, 14)
                .frame(height: 44)
                // 2026-12-13（液态玻璃补全）：实心 `AE.accentSoft` → 玻璃底，与本页昵称输入框
                // （上面 `nameBlock` 那处 `.glassSurface(cornerRadius: 16)`）同一套材质。
                // 高度 / 圆角 12 不变；聚焦描边保留。
                .glassSurface(cornerRadius: 12, tint: AE.accent, fillOpacity: 0.16,
                              darkFillOpacity: 0.22)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(focused == field ? AE.accent.opacity(0.55) : Color.clear, lineWidth: 1)
                )
                .focused($focused, equals: field)
        }
    }

    @MainActor
    private func save() async {
        // 1) 本地先拦「两次不一致」——这类错误没必要打网
        guard newPassword == confirmPassword else {
            tip = "两次输入不一致"
            return
        }
        guard newPassword.count >= 8 else {
            tip = "密码太短，至少 8 位"
            return
        }
        guard !oldPassword.isEmpty else {
            tip = "请输入当前密码"
            return
        }
        guard let token = session.token, !token.isEmpty else {
            tip = "登录已过期，请重新登录"
            return
        }

        tip = ""
        busy = true
        do {
            try await APIClient.changePassword(
                token: token, oldPassword: oldPassword, newPassword: newPassword)
            busy = false
            dismiss()
            AppGate.shared.toast = "密码已修改"
        } catch {
            busy = false
            tip = APIError.passwordMessage(error)
        }
    }
}

// MARK: - 关于页（2026-12-03）

/// 关于：以前只有一个版本号、点了没反应。现在分三块：
/// 关于本机（版本/系统/设备/线路/会员）、法律入口（隐私政策 / 用户协议 / 第三方 SDK）、
/// 联系方式（官网 / 客服 QQ）。
///
/// 所有「本机」字段都是**真读**，读不到就显示「—」，不写死。
///
/// 2026-12-11：设置页的「关于」改成**整页全屏**（用户：「关于也是全屏，它不是二级页面」），
/// 所以这里加了 `showsCloseButton`：全屏呈现时左上角给一个 `xmark`，否则全屏后出不去。
/// 退出登录也随之搬进来 —— 设置首页的「关于」原来 push 的那个二级页已经不再使用。
struct AboutView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

    /// 全屏呈现时左上角需要明确的关闭按钮；从账号中心 push 进来时用系统返回，不用重复加。
    var showsCloseButton: Bool = false

    /// 2026-12-12 转场统一：被设置页以「从右往左」整页覆盖呈现时，由外层注入关闭动作。
    var onClose: (() -> Void)? = nil

    @State private var memberDays: Int? = nil
    @State private var doc: AgreementContentStore.Name? = nil

    /// 关闭：外层注入了 `onClose`（整页覆盖呈现）就交给它，否则走系统模态 dismiss。
    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    private var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "—"
    }
    private var build: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "—"
    }
    private var systemText: String {
        "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    }
    /// `UIDevice.current.model` 只给机型大类（iPhone / iPad）；精确型号要 uname，
    /// App Store 也不鼓励展示，这里补一个屏幕宽度帮助区分。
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
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 顶部品牌位（2026-12-03 用户要求给 logo 加浅色底板，
                // 暗色模式下深色笔画才不会糊进背景）
                HStack(spacing: 10) {
                    AevisMascotMark(pose: .front, size: 40)
                        .iconPlate(side: 52, radius: 12, inset: 6)
                    Text("Aevis")
                        .font(.ae(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(AE.textPrimary)
                    Spacer(minLength: 0)
                }
                .padding(.bottom, 2)

                card("关于本机") {
                    infoRow("App 版本", "\(version)（\(build)）")
                    divider
                    infoRow("系统版本", systemText)
                    divider
                    infoRow("设备型号", deviceText)
                    divider
                    infoRow("当前线路", lineText)
                    divider
                    infoRow("会员状态", memberText)
                }

                card("法律") {
                    docRow("隐私政策", "lock.shield") { doc = .privacy }
                    divider
                    docRow("用户协议", "doc.text") { doc = .terms }
                    divider
                    docRow("第三方 SDK 清单", "shippingbox") { doc = .sdk }
                }

                Text("Aevis \(version) · build \(build)")
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 4)

                card("联系我们") {
                    Link(destination: URL(string: "https://aevis.cn")!) {
                        HStack(spacing: 10) {
                            Image(systemName: "globe").font(.ae(size: 14))
                                .foregroundStyle(AE.accent).frame(width: 24)
                            Text("官网 aevis.cn")
                                .font(.ae(size: 14)).foregroundStyle(AE.textPrimary)
                            Spacer(minLength: 8)
                            Image(systemName: "arrow.up.right")
                                .font(.ae(size: 11)).foregroundStyle(AE.textSecondary)
                        }
                        .padding(.horizontal, 14).frame(height: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    divider
                    infoRow("客服 QQ", "3951214172")
                }

                // 全屏「关于」里必须能退出登录（设置首页原来那个 push 的关于页已经不走了）
                if showsCloseButton {
                    card("其他") {
                        Button {
                            session.signOut()
                            close()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "power")
                                    .font(.ae(size: 14, weight: .semibold))
                                    .foregroundStyle(Color.hex(0xE5484D))
                                    .frame(width: 24)
                                Text("退出登录")
                                    .font(.ae(size: 14))
                                    .foregroundStyle(Color.hex(0xE5484D))
                                Spacer(minLength: 8)
                            }
                            .padding(.horizontal, 14).frame(height: 46)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 40)
        }
        .background(Color.clear)
        // 2026-12-12：push / 全屏 cover 都要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        .hidesCapsuleDock()
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsCloseButton {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { close() } label: {
                        Image(systemName: "xmark")
                            .font(.ae(size: 14, weight: .semibold))
                            .foregroundStyle(AE.textPrimary)
                    }
                    .accessibilityLabel("关闭")
                }
            }
        }
        .task {
            if let d = try? await APIClient.membershipDays(token: session.token ?? "") {
                memberDays = d
            }
        }
        .sheet(item: $doc) { n in
            AgreementWebView(name: n)
        }
    }

    private func card<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.ae(size: 12.5, weight: .medium))
                .foregroundStyle(AE.textSecondary)
                .padding(.leading, 4)
            VStack(spacing: 0) { content() }
                .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.18)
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

    private func docRow(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.ae(size: 14))
                    .foregroundStyle(AE.accent)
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

// MARK: - 第三方账号绑定回跳（aevis://bind，2026-12-10）

/// 绑定回跳的统一落地点。
///
/// 链路：账号中心点「去绑定」→ `GET /v1/auth/social/bind/start?type=<key>` 拿授权页 →
/// `ASWebAuthenticationSession`（callbackURLScheme = "aevis"）打开 → 平台授权完 302 回后端 →
/// 后端 302 到 `aevis://bind?src=<key>&ok=1`；失败是
/// `aevis://bind?src=<key>&ok=0&err=<code>&msg=<中文>`。
///
/// 两条入口都可能收到同一个回跳：本页 `ASWebAuthenticationSession` 的 completion、
/// 根视图 `.onOpenURL` → `LoginReturnCenter.handle`。所以按 URL 去重，
/// 保证「只提示一次、只刷新一次」。
///
/// ⚠️ **它不是登录**：这里绝不碰 `Session.applyLogin` / `LoginReturnCenter` 的 token 分支，
/// 只发 toast 并给设置页一个刷新信号（`tick`）。
@MainActor
final class IdentityBindCenter: ObservableObject {
    static let shared = IdentityBindCenter()

    /// 绑定成功后 +1：账号中心「第三方账号」区据此重拉 `/v1/me/identities`。
    @Published private(set) var tick = 0

    /// 已处理过的回跳 URL（completion / onOpenURL 共用同一集合做去重）。
    private var handled: Set<String> = []

    /// 平台 key → 中文名（回跳只带 key 不带 name，与后端 `PROVIDERS` 同一套口径）。
    static func label(_ src: String) -> String {
        switch src.lowercased() {
        case "wx", "wechat":     return "微信"
        case "qq":               return "QQ"
        case "sina", "weibo":    return "微博"
        case "douyin", "tiktok": return "抖音"
        case "huawei":           return "华为"
        case "xiaomi":           return "小米"
        default:                 return "第三方账号"
        }
    }

    /// 解析 `aevis://bind?…`。返回 true 表示「这条 URL 确实是绑定回跳」（已处理或已去重），
    /// 调用方（`LoginReturnCenter.handle`）必须直接返回，不要再当登录解析。
    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard (url.scheme ?? "").lowercased() == "aevis" else { return false }
        // werkzeug 的 redirect() 会把 `aevis://bind?…` 规范成 `aevis://bind/?…`（多一个斜杠），
        // 与 login 一样要同时认 host 与 path 两种形态。
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()
        guard host == "bind" || path == "/bind" || path.hasPrefix("/bind") else { return false }

        // 同一条回跳只处理一次（completion 与 onOpenURL 都会到）
        guard handled.insert(url.absoluteString).inserted else { return true }

        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String {
            items.first(where: { $0.name == name })?.value ?? ""
        }
        let src = value("src")
        let name = Self.label(src)
        let okRaw = value("ok").lowercased()
        let ok = okRaw == "1" || okRaw == "true"
        NSLog("[IdentityBind] 回跳 src=\(src) ok=\(okRaw) err=\(value("err")) msgLen=\(value("msg").count)")

        if ok {
            tick &+= 1
            AppGate.shared.toast = "\(name)绑定成功"
        } else {
            let msg = value("msg")
            let err = value("err")
            AppGate.shared.toast = "\(name)绑定失败：\(msg.isEmpty ? Self.fallback(err) : msg)"
        }
        return true
    }

    /// `msg` 为空时按 err 给的兜底（后端正常都带中文 msg，这里只防旧节点或参数被截断）。
    private static func fallback(_ err: String) -> String {
        switch err {
        case "4214":         return "不支持的绑定方式"
        case "4215":         return "缺少授权码，请回到 App 重新发起绑定"
        case "4216", "4300": return "第三方登录未配置，请联系客服"
        default:             return err.isEmpty ? "请重试" : "请重试（错误码 \(err)）"
        }
    }
}
