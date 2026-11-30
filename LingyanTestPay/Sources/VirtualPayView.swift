import SwiftUI

/// 内测虚拟支付：输订单号 → 模拟付款 → 自动发码。需登录且在白名单。
struct VirtualPayView: View {
    @ObservedObject private var cfg = Config.shared
    @State private var orderNo = ""
    @State private var busy = false
    @State private var msg = ""
    @State private var ok = false
    @State private var lastCode = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "banknote").font(.system(size: 40))
                        Text("内测虚拟支付").font(.title3.weight(.semibold))
                        Text("模拟付款，不收真钱，自动走发码流程。仅白名单账号可用。")
                            .font(.footnote).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity).padding(.vertical, 8)
                }

                Section("当前账号") {
                    HStack {
                        Text(cfg.username.isEmpty ? "未登录" : cfg.username)
                        Spacer()
                        Label(cfg.allowed ? "有内测权限" : "无内测权限",
                              systemImage: cfg.allowed ? "checkmark.seal.fill" : "xmark.seal")
                            .foregroundStyle(cfg.allowed ? .green : .orange)
                            .font(.caption)
                    }
                    Button("刷新权限") { Task { await refreshMe() } }.font(.footnote)
                }

                Section("订单") {
                    TextField("LY 开头的订单号", text: $orderNo)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of: orderNo) { _ in lastCode = "" }
                }

                if !lastCode.isEmpty {
                    Section("激活码") {
                        Text(lastCode).font(.system(.title3, design: .monospaced).weight(.bold))
                        Button("复制") { UIPasteboard.general.string = lastCode }.font(.footnote)
                    }
                }

                if !msg.isEmpty {
                    Section {
                        Label(msg, systemImage: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(ok ? .green : .red).font(.footnote)
                    }
                }

                Section {
                    Button {
                        Task { await pay() }
                    } label: {
                        HStack { Spacer()
                            if busy { ProgressView() }
                            Text(busy ? "处理中…" : "模拟支付并自动发码").fontWeight(.semibold)
                            Spacer() }
                    }
                    .disabled(busy || orderNo.isEmpty || !cfg.allowed)
                } footer: {
                    Text(cfg.allowed ? "点击后会真实走发码逻辑，但不会产生任何收款。" : "你的账号还没有内测权限，请联系站长在白名单里添加。")
                }
            }
            .navigationTitle("虚拟支付")
        }
    }

    private func refreshMe() async {
        do {
            let d = try await API.shared.me(cfg.token)
            if let al = d["allowed"] as? Bool { cfg.allowed = al }
            msg = "权限已刷新"; ok = true
        } catch { msg = error.localizedDescription; ok = false }
    }

    private func pay() async {
        busy = true; msg = ""
        do {
            let d = try await API.shared.virtualPay(orderNo: orderNo.trimmingCharacters(in: .whitespaces).uppercased(), token: cfg.token)
            ok = true
            msg = d["msg"] as? String ?? "内测支付成功"
            lastCode = d["verify_code"] as? String ?? ""
        } catch { ok = false; msg = error.localizedDescription }
        busy = false
    }
}
