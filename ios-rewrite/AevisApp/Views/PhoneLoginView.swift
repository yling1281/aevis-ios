import SwiftUI

/// 手机号登录 / 注册 / 找回密码（2026-12-25）。
/// 规则：登录只用「手机号 + 密码」；短信验证码只用于注册和找回密码。
/// 仅支持中国大陆手机号（+86，11 位）。
struct PhoneLoginView: View {
    enum Mode { case login, register, reset }

    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

    @State private var mode: Mode = .login
    @State private var phone = ""
    @State private var password = ""
    @State private var code = ""
    @State private var promo = ""
    @State private var busy = false
    @State private var error = ""
    @State private var sent = false
    @State private var until: Date? = nil
    @State private var now = Date()

    private var needsCode: Bool { mode != .login }
    private var canSend: Bool {
        APIClient.isMainlandPhone(phone) && !busy && (until.map { $0 <= now } ?? true)
    }
    private var resendTitle: String {
        guard let u = until, u > now else { return sent ? "重新发送" : "发送验证码" }
        return "重新发送 \(Int(ceil(u.timeIntervalSince(now))))s"
    }
    private var title: String {
        switch mode {
        case .login: return "手机号登录"
        case .register: return "手机号注册"
        case .reset: return "找回密码"
        }
    }
    private var submitTitle: String {
        switch mode {
        case .login: return "登录"
        case .register: return "注册并登录"
        case .reset: return "重设密码并登录"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title)
                    .font(.system(size: 22, weight: .semibold))
                    .padding(.top, 8)

                Text("目前仅支持中国大陆手机号（+86）")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Text("+86")
                        .font(.system(size: 15, weight: .medium))
                        .padding(.horizontal, 10).padding(.vertical, 12)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    TextField("11 位手机号", text: $phone)
                        .keyboardType(.numberPad)
                        .textContentType(.telephoneNumber)
                        .padding(.horizontal, 12).padding(.vertical, 12)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }

                if needsCode {
                    HStack(spacing: 8) {
                        TextField("6 位短信验证码", text: $code)
                            .keyboardType(.numberPad)
                            .padding(.horizontal, 12).padding(.vertical, 12)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        Button(resendTitle) { Task { await sendCode() } }
                            .disabled(!canSend)
                            .padding(.horizontal, 12).padding(.vertical, 12)
                            .background(Color.accentColor.opacity(canSend ? 1 : 0.3), in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(.white)
                    }
                }

                SecureField(mode == .reset ? "新密码（至少 8 位）" : "密码（至少 8 位）", text: $password)
                    .textContentType(mode == .register ? .newPassword : .password)
                    .padding(.horizontal, 12).padding(.vertical, 12)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

                if mode == .register {
                    TextField("邀请码（选填）", text: $promo)
                        .padding(.horizontal, 12).padding(.vertical, 12)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }

                if mode == .login {
                    Text("登录只支持「手机号 + 密码」；验证码仅用于注册和找回密码。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                if !error.isEmpty {
                    Text(error).font(.system(size: 12)).foregroundStyle(.red)
                }

                Button { Task { await submit() } } label: {
                    Text(busy ? "请稍候…" : submitTitle)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14))
                        .foregroundStyle(.white)
                }
                .disabled(busy)

                HStack {
                    if mode != .register {
                        Button("没有账号？注册") { switchMode(.register) }
                    }
                    Spacer()
                    if mode != .reset {
                        Button("忘记密码？") { switchMode(.reset) }
                    }
                    if mode != .login {
                        Button("返回登录") { switchMode(.login) }
                    }
                }
                .font(.system(size: 13))

                Spacer(minLength: 20)
            }
            .padding(.horizontal, 22)
        }
        .task {
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    private func switchMode(_ m: Mode) {
        mode = m
        code = ""
        error = ""
        sent = false
        until = nil
    }

    private func sendCode() async {
        guard APIClient.isMainlandPhone(phone) else { error = "目前仅支持中国大陆手机号（+86）"; return }
        busy = true; error = ""
        defer { busy = false }
        do {
            // 验证码只用于注册 / 找回密码
            try await APIClient.sendPhoneCode(phone: phone, scene: mode == .reset ? "reset" : "register")
            sent = true
            until = Date().addingTimeInterval(60)
        } catch {
            self.error = APIClient.userFacingMessage(code: 0, serverMessage: error.localizedDescription)
        }
    }

    private func submit() async {
        guard APIClient.isMainlandPhone(phone) else { error = "目前仅支持中国大陆手机号（+86）"; return }
        if password.count < 8 { error = "密码至少 8 位"; return }
        if needsCode && code.count != 6 { error = "请输入 6 位短信验证码"; return }
        busy = true; error = ""
        defer { busy = false }
        do {
            let r: APIClient.LoginResult
            switch mode {
            case .login:
                r = try await APIClient.loginByPhone(phone: phone, password: password)
            case .register:
                r = try await APIClient.registerByPhone(phone: phone, password: password, code: code, promoCode: promo)
            case .reset:
                r = try await APIClient.resetPasswordByPhone(phone: phone, code: code, newPassword: password)
            }
            let ok = await session.applyLogin(token: r.token, email: "")
            if ok { dismiss() } else { error = "登录状态校验失败，请重试" }
        } catch {
            self.error = APIClient.userFacingMessage(code: 0, serverMessage: error.localizedDescription)
        }
    }
}
