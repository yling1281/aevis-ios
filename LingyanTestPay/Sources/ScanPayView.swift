import SwiftUI
import UIKit

/// 扫一扫：用 App 当扫码枪，去扫电脑/网页上的聚合收款码，扫完直接模拟支付发码。
///
/// 一个入口识别两种码：
///   · 收款码（内容含 LY 订单号）→ 查金额 → 点「模拟支付」→ 出激活码
///   · 登录码（内容含 ticket=）  → 用当前账号确认登录，浏览器自动进后台
struct ScanPayView: View {
    @ObservedObject private var cfg = Config.shared

    @State private var showScanner = false
    @State private var manualNo = ""
    @State private var orderNo = ""
    @State private var amount = ""
    @State private var orderStatus = ""
    @State private var loading = false
    @State private var paying = false
    @State private var msg = ""
    @State private var isErr = false
    @State private var code = ""
    @State private var loginOK = false
    @State private var rawCode = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    header

                    Button {
                        msg = ""; isErr = false
                        showScanner = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "camera.viewfinder")
                            Text("扫一扫").fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    if loginOK { loginCard }
                    if !orderNo.isEmpty { orderCard }
                    if !code.isEmpty { codeCard }

                    if !msg.isEmpty {
                        Label(msg, systemImage: isErr ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(isErr ? .red : .green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }

                    manualCard
                    if !rawCode.isEmpty { rawCard }
                    Spacer(minLength: 8)
                }
                .padding()
            }
            .navigationTitle("扫一扫")
            .sheet(isPresented: $showScanner) {
                QRScannerView(
                    onFound: { s in
                        showScanner = false
                        rawCode = s
                        handle(s)
                    },
                    onCancel: { showScanner = false }
                )
                .ignoresSafeArea()
            }
        }
    }

    // MARK: - 组件

    private var header: some View {
        VStack(spacing: 6) {
            Image(systemName: "qrcode.viewfinder").font(.system(size: 44))
            Text("扫聚合码 · 模拟支付").font(.title3.weight(.semibold))
            Text("对着电脑上那一单的聚合收款码扫一下，自动带出金额，点一下就出激活码")
                .font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.bottom, 2)
    }

    private var loginCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("登录已确认", systemImage: "person.badge.key.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.green)
            Text("浏览器那边会自动进入后台，不用再输密码。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }

    private var orderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("订单").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(orderNo).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("¥").font(.title3.weight(.semibold))
                Text(amount.isEmpty ? "--" : amount)
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                Spacer()
                if !orderStatus.isEmpty {
                    Text(statusText).font(.caption)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(statusColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(statusColor)
                }
            }

            Button {
                Task { await doPay() }
            } label: {
                HStack(spacing: 8) {
                    if paying { ProgressView().tint(.white) }
                    Text(paying ? "处理中…" : (cfg.allowed ? "模拟支付并发码" : "模拟支付"))
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(.black)
            .disabled(paying || orderStatus == "done")

            if !cfg.allowed && !cfg.username.isEmpty {
                Text("当前账号 \(cfg.username) 没有内测权限，去「我的」看白名单")
                    .font(.caption2).foregroundStyle(.orange)
            }
            if !cfg.hasToken {
                Text("还没登录账号，先去「我的」登录")
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var codeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("激活码").font(.caption).foregroundStyle(.secondary)
            Text(code)
                .font(.system(size: 26, weight: .bold, design: .monospaced))
                .textSelection(.enabled)
            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = code
                    msg = "激活码已复制"
                    isErr = false
                } label: {
                    Label("复制", systemImage: "doc.on.doc").font(.footnote)
                }
                .buttonStyle(.bordered)
                Button {
                    Task { await loadOrder(orderNo) }
                } label: {
                    Label("刷新状态", systemImage: "arrow.clockwise").font(.footnote)
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
    }

    private var manualCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("扫不出来？手动输订单号").font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("LY261130XXXX", text: $manualNo)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                Button("查单") {
                    let no = manualNo.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    guard !no.isEmpty else { return }
                    Task { await loadOrder(no) }
                }
                .buttonStyle(.bordered)
                .disabled(loading || manualNo.isEmpty)
            }
            if loading { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var rawCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("上次扫码内容").font(.caption2).foregroundStyle(.secondary)
            Text(rawCode).font(.caption2.monospaced())
                .foregroundStyle(.secondary).lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 逻辑

    private var statusText: String {
        switch orderStatus {
        case "pending": return "待支付"
        case "paid": return "已支付"
        case "done": return "已发码"
        case "canceled": return "已取消"
        default: return orderStatus
        }
    }

    private var statusColor: Color {
        switch orderStatus {
        case "done": return .green
        case "paid": return .blue
        case "canceled": return .gray
        default: return .orange
        }
    }

    private func handle(_ s: String) {
        msg = ""; isErr = false; code = ""; loginOK = false

        // 登录码
        if let t = queryValue(s, "ticket"), !t.isEmpty {
            Task { await confirmLogin(t) }
            return
        }

        // 收款码
        if let no = extractOrderNo(s) {
            manualNo = no
            Task { await loadOrder(no) }
            return
        }

        isErr = true
        msg = "这个码不是零砚的收款码，也不是登录码"
    }

    private func queryValue(_ s: String, _ name: String) -> String? {
        guard let u = URL(string: s),
              let items = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        return items.first(where: { $0.name == name })?.value
    }

    private func extractOrderNo(_ s: String) -> String? {
        let up = s.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let exact = "^LY[0-9A-Z]{6,16}$"
        if up.range(of: exact, options: .regularExpression) != nil { return up }
        if let u = URL(string: s) {
            for comp in u.pathComponents.reversed() {
                let c = comp.uppercased()
                if c.range(of: exact, options: .regularExpression) != nil { return c }
            }
        }
        if let r = up.range(of: "LY[0-9]{6}[0-9A-Z]{0,10}", options: .regularExpression) {
            return String(up[r])
        }
        return nil
    }

    private func num(_ v: Any?) -> String? {
        if let d = v as? Double { return String(format: "%.2f", d) }
        if let i = v as? Int { return String(format: "%.2f", Double(i)) }
        if let s = v as? String, let d = Double(s) { return String(format: "%.2f", d) }
        return nil
    }

    private func loadOrder(_ no: String) async {
        loading = true
        orderNo = no
        code = ""
        do {
            let d = try await API.shared.order(no)
            amount = num(d["pay_amount"]) ?? num(d["amount"]) ?? "0.00"
            orderStatus = (d["status"] as? String) ?? ""
            msg = ""
            isErr = false
        } catch {
            orderNo = ""
            amount = ""
            orderStatus = ""
            isErr = true
            msg = error.localizedDescription
        }
        loading = false
    }

    private func doPay() async {
        guard cfg.hasToken else {
            isErr = true; msg = "先到「我的」用账号登录，再回来模拟支付"
            return
        }
        paying = true
        msg = ""
        do {
            let d = try await API.shared.virtualPay(orderNo: orderNo, token: cfg.token)
            code = (d["verify_code"] as? String) ?? ""
            isErr = false
            msg = (d["msg"] as? String) ?? "已完成"
            orderStatus = "done"
            if code.isEmpty {
                isErr = true
                msg = "支付成功但后端没返回激活码，去后台确认一下这单状态"
            }
        } catch {
            isErr = true
            msg = error.localizedDescription
        }
        paying = false
    }

    private func confirmLogin(_ ticket: String) async {
        guard cfg.hasToken else {
            isErr = true
            msg = "先到「我的」登录账号，再扫登录码"
            return
        }
        do {
            let d = try await API.shared.qrConfirm(ticket: ticket, token: cfg.token)
            loginOK = true
            isErr = false
            msg = "已确认登录：\((d["user"] as? String) ?? cfg.username)"
        } catch {
            isErr = true
            msg = error.localizedDescription
        }
    }
}
