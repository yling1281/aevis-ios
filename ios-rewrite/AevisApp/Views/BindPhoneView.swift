import SwiftUI

/// 绑定/更换手机号（2026-12-26）——玻璃质感二级页，样式同注册第 1 页。
/// 手机号只能换绑、不能解绑。
struct BindPhoneView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss

    @State private var phone = ""
    @State private var code = ""
    @State private var busy = false
    @State private var sent = false
    @State private var until: Date? = nil
    @State private var now = Date()
    @State private var tip = ""

    private var canSend: Bool {
        APIClient.isMainlandPhone(phone) && !busy && (until.map { $0 <= now } ?? true)
    }
    private var resendTitle: String {
        guard let u = until, u > now else { return sent ? "重新发送" : "发送验证码" }
        return "重新发送 \(Int(ceil(u.timeIntervalSince(now))))s"
    }

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    HStack { AEBackPill(title: "返回") { dismiss() }; Spacer() }
                    Text("绑定手机号")
                        .font(.ae(size: 26, weight: .semibold))
                        .foregroundStyle(AE.brandInk)
                        .padding(.top, 2)
                    Text("验证码会发送到你的手机（仅支持中国大陆 +86）")
                        .font(.ae(size: 13))
                        .foregroundStyle(AE.textSecondary)
                        .padding(.top, 8)

                    VStack(spacing: 12) {
                        TextField("11 位手机号", text: $phone)
                            .keyboardType(.numberPad)
                            .font(.ae(size: 16))
                            .foregroundStyle(AE.brandInk)
                            .padding(.horizontal, 14).padding(.vertical, 14)
                            .glassSurface(cornerRadius: 14, material: .ultraThinMaterial,
                                          fillOpacity: 0.12, strokeOpacity: 0.22)
                        HStack(spacing: 10) {
                            TextField("6 位验证码", text: $code)
                                .keyboardType(.numberPad)
                                .font(.ae(size: 16))
                                .foregroundStyle(AE.brandInk)
                                .padding(.horizontal, 14).padding(.vertical, 14)
                                .glassSurface(cornerRadius: 14, material: .ultraThinMaterial,
                                              fillOpacity: 0.12, strokeOpacity: 0.22)
                            Button(resendTitle) { Task { await send() } }
                                .disabled(!canSend)
                                .font(.ae(size: 13.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14).frame(height: 48)
                                .background(RoundedRectangle(cornerRadius: 14)
                                    .fill(canSend ? AE.accent : AE.accentSoft))
                        }
                        if !tip.isEmpty {
                            Text(tip)
                                .font(.ae(size: 12.5))
                                .foregroundStyle(AE.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Button { Task { await submit() } } label: {
                            Text(busy ? "请稍候…" : "确认绑定")
                                .font(.ae(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity).frame(height: 50)
                                .background(RoundedRectangle(cornerRadius: 14).fill(AE.accent))
                        }
                        .disabled(busy)
                    }
                    .padding(.top, 22)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 36)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .task {
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    private func send() async {
        guard APIClient.isMainlandPhone(phone) else { tip = "请输入 11 位中国大陆手机号"; return }
        tip = ""
        do {
            try await APIClient.sendPhoneCode(phone: phone, scene: "bind")
            sent = true
            until = Date().addingTimeInterval(60)
            tip = "验证码已发送"
        } catch {
            tip = error.localizedDescription
        }
    }

    private func submit() async {
        guard APIClient.isMainlandPhone(phone) else { tip = "请输入 11 位中国大陆手机号"; return }
        guard code.count == 6 else { tip = "请输入 6 位验证码"; return }
        guard let token = session.token, !token.isEmpty else { tip = "登录已过期，请重新登录"; return }
        busy = true
        tip = ""
        defer { busy = false }
        do {
            try await APIClient.bindPhone(phone: phone, code: code, token: token)
            AppGate.shared.toast = "手机号已绑定"
            dismiss()
        } catch {
            tip = error.localizedDescription
        }
    }
}
