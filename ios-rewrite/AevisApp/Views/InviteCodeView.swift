import SwiftUI
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// 我的邀请码（活动中心 → 「我的邀请码」）。
///
/// **码只有一个来源**：`GET /v1/growth/promo`（带 Bearer）的 `code` 字段 ——
/// 后端一人一码、惰性生成后永不改变。客户端**绝不**本地随机生成、绝不拼假码。
///
/// 这里比 `InviteView` 多一块**二维码**：用 CoreImage 在本地把「分享链接」画成二维码
/// （码本身仍然来自服务器，二维码只是它的一个载体，扫出来就是 `inviteLink`）。
/// 生成失败就整块不渲染 —— 不显示裂图、不显示空框。
///
/// 分享链接基址来自 `GET /v1/growth/config` 的 `inviteBaseUrl`；
/// **code 为空时直接禁用复制/分享**，不会拼出 `https://aevis.cn/i/` 这种空码链接。
struct InviteCodeView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    @State private var code = ""
    @State private var invited = 0
    @State private var earned = 0
    @State private var rewardPerInvite = 0
    @State private var newcomerGift = 0
    @State private var maxReward = 0
    @State private var baseURL = ""
    @State private var loading: Bool = false
    @State private var loaded: Bool = false
    @State private var errorText = ""
    @State private var toast = ""
    @State private var qrImage: UIImage? = nil

    private var isLoggedIn: Bool {
        !(session.token ?? "").isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    if !isLoggedIn {
                        loginCard
                    } else {
                        if !errorText.isEmpty { errorCard }
                        codeCard
                        statsCard
                        noteCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
        }
        .background(Color.clear)
        .appBackground()
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
        .overlay(alignment: .bottom) { toastBar }
        .task { await load() }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 2) {
            Button { dismiss() } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left")
                        .font(.ae(size: 17, weight: .semibold))
                    Text("我的邀请码")
                        .font(.ae(size: 16, weight: .semibold))
                }
                .foregroundStyle(AE.textPrimary)
                .frame(minWidth: 64, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")

            Spacer(minLength: 0)

            Button { Task { await load() } } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.ae(size: 14, weight: .medium))
                    .foregroundStyle(AE.textSecondary)
                    .frame(width: 44, height: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(loading)
            .accessibilityLabel("刷新")
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    // MARK: - 未登录

    private var loginCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .font(.ae(size: 24))
                .foregroundStyle(AE.textSecondary)
            Text("登录后才能看到邀请码")
                .font(.ae(size: 14, weight: .medium))
                .foregroundStyle(AE.textPrimary)
            Text("邀请码跟着账号走，登录后才有属于你的那一个")
                .font(.ae(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .glassSurface(cornerRadius: 18)
    }

    private var errorCard: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.ae(size: 11))
                .foregroundStyle(AE.warm)
            Text(errorText)
                .font(.ae(size: 11.5))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(AE.warm.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 码 + 二维码

    private var codeCard: some View {
        VStack(spacing: 12) {
            if loading && code.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(height: 52)
            } else if code.isEmpty {
                Text("—")
                    .font(.ae(size: 32, weight: .bold, design: .monospaced))
                    .foregroundStyle(AE.textSecondary)
                    .frame(height: 52)
                Text("邀请码暂时取不到，点右上角刷新")
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
            } else {
                // 2026-12-13：对外统一带 `AEVIS-` 前缀（服务端仍只存 6 位原始码）。
                // 12 个字符放不进 34pt，降到 30pt + 收窄字距 + 自动缩放，窄屏也不折行。
                Text(GrowthAPI.displayPromoCode(code))
                    .font(.ae(size: 30, weight: .bold, design: .monospaced))
                    .foregroundStyle(AE.textPrimary)
                    .tracking(2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .textSelection(.enabled)
                    .frame(height: 52)
                Text("一个账号一个码，不会改变")
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
            }

            // 生成失败（或还没加载出来）就整块不渲染：宁可少一块，也不给裂图。
            if let qrImage {
                Image(uiImage: qrImage)
                    .interpolation(.none)   // 二维码不能平滑插值，否则放大即糊、扫不出来
                    .resizable()
                    .frame(width: 220, height: 220)
                    .padding(10)
                    // 二维码必须白底才扫得动（唯一的白底例外，深浅模式都一样）。
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.top, 2)
                    .accessibilityLabel("邀请二维码")

                Text("让对方扫码打开分享链接")
                    .font(.ae(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
            }

            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = shareText
                    showToast("邀请链接已复制")
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc")
                            .font(.ae(size: 13, weight: .medium))
                        Text("复制")
                            .font(.ae(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(AE.accentDeep, in: Capsule())
                    .opacity(code.isEmpty ? 0.45 : 1)
                }
                .buttonStyle(.plain)
                .disabled(code.isEmpty)

                if code.isEmpty {
                    disabledShareLabel
                } else {
                    ShareLink(item: shareText) {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.ae(size: 13, weight: .medium))
                            Text("分享")
                                .font(.ae(size: 14, weight: .semibold))
                        }
                        .foregroundStyle(AE.accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(AE.accentSoft, in: Capsule())
                    }
                }
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .glassSurface(cornerRadius: 18)
    }

    private var disabledShareLabel: some View {
        HStack(spacing: 5) {
            Image(systemName: "square.and.arrow.up")
                .font(.ae(size: 13, weight: .medium))
            Text("分享")
                .font(.ae(size: 14, weight: .semibold))
        }
        .foregroundStyle(AE.textSecondary)
        .frame(maxWidth: .infinity)
        .frame(height: 42)
        .background(AE.accentSoft, in: Capsule())
        .opacity(0.5)
    }

    // MARK: - 战绩

    private var statsCard: some View {
        Group {
            if loaded {
                statsBody
            } else {
                statsBody.redacted(reason: .placeholder)
            }
        }
        .padding(.horizontal, 14)
        .glassSurface(cornerRadius: 16)
    }

    private var statsBody: some View {
        VStack(spacing: 0) {
            statRow("已邀请", "\(invited) 人", "person.2.fill")
            divider
            statRow("已获得", "\(earned) 墨点", "drop.fill")
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.12))
            .frame(height: 1)
    }

    private func statRow(_ title: String, _ value: String, _ icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.ae(size: 13))
                .foregroundStyle(AE.textSecondary)
                .frame(width: 20, alignment: .center)
            Text(title)
                .font(.ae(size: 13))
                .foregroundStyle(AE.textSecondary)
            Spacer(minLength: 0)
            Text(value)
                .font(.ae(size: 15, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
        }
        .frame(height: 46)
    }

    private var noteCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(inviteRuleText)
            Text("宣传投稿经人工审核通过后发放，每条最高奖励 \(capPoints) 墨点。")
            // 对方是谁不重要，关键是两种写法后端都认 —— 所以粘贴时不要求用户删前缀。
            Text("对方填 AEVIS-XXXXXX 或直接填 XXXXXX 都可以。")
            Text("新用户注册时填这个码，你得墨点，对方也有见面礼；一个账号只能被邀请一次。")
        }
        .font(.ae(size: 11.5))
        .foregroundStyle(AE.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// 宣传投稿的单笔硬上限（后端 `admin_submission_review` 的硬上限，服务端未下发字段）。
    /// 将来后端下发 `maxRewardPoints`，`PromoInfo.maxRewardPoints` 会自动优先，这里只是兜底。
    private let maxSubmissionPoints = 1000

    private var capPoints: Int {
        maxReward > 0 ? maxReward : maxSubmissionPoints
    }

    /// 奖励数字**全部取自接口**（`rewardPerInvite` / `newcomerGift`），一个都不写死。
    private var inviteRuleText: String {
        if rewardPerInvite > 0 && newcomerGift > 0 {
            return "每邀请一位新用户，你得 \(rewardPerInvite) 墨点，对方得 \(newcomerGift) 墨点。"
        }
        if rewardPerInvite > 0 {
            return "每邀请一位新用户，你得 \(rewardPerInvite) 墨点。"
        }
        return "邀请奖励以服务端配置为准。"
    }

    // MARK: - toast

    private var toastBar: some View {
        Group {
            if !toast.isEmpty {
                Text(toast)
                    .font(.ae(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(AE.accentDeep.opacity(0.92), in: Capsule())
                    .padding(.bottom, 18)
            }
        }
    }

    private func showToast(_ text: String) {
        withAnimation { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run { withAnimation { toast = "" } }
        }
    }

    // MARK: - 链接

    private var shareText: String {
        guard !code.isEmpty else { return "" }
        return "我在用 Aevis，注册时填我的邀请码 \(GrowthAPI.displayPromoCode(code)) 就能拿墨点见面礼：\(inviteLink) #Aevis"
    }

    private var inviteLink: String {
        // 2026-12-13：链接里用**归一后的原始码**（不带前缀），码为空则空串（按钮已禁用）。
        // 绝不拼出只有域名没有码的假链接。
        let core = GrowthAPI.normalizedPromoCode(code)
        guard !core.isEmpty else { return "" }
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { return "https://aevis.cn/i/" + core }
        if base.contains("<code>") {
            return base.replacingOccurrences(of: "<code>", with: core)
        }
        if base.hasSuffix("/") { return base + core }
        if base.contains("{code}") {
            return base.replacingOccurrences(of: "{code}", with: core)
        }
        return base + "/" + core
    }

    // MARK: - 二维码

    /// 本地把分享链接画成二维码。返回 nil = 生成失败 → 调用方整块不显示。
    private func makeQRImage(_ text: String) -> UIImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        // 先放大约 12 倍再交给 SwiftUI 用 `interpolation(.none)` 缩到 220pt：
        // 原始位图只有 25px 左右，直接缩放会被平滑成一团灰块。
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let context = CIContext(options: nil)
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    // MARK: - 数据

    @MainActor
    private func load() async {
        guard let token = session.token, !token.isEmpty else {
            // 未登录不发请求（后端会 401，白白刷一条错误出来）。
            loaded = true
            qrImage = nil
            return
        }
        loading = true
        errorText = ""
        do {
            let json = try await APIClient.request("/v1/growth/promo", token: token)
            // 字段解析统一走 GrowthAPI.parsePromo（与 InviteView / 活动规则页同一口径），
            // 这里只额外负责把错误文案讲清楚。
            let info = GrowthAPI.parsePromo(json)
            code = info.code
            invited = info.inviteCount
            earned = info.earnedPoints
            rewardPerInvite = info.rewardPerInvite
            newcomerGift = info.newcomerGift
            maxReward = info.maxRewardPoints
            if code.isEmpty { errorText = "服务端没有返回邀请码，稍后再试" }
        } catch {
            let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            errorText = text.isEmpty ? "邀请码读取失败，稍后再试" : text
        }
        loading = false
        loaded = true

        // 分享基址：没下发就退回默认域名（与 InviteView 同口径）。
        if let cfg = await GrowthAPI.config(force: false), !cfg.inviteBaseUrl.isEmpty {
            baseURL = cfg.inviteBaseUrl
        }
        qrImage = makeQRImage(inviteLink)
    }
}

