import SwiftUI

struct LoginView: View {
    @ObservedObject private var cfg = Config.shared
    @State private var user = ""
    @State private var pass = ""
    @State private var busy = false
    @State private var msg = ""
    @State private var ok = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "seal.fill")
                            .font(.system(size: 46))
                        Text("零砚内测通").font(.title2.weight(.semibold))
                        Text("账号登录 · 扫码登录 · 内测虚拟支付")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                }

                Section("账号") {
                    TextField("账号", text: $user)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("密码", text: $pass)
                }

                if !msg.isEmpty {
                    Section {
                        Label(msg, systemImage: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(ok ? .green : .red).font(.footnote)
                    }
                }

                Section {
                    Button {
                        Task { await doLogin() }
                    } label: {
                        HStack { Spacer()
                            if busy { ProgressView() }
                            Text(busy ? "登录中…" : "登录").fontWeight(.semibold)
                            Spacer() }
                    }
                    .disabled(busy || user.isEmpty || pass.isEmpty)
                }
            }
            .navigationTitle("登录")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func doLogin() async {
        busy = true; msg = ""
        do {
            let d = try await API.shared.login(user: user.trimmingCharacters(in: .whitespaces), pass: pass)
            cfg.applyLogin(d)
            ok = true; msg = "登录成功：\(cfg.username)"
        } catch {
            ok = false; msg = error.localizedDescription
        }
        busy = false
    }
}
