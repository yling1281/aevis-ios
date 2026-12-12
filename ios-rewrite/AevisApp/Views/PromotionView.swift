import SwiftUI

/// 宣传活动（主页「服务」宫格入口）。
///
/// 真实接口（`srv_edit/aevis_growth.py`）：
///   · `GET  /v1/growth/activities`      → `data.rows[]`：id / title / rewardPoints / url …
///                                          （只回有效期内的活动；「每条最高 N 墨点」就取这里的最大值）
///   · `GET  /v1/growth/submission/mine` → `data:{rows:[{id,activityId,activityTitle,url,note,
///                                          status,rewardPoints,rejectReason,createdAt,reviewedAt}],
///                                          pending,approved,earnedPoints}`（要登录）
///   · `POST /v1/growth/submission`      → body `{activityId,url,note}` → `data:{id,status:"pending"}`
///                                          允许直接粘整段分享文案（服务端抽第一个链接）
///
/// 注意：`GET /v1/growth/config` **没有** rewardPoints 字段（只有 5 个链接），
/// 所以「每条最高 N 墨点」只能从活动列表拿，拿不到就不显示数字。
struct PromotionView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    @State private var text = ""
    @State private var sending = false
    @State private var loading = false
    @State private var loaded = false
    @State private var errorText = ""
    @State private var items: [Submission] = []
    @State private var pending = 0
    @State private var earned = 0
    @State private var maxReward = 0
    @State private var activityId = 0
    @State private var activityTitle = ""
    @State private var toast = ""

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("粘贴作品分享链接，人工审核通过后发放墨点。")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if maxReward > 0 {
                        Text(activityTitle.isEmpty
                             ? "每条最高 \(maxReward) 墨点"
                             : "「\(activityTitle)」每条最高 \(maxReward) 墨点")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(AE.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(AE.accentSoft, in: Capsule())
                    }

                    submitCard
                    if !errorText.isEmpty { errorCard }
                    statsCard
                    listSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
        }
        .background(Color.clear)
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
                        .font(.system(size: 17, weight: .semibold))
                    Text("宣传活动")
                        .font(.system(size: 16, weight: .semibold))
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
                    .font(.system(size: 14, weight: .medium))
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

    // MARK: - 提交

    private var submitCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .font(.system(size: 13))
                    .foregroundStyle(AE.textSecondary)
                TextField("粘贴作品分享链接", text: $text, axis: .vertical)
                    .font(.system(size: 13))
                    .foregroundStyle(AE.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(1...3)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button { Task { await submit() } } label: {
                HStack(spacing: 6) {
                    if sending { ProgressView().controlSize(.mini).tint(.white) }
                    Text(sending ? "正在提交…" : "提交审核")
                        .font(.system(size: 14.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(AE.accentDeep, in: Capsule())
                .opacity(canSubmit ? 1 : 0.45)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)

            Text("支持 B 站 / 抖音 / 小红书 / 微博 等作品分享链接；审核通过后墨点自动到账。")
                .font(.system(size: 10.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(AE.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var canSubmit: Bool {
        !sending && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var errorCard: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(AE.warm)
            Text(errorText)
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(AE.warm.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 统计

    private var statsCard: some View {
        VStack(spacing: 0) {
            statRow("审核中", "\(pending) 条")
            divider
            statRow("已获得", "\(earned) 墨点")
        }
        .padding(.horizontal, 14)
        .background(AE.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var divider: some View {
        Rectangle()
            .fill(AE.textSecondary.opacity(0.12))
            .frame(height: 1)
    }

    private func statRow(_ title: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(AE.textSecondary)
            Spacer(minLength: 0)
            Text(loaded ? value : "—")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
        }
        .frame(height: 46)
        .redacted(reason: loading && !loaded ? .placeholder : [])
    }

    // MARK: - 我的提交

    private var listSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("我的提交")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AE.textPrimary)

            if loading && items.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("正在读取…")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
            } else if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "paperplane")
                        .font(.system(size: 24))
                        .foregroundStyle(AE.textSecondary.opacity(0.7))
                    Text(session.token?.isEmpty == false ? "还没有提交过作品" : "登录后才能提交作品")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .background(AE.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                ForEach(items) { item in
                    submissionRow(item)
                }
            }
        }
    }

    private func submissionRow(_ item: Submission) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(item.statusText)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(item.statusColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(item.statusColor.opacity(0.14), in: Capsule())
                if item.rewardPoints > 0 {
                    Text("+\(item.rewardPoints) 墨点")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(AE.accent)
                }
                Spacer(minLength: 0)
                if !item.createdAt.isEmpty {
                    Text(String(item.createdAt.prefix(16)).replacingOccurrences(of: "T", with: " "))
                        .font(.system(size: 10))
                        .foregroundStyle(AE.textSecondary)
                }
            }

            Text(item.url)
                .font(.system(size: 12))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.leading)

            if !item.activityTitle.isEmpty {
                Text("活动：\(item.activityTitle)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AE.textSecondary)
                    .lineLimit(1)
            }

            if !item.rejectReason.isEmpty {
                Text("原因：\(item.rejectReason)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AE.warm)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AE.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var toastBar: some View {
        Group {
            if !toast.isEmpty {
                Text(toast)
                    .font(.system(size: 12, weight: .medium))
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
        loading = true

        // 活动：拿「每条最高 N 墨点」和 activityId（公开接口，不需要登录）
        if let act = await PromotionActivity.best() {
            maxReward = act.rewardPoints
            activityId = act.id
            activityTitle = act.title
        }

        guard let token = session.token, !token.isEmpty else {
            errorText = "登录后才能提交作品"
            loading = false
            loaded = true
            return
        }

        do {
            let json = try await APIClient.request(
                "/v1/growth/submission/mine", token: token)
            let d = (json["data"] as? [String: Any]) ?? json
            let rows = (d["rows"] as? [[String: Any]]) ?? (d["items"] as? [[String: Any]]) ?? []
            items = rows.compactMap { Submission(json: $0) }
            pending = PromoNum(d["pending"])
            earned = PromoNum(d["earnedPoints"] ?? d["earned"])
            if pending == 0 { pending = items.filter { $0.status == "pending" }.count }
        } catch {
            let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            errorText = text.isEmpty ? "提交记录读取失败，稍后再试" : text
        }
        loading = false
        loaded = true
    }

    @MainActor
    private func submit() async {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            errorText = "请先粘贴作品分享链接"
            return
        }
        guard let token = session.token, !token.isEmpty else {
            errorText = "登录后才能提交作品"
            return
        }
        sending = true
        errorText = ""
        defer { sending = false }

        var payload: [String: Any] = ["url": raw, "note": ""]
        if activityId > 0 { payload["activityId"] = activityId }

        do {
            let json = try await APIClient.request(
                "/v1/growth/submission", method: "POST", body: payload, token: token)
            let msg = (json["msg"] as? String) ?? ""
            text = ""
            showToast(msg.isEmpty ? "已提交，等审核" : msg)
            await load()
        } catch {
            let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            errorText = text.isEmpty ? "提交失败，稍后再试" : text
        }
    }

    private func showToast(_ text: String) {
        withAnimation { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            await MainActor.run { withAnimation { toast = "" } }
        }
    }
}

// MARK: - 模型

private struct Submission: Identifiable {
    let id: String
    var url: String
    var status: String
    var rewardPoints: Int
    var rejectReason: String
    var createdAt: String
    var activityTitle: String

    init?(json: [String: Any]) {
        guard let raw = json["id"] else { return nil }
        if let s = raw as? String {
            self.id = s
        } else if let n = raw as? NSNumber {
            self.id = n.stringValue
        } else {
            return nil
        }
        url = (json["url"] as? String) ?? ""
        status = (json["status"] as? String) ?? "pending"
        rewardPoints = PromoNum(json["rewardPoints"])
        rejectReason = (json["rejectReason"] as? String) ?? ""
        createdAt = (json["createdAt"] as? String) ?? ""
        activityTitle = (json["activityTitle"] as? String) ?? ""
    }

    var statusText: String {
        switch status {
        case "approved": return "已通过"
        case "rejected": return "未通过"
        default: return "审核中"
        }
    }

    var statusColor: Color {
        switch status {
        case "approved": return AE.accent
        case "rejected": return AE.warm
        default: return AE.textSecondary
        }
    }
}

/// `GET /v1/growth/activities` 里挑奖励最高的一条（同价取最新）。
private enum PromotionActivity {
    struct Item {
        var id: Int
        var title: String
        var rewardPoints: Int
    }

    static func best() async -> Item? {
        let list = await GrowthAPI.activities()
        let parsed = list.compactMap { a -> Item? in
            guard let id = Int(a.id) else { return nil }
            return Item(id: id, title: a.title, rewardPoints: a.rewardPoints)
        }
        guard !parsed.isEmpty else { return nil }
        return parsed.max { $0.rewardPoints < $1.rewardPoints }
    }
}

/// 后端数字有时是 Int、有时是 String，统一转一次。
private func PromoNum(_ raw: Any?) -> Int {
    if let n = raw as? NSNumber { return n.intValue }
    if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespaces)) ?? 0 }
    return 0
}
