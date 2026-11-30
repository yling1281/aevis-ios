import SwiftUI
import AVFoundation
import UIKit
import AudioToolbox

/// 健壮版二维码扫码器。
///
/// 老版本闪退的根因：在没有真正接上摄像头输入时就去设置
/// `metadataObjectTypes`，AVFoundation 会直接抛 ObjC 异常把 App 干掉
/// （权限被拒、摄像头被微信占用、addInput 静默失败都会踩到）。
/// 这里做了：权限预检 + canAddInput/canAddOutput + availableMetadataObjectTypes 交集
/// + begin/commitConfiguration + 后台队列 startRunning，任何一步失败都只降级提示，不崩。
struct QRScannerView: UIViewControllerRepresentable {
    let onFound: (String) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> QRScannerVC {
        let vc = QRScannerVC()
        vc.onFound = onFound
        vc.onCancel = onCancel
        return vc
    }

    func updateUIViewController(_ uiViewController: QRScannerVC, context: Context) {}
}

final class QRScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onFound: ((String) -> Void)?
    var onCancel: (() -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "cn.lingyan.testpay.scan")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var device: AVCaptureDevice?
    private var handled = false
    private var configured = false
    private var torchOn = false
    private var running = false

    private let maskLayer = CAShapeLayer()
    private let frameLayer = CAShapeLayer()
    private let hintLabel = UILabel()
    private let titleLabel = UILabel()
    private let cancelButton = UIButton(type: .system)
    private let torchButton = UIButton(type: .system)

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        buildOverlay()
        prepare()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let pl = previewLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pl.frame = view.bounds
        layoutMask()
        CATransaction.commit()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
    }

    // MARK: - 界面

    private func buildOverlay() {
        titleLabel.text = "扫一扫"
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.textAlignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)

        hintLabel.text = "对准聚合收款码 / 登录码"
        hintLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        hintLabel.font = .systemFont(ofSize: 13)
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 0
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hintLabel)

        cancelButton.setTitle("取消", for: .normal)
        cancelButton.setTitleColor(.white, for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 16)
        cancelButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(cancelButton)

        torchButton.setTitle("手电筒", for: .normal)
        torchButton.setTitleColor(.white, for: .normal)
        torchButton.titleLabel?.font = .systemFont(ofSize: 15)
        torchButton.addTarget(self, action: #selector(torchTapped), for: .touchUpInside)
        torchButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(torchButton)

        maskLayer.fillRule = .evenOdd
        maskLayer.fillColor = UIColor.black.withAlphaComponent(0.55).cgColor
        view.layer.addSublayer(maskLayer)

        frameLayer.fillColor = UIColor.clear.cgColor
        frameLayer.strokeColor = UIColor.white.cgColor
        frameLayer.lineWidth = 2
        frameLayer.cornerRadius = 16
        view.layer.addSublayer(frameLayer)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            titleLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            cancelButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            cancelButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            hintLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -66),

            torchButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            torchButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -22),
        ])
    }

    private func layoutMask() {
        let side = min(view.bounds.width, view.bounds.height) * 0.62
        let rect = CGRect(x: (view.bounds.width - side) / 2,
                          y: (view.bounds.height - side) / 2,
                          width: side, height: side)
        let path = UIBezierPath(rect: view.bounds)
        path.append(UIBezierPath(roundedRect: rect, cornerRadius: 16))
        maskLayer.path = path.cgPath
        maskLayer.frame = view.bounds
        frameLayer.path = UIBezierPath(roundedRect: rect, cornerRadius: 16).cgPath
        frameLayer.frame = view.bounds
    }

    private func setHint(_ text: String) {
        DispatchQueue.main.async { self.hintLabel.text = text }
    }

    // MARK: - 权限 + 配置

    private func prepare() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndStart()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted {
                    self.configureAndStart()
                } else {
                    self.showDenied()
                }
            }
        default:
            showDenied()
        }
    }

    private func showDenied() {
        setHint("没有摄像头权限\n去 iPhone 设置 → 零砚内测通 → 相机 打开后重试")
        torchButton.isHidden = true
    }

    private func configureAndStart() {
        sessionQueue.async { [weak self] in
            guard let self = self, !self.configured else { return }
            guard let dev = AVCaptureDevice.default(for: .video) else {
                self.setHint("这台设备没有可用的摄像头")
                return
            }
            self.device = dev

            guard let input = try? AVCaptureDeviceInput(device: dev) else {
                self.setHint("摄像头被占用，请关掉相机/微信后重试")
                return
            }

            self.session.beginConfiguration()
            self.session.sessionPreset = .high

            // 关键：加不上就立刻收手，绝不继续设置 metadataObjectTypes
            guard self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                self.setHint("摄像头被占用，请关掉相机/微信后重试")
                return
            }
            self.session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard self.session.canAddOutput(output) else {
                self.session.commitConfiguration()
                self.setHint("相机初始化失败，请重试")
                return
            }
            self.session.addOutput(output)

            // 关键：只设 session 真正支持的类型，否则抛异常闪退
            let available = output.availableMetadataObjectTypes
            if available.contains(.qr) {
                output.metadataObjectTypes = [.qr]
            } else if !available.isEmpty {
                output.metadataObjectTypes = available
            } else {
                self.session.commitConfiguration()
                self.setHint("这台设备不支持二维码识别")
                return
            }
            output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)

            self.session.commitConfiguration()
            self.configured = true

            DispatchQueue.main.async {
                let pl = AVCaptureVideoPreviewLayer(session: self.session)
                pl.videoGravity = .resizeAspectFill
                pl.frame = self.view.bounds
                self.view.layer.insertSublayer(pl, at: 0)
                // 遮罩和取景框放到预览层之上
                self.view.layer.addSublayer(self.maskLayer)
                self.view.layer.addSublayer(self.frameLayer)
                self.previewLayer = pl
                self.view.setNeedsLayout()
            }

            if !self.session.isRunning {
                self.session.startRunning()
                self.running = true
            }
        }
    }

    private func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.session.isRunning { self.session.stopRunning() }
            self.running = false
        }
    }

    // MARK: - 动作

    @objc private func closeTapped() {
        stopSession()
        onCancel?()
    }

    @objc private func torchTapped() {
        guard let dev = device, dev.hasTorch else {
            setHint("这台设备没有手电筒")
            return
        }
        guard (try? dev.lockForConfiguration()) != nil else { return }
        torchOn.toggle()
        dev.torchMode = torchOn ? .on : .off
        dev.unlockForConfiguration()
        torchButton.setTitle(torchOn ? "关闭手电筒" : "手电筒", for: .normal)
    }

    // MARK: - 扫到结果

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !handled else { return }
        guard let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let s = obj.stringValue, !s.isEmpty else { return }
        handled = true
        stopSession()
        AudioServicesPlaySystemSound(1057)
        onFound?(s)
    }
}
