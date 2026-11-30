import SwiftUI

/// 按订单聚合码：展示一张二维码，微信扫跳微信支付（金额固定），支付宝/QQ 扫跳支付宝。
/// 页面底部嵌「内测虚拟支付」入口（跳到虚拟支付 tab）。
struct AggQRView: View {
    @State private var orderNo = ""
    @State private var qrURL: URL? = nil
    @State private var amount = ""
    @State private var msg = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 8) {
                        Image(systemName: "qrcode").font(.system(size: 46))
                        Text("聚合收款码").font(.title2.weight(.semibold))
                        Text("一个码，微信扫跳微信、支付宝/QQ 扫跳支付宝")
                            .font(.footnote).foregroundStyle(.secondary)
                    }

                    HStack {
                        TextField("LY 开头的订单号", text: $orderNo)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("生成") { Task { await load() } }.buttonStyle(.borderedProminent)
                            .disabled(orderNo.isEmpty || busy)
                    }

                    if busy { ProgressView() }
                    if !msg.isEmpty {
                        Label(msg, systemImage: "info.circle.fill").font(.footnote)
                            .foregroundStyle(qrURL == nil ? .red : .secondary)
                    }

                    if let u = qrURL {
                        VStack(spacing: 10) {
                            AsyncImage(url: u) { phase in
                                switch phase {
                                case .success(let img):
                                    img.resizable().scaledToFit().frame(width: 260, height: 260)
                                        .padding(10).background(.white)
                                case .failure:
                                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                                default:
                                    ProgressView().frame(width: 260, height: 260)
                                }
                            }
                            if !amount.isEmpty {
                                Text("¥\(amount)").font(.system(size: 30, weight: .bold))
                            }
                            Text("订单 \(orderNo.uppercased())").font(.caption).foregroundStyle(.secondary)
                            Text("微信扫 → 微信支付（金额已填好）\n支付宝 / QQ 扫 → 支付宝支付")
                                .font(.caption).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                    Spacer(minLength: 20)
                }
                .padding()
            }
            .navigationTitle("聚合码")
        }
    }

    private func load() async {
        busy = true; msg = ""; qrURL = nil
        let no = orderNo.trimmingCharacters(in: .whitespaces).uppercased()
        do {
            let d = try await API.shared.order(no)
            var amt = 0.0
            if let x = d["amount"] as? Double { amt = x }
            else if let x = d["amount"] as? Int { amt = Double(x) }
            else if let x = d["amount"] as? String { amt = Double(x) ?? 0 }
            amount = String(format: "%.2f", amt)
            qrURL = URL(string: Config.server + "/api/testpay/agg/" + no + "?t=" + UUID().uuidString)
            msg = "已生成"
        } catch {
            msg = error.localizedDescription
        }
        busy = false
    }
}
