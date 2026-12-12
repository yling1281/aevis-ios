import SwiftUI

/// QQ 授权回来发现「这个 QQ 没绑过 Aevis 账号」时的引导页。
///
/// 服务端 `POST /v1/auth/qq/bind` 要求：未登录 + 邮箱/手机号 + 密码证明身份，
/// 成功后直接下发 Aevis token。这里只收邮箱（用户诉求），没有账号可去注册。
struct QQAccountBindView: View {
    let info: APIClient.QQNeedBind
    /// 绑定成功后把 token + 真实邮箱交回登录页，统一走 Session.applyLogin。
    var onBound: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    @State private var tip = ""
    @State private var showRegister = false
    @FocusState private var focus: Field?

    private enum Field: Hashable { case email, password }

    private var canBind: Bool {
        !busy && email.contains("@") && password.count >= 8
    }

    private var avatarURL: URL? {
        guard let avatar = info.avatar, !avatar.isEmpty else { return nil }
        let s = avatar.hasPrefix("//") ? "https:" + avatar : avatar
        return URL(string: s)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                // 2026-12-12：原来这层是 `Color.paper`（不透明浅底），会把全局背景整片盖住 ——
                // 改成透明 + 页面级背景，点空白收键盘的手势保留。
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { focus = nil }

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(spacing: 14) {
                            Group {
                                if let avatarURL {
                                    AsyncImage(url: avatarURL) { phase in
                                        if case let .success(image) = phase {
                                            image.resizable().scaledToFill()
                                        } else {
                                            Image(systemName: "person.circle.fill")
                                                .resizable().scaledToFit()
                                                .foregroundStyle(AE.textSecondary)
                                        }
                                    }
                                } else {
                                    Image(systemName: "person.circle.fill")
                                        .resizable().scaledToFit()
                                        .foregroundStyle(AE.textSecondary)
                                }
                            }
                            .frame(width: 54, height: 54)
                            .clipShape(Circle())

                            VStack(alignment: .leading, spacing: 4) {
                                Text("没有找到绑定账号")
                                    .font(.system(size: 19, weight: .semibold))
                                    .foregroundStyle(AE.brandInk)
                                Text(info.nickname?.isEmpty == false ? info.nickname! : "QQ 用户")
                                    .font(.system(size: 13))
                                    .foregroundStyle(AE.textSecondary)
                            }
                        }
                        .padding(.top, 8)

                        Text("这个 QQ 还没有绑定 Aevis 账号。输入你已有的邮箱和密码，绑定后以后可直接用 QQ 登录。")
                            .font(.system(size: 13))
                            .foregroundStyle(AE.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)

                        field(title: "邮箱", systemImage: "envelope", placeholder: "you@example.com",
                              text: $email, field: .email, secure: false)
                        field(title: "密码", systemImage: "lock", placeholder: "至少 8 位",
                              text: $password, field: .password, secure: true)

                        if !tip.isEmpty {
                            Text(tip)
                                .font(.system(size: 12.5))
                                .foregroundStyle(LK.bad)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Button {
                            Task { await bind() }
                        } label: {
                            HStack(spacing: 8) {
                                if busy { ProgressView().tint(.white) }
                                Text(busy ? "绑定中…" : "绑定并登录")
                                    .font(.system(size: 16, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 46)
                            .background(AE.accentDeep, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(!canBind)
                        .opacity(canBind ? 1 : 0.55)

                        Button {
                            showRegister = true
                        } label: {
                            Text("没有账号？去注册")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(AE.accentDeep)
                                .frame(maxWidth: .infinity)
                                .frame(height: 40)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("绑定邮箱")
            .navigationBarTitleDisplayMode(.inline)
            // 2026-12-12：sheet 也有系统不透明底，自己垫一张背景
            .appBackground()
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("取消") { dismiss() }
                        .font(.system(size: 14))
                        .foregroundStyle(AE.textSecondary)
                }
            }
            .fullScreenCover(isPresented: $showRegister) {
                RegisterView().environmentObject(Session.shared)
            }
        }
    }

    @ViewBuilder
    private func field(title: String, systemImage: String, placeholder: String,
                       text: Binding<String>, field: Field, secure: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 14))
                    .foregroundStyle(AE.textSecondary)
                    .frame(width: 18)
                Group {
                    if secure {
                        SecureField(placeholder, text: text)
                    } else {
                        TextField(placeholder, text: text)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .textContentType(.emailAddress)
                    }
                }
                .font(.system(size: 15))
                .foregroundStyle(AE.brandInk)
                .focused($focus, equals: field)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(AE.brandWell, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(LK.hairline, lineWidth: 1)
            )
        }
    }

    private func bind() async {
        guard canBind else { return }
        busy = true
        tip = ""
        defer { busy = false }
        do {
            let token = try await APIClient.qqBindAccount(
                openid: info.openid,
                bindTicket: info.bind_ticket,
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password
            )
            let boundEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
            await MainActor.run {
                dismiss()
                onBound(token, boundEmail)
            }
        } catch {
            tip = error.localizedDescription
        }
    }
}
