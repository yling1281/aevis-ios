import SwiftUI
import PhotosUI
import UIKit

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
/// 入口：`SettingsView` 顶部品牌卡点击（sheet 呈现，自带「完成」关闭）。
struct AccountCenterView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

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

    /// 2.71：个人资料 / 头像 / 绑定邮箱 / 修改密码统一改成 NavigationStack push 二级页；
    /// 只有「选照片」「确认删除」这类小交互才保留系统弹层。
    @State private var showNicknameEdit = false
    @State private var showAvatarEdit = false
    @State private var showBindEmail = false
    @State private var showChangePassword = false

    private let dangerRed = Color.hex(0xE5484D)

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    headerCard

                    if loadFailed {
                        Text("账号信息暂时取不到，下拉可重试")
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    // 可点的账号/头像设置：都是完整二级页（push），不再用半屏弹窗。
                    groupBlock("账号") {
                        avatarRow
                        rowDivider
                        nicknameRow
                        rowDivider
                        bindEmailRow
                        rowDivider
                        changePasswordRow
                    }

                    groupBlock("系统") {
                        aboutRow
                    }

                    signOutButton
                        .padding(.top, 4)
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 40)
            }
            .background(Color.clear)
            .navigationTitle("账号中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(AE.accent)
                }
            }
            .task { await load() }
            .refreshable { await load() }
            // 完整二级页：昵称 / 头像 / 绑定邮箱 / 修改密码，全部 push，不用半屏弹窗。
            .navigationDestination(isPresented: $showNicknameEdit) {
                NicknameEditView(initial: info.nickname) {
                    Task { await load() }
                }
            }
            .navigationDestination(isPresented: $showAvatarEdit) {
                AvatarEditView {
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
            .navigationDestination(isPresented: $showChangePassword) {
                ChangePasswordView()
            }
        }
        .tint(AE.accent)
    }

    // MARK: - 顶部大卡

    private var headerCard: some View {
        HStack(spacing: 14) {
            avatarView
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Button { showNicknameEdit = true } label: {
                        HStack(spacing: 3) {
                            Text(displayName)
                                .font(.system(size: 20, weight: .bold, design: .rounded))
                                .foregroundStyle(AE.textPrimary)
                                .lineLimit(1)
                            Image(systemName: "pencil")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(AE.textSecondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("编辑昵称")
                    badge
                }
                Text("账号 \(accountText)")
                    .font(.system(size: 12.5))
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

    /// 头像：硬缓存（磁盘 + 条件请求 304），AsyncImage 会每次重新下载且断网就没了。
    private var avatarView: some View {
        Group {
            if let url = avatarURL {
                CachedRemoteImage(url: url, scope: "user:\(session.email)") {
                    avatarPlaceholder
                }
            } else {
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
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
    }

    private var badge: some View {
        HStack(spacing: 3.5) {
            Image(systemName: info.memberActive ? "crown.fill" : "person.fill")
                .font(.system(size: 8.5, weight: .bold))
            Text(badgeText)
                .font(.system(size: 10, weight: .bold))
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

    /// 「更换头像」行：push 一个完整二级页；相册选择只作为页内的小交互。
    private var avatarRow: some View {
        Button { showAvatarEdit = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                Text("修改头像")
                    .font(.system(size: 15.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.45))
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("修改头像")
    }

    /// 「个人资料」行：与头像同款，push 昵称编辑二级页。
    private var nicknameRow: some View {
        Button { showNicknameEdit = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.text.rectangle")
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                Text("个人资料")
                    .font(.system(size: 15.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.45))
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("个人资料")
    }

    /// 「绑定邮箱」入口：已绑过显示当前邮箱（脱敏），可进二级页换绑。
    private var bindEmailRow: some View {
        Button { showBindEmail = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "envelope.circle")
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text("绑定邮箱")
                        .font(.system(size: 15.5))
                        .foregroundStyle(AE.textPrimary)
                    if !info.email.isEmpty {
                        Text("已绑定 \(maskedEmail(info.email))")
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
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
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                Text("修改密码")
                    .font(.system(size: 15.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AE.textSecondary.opacity(0.45))
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("修改密码")
    }

    // MARK: - 分组（只读信息，不带可点感）

    @ViewBuilder
    private func groupBlock<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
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
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24, alignment: .center)
                Text("关于")
                    .font(.system(size: 15.5))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Text(versionText)
                    .font(.system(size: 13))
                    .foregroundStyle(AE.textSecondary)
                    .monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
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
                    .font(.system(size: 15, weight: .semibold))
                Text("退出登录")
                    .font(.system(size: 15.5, weight: .medium))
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

    /// 头像地址：服务端可能下发相对路径（`/static/...`），补成绝对地址。
    private var avatarURL: URL? {
        let path = info.avatar
        guard !path.isEmpty else { return nil }
        if path.hasPrefix("http") { return URL(string: path) }
        if path.hasPrefix("/") { return URL(string: APIClient.base + path) }
        return URL(string: path)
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

// MARK: - 个人资料 / 头像（2.71：完整二级页，push 进入）

/// 个人资料：只改昵称，字段与保存接口沿用原来的 `POST /v1/me/profile`。
struct NicknameEditView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss
    let initial: String
    let onSaved: () -> Void

    @State private var nickname = ""
    @State private var tip = ""
    @State private var busy = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("昵称")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(AE.textPrimary)
                    Text("昵称会显示在聊天和账号中心，修改后立刻生效。")
                        .font(.system(size: 13))
                        .foregroundStyle(AE.textSecondary)
                }
                TextField("新的昵称", text: $nickname)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .foregroundStyle(AE.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                if !tip.isEmpty {
                    Text(tip)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.hex(0xE5484D))
                }
                Button {
                    Task { await save() }
                } label: {
                    Text(busy ? "保存中…" : "保存")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(canSave ? Color.white : AE.textSecondary)
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(canSave ? AE.accentDeep : AE.accentSoft)
                        )
                }
                .buttonStyle(AevisPressStyle(scale: 0.98))
                .disabled(!canSave)
            }
            .padding(20)
        }
        .background(Color.paper.ignoresSafeArea())
        .navigationTitle("个人资料")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if nickname.isEmpty { nickname = initial } }
    }

    private var canSave: Bool {
        !busy && !nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @MainActor
    private func save() async {
        guard let token = session.token, !token.isEmpty else {
            tip = APIError.userFacingMessage(code: 4401)
            return
        }
        let name = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await APIClient.updateProfile(token: token, nickname: name)
            dismiss()
            onSaved()
        } catch {
            tip = "保存失败：\(error.localizedDescription)"
        }
    }
}

/// 修改头像：完整二级页，页内 PhotosPicker 只负责选图（系统小交互，不是半屏业务弹窗）。
/// 上传继续走 `/v1/media` → `POST /v1/me/profile` → `Session.applyAvatar`。
struct AvatarEditView: View {
    @EnvironmentObject private var session: Session
    let onUpdated: () -> Void

    @State private var pickerItem: PhotosPickerItem?
    @State private var busy = false
    @State private var tip = ""

    private var avatarURL: URL? {
        let path = session.avatar
        guard !path.isEmpty else { return nil }
        if path.hasPrefix("http") { return URL(string: path) }
        if path.hasPrefix("/") { return URL(string: APIClient.base + path) }
        return URL(string: path)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Spacer(minLength: 0)
                    Group {
                        if let url = avatarURL {
                            CachedRemoteImage(url: url, scope: "user:\(session.email)") {
                                placeholder
                            }
                        } else {
                            placeholder
                        }
                    }
                    .frame(width: 132, height: 132)
                    .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
                    Spacer(minLength: 0)
                }
                Text("选一张清晰的正面照片，上传后会自动压缩到长边 512 像素。")
                    .font(.system(size: 13))
                    .foregroundStyle(AE.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                    HStack(spacing: 8) {
                        if busy { ProgressView().controlSize(.small) }
                        Image(systemName: "photo")
                        Text(busy ? "上传中…" : "从相册选择")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(busy ? AE.textSecondary : Color.white)
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(busy ? AE.accentSoft : AE.accentDeep)
                    )
                }
                .buttonStyle(AevisPressStyle(scale: 0.98))
                .disabled(busy)

                if !tip.isEmpty {
                    Text(tip)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.hex(0xE5484D))
                }
            }
            .padding(20)
        }
        .background(Color.paper.ignoresSafeArea())
        .navigationTitle("修改头像")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            Task { await upload(item) }
        }
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [AE.accentLift, AE.accentDeep],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "person.fill")
                .font(.system(size: 44))
                .foregroundStyle(.white)
        }
    }

    @MainActor
    private func upload(_ item: PhotosPickerItem) async {
        guard let token = session.token, !token.isEmpty else {
            tip = "登录状态已失效，请重新登录"
            pickerItem = nil
            return
        }
        busy = true
        defer { busy = false; pickerItem = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let raw = UIImage(data: data) else {
                throw NSError(domain: "aevis.avatar", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "这张图片读不出来，换一张试试。"])
            }
            guard let jpg = Self.downscaled(raw, maxSide: 512)
                .jpegData(compressionQuality: 0.85) else {
                throw NSError(domain: "aevis.avatar", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "图片压缩失败，换一张试试。"])
            }
            let path = try await APIClient.uploadImage(
                token: token, data: jpg, filename: "avatar.jpg")
            _ = try await APIClient.updateProfile(token: token, avatar: path)
            session.applyAvatar(Self.cacheBusted(path))
            onUpdated()
        } catch {
            tip = error.localizedDescription
        }
    }

    /// CDN / URLCache 按 URL 缓存：路径不变时必须拼时间戳，否则用户看到旧头像。
    private static func cacheBusted(_ path: String) -> String {
        let t = Int(Date().timeIntervalSince1970)
        return path.contains("?") ? path + "&t=\(t)" : path + "?t=\(t)"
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
                    .font(.system(size: 13))
                    .foregroundStyle(AE.textSecondary)

                VStack(alignment: .leading, spacing: 12) {
                    secureField("当前密码", $oldPassword, .old, "输入现在的密码")
                    secureField("新密码（至少 8 位）", $newPassword, .new, "至少 8 位")
                    secureField("确认新密码", $confirmPassword, .confirm, "再输入一次新密码")
                }

                if !tip.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.circle")
                            .font(.system(size: 12, weight: .medium))
                        Text(tip)
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Color.hex(0xE5484D))
                }

                Button {
                    Task { await save() }
                } label: {
                    Text(busy ? "提交中…" : "确认修改")
                        .font(.system(size: 15, weight: .semibold))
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
        .background(Color.paper.ignoresSafeArea())
        .navigationTitle("修改密码")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 一个带标题的密码框（SecureField，不设 textContentType 以免系统强密码气泡遮挡）
    private func secureField(
        _ label: String, _ text: Binding<String>, _ field: Field, _ placeholder: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AE.textSecondary)
            SecureField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(AE.textPrimary)
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
struct AboutView: View {
    @EnvironmentObject private var session: Session

    @State private var memberDays: Int? = nil
    @State private var doc: AgreementContentStore.Name? = nil
    @State private var showSDK = false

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
                        .font(.system(size: 20, weight: .bold, design: .rounded))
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
                    docRow("第三方 SDK 清单", "shippingbox") { showSDK = true }
                }

                Text("Aevis \(version) · build \(build)")
                    .font(.system(size: 11))
                    .foregroundStyle(AE.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 4)

                card("联系我们") {
                    Link(destination: URL(string: "https://aevis.cn")!) {
                        HStack(spacing: 10) {
                            Image(systemName: "globe").font(.system(size: 14))
                                .foregroundStyle(AE.accent).frame(width: 24)
                            Text("官网 aevis.cn")
                                .font(.system(size: 14)).foregroundStyle(AE.textPrimary)
                            Spacer(minLength: 8)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 11)).foregroundStyle(AE.textSecondary)
                        }
                        .padding(.horizontal, 14).frame(height: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    divider
                    infoRow("客服 QQ", "3951214172")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 40)
        }
        .background(Color.paper)
        .hidesCapsuleDock()
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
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

    private var sdkSheet: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("本 App 只使用 Apple 系统框架，不接入第三方广告、统计、社交 SDK，也不采集 IDFA。")
                        .font(.system(size: 13.5))
                        .foregroundStyle(AE.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("使用到的系统框架")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(AE.textSecondary)
                    ForEach(["WebKit（协议与隐私政策渲染）",
                             "AVFoundation / Speech（语音输入）",
                             "CoreImage（生成二维码）",
                             "CoreLocation（天气定位，可拒绝）",
                             "CryptoKit（本地缓存完整性校验）",
                             "UserNotifications（消息提醒，可关闭）"], id: \.self) { s in
                        Text("· " + s)
                            .font(.system(size: 13))
                            .foregroundStyle(AE.textPrimary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
            .navigationTitle("第三方 SDK 清单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showSDK = false }
                }
            }
        }
    }

    private func card<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(AE.textSecondary)
                .padding(.leading, 4)
            VStack(spacing: 0) { content() }
                .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.18)
        }
    }

    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack(spacing: 12) {
            Text(k).font(.system(size: 14)).foregroundStyle(AE.textSecondary)
            Spacer(minLength: 8)
            Text(v)
                .font(.system(size: 13.5))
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
                    .font(.system(size: 14))
                    .foregroundStyle(AE.accent)
                    .frame(width: 24)
                Text(title).font(.system(size: 14)).foregroundStyle(AE.textPrimary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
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
