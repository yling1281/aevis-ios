import SwiftUI

/// 管理员登录：填 `AEVIS_ADMIN_TOKEN`（跟网页后台用的是同一个）。
struct AdminLoginView: View {
    @EnvironmentObject private var state: AdminState
    @State private var input = ""
    @State private var busy = false
    @State private var err = ""

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 40)

            VStack(spacing: 8) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 42, weight: .light))
                    .foregroundStyle(AC.accent)
                Text("Aevis 后台")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(AC.textPri)
                Text("填入管理员令牌")
                    .font(.system(size: 13))
                    .foregroundStyle(AC.textSec)
            }

            VStack(alignment: .leading, spacing: 10) {
                SecureField("管理员令牌", text: $input)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 15, design: .monospaced))
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(AC.cardAlt, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(AC.hairline, lineWidth: 1)
                    )

                if !err.isEmpty {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(AC.bad)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    Task { await login() }
                } label: {
                    HStack(spacing: 6) {
                        if busy { ProgressView().scaleEffect(0.7).tint(.white) }
                        Text(busy ? "验证中…" : "登录")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(AC.accentDeep.opacity(busy ? 0.6 : 1),
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(busy || input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .frame(maxWidth: 380)

            Text("令牌在服务器 /opt/aevis/service/.env 的 AEVIS_ADMIN_TOKEN")
                .font(.system(size: 11))
                .foregroundStyle(AC.textSec.opacity(0.75))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)

            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .adminPageBackground()
    }

    @MainActor
    private func login() async {
        busy = true
        err = ""
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        state.save(t)
        do {
            // 用 getRouters 探一次：200 说明令牌有效
            _ = try await AdminAPI.get("/getRouters", token: state.token)
            state.flash("欢迎回来")
        } catch {
            state.logout()
            err = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        busy = false
    }
}
