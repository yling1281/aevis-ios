import SwiftUI

/// 绑定 / 换绑邮箱（2.71）。
///
/// 这是一个**完整二级页**：由登录页（第三方回跳 need_email=1）或账号中心 push 进来，
/// 不复用 sheet / presentationDetents。用户要求「绑定邮箱我们需要自己做一个，整体界面、
/// 隐藏二级菜单，绑定才能进去」——因此：
/// · 第三方入口：token 由 LoginReturnCenter 暂时扣住，本页绑定成功回调 `onBound`
///   后才调 `Session.applyLogin` 进主界面；绑定前不写登录态。
/// · 账号中心入口：已在登录态，换绑需原邮箱验证码（服务端按 uid 取真实地址发码），
///   绑定成功后把新邮箱写回本地 scope。
///
/// 服务端契约：`POST /v1/auth/email/code`（新邮箱 / `self:true` 原邮箱）
/// 和 `POST /v1/auth/email/bind`（email + code + 可选 old_code）。
struct BindEmailView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

    /// 第三方待登录 token。nil = 账号中心换绑（用 session.token）。
    let token: String?
    /// 已绑邮箱（账号中心传入；第三方首次绑定传空）。
    let initialEmail: String
    /// 账号中心已有真实邮箱时需要原邮箱验证码；占位邮箱 `@aevis.wx` 按首次绑定处理。
    let requireOldCode: Bool
    /// 绑定成功回调（真实邮箱）。第三方入口在这里继续登录流程。
    let onBound: (String) -> Void

    @State private var email = ""
    @State private var code = ""
    @State private var oldCode = ""
    @State private var tip = ""
    @State private var busy = false
    /// 新 / 原邮箱各自的 60 秒重发冷却；Task 内用绝对到期时刻重算，切后台回来不会多挡。
    @State private var resendLeft = 0
    @State private var oldResendLeft = 0

    private var authToken: String {
        if let token, !token.isEmpty { return token }
        return session.token ?? ""
    }

    private var needsOldCode: Bool {
        guard requireOldCode else { return false }
        let e = initialEmail.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return !e.isEmpty && !e.hasSuffix("@aevis.wx")
    }

    private var canSubmit: Bool {
        !busy && email.contains("@") && code.count == 6
            && (!needsOldCode || oldCode.count == 6)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("绑定邮箱后即可使用完整账号功能")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(AE.textPrimary)
                    Text("邮箱是账号的唯一凭证。绑定后可以用于登录、找回密码和接收通知。")
                        .font(.system(size: 13))
                        .foregroundStyle(AE.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if needsOldCode {
                    infoCard("当前账号已绑定 \(masked(initialEmail))，换绑需要原邮箱验证码。")
                }

                VStack(alignment: .leading, spacing: 12) {
                    fieldLabel("新邮箱")
                    TextField("请输入要绑定的邮箱", text: $email)
                        .textFieldStyle(.plain)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .autocorrectionDisabled()
                        .font(.system(size: 15))
                        .foregroundStyle(AE.textPrimary)
                        .padding(.horizontal, 14)
                        .frame(height: 46)
                        .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    fieldLabel("新邮箱验证码")
                    HStack(spacing: 10) {
                        TextField("6 位验证码", text: $code)
                            .textFieldStyle(.plain)
                            .keyboardType(.numberPad)
                            .font(.system(size: 15))
                            .foregroundStyle(AE.textPrimary)
                            .frame(height: 46)
                        Button {
                            Task { await sendCode() }
                        } label: {
                            Text(resendLeft > 0 ? "\(resendLeft)s" : "获取验证码")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(AE.accent)
                                .frame(minWidth: 82, minHeight: 40)
                        }
                        .disabled(busy || !email.contains("@") || resendLeft > 0)
                    }
                    .padding(.horizontal, 14)
                    .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    if needsOldCode {
                        fieldLabel("原邮箱验证码")
                        HStack(spacing: 10) {
                            TextField("6 位验证码", text: $oldCode)
                                .textFieldStyle(.plain)
                                .keyboardType(.numberPad)
                                .font(.system(size: 15))
                                .foregroundStyle(AE.textPrimary)
                                .frame(height: 46)
                            Button {
                                Task { await sendOldCode() }
                            } label: {
                                Text(oldResendLeft > 0 ? "\(oldResendLeft)s" : "获取验证码")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(AE.accent)
                                    .frame(minWidth: 82, minHeight: 40)
                            }
                            .disabled(busy || oldResendLeft > 0)
                        }
                        .padding(.horizontal, 14)
                        .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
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
                    Task { await submit() }
                } label: {
                    Text(busy ? "提交中…" : "确认绑定")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(canSubmit ? Color.white : AE.textSecondary)
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(canSubmit ? AE.accentDeep : AE.accentSoft)
                        )
                }
                .buttonStyle(AevisPressStyle(scale: 0.98))
                .disabled(busy)

                Text("验证码 60 秒内有效；一个邮箱只能绑定一个账号。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(AE.textSecondary)
            }
            .padding(20)
        }
        // 整页透明：背景由 AppBackground（账号中心/根视图）提供
        .background(Color.clear)
        // 2026-12-12：push 页要自己垫一张背景（系统宿主底色会挡住根层那张）
        .appBackground()
        .navigationTitle("绑定邮箱")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if email.isEmpty { email = initialEmail }
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(AE.textSecondary)
    }

    private func infoCard(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(AE.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AE.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func masked(_ raw: String) -> String {
        guard let at = raw.firstIndex(of: "@") else { return raw }
        let name = String(raw[..<at])
        let domain = String(raw[raw.index(after: at)...])
        let head = name.prefix(1)
        return "\(head)***@\(domain)"
    }

    // MARK: - 发码

    @MainActor
    private func sendCode() async {
        tip = ""
        busy = true
        defer { busy = false }
        do {
            try await APIClient.sendEmailCode(email: email)
            startCountdown(new: true)
        } catch {
            tip = "验证码发送失败：\(error.localizedDescription)"
            if error.localizedDescription.contains("频繁") { startCountdown(new: true) }
        }
    }

    @MainActor
    private func sendOldCode() async {
        tip = ""
        guard !authToken.isEmpty else {
            tip = "登录状态已失效，请重新登录"
            return
        }
        busy = true
        defer { busy = false }
        do {
            try await APIClient.sendEmailCodeToSelf(token: authToken)
            startCountdown(new: false)
        } catch {
            tip = "原邮箱验证码发送失败：\(error.localizedDescription)"
            if error.localizedDescription.contains("频繁") { startCountdown(new: false) }
        }
    }

    /// 绝对到期时刻 + 每秒重算：切后台不会把冷却越挡越长。
    @MainActor
    private func startCountdown(new: Bool) {
        let until = Date().addingTimeInterval(60)
        if new { resendLeft = 60 } else { oldResendLeft = 60 }
        Task { @MainActor in
            while true {
                let left = max(0, Int(until.timeIntervalSinceNow.rounded(.up)))
                if new { resendLeft = left } else { oldResendLeft = left }
                if left <= 0 { return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    // MARK: - 提交

    @MainActor
    private func submit() async {
        tip = ""
        guard email.contains("@") else { tip = "请填写正确的邮箱地址"; return }
        guard code.count == 6 else { tip = "新邮箱验证码是 6 位数字"; return }
        if needsOldCode && oldCode.count != 6 {
            tip = "请填写原邮箱验证码"
            return
        }
        guard !authToken.isEmpty else { tip = "登录状态已失效，请重新登录"; return }

        busy = true
        defer { busy = false }
        do {
            let bound = try await APIClient.emailBind(
                token: authToken,
                email: email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                code: code,
                oldCode: needsOldCode ? oldCode : ""
            )
            // 账号中心换绑：本地已登录，只更新邮箱 scope；
            // 第三方首次绑定：不在这里落登录态，交给 onBound → finishEmailBind → applyLogin。
            if token == nil { session.save(token: authToken, email: bound) }
            // 先回调再 dismiss：第三方入口的 onBound 会清 pendingEmailBind 并继续登录；
            // 反过来先 dismiss 会把 pending 清掉，token 就丢了。
            onBound(bound)
            dismiss()
        } catch {
            tip = "绑定失败：\(error.localizedDescription)"
        }
    }
}
