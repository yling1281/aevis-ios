import SwiftUI
import UIKit

/// 自己搓一个人设（2026-11-24）：人设广场的「创建」入口。
///
/// 后端已有 `POST /v1/psquare/publish`（需 X-Account），所以这是**真创建**而不是本地占位：
/// 提交后 AI 审核通过即 status="listing"（广场可见、非推荐位），未过返回 rejected + 原因。
/// 最少只要求名字；标签/设定/头像 URL 都可选。头像用远程 URL，走广场列表同一套解析。
struct PersonaCreateView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: Session

    /// 创建成功后回调（广场页据此刷新列表）
    var onCreated: ((APIClient.PersonaCreateResult) -> Void)? = nil

    @State private var name = ""
    @State private var tagline = ""
    @State private var personality = ""
    @State private var avatarURL = ""
    @State private var sending = false
    @State private var tip = ""
    /// 创作者客服链接：来自 `/v1/growth/config`，不写死；没下发就不显示按钮。
    @State private var creatorSupportURL = ""

    // 2026-12-04 用户改需求：人设创建改成「用一整段话描述，后端解析」。
    @State private var rawText = ""
    /// 解析模式（2026-12-04 后端新增）：raw = 逐字保存原文，ai = 模型整理
    @State private var mode = "ai"
    @State private var parsing = false
    /// 解析出来的预览（nil = 还没解析成功）
    @State private var parsed: ParsedPersona? = nil
    /// 高级：手动分字段（原来的表单保留，折叠起来）
    @State private var showAdvanced = false

    struct ParsedPersona: Equatable {
        var name: String
        var tagline: String
        var persona: String
    }

    var body: some View {
        ZStack {
            GlassBackdrop()
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("创建人设")
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(AE.textPrimary)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(AE.textSecondary)
                            .frame(width: 28, height: 28)
                            .background(AE.accentSoft, in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        // —— 一整段话生成（2026-12-04 主路径）——
                        composeBlock

                        // —— 高级：手动分字段（老表单保留，默认折叠）——
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) { showAdvanced.toggle() }
                        } label: {
                            HStack(spacing: 5) {
                                Text("高级：手动调整")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(AE.textSecondary)
                                Image(systemName: showAdvanced ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(AE.textSecondary)
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(.plain)

                        if showAdvanced {
                            field("名字 *", text: $name, placeholder: "例：深夜电台的主持人")
                            field("一句话标签", text: $tagline, placeholder: "温柔、慢热、爱讲冷笑话")
                            field("人设设定", text: $personality, placeholder: "性格、身份、说话方式…", height: 90)
                            field("头像链接（可选）", text: $avatarURL, placeholder: "https://…")
                        }

                        Text("提交后由服务端审核；通过后会出现在人设广场，未通过会返回原因。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if !creatorSupportURL.isEmpty {
                            Button {
                                guard let u = URL(string: creatorSupportURL),
                                      UIApplication.shared.canOpenURL(u) else { return }
                                UIApplication.shared.open(u, options: [:], completionHandler: nil)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "person.crop.square.fill.and.at.rectangle")
                                        .font(.system(size: 13))
                                    Text("创作者客服（企业微信）")
                                        .font(.system(size: 12, weight: .medium))
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10))
                                }
                                .foregroundStyle(AE.accent)
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                                .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }

                        if !tip.isEmpty {
                            Text(tip)
                                .font(.system(size: 12))
                                .foregroundStyle(AE.brandPurple)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Button { Task { await submit() } } label: {
                            Text(sending ? "提交中…" : "提交到人设广场")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity).frame(height: 46)
                                .background(name.trimmingCharacters(in: .whitespaces).isEmpty
                                            || sending ? AE.accentDeep.opacity(0.45) : AE.accentDeep,
                                            in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(sending || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 14)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .glassSheetBackground()
        .task {
            let cfg = await GrowthAPI.config(force: false)
            await MainActor.run { creatorSupportURL = cfg?.wechatWorkUrl ?? "" }
        }
    }

    private func field(
        _ title: String,
        text: Binding<String>,
        placeholder: String,
        height: CGFloat = 44
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AE.textSecondary)
            TextField(placeholder, text: text, axis: height > 60 ? .vertical : .horizontal)
                .font(.system(size: 14))
                .foregroundStyle(AE.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: height, alignment: .top)
                .glassCard(cornerRadius: 12, material: .thin, tintOpacity: 0.14)
        }
    }

    @MainActor
    private func submit() async {
        guard !sending else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { tip = "请填写名字"; return }
        guard !session.email.isEmpty else {
            tip = "请先登录后再创建人设"
            return
        }
        sending = true
        tip = ""
        do {
            let result = try await APIClient.createPersona(
                name: n,
                tagline: tagline.trimmingCharacters(in: .whitespacesAndNewlines),
                personality: personality.trimmingCharacters(in: .whitespacesAndNewlines),
                avatarURL: avatarURL.trimmingCharacters(in: .whitespacesAndNewlines),
                account: session.email
            )
            sending = false
            onCreated?(result)
            tip = result.listed ? "已提交，审核通过，广场可见" : "已提交，但未通过审核：\(result.reason)"
            if result.listed {
                try? await Task.sleep(nanoseconds: 600_000_000)
                dismiss()
            }
        } catch {
            sending = false
            tip = "提交失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 一整段话生成人设（2026-12-04）

extension PersonaCreateView {

    /// 主路径：一个大文本框 + 一个「生成人设」按钮。
    @ViewBuilder
    var composeBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("用你自己的话，把她写成一个人")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
            Text("她叫什么、多大、做什么、性格怎么样、怎么说话…想到什么写什么")
                .font(.system(size: 11.5))
                .foregroundStyle(AE.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            // 模式开关：我自己写好了（原文保存） / 帮我整理一下（默认）
            HStack(spacing: 8) {
                modeChip("ai", "帮我整理一下")
                modeChip("raw", "我自己写好了")
                Spacer(minLength: 0)
            }

            ZStack(alignment: .topLeading) {
                if rawText.isEmpty {
                    Text("她叫什么、多大、做什么、性格怎么样、怎么说话…想到什么写什么")
                        .font(.system(size: 14))
                        .foregroundStyle(AE.textSecondary.opacity(0.6))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $rawText)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 168)          // ≈ 8 行
                    .padding(4)
            }
            .background(AE.textSecondary.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack {
                // 超 2000 **变红但不截断**：让用户看到字数超了，由后端判断要不要拒。
                Text("\(rawText.count) / 2000")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(rawText.count > 2000 ? Color.red : AE.textSecondary)
                Spacer(minLength: 0)
            }

            Button { Task { await parse() } } label: {
                HStack(spacing: 8) {
                    if parsing { LoadingDots() }
                    Text(parsing ? "正在读你写的话…" : "生成人设")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? AE.accent.opacity(0.35) : AE.accentDeep,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(parsing || rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if let p = parsed { previewCard(p) }
        }
    }

    /// 预览卡：头像占位 + 名字 + 一句话简介 + 前两行人设，底下两个按钮。
    @ViewBuilder
    func previewCard(_ p: ParsedPersona) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Circle()
                    .fill(AE.accent.opacity(0.15))
                    .frame(width: 44, height: 44)
                    .overlay(
                        Text(String(p.name.prefix(1)))
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(AE.accent)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name.isEmpty ? "（没读到名字）" : p.name)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(AE.textPrimary)
                    if !p.tagline.isEmpty {
                        Text(p.tagline)
                            .font(.system(size: 11.5))
                            .foregroundStyle(AE.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            if !p.persona.isEmpty {
                Text(p.persona)
                    .font(.system(size: 12.5))
                    .foregroundStyle(AE.textPrimary)
                    .lineLimit(2)          // 只看前两行，细节进「高级」里看
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button {
                    // 「再改改」= 回到文本框，保留原文
                    withAnimation(.easeInOut(duration: 0.18)) { parsed = nil }
                } label: {
                    Text("再改改")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(AE.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(AE.textSecondary.opacity(0.10),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    // 「就这样发」= 把解析结果灌进老表单字段，再走原来的发布流程
                    name = p.name
                    tagline = p.tagline
                    personality = p.persona
                    showAdvanced = true
                } label: {
                    Text("就这样发")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(AE.accentDeep,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AE.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// 调 `POST /v1/persona/parse`。
    ///
    /// 失败（含 422「没读懂」）**不清空输入**，只把服务端 msg 显示出来 —— 用户写了一百字
    /// 被清空是最糟的体验。
    /// 两个模式切换片
    @ViewBuilder
    func modeChip(_ value: String, _ label: String) -> some View {
        let on = mode == value
        Button { mode = value } label: {
            Text(label)
                .font(.system(size: 12, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? .white : AE.textSecondary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(on ? AE.accent : AE.textSecondary.opacity(0.10),
                            in: Capsule())
        }
        .buttonStyle(.plain)
    }

    func parse() async {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !parsing else { return }
        parsing = true
        defer { parsing = false }
        do {
            parsed = try await APIClient.personaParse(token: session.token, text: text, mode: mode)
        } catch {
            tip = error.localizedDescription
        }
    }
}

/// 自绘的三点加载态（用户明确不要系统菊花）。
struct LoadingDots: View {
    @State private var phase = 0

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(Color.white.opacity(phase == i ? 1 : 0.45))
                    .frame(width: 5, height: 5)
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.45).repeatForever(autoreverses: false)) {
                phase = 1
            }
        }
    }
}

extension APIClient {

    /// 一整段话 → 结构化人设（`POST /v1/persona/parse`，body `{"text": "…"}`）。
    ///
    /// 响应字段后端还没最终定，这里**容错解析**：`data` 里 `name` / `tagline` /
    /// `persona`（也接受 `personality`、`description`），拿不到名字就抛错让界面提示
    /// 「没读懂」，绝不自己编一个人名出来。
    static func personaParse(
        token: String?, text: String, mode: String = "ai"
    ) async throws -> PersonaCreateView.ParsedPersona {
        let json = try await request(
            "/v1/persona/parse", method: "POST",
            body: ["text": text, "mode": mode], token: token)
        let d = (json["data"] as? [String: Any]) ?? json
        let name = ((d["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let tagline = (d["tagline"] as? String) ?? (d["summary"] as? String) ?? ""
        let persona = (d["persona"] as? String)
            ?? (d["personality"] as? String)
            ?? (d["description"] as? String)
            ?? ""
        guard !name.isEmpty else {
            throw APIError.decode("没读懂，再具体一点或多写两句")
        }
        return PersonaCreateView.ParsedPersona(
            name: name, tagline: tagline, persona: persona)
    }
}
