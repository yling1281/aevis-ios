import SwiftUI
import AVFoundation

/// 扫码登录：App 扫「网页后台」显示的二维码（内容是一个 confirm-page URL，
/// 里面带 ticket），解析出 ticket 后用当前登录 token 调 /qr/confirm 完成登录。
struct ScanLoginView: View {
    @ObservedObject private var cfg = Config.shared
    @State private var msg = "把摄像头对准电脑后台「扫码登录」的二维码"
    @State private var ok = false
    @State private var showScanner = false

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
                    .padding(.horizontal)
            }

            Button { showScanner = true } label: {
                Label("开始扫码", systemImage: "camera").fontWeight(.semibold)
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        }
        .padding()
        .navigationTitle("扫码登录")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showScanner) {
            ScannerView { code in
                showScanner = false
                Task { await confirm(code) }
            }
        }
    }

    private func confirm(_ code: String) async {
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

/// 极简扫码器（AVFoundation），扫到字符串就回调。
struct ScannerView: UIViewControllerRepresentable {
    let onFound: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerVC {
        let vc = ScannerVC()
        vc.onFound = onFound
        return vc
    }
    func updateUIViewController(_ uiViewController: ScannerVC, context: Context) {}
}

final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onFound: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var done = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            fallback(); return
        }
        session.addInput(input)
        let out = AVCaptureMetadataOutput()
        out.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
        out.metadataObjectTypes = [.qr]
        session.addOutput(out)
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.frame = view.bounds
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        session.startRunning()

        let cancel = UIButton(type: .system)
        cancel.setTitle("取消", for: .normal)
        cancel.frame = CGRect(x: 16, y: 40, width: 64, height: 40)
        cancel.addTarget(self, action: #selector(close), for: .touchUpInside)
        view.addSubview(cancel)
    }

    private func fallback() {
        let l = UILabel(frame: view.bounds)
        l.text = "无法打开摄像头"; l.textColor = .white; l.textAlignment = .center
        view.addSubview(l)
    }

    @objc private func close() { dismiss(animated: true) }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !done,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let s = obj.stringValue else { return }
        done = true
        session.stopRunning()
        dismiss(animated: true) { self.onFound?(s) }
    }
}
