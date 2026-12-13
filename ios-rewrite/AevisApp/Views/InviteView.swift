import SwiftUI
import UIKit

/// 邀请好友（主页「服务」宫格入口）。
///
/// 真实接口（`srv_edit/aevis_growth.py` 的 `promo_mine`）：
///   `GET /v1/growth/promo`（带 Bearer）
///   `data: {code, inviteCount, earnedPoints, rewardPerInvite, newcomerGift}`
///     · code           —— 一人一码，惰性生成后不变
///     · inviteCount    —— 已邀请人数
///     · earnedPoints   —— 已获得墨点（账本口径，不可用时后端用 count×reward 兜底）
///     · rewardPerInvite—— 每邀一人你得多少墨点
///     · newcomerGift   —— 对方得多少墨点
/// 分享链接的基址来自 `GET /v1/growth/config` 的 `inviteBaseUrl`（没有就用 https://aevis.cn/i/）。
struct InviteView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    @State private var code = ""
    @State private var invited = 0
    @State private var earned = 0
    @State private var rewardPerInvite = 0
    @State private var newcomerGift = 0
    @State private var baseURL = ""
    @State private var loading = false
    @State private var loaded = false
    @State private var errorText = ""
    @State private var toast = ""

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("把推广码发给朋友：对方注册时填上，你就得墨点，对方也有见面礼。")
                        .font(.ae(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !errorText.isEmpty { errorCard }
                    codeCard
                    statsCard
                    noteCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
        }
        .background(Color.clear)
        // 2026-12-12：本页是 push 进来的二级页，`NavigationStack` 会给它套一层**不透明**宿主底，
        // 根层 `AppBackgroundHost` 那张照片透不上来（用户：「点工具它的背景是没有的」）。
        // 自己垫一份同一张全局背景（走 `BackgroundImageStore` 缓存，不重复解码）。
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
                    Text("邀请好友")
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

    // MARK: - 推广码

    private var codeCard: some View {
        VStack(spacing: 12) {
            Text("我的推广码")
                .font(.ae(size: 11.5))
                .foregroundStyle(AE.textSecondary)

            if loading && code.isEmpty {
                ProgressView().controlSize(.small).frame(height: 52)
            } else if code.isEmpty {
                Text("—")
                    .font(.ae(size: 32, weight: .bold, design: .monospaced))
                    .foregroundStyle(AE.textSecondary)
                    .frame(height: 52)
                Text(session.token?.isEmpty == false ? "推广码暂时取不到，点右上角刷新" : "登录后才能看到推广码")
                    .font(.ae(size: 11))
                    .foregroundStyle(AE.textSecondary)
            } else {
                // 2026-12-13：对外统一带 `AEVIS-` 前缀（用户：「我们是带 a-e-v-i-s」）。
                // 服务端仍然只存 6 位原始码，前缀是纯展示；12 个字符放不下 34pt，
                // 所以降到 27pt + 收窄字距 + 自动缩放，窄屏也不会折行。
                Text(GrowthAPI.displayPromoCode(code))
                    .font(.ae(size: 27, weight: .bold, design: .monospaced))
                    .foregroundStyle(AE.textPrimary)
                    .tracking(2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .textSelection(.enabled)
                    .frame(height: 52)
            }

            HStack(spacing: 10) {
                Button {
                    // 2026-12-13：复制出去的是带前缀的完整码（对方看到/粘贴的都是 `AEVIS-XXXXXX`）。
                    UIPasteboard.general.string = GrowthAPI.displayPromoCode(code)
                    showToast("推广码已复制")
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

    // MARK: - 统计

    private var statsCard: some View {
        VStack(spacing: 0) {
            statRow("已邀请", "\(invited) 人", "person.2.fill")
            divider
            statRow("已获得", "\(earned) 墨点", "drop.fill")
        }
        .padding(.horizontal, 14)
        .glassSurface(cornerRadius: 16)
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
            Text(loaded ? value : "—")
                .font(.ae(size: 15, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
        }
        .frame(height: 46)
        .redacted(reason: loading && !loaded ? .placeholder : [])
    }

    private var noteCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(ruleText)
                .font(.ae(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("新用户注册时填推广码，或注册后在「邀请」里补填，都算一次邀请；一个账号只能被邀请一次。")
                .font(.ae(size: 10.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// 数字全部来自接口；任一没给就说清楚，不写死「50 / 25」。
    private var ruleText: String {
        if rewardPerInvite > 0 && newcomerGift > 0 {
            return "每邀请一位新用户，你得 \(rewardPerInvite) 墨点，对方得 \(newcomerGift) 墨点。"
        }
        if rewardPerInvite > 0 {
            return "每邀请一位新用户，你得 \(rewardPerInvite) 墨点。"
        }
        return "邀请奖励以服务端配置为准。"
    }

    private var shareText: String {
        "我在用 Aevis，注册时填我的推广码 \(GrowthAPI.displayPromoCode(code)) 就能拿墨点见面礼：\(inviteLink) #Aevis"
    }

    private var inviteLink: String {
        // 2026-12-13：链接里给后端的是**归一后的原始码**（不带 `AEVIS-` 前缀），
        // 落地页/后端都不用为前缀再改一次解析。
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

    // MARK: - 数据

    @MainActor
    private func load() async {
        guard let token = session.token, !token.isEmpty else {
            errorText = "登录后才能生成推广码"
            loaded = true
            return
        }
        loading = true
        errorText = ""
        do {
            let json = try await APIClient.request("/v1/growth/promo", token: token)
            let d = (json["data"] as? [String: Any]) ?? json
            code = (d["code"] as? String) ?? (d["promoCode"] as? String) ?? ""
            // 字段名与后端保持一致，同时兼容任务书里的旧叫法（invited / rewardPoints / earned）
            invited = IntValue(d["inviteCount"] ?? d["invited"])
            earned = IntValue(d["earnedPoints"] ?? d["earned"])
            rewardPerInvite = IntValue(d["rewardPerInvite"] ?? d["rewardPoints"])
            newcomerGift = IntValue(d["newcomerGift"] ?? d["newcomerPoints"])
            if code.isEmpty { errorText = "服务端没有返回推广码，稍后再试" }
        } catch {
            let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            errorText = text.isEmpty ? "推广码读取失败，稍后再试" : text
        }
        loading = false
        loaded = true

        // 分享基址（不写死；配置没下发就退回默认域名）
        if let cfg = await GrowthAPI.config(force: false), !cfg.inviteBaseUrl.isEmpty {
            baseURL = cfg.inviteBaseUrl
        }
    }

    private func showToast(_ text: String) {
        withAnimation { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run { withAnimation { toast = "" } }
        }
    }
}

/// 后端数字有时是 Int、有时是 String，统一转一次。
private func IntValue(_ raw: Any?) -> Int {
    if let n = raw as? NSNumber { return n.intValue }
    if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespaces)) ?? 0 }
    return 0
}
