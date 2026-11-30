import SwiftUI

/// 扫码登录：App 扫「网页后台」显示的二维码（内容是一个 confirm-page URL，
/// 里面带 ticket），解析出 ticket 后用当前登录 token 调 /qr/confirm 完成登录。
///
/// 扫码器统一用 QRScannerView（健壮版），不再自己实现 AVCaptureSession。
struct ScanLoginView: View {
    @ObservedObject private var cfg = Config.shared
    @State private var msg = "把摄像头对准电脑后台「扫码登录」的二维码"
    @State private var ok = false
    @State private var showScanner = false
    @State private var busy = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "qrcode.viewfinder").font(.system(size: 56))
            Text("扫码登录后台").font(.title2.weight(.semibold))
            Text("扫描电脑后台显示的登录二维码，扫描后本 App 会确认登录，浏览器自动进入后台。")
                .font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal)

            if !msg.isEmpty {
                Label(msg, systemImage: ok ? "checkmark.circle.fill" : "info.circle.fill")
                    .foregroundStyle(ok ? .green : .orange).font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

            if busy { ProgressView() }

            Button { showScanner = true } label: {
                Label("开始扫码", systemImage: "camera").fontWeight(.semibold)
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy || !cfg.hasToken)

            if !cfg.hasToken {
                Text("先回到「我的」登录账号，再来扫登录码")
                    .font(.caption).foregroundStyle(.orange)
            }
            Spacer()
        }
        .padding()
        .navigationTitle("扫码登录")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showScanner) {
            QRScannerView(
                onFound: { s in
                    showScanner = false
                    Task { await confirm(s) }
                },
                onCancel: { showScanner = false }
            )
            .ignoresSafeArea()
        }
    }

    private func confirm(_ code: String) async {
        busy = true
        defer { busy = false }

        // 从扫码内容里抠出 ticket 参数（兼容 confirm-page?ticket=xxx）
        var ticket = code
        if let url = URL(string: code),
           let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           let t = q.first(where: { $0.name == "ticket" })?.value {
            ticket = t
        }
        guard !ticket.isEmpty else {
            ok = false; msg = "二维码里没有找到票据"; return
        }
        do {
            let d = try await API.shared.qrConfirm(ticket: ticket, token: cfg.token)
            ok = true
            msg = "已确认登录：\(d["user"] as? String ?? cfg.username)，浏览器会自动跳转"
        } catch {
            ok = false; msg = error.localizedDescription
        }
    }
}
