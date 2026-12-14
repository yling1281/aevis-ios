import SwiftUI
// `ASWebAuthenticationSessionError`（绑定授权页取消判定）在这个模块里
import AuthenticationServices

// MARK: - 账号信息（2026-12-12 新增）

/// 「账号信息」二级页。
///
/// ## 为什么单独拆一页（拆分口径）
/// 用户原话：「个人信息应该是什么……里面应该是有……单独做一个二级菜单栏，里面是用户名、
/// 用户 ID、用户的邮箱、已经绑定了多少个第三方，然后退出登录、注销账号。然后个人资料再是
/// 那个，就是跟点头像一样的那个个人资料。」
///
/// 也就是说以前「个人信息 / 个人资料 / 点头像」三处点进去是同一个东西，用户分不清。现在：
/// - **这一页 = 账号本身的信息**（用户名 / 用户 ID / 邮箱 / 第三方绑定数 / 退出登录 / 注销账号），
///   是「我是谁、这个账号绑了什么、怎么离开」；
/// - **个人资料（`ProfileEditView`）= 我怎么被看见**（头像 / 名称 / 我的人设 / 用户状态）。
///
/// 所以这一页**刻意不出现**头像、名称编辑、人设编辑 —— 那三样都在「个人资料」里。
///
/// ## 数据来源
/// - 昵称 / 用户 ID / 会员：`GET /v1/me`（`uid` / `nickname` / `membership`），
///   本地登录邮箱用 `Session.email`；邮箱**一律打码**展示（`AccountMask.email`）。
/// - 第三方绑定数：`GET /v1/me/identities`，只数 `bound == true` 的行；点进去是绑定管理页。
/// - 注销账号：当前 App 没有对应接口（`grep 注销` 只有 4113「账号已注销」的错误码），
///   所以**禁用**并标「暂未开放」，不做假的成功。
struct AccountInfoView: View {
    @EnvironmentObject private var session: Session
    /// 自绘返回胶囊用。必须解析自**本页**（被 push 出来的那个视图），
    /// 拿上一层的 `dismiss` 只会 pop 上一层，点了没反应。
    @Environment(\.dismiss) private var dismiss

    /// `/v1/me` 解析结果
    @State private var nickname = ""
    @State private var uid = ""
    @State private var serverEmail = ""
    @State private var memberActive = false
    @State private var memberDays = 0
    @State private var loadFailed = false

    /// 第三方账号：右侧只显示「已绑定 N 个」，nil = 还没取到（显示「—」，不编 0）
    @State private var boundCount: Int? = nil
    @State private var identitiesNote = ""

    /// 退出登录二次确认
    @State private var showSignOut = false

    private let dangerRed = Color.hex(0xE5484D)

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: AE.groupGap) {
                groupTitle("账号")
                accountCard

                groupTitle("第三方")
                thirdPartyCard

                groupTitle("账号操作")
                actionCard

                if loadFailed {
                    Text("账号信息没取到（下拉可重试）。下面照旧显示本机登录邮箱，不编其它字段。")
                        .font(.ae(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }

                Text("这一页只管账号信息。头像、名称、我的人设、用户状态都在「个人资料」页。")
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary.opacity(0.85))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            // 底部安全区：最后一行要能滚到 home indicator 之上（40 会被吞掉一截）。
            .padding(.bottom, 48)
        }
        .background(Color.clear)
        // push 进来的二级页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        // 2026-12-14：和设置里其它二级页同一套顶栏 —— 自绘磨砂返回胶囊，
        // 不再靠系统导航栏的返回键（用户实测「有页面但退不出去」，就当成了没做）。
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                AEBackPill(title: "账号信息") { dismiss() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 6)
        }
        // 系统导航栏整条藏掉：否则会和自绘胶囊叠成两条顶栏。
        // 边缘右滑返回由 `AEPopGestureGate` 保着（SettingsView 的 NavigationStack 根上装的）。
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("账号信息")
        .navigationBarTitleDisplayMode(.inline)
        .hidesCapsuleDock()
        .task {
            await loadMe()
            await loadIdentities()
        }
        .refreshable {
            await loadMe()
            await loadIdentities()
        }
        // 退出登录：大动作，先问一句
        .alert("退出登录？", isPresented: $showSignOut) {
            Button("退出登录", role: .destructive) { session.signOut() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("退出后要重新用邮箱验证码登录才能继续聊天。本机聊天记录不会被删除。")
        }
    }

    // MARK: - 账号信息卡

    private var accountCard: some View {
        listCard {
            infoRow(icon: "person.fill", title: "用户名", value: nameText, mono: false)
            hairline
            infoRow(icon: "number", title: "用户 ID", value: uidText, mono: true)
            hairline
            infoRow(icon: "envelope.fill", title: "邮箱", value: emailText, mono: false)
            hairline
            infoRow(icon: "crown.fill", title: "账号类型", value: memberText, mono: false)
        }
    }

    private var nameText: String {
        nickname.isEmpty ? "—" : nickname
    }

    private var uidText: String {
        uid.isEmpty ? "—" : uid
    }

    /// 邮箱：本地登录邮箱优先，其次 `/v1/me` 下发的（服务端本来就脱敏），**统一再打一次码**，
    /// 避免明文全露。取不到就是「—」。
    private var emailText: String {
        let local = session.email.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = local.isEmpty ? serverEmail : local
        return raw.isEmpty ? "—" : AccountMask.email(raw)
    }

    private var memberText: String {
        guard memberActive else { return "普通用户" }
        return memberDays > 0 ? "会员 · 剩 \(memberDays) 天" : "会员"
    }

    // MARK: - 第三方账号（只显示数量，详情在下一页）

    private var thirdPartyCard: some View {
        listCard {
            NavigationLink {
                ThirdPartyAccountsPage()
                    .environmentObject(session)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "link")
                        .font(.ae(size: 17, weight: .regular))
                        .foregroundStyle(AE.accent)
                        .frame(width: 24, alignment: .leading)
                    Text("第三方账号")
                        .font(.ae(size: 15))
                        .foregroundStyle(AE.textPrimary)
                    Spacer(minLength: 8)
                    Text(boundText)
                        .font(.ae(size: 13))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.ae(size: 12, weight: .semibold))
                        .foregroundStyle(AE.textSecondary.opacity(0.42))
                        .padding(.leading, 2)
                }
                .frame(height: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !identitiesNote.isEmpty {
                hairline
                Text(identitiesNote)
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
            }
        }
    }

    private var boundText: String {
        guard let n = boundCount else { return "—" }
        return n > 0 ? "已绑定 \(n) 个" : "未绑定"
    }

    // MARK: - 账号操作（退出 / 注销）

    private var actionCard: some View {
        listCard {
            Button { showSignOut = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "power")
                        .font(.ae(size: 17, weight: .regular))
                        .foregroundStyle(dangerRed)
                        .frame(width: 24, alignment: .leading)
                    Text("退出登录")
                        .font(.ae(size: 15))
                        .foregroundStyle(dangerRed)
                    Spacer(minLength: 8)
                }
                .frame(height: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            hairline

            // 注销：没有接口 → 禁用 + 标注，绝不做假成功
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle.badge.xmark")
                    .font(.ae(size: 17, weight: .regular))
                    .foregroundStyle(dangerRed.opacity(0.45))
                    .frame(width: 24, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text("注销账号")
                        .font(.ae(size: 15))
                        .foregroundStyle(dangerRed.opacity(0.45))
                    Text("注销后数据不可恢复")
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary.opacity(0.8))
                }
                Spacer(minLength: 8)
                Text("暂未开放")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AE.textSecondary.opacity(0.12), in: Capsule())
            }
            .frame(height: 60)

            hairline

            Text("当前版本还没有开放注销入口（服务端没有注销接口）。真要注销请通过 App 内的客服 / QQ 群联系，由我们人工处理，避免「点了没反应」的假成功。")
                .font(.ae(size: 11))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 8)
        }
    }

    // MARK: - 组件

    private func infoRow(icon: String, title: String, value: String, mono: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.ae(size: 17, weight: .regular))
                .foregroundStyle(AE.accent)
                .frame(width: 24, alignment: .leading)
            Text(title)
                .font(.ae(size: 15))
                .foregroundStyle(AE.textPrimary)
            Spacer(minLength: 8)
            Text(value)
                .font(.ae(size: 13, weight: mono ? .regular : .regular,
                              design: mono ? .monospaced : .default))
                .foregroundStyle(AE.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(height: 52)
        .contentShape(Rectangle())
    }

    private func groupTitle(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 11.5, weight: .medium))
            .foregroundStyle(AE.textSecondary.opacity(0.75))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 4)
            .padding(.top, 4)
    }

    private func listCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .glassCard(cornerRadius: 16, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    private var hairline: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.14))
            .frame(height: 0.7)
            .padding(.leading, 36)
    }

    // MARK: - 加载

    private func loadMe() async {
        guard let token = session.token, !token.isEmpty else {
            await MainActor.run { loadFailed = false }
            return
        }
        do {
            let json = try await APIClient.me(token: token)
            var nick = (json["nickname"] as? String) ?? ""
            if nick.isEmpty {
                let d = (json["data"] as? [String: Any]) ?? json
                nick = (d["nickname"] as? String) ?? ""
            }
            var newUid = ""
            if let n = json["uid"] as? NSNumber { newUid = n.stringValue }
            else if let s = json["uid"] as? String { newUid = s }
            let mail = (json["email"] as? String) ?? ""
            var active = false
            var days = 0
            if let mm = json["membership"] as? [String: Any] {
                active = (mm["active"] as? Bool) ?? false
                days = (mm["days_left"] as? NSNumber)?.intValue ?? 0
            }
            await MainActor.run {
                nickname = nick
                uid = newUid
                serverEmail = mail
                memberActive = active
                memberDays = days
                loadFailed = false
            }
        } catch {
            // 账号状态类（4113/4114/4115）必须走统一登出，让用户看到真实原因
            await MainActor.run { _ = session.signOutIfAccountStatusBlocked(error) }
            await MainActor.run { loadFailed = true }
        }
    }

    private func loadIdentities() async {
        guard let token = session.token, !token.isEmpty else { return }
        do {
            let info = try await APIClient.identities(token: token)
            let n = info.platforms.filter { $0.bound }.count
            await MainActor.run {
                boundCount = n
                identitiesNote = ""
            }
        } catch {
            await MainActor.run {
                boundCount = nil
                identitiesNote = "第三方绑定状态没取到：\(error.localizedDescription)"
            }
        }
    }
}

// MARK: - 邮箱打码（全 App 一处，别各写一份）

enum AccountMask {
    /// `3113000000@qq.com` → `3113***@qq.com`。
    /// 已经带 `*`（服务端返回的就是脱敏串）就原样返回；`@` 前不足 4 位就只留 1 位再补 `***`。
    static func email(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains("*") else { return s }
        guard let at = s.firstIndex(of: "@") else {
            // 不是邮箱（可能是手机号 / 用户名）：中间打码
            if s.count <= 3 { return s }
            return String(s.prefix(3)) + "***"
        }
        let head = String(s[..<at])
        let domain = String(s[s.index(after: at)...])
        guard !head.isEmpty else { return s }
        let keep = String(head.prefix(min(4, head.count)))
        return "\(keep)***@\(domain)"
    }
}

// MARK: - 第三方账号（绑定管理页）

/// 「第三方账号」独立页（2026-12-12）。
///
/// 现状说明（如实写）：账号中心 `AccountCenterView` 里那块「第三方账号」是**内联**的
/// （`thirdPartyBlock`），工程里没有可 push 的独立页面。这里不重写绑定流程，只复用
/// 同一条接口链和同一套组件：
/// - 列表：`APIClient.identities(token:)`（`/v1/me/identities`）
/// - 解绑：`APIClient.unbindIdentity(provider:token:)`
/// - 绑定：`APIClient.socialBindStart(type:token:)` + `SocialWebAuth` + `IdentityBindCenter`
/// 行样式与账号中心保持一致，避免两个入口看起来像两个功能。
struct ThirdPartyAccountsPage: View {
    @EnvironmentObject private var session: Session
    @ObservedObject private var bindCenter = IdentityBindCenter.shared
    /// 自绘返回胶囊（同 `AccountInfoView`：必须本页解析，见那边的注释）。
    @Environment(\.dismiss) private var dismiss

    @State private var platforms: [APIClient.IdentityPlatform] = []
    @State private var loading = false
    @State private var errorText = ""
    @State private var pendingUnbind: APIClient.IdentityPlatform?
    @State private var workingKey = ""
    /// `ASWebAuthenticationSession` 必须强引用持有，否则 start() 后立刻释放。
    @State private var webAuth: SocialWebAuth?

    private let dangerRed = Color.hex(0xE5484D)

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                Text("绑定的第三方账号可以用来登录同一个 Aevis 账号；解绑后该方式不能再登录。")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)

                card {
                    if loading && platforms.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("正在获取绑定状态…")
                                .font(.ae(size: 13))
                                .foregroundStyle(AE.textSecondary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 54)
                    } else if platforms.isEmpty {
                        HStack(spacing: 10) {
                            Text(errorText.isEmpty ? "暂时没取到可管理的第三方账号" : errorText)
                                .font(.ae(size: 13))
                                .foregroundStyle(AE.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button("重试") { Task { await load() } }
                                .font(.ae(size: 13, weight: .medium))
                                .foregroundStyle(AE.accent)
                                .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                    } else {
                        ForEach(Array(platforms.enumerated()), id: \.element.id) { index, p in
                            if index > 0 { divider }
                            row(p)
                        }
                        if !errorText.isEmpty {
                            divider
                            Text(errorText)
                                .font(.ae(size: 11.5))
                                .foregroundStyle(dangerRed)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 48)
        }
        .background(Color.clear)
        .appBackground()
        // 2026-12-14：从「账号信息」再往里点进来的这一页同样换成自绘返回胶囊。
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                AEBackPill(title: "第三方账号") { dismiss() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 6)
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("第三方账号")
        .navigationBarTitleDisplayMode(.inline)
        .hidesCapsuleDock()
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: bindCenter.tick) { _ in Task { await load() } }
        .confirmationDialog(
            pendingUnbind.map { "解绑\($0.name)？" } ?? "解绑？",
            isPresented: Binding(
                get: { pendingUnbind != nil },
                set: { if !$0 { pendingUnbind = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingUnbind
        ) { p in
            Button("解绑\(p.name)", role: .destructive) { Task { await unbind(p) } }
            Button("取消", role: .cancel) { pendingUnbind = nil }
        } message: { p in
            Text("解绑后就不能再用\(p.name)登录这个账号了，其它已绑定方式不受影响。")
        }
    }

    // MARK: 行

    private func row(_ p: APIClient.IdentityPlatform) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon(p.key))
                .font(.ae(size: 16.5, weight: .medium))
                .foregroundStyle(AE.accent)
                .frame(width: 24, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name)
                    .font(.ae(size: 15.5))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                Text(subtitle(p))
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing(p)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 58)
    }

    private func subtitle(_ p: APIClient.IdentityPlatform) -> String {
        guard p.bound else { return p.canBind ? "未绑定" : "暂不支持绑定" }
        var parts: [String] = ["已绑定"]
        if !p.nickname.isEmpty { parts.append(p.nickname) }
        if !p.boundDate.isEmpty { parts.append(p.boundDate) }
        if !p.canUnbind { parts.append("唯一登录方式") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func trailing(_ p: APIClient.IdentityPlatform) -> some View {
        if p.bound {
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
        } else {
            Text("不可绑定")
                .font(.ae(size: 12.5))
                .foregroundStyle(AE.textSecondary)
        }
    }

    private func icon(_ key: String) -> String {
        switch key.lowercased() {
        case "huawei": return "antenna.radiowaves.left.and.right"
        case "xiaomi": return "circle.grid.2x2"
        default:       return LoginView.socialIcon(key)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.12))
            .frame(height: 0.7)
            .padding(.leading, 52)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.18)
            .shadow(color: AE.shadowColor, radius: 8, y: 3)
    }

    // MARK: 加载 / 解绑 / 绑定

    @MainActor
    private func load() async {
        guard let token = session.token, !token.isEmpty else { return }
        loading = true
        do {
            let result = try await APIClient.identities(token: token)
            platforms = result.platforms
            errorText = result.platforms.isEmpty ? "暂时没取到可管理的第三方账号" : ""
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }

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
            await load()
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
        // QQ 没有「已登录态加绑」链路（服务端 QQ 回调固定做登录），给指引而不是必然失败的请求
        guard p.key.lowercased() != "qq" else {
            AppGate.shared.toast = "QQ 请在登录页用「QQ」入口完成绑定"
            return
        }
        workingKey = p.key
        defer { workingKey = "" }
        do {
            let start = try await APIClient.socialBindStart(type: p.key, token: token)
            let raw = start.url.isEmpty ? start.qrcode : start.url
            guard !raw.isEmpty, let url = URL(string: raw) else {
                AppGate.shared.toast = "\(p.name)绑定地址无效，请稍后重试"
                return
            }
            let auth = webAuth ?? SocialWebAuth()
            webAuth = auth
            let started = auth.open(url: url) { cb, err in
                if let err {
                    let ns = err as NSError
                    if ns.code == ASWebAuthenticationSessionError.canceledLogin.rawValue { return }
                    AppGate.shared.toast = "\(p.name)绑定未完成：\(err.localizedDescription)"
                    return
                }
                guard let cb else {
                    AppGate.shared.toast = "\(p.name)绑定回调为空，请重试"
                    return
                }
                if !IdentityBindCenter.shared.handle(cb) {
                    AppGate.shared.toast = "\(p.name)绑定回调无法识别，请重试"
                }
            }
            if !started {
                AppGate.shared.toast = "无法打开授权页面，请检查 aevis:// 回调地址是否已注册"
            }
        } catch {
            AppGate.shared.toast = "\(p.name)绑定失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 本机占用统计（2026-12-12 新增）

/// 「存储设置」里的本机占用读数。
///
/// 用户原话：「储存设置里面的话呢，不止可以导出聊天记录，导出聊天数据，聊天导入数据，
/// 还要可以看到本机的人设、本机的媒体文件、本机一共聊了多少条消息、然后记忆文件。」
///
/// 四项数据**全部真读本机**，取不到就返回 nil + 原因，页面显示「—」，不写死 0：
/// - 人设 → `PersonaStore.all()`（`Documents/aevis-personas.json`）
/// - 媒体文件 → `Documents/aevis-imgcache/`（聊天图片 / 表情 / 远程头像缓存）+ `Documents/AevisProfileImages/`（形象图）
/// - 消息 → `LocalStore.exportAll()`（`Documents/convs.json`，按会话数行数）
/// - 记忆文件 → `Documents/u-<账号>/aevis-memory.json`（`MemoryLocalStore`：整理结果只存本机，
///   服务端只出算力）；还没整理过 → nil，页面显示「—」+ 原因。
enum LocalUsageStats {

    /// 一张本机文件（媒体列表用）
    struct FileItem: Identifiable {
        let dir: String
        let name: String
        let bytes: Int64
        var id: String { dir + "/" + name }
    }

    /// 一个会话的条数（消息列表用）
    struct ConvItem: Identifiable {
        let pid: String
        let title: String
        let msgs: Int
        var id: String { pid }
    }

    private static var fm: FileManager { FileManager.default }

    private static var docs: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    // MARK: 人设

    static func personas() -> [Persona] {
        PersonaStore.all()
    }

    // MARK: 媒体

    /// 聊天图片缓存目录（`ImageCache` 落盘位置，见 `LocalStoreExt.ImageCache.init`）
    private static var imageCacheDir: URL {
        docs.appendingPathComponent("aevis-imgcache", isDirectory: true)
    }

    /// 个人资料「形象图」目录（见 `ProfileEditView.galleryDir`）
    private static var profileImagesDir: URL {
        docs.appendingPathComponent("AevisProfileImages", isDirectory: true)
    }

    static func mediaFiles() -> [FileItem] {
        var out = files(in: imageCacheDir, label: "聊天图片", skipJSON: true)
        out += files(in: profileImagesDir, label: "形象图", skipJSON: true)
        return out.sorted { $0.bytes > $1.bytes }
    }

    /// 列目录里的普通文件；`skipJSON` 用来跳过 `aevis-urlindex.json` / `*.meta` 这类索引文件。
    private static func files(in dir: URL, label: String, skipJSON: Bool) -> [FileItem] {
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
        var out: [FileItem] = []
        for name in names {
            if skipJSON && (name.hasSuffix(".json") || name.hasSuffix(".meta")) { continue }
            let path = dir.appendingPathComponent(name).path
            guard let attrs = try? fm.attributesOfItem(atPath: path) else { continue }
            guard (attrs[.type] as? FileAttributeType) == .typeRegular else { continue }
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            out.append(FileItem(dir: label, name: name, bytes: size))
        }
        return out
    }

    // MARK: 消息

    static func conversations() -> [ConvItem] {
        let all = LocalStore.exportAll()
        return all.map { pid, rows in
            let title = LocalStore.displayName(pid, fallback: pid.isEmpty ? "角色" : pid)
            return ConvItem(pid: pid, title: title, msgs: rows.count)
        }
        .sorted { $0.msgs > $1.msgs }
    }

    static func totalMessages() -> Int {
        conversations().reduce(0) { $0 + $1.msgs }
    }

    // MARK: 记忆

    /// 记忆文件（本机）：`Documents/u-<账号>/aevis-memory.json`（`MemoryLocalStore` 落盘）。
    ///
    /// 2026-12-14 零砚：「记忆整理接口只是给它算力……只是存本地。」
    /// → 服务端不再存记忆正文，本机这份就是唯一一份，所以这里**真读文件**；
    /// 还没整理过 / 文件被清 → nil（页面继续显示「—」+ 原因）。
    static func memoryFiles() -> [FileItem]? {
        let url = AccountScope.file(MemoryLocalStore.fileName)
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular else { return nil }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return [FileItem(dir: "记忆", name: url.lastPathComponent, bytes: size)]
    }

    /// 记忆这一项的原因说明（页面上直接展示，避免用户以为是 bug）
    static var memoryNote: String {
        "记忆整理结果只保存在本机（Documents/u-<账号>/aevis-memory.json），服务端只出算力、不留正文，也不会上传云端"
    }

    // MARK: 格式化

    static func bytesText(_ b: Int64) -> String {
        guard b > 0 else { return "0 KB" }
        let kb = Double(b) / 1024
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        return String(format: "%.1f MB", kb / 1024)
    }

    static func bytesText(_ items: [FileItem]) -> String {
        bytesText(items.reduce(0) { $0 + $1.bytes })
    }
}

/// 存储详情页的四种列表
enum LocalStorageKind: String, Identifiable {
    case personas, media, messages, memory
    var id: String { rawValue }

    var title: String {
        switch self {
        case .personas: return "本机人设"
        case .media:    return "媒体文件"
        case .messages: return "聊天消息"
        case .memory:   return "记忆文件"
        }
    }

    var icon: String {
        switch self {
        case .personas: return "person.crop.circle"
        case .media:    return "photo.on.rectangle.angled"
        case .messages: return "bubble.left.and.bubble.right"
        case .memory:   return "brain"
        }
    }
}

/// 「本机占用」卡片：设置 → 存储配置 里的一块只读统计（2026-12-12）。
///
/// 每行都能点进去看到真实列表（人或文件），不是死行。
struct LocalStorageUsageCard: View {
    @State private var personaCount = 0
    @State private var media: [LocalUsageStats.FileItem] = []
    @State private var convs: [LocalUsageStats.ConvItem] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Image(systemName: "internaldrive")
                    .font(.ae(size: 15, weight: .regular))
                    .foregroundStyle(AE.accent)
                Text("本机占用")
                    .font(.ae(size: AE.sectionTitle, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 6)
                Text("只读统计")
                    .font(.ae(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(AE.textSecondary.opacity(0.12), in: Capsule())
            }

            VStack(spacing: 0) {
                row(.personas, value: "\(personaCount) 个")
                divider
                row(.media, value: "\(media.count) 个 · \(LocalUsageStats.bytesText(media))")
                divider
                row(.messages, value: "\(LocalUsageStats.totalMessages) 条 · \(convs.count) 个会话")
                divider
                row(.memory, value: LocalUsageStats.memoryFiles()
                    .map { "\($0.count) 个 · \(LocalUsageStats.bytesText($0))" } ?? "—")
                divider
                Text("记忆文件：\(LocalUsageStats.memoryNote)。")
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 8)
            }

            Text("统计的是这台手机上的真实文件（人设 / 聊天记录 / 图片缓存），不是云端数据；换机或重装后这些内容不跟着走。")
                .font(.ae(size: 11))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.20)
        .shadow(color: AE.shadowColor, radius: 8, y: 3)
        .onAppear(perform: refresh)
    }

    private func row(_ kind: LocalStorageKind, value: String) -> some View {
        NavigationLink {
            StorageDetailView(kind: kind)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: kind.icon)
                    .font(.ae(size: 17, weight: .regular))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .leading)
                Text(kind.title)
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

    private var divider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.14))
            .frame(height: 0.7)
            .padding(.leading, 36)
    }

    private func refresh() {
        personaCount = LocalUsageStats.personas().count
        media = LocalUsageStats.mediaFiles()
        convs = LocalUsageStats.conversations()
    }
}

/// 本机占用 → 具体列表（人设 / 媒体文件 / 会话条数 / 记忆说明）
struct StorageDetailView: View {
    let kind: LocalStorageKind
    /// 自绘返回胶囊（同 `AccountInfoView`）。
    @Environment(\.dismiss) private var dismiss

    @State private var personas: [Persona] = []
    @State private var files: [LocalUsageStats.FileItem] = []
    @State private var convs: [LocalUsageStats.ConvItem] = []

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                summary
                content
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 48)
        }
        .background(Color.clear)
        .appBackground()
        // 2026-12-14：同一套自绘顶栏（这一页也是 push 进来的二级页）。
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                AEBackPill(title: kind.title) { dismiss() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 6)
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .hidesCapsuleDock()
        .onAppear(perform: refresh)
    }

    private var summary: some View {
        HStack(spacing: 8) {
            Image(systemName: kind.icon)
                .font(.ae(size: 14))
                .foregroundStyle(AE.accent)
            Text(summaryText)
                .font(.ae(size: 12.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    private var summaryText: String {
        switch kind {
        case .personas:
            return "本机共 \(personas.count) 个人设（存在 Documents/aevis-personas.json）"
        case .media:
            return "本机共 \(files.count) 个图片文件，合计 \(LocalUsageStats.bytesText(files))（聊天图片缓存 + 形象图）"
        case .messages:
            let total = convs.reduce(0) { $0 + $1.msgs }
            return "本机共 \(convs.count) 个会话、\(total) 条消息（存在 Documents/convs.json）"
        case .memory:
            if let memo = LocalUsageStats.memoryFiles(), let f = memo.first {
                return "本机有 1 个记忆文件、\(LocalUsageStats.bytesText(memo))（存在 Documents/u-<账号>/\(f.name)）"
            }
            return "本机还没有记忆文件（在「角色设置 → 记忆中心」整理过才会有）"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .personas:
            if personas.isEmpty {
                emptyText("还没有本机人设。去聊天列表新建一个角色就会出现在这里。")
            } else {
                ForEach(personas) { p in
                    HStack(spacing: 12) {
                        PersonaAvatar(persona: p, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name.isEmpty ? "未命名角色" : p.name)
                                .font(.ae(size: 14.5))
                                .foregroundStyle(AE.textPrimary)
                                .lineLimit(1)
                            if !p.tagline.isEmpty {
                                Text(p.tagline)
                                    .font(.ae(size: 11))
                                    .foregroundStyle(AE.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 8)
                        Text(p.id)
                            .font(.ae(size: 10.5, design: .monospaced))
                            .foregroundStyle(AE.textSecondary.opacity(0.7))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 56)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(cornerRadius: 14, material: .regular, tintOpacity: 0.18)
                }
            }

        case .media:
            if files.isEmpty {
                emptyText("还没有缓存图片。聊天里收发的图片、表情会缓存在本机。")
            } else {
                ForEach(files.prefix(300)) { f in
                    HStack(spacing: 12) {
                        Image(systemName: "photo")
                            .font(.ae(size: 15))
                            .foregroundStyle(AE.accent)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.name)
                                .font(.ae(size: 12.5, design: .monospaced))
                                .foregroundStyle(AE.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(f.dir)
                                .font(.ae(size: 10.5))
                                .foregroundStyle(AE.textSecondary)
                        }
                        Spacer(minLength: 8)
                        Text(LocalUsageStats.bytesText(f.bytes))
                            .font(.ae(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 52)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(cornerRadius: 14, material: .regular, tintOpacity: 0.18)
                }
                if files.count > 300 {
                    Text("只列出最大的 300 个文件，其余 \(files.count - 300) 个未展开。")
                        .font(.ae(size: 11))
                        .foregroundStyle(AE.textSecondary)
                        .padding(.horizontal, 4)
                }
            }

        case .messages:
            if convs.isEmpty {
                emptyText("本机还没有聊天记录。")
            } else {
                ForEach(convs) { c in
                    HStack(spacing: 12) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.ae(size: 15))
                            .foregroundStyle(AE.accent)
                            .frame(width: 20)
                        Text(c.title)
                            .font(.ae(size: 14.5))
                            .foregroundStyle(AE.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(c.msgs) 条")
                            .font(.ae(size: 12))
                            .foregroundStyle(AE.textSecondary)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 50)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(cornerRadius: 14, material: .regular, tintOpacity: 0.18)
                }
            }

        case .memory:
            VStack(alignment: .leading, spacing: 8) {
                Text("记忆文件：" + (LocalUsageStats.memoryFiles() == nil ? "还没有整理过" : "在本机"))
                    .font(.ae(size: 14.5, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                Text(LocalUsageStats.memoryNote + "。想看记忆内容请进「角色设置 → 记忆中心」。")
                    .font(.ae(size: 12.5))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 16, material: .regular, tintOpacity: 0.18)
        }
    }

    private func emptyText(_ text: String) -> some View {
        Text(text)
            .font(.ae(size: 12.5))
            .foregroundStyle(AE.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .glassCard(cornerRadius: 16, material: .regular, tintOpacity: 0.18)
    }

    private func refresh() {
        switch kind {
        case .personas:
            personas = LocalUsageStats.personas()
        case .media:
            files = LocalUsageStats.mediaFiles()
        case .messages:
            convs = LocalUsageStats.conversations()
        case .memory:
            break
        }
    }
}
