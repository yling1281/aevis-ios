import SwiftUI

/// 活动规则（活动中心 → 「活动规则」）。
///
/// 正文来自 `GET /v1/growth/config` 的 `activityRules`（纯文本，后台可随时改，不用发版）。
/// 这是**这次新加的字段**，服务器没部署时读到空串是完全正常的 —— 这里给一条「暂未公布」，
/// 不报错、不白屏，刷新按钮一直可用。
///
/// 渲染规则（后台写文案的人只需要会换行）：
/// - 按 `\n` 切行、去掉首尾空白；
/// - **空行保留为段间距**（6pt），不然整篇会糊成一大块；
/// - `·` / `•` / `-` 开头 → 列表项（左侧圆点 + 12.5pt）；
/// - `1.` / `1、` 开头 → 列表项（保留序号）；
/// - 其余按段落（13pt，行距 4）。
///
/// 2026-12-13 追加：正文为空（后端还没配这段文案）时，兜底卡里补两条固定口径 ——
/// ① 每邀请一位新用户双方各得多少墨点（取 `rewardPerInvite` / `newcomerGift`，取不到不写数字）；
/// ② 宣传投稿经人工审核通过后发放，**每条最高奖励 1000 墨点**（常量 `maxSubmissionPoints`）。
/// 正文**非空时一个字都不塞**，全由运营写。
struct ActivityRulesView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    @State private var config: GrowthAPI.GrowthConfig? = nil
    @State private var promo: GrowthAPI.PromoInfo? = nil
    @State private var loading: Bool = false
    @State private var loaded: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    if loading && !loaded {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    } else if rulesBody.isEmpty {
                        // 正文为空（后端还没配 / 这次刚上线的字段）= 走本地兜底：
                        // 只有这种时候才由客户端补奖励口径，**不往运营写的正文里塞任何字**。
                        emptyCard
                    } else {
                        rulesCard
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
        .task { await load() }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 2) {
            Button { dismiss() } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left")
                        .font(.ae(size: 17, weight: .semibold))
                    Text("活动规则")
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

    // MARK: - 奖励说明（只在「正文为空」的兜底态里出现）
    //
    // 口径（2026-12-13 二次确认）：正文非空时**完全**由运营写，客户端一个字不塞；
    // 只有后端还没配 / 这次刚上线的字段还是空串时，才由客户端补上奖励口径，
    // 不然用户点进「活动规则」只会看到一句「暂未公布」。

    /// 宣传投稿的单笔硬上限（后端 `admin_submission_review` 的硬上限，服务端未下发字段）。
    /// 将来后端下发 `maxRewardPoints`，`PromoInfo.maxRewardPoints` 会自动优先，这里只是兜底。
    private let maxSubmissionPoints = 1000

    private func rewardLine(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text("•")
                .font(.ae(size: 12.5))
                .foregroundStyle(AE.accent)
                .frame(minWidth: 10, alignment: .leading)
            Text(text)
                .font(.ae(size: 12.5))
                .foregroundStyle(AE.textPrimary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 邀请奖励**取接口数值**（未登录 / 取不到就换成不带数字的说法，绝不写死）。
    private var inviteRuleText: String {
        let reward = promo?.rewardPerInvite ?? 0
        let gift = promo?.newcomerGift ?? 0
        if reward > 0 && gift > 0 {
            return "每邀请一位新用户，你得 \(reward) 墨点，对方得 \(gift) 墨点。"
        }
        if reward > 0 {
            return "每邀请一位新用户，你得 \(reward) 墨点。"
        }
        return "每邀请一位新用户，你和对方都会得到墨点奖励（具体数值以服务端配置为准）。"
    }

    private var capText: String {
        let fromServer = promo?.maxRewardPoints ?? config?.maxRewardPoints ?? 0
        let cap = fromServer > 0 ? fromServer : maxSubmissionPoints
        return "宣传投稿经人工审核通过后发放，每条最高奖励 \(cap) 墨点。"
    }

    // MARK: - 正文

    private var rulesBody: String {
        (config?.activityRules ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct RuleLine: Identifiable {
        enum Kind {
            case blank
            case bullet
            case paragraph
        }
        let id: Int
        let kind: Kind
        /// 列表项左侧的标记（`•` 或原文序号）；段落为空串。
        let marker: String
        let text: String
    }

    private var ruleLines: [RuleLine] {
        let body = rulesBody
        guard !body.isEmpty else { return [] }
        var out: [RuleLine] = []
        for (idx, raw) in body.components(separatedBy: "\n").enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                out.append(RuleLine(id: idx, kind: .blank, marker: "", text: ""))
                continue
            }
            if let item = Self.splitBullet(trimmed) {
                out.append(RuleLine(id: idx, kind: .bullet, marker: item.marker, text: item.text))
            } else {
                out.append(RuleLine(id: idx, kind: .paragraph, marker: "", text: trimmed))
            }
        }
        return out
    }

    /// 拆「列表项」：返回 (左侧标记, 正文)。不是列表项返回 nil。
    private static func splitBullet(_ line: String) -> (marker: String, text: String)? {
        for sym in ["·", "•", "-"] where line.hasPrefix(sym) {
            let rest = line.dropFirst(sym.count).trimmingCharacters(in: .whitespaces)
            guard !rest.isEmpty else { return nil }
            return ("•", rest)
        }
        // 序号：最多两位数字，避免把「2026.12 ……」这种日期当序号。
        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty && digits.count <= 2 {
            let tail = line.dropFirst(digits.count)
            if tail.hasPrefix(".") || tail.hasPrefix("、") {
                let rest = String(tail.dropFirst()).trimmingCharacters(in: .whitespaces)
                guard !rest.isEmpty else { return nil }
                return (String(digits), rest)
            }
        }
        return nil
    }

    private var rulesCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(ruleLines) { line in
                switch line.kind {
                case .blank:
                    Color.clear.frame(height: 6)
                case .bullet:
                    HStack(alignment: .top, spacing: 7) {
                        Text(line.marker)
                            .font(.ae(size: 12.5))
                            .foregroundStyle(AE.accent)
                            .frame(minWidth: 10, alignment: .leading)
                        Text(line.text)
                            .font(.ae(size: 12.5))
                            .foregroundStyle(AE.textPrimary)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 1)
                case .paragraph:
                    Text(line.text)
                        .font(.ae(size: 13))
                        .foregroundStyle(AE.textPrimary)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassSurface(cornerRadius: 18)
    }

    private var emptyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.ae(size: 22))
                    .foregroundStyle(AE.textSecondary)
                Text("活动规则暂未公布")
                    .font(.ae(size: 14, weight: .medium))
                    .foregroundStyle(AE.textPrimary)
                Text("加入用户群可查看最新活动公告")
                    .font(.ae(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 12)

            Rectangle()
                .fill(AE.textSecondary.opacity(0.12))
                .frame(height: 1)

            // 兜底态补上用户最关心的两条口径（正文一旦由运营下发，这里就不再出现）。
            rewardLine(inviteRuleText)
            rewardLine(capText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .padding(.bottom, 6)
        .glassSurface(cornerRadius: 18)
    }

    // MARK: - 数据

    @MainActor
    private func load() async {
        loading = true
        // 每次进页面强制拉一次：后台改完规则，用户下拉/重进就能看到新文案。
        let cfg = await GrowthAPI.config(force: true)
        // 邀请奖励的实际数值在 /v1/growth/promo（未登录返回 nil，用兜底文案）。
        let info = await GrowthAPI.promo(token: session.token)
        config = cfg
        promo = info
        loading = false
        loaded = true
    }
}
