import SwiftUI
import UIKit

// MARK: - 切换账号的跨页信号
//
/// 「我的设置」→「账号」里点**切换账号**：先退出登录，再发这个信号，
/// 由 `MusicCloudBrowser`（网易云内容页的宿主）收到后关掉「我的设置」并弹出登录面板。
///
/// ⚠️ 本页只负责「退出 + 发信号 + 关自己」，**不自己弹登录面板**：
/// 登录面板（`NeteaseLoginSheet`）挂在内容页上，本页是 `fullScreenCover` 里的一层，
/// 在这里再叠一个 sheet 会在关闭时两层一起收，视觉上像「闪一下又回到原点」。
enum NeteaseAccountSwitch {
    static let requested = Notification.Name("aevisNeteaseSwitchAccount")
}

// MARK: - 账号详情
//
/// 用户原话（2026-12-13）：「点击右上角的头像，进入个人的"我的设置"…**再次点击头像**，
/// 可以看到账号的具体信息，并支持退出登录和切换账号等操作。」
///
/// 所以本页是「我的设置」之上再一层的账号详情：大头像 + 昵称 + 等级/VIP → 信息列表
/// （ID / 关注 / 粉丝 / 累计听歌）→ 底部「退出登录」+「切换账号」。
///
/// 三条原则：
/// 1. 背景一律 `.background { … }`，**不能**当 `ZStack` 兄弟节点（`AppBackground()` 自带
///    `ignoresSafeArea()`，做兄弟会把这页撑高 ~90pt，2.97 那次事故）。
/// 2. **拿不到的项整行不显示**，绝不拿 0 冒充（接口缺字段时解出来就是 0）。
/// 3. 网易云接口失败只降级成本地已缓存的信息（昵称 / 头像 / uid），不弹错、不拦人。
struct NeteaseAccountView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var session = NeteaseSession.shared

    /// 已退出登录 → 让上层把「我的设置」也一起关掉
    var onSignedOut: () -> Void

    @State private var detail: NeteaseUserDetail?
    @State private var avatarImage: UIImage?
    @State private var loading = true
    @State private var toast = ""
    @State private var confirmSignOut = false
    @State private var confirmSwitch = false

    /// 危险动作的语义色（浅色深红 / 深色提亮，别用纯 `.red`，夜间刺眼）
    private let dangerTint = Color.adaptive(dark: Color.hex(0xFF8B80), light: Color.hex(0xC93A2E))

    // MARK: 取数

    private var displayName: String {
        let raw = (detail?.nickname.isEmpty == false) ? (detail?.nickname ?? "") : session.nickname
        return raw.isEmpty ? "网易云用户" : raw
    }

    private var uidText: String {
        let trimmed = ((detail?.uid.isEmpty == false) ? (detail?.uid ?? "") : session.uid)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed
    }

    private var level: Int { detail?.level ?? 0 }
    private var isVip: Bool { detail?.isVip ?? false }

    /// 只放**真的拿到了**的项：`detail == nil` 时一条 stat 都不显示，值为 0 也当没拿到
    private var infoRows: [(title: String, value: String, copyable: Bool)] {
        var out: [(title: String, value: String, copyable: Bool)] = []
        if !uidText.isEmpty {
            out.append((title: "网易云 ID", value: uidText, copyable: true))
        }
        if let d = detail {
            if d.follows > 0 { out.append((title: "关注", value: Self.countText(d.follows), copyable: false)) }
            if d.fans > 0 { out.append((title: "粉丝", value: Self.countText(d.fans), copyable: false)) }
            if d.listenSongs > 0 {
                out.append((title: "累计听歌", value: Self.countText(d.listenSongs), copyable: false))
            }
        }
        return out
    }

    /// `1.2 万` / `1.3 亿`（累计听歌常年五位数，原样打出来会把行挤爆）
    private static func countText(_ value: Int) -> String {
        if value >= 100_000_000 { return String(format: "%.1f 亿", Double(value) / 100_000_000) }
        if value >= 10_000 { return String(format: "%.1f 万", Double(value) / 10_000) }
        return "\(value)"
    }

    // MARK: body

    var body: some View {
        VStack(spacing: 0) {
            header

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    profileBlock
                    infoCard
                    actions
                    Text("退出后回到游客态：搜索和免费曲照常能听，会员曲会变灰。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(AE.textSecondary.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 36)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // ⚠️ 必须 `.background`：`AppBackground()` 自带 ignoresSafeArea，当 ZStack 兄弟节点会撑爆布局
        .background { AppBackground().ignoresSafeArea() }
        .aeEdgeSwipeBack { dismiss() }
        .overlay(alignment: .bottom) { toastView }
        .task { await load() }
        .task(id: session.avatar) { await loadAvatar() }
    }

    // MARK: 顶栏

    private var header: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(AE.textPrimary.opacity(0.06)))
                    .overlay(Circle().stroke(AE.textSecondary.opacity(0.14), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Text("账号")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(AE.textPrimary)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }

    // MARK: 账号头部

    private var profileBlock: some View {
        VStack(spacing: 10) {
            avatarView

            Text(displayName)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 12)

            if level > 0 || isVip {
                HStack(spacing: 6) {
                    if level > 0 {
                        Text("Lv.\(level)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(AE.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(AE.accent.opacity(0.14)))
                    }
                    if isVip {
                        Text("VIP")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.hex(0xB8860B))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(Color.hex(0xF2E2A8).opacity(0.55)))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    // MARK: 头像

    /// 头像地址：网易云给的是 `http://`，ATS 不放行明文，统一补成 `https://`
    private var avatarURL: URL? {
        var s = ((detail?.avatar.isEmpty == false) ? (detail?.avatar ?? "") : session.avatar)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("http://") { s = "https://" + s.dropFirst("http://".count) }
        return URL(string: s)
    }

    private var avatarView: some View {
        Group {
            if let avatarImage {
                Image(uiImage: avatarImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Text(String(displayName.first ?? "网"))
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(AE.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AE.accent.opacity(0.14))
            }
        }
        .frame(width: 84, height: 84)
        .clipShape(Circle())
        .overlay(Circle().stroke(AE.textSecondary.opacity(0.16), lineWidth: 0.8))
    }

    @MainActor
    private func loadAvatar() async {
        // 拿不到地址就保持当前画面（退出登录会清空 session.avatar，别把头像闪成白块）
        guard let url = avatarURL else { return }
        // 和「我的设置」/封面同一套缓存（内存 → 磁盘 → 网络）
        let key = "ncavatar-" + MusicArtworkCache.urlKey(url)
        let image = await MusicArtworkCache.shared.image(for: key, url: url, maxPixel: 252)
        if let image { avatarImage = image }
    }

    // MARK: 信息列表

    /// 列表内容（`infoRows` 的定名副本：`ViewBuilder` 里不写 `let`，避免老版本 Swift 报错）
    private var infoItems: [(title: String, value: String, copyable: Bool)] { infoRows }

    private var infoCard: some View {
        VStack(spacing: 0) {
            if infoItems.isEmpty {
                HStack(spacing: 8) {
                    if loading { ProgressView().controlSize(.mini) }
                    Text(loading ? "正在同步账号信息…" : "这次没拿到更多账号信息")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 56)
            } else {
                ForEach(Array(infoItems.enumerated()), id: \.offset) { index, row in
                    infoRow(row)
                    if index < infoItems.count - 1 {
                        Rectangle()
                            .fill(AE.textSecondary.opacity(0.10))
                            .frame(height: 0.5)
                            .padding(.leading, 14)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .glassSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous),
                      material: .ultraThinMaterial)
    }

    private func infoRow(_ row: (title: String, value: String, copyable: Bool)) -> some View {
        Button {
            guard row.copyable else { return }
            copyToPasteboard(row.value)
        } label: {
            HStack(spacing: 10) {
                Text(row.title)
                    .font(.system(size: 14))
                    .foregroundStyle(AE.textSecondary)

                Spacer(minLength: 8)

                Text(row.value)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if row.copyable {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AE.textSecondary.opacity(0.7))
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 不用 `.disabled`：那会让非可复制的行整行变灰，这里只在 action 里 no-op
        .accessibilityLabel(row.copyable ? "\(row.title) \(row.value)，点击复制" : "\(row.title) \(row.value)")
    }

    private func copyToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
        withAnimation(.easeOut(duration: 0.18)) { toast = "已复制" }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            withAnimation(.easeOut(duration: 0.2)) { toast = "" }
        }
    }

    private var toastView: some View {
        Group {
            if !toast.isEmpty {
                Text(toast)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassSurface(in: Capsule(), material: .ultraThinMaterial)
                    .padding(.bottom, 26)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: 底部动作

    private var actions: some View {
        VStack(spacing: 10) {
            signOutButton
            switchButton
        }
        .padding(.top, 4)
    }

    private var signOutButton: some View {
        Button {
            confirmSignOut = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(.system(size: 13, weight: .semibold))
                Text("退出登录")
                    .font(.system(size: 14.5, weight: .semibold))
            }
            .foregroundStyle(dangerTint)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(dangerTint.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(dangerTint.opacity(0.28), lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(AevisPressStyle(scale: 0.98))
        .accessibilityLabel("退出网易云登录")
        .confirmationDialog("退出网易云登录？", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                session.signOut()
                // 上层（我的设置）跟着一起关：登录态没了，那一页也没内容可看
                onSignedOut()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后回到游客态：搜索和免费曲照常能听，会员曲会变灰。")
        }
    }

    private var switchButton: some View {
        Button {
            confirmSwitch = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 13, weight: .semibold))
                Text("切换账号")
                    .font(.system(size: 14.5, weight: .semibold))
            }
            .foregroundStyle(AE.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(AE.textPrimary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(AE.textSecondary.opacity(0.22), lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(AevisPressStyle(scale: 0.98))
        .accessibilityLabel("切换网易云账号")
        .confirmationDialog("切换账号？", isPresented: $confirmSwitch, titleVisibility: .visible) {
            Button("退出并切换") {
                session.signOut()
                // 先发信号（上层据此自己关「我的设置」并弹登录面板），再关本页
                NotificationCenter.default.post(name: NeteaseAccountSwitch.requested, object: nil)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会先退出当前网易云账号，然后回到登录入口重新登录。")
        }
    }

    // MARK: 数据

    @MainActor
    private func load(force: Bool = false) async {
        guard session.loggedIn else {
            loading = false
            return
        }
        if !force, detail != nil {
            loading = false
            return
        }
        let uid = session.uid.isEmpty ? (detail?.uid ?? "") : session.uid
        guard !uid.isEmpty else {
            loading = false
            return
        }
        loading = true
        detail = try? await NeteaseAPI.userDetail(uid: uid)
        loading = false
        // 详情里的头像地址才是最新的（本地缓存的那个可能是登录时的旧图）
        await loadAvatar()
    }
}
