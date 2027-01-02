import SwiftUI
import UIKit
import CoreImage

/// App 内扫码支付面板（半屏 + 磨砂玻璃，2026-12-14 19:51 用户新口径）。
///
/// 用户原话：「我要的可能是那个就是说支付，就是说在 APP 里面完成吧，就不跳转到浏览器了。
/// 微信的话呢，就是截图扫码啊。」—— 覆盖 2026-12-10 的「所有渠道都不在 App 内画二维码」。
///
/// 现在的流程（**全程不跳浏览器**）：
///   下单 → 本面板直接拉起
///   → 拉 `GET /v1/shop/paylink/<单号>/pay?type=wxpay|alipay` 拿服务端出码内容
///   → 本地 `CIQRCodeGenerator` 现画二维码（白底黑码、整数像素模块、四周静区）
///   → 用户「另一台手机扫」或「截图后在微信扫一扫里选相册识别」
///   → 静默查单（每 4 秒一次、最多 75 次 ≈5 分钟；回前台立刻补一次）→ 到账 `onPaid`。
///
/// 兜底顺序：
///   1. `/pay` 给了 `qrcode` → 画它；
///   2. `qrcode` 空但 `scheme` 非空（少数通道回 `weixin://…`）→ 直接拉起 scheme；
///   3. 两者都空 → 用下单返回的聚合短链 / 收银台地址出码；
///   4. 还拿不到 → 只剩「复制支付链接 + 手动查询」。
///
/// 金额 / 订单号 / 通道一律用服务端返回值（`/pay` 的 `amount` / 下单返回的 `priceYuan`），
/// 客户端不自己算。
struct PayQRView: View {
    @Environment(\.dismiss) private var dismiss
    /// 回前台要立刻补查一次：用户付完切回来，最多等一个轮询间隔太钝。
    @Environment(\.scenePhase) private var scenePhase

    /// 订单号（`/pay` 与查单都用它；订单号本身就是凭证）。
    let orderID: String
    /// `/pay?type=` 用的渠道：`"wxpay"`（微信 / 易支付）或 `"alipay"`。
    let payType: String
    /// 标题，由调用方拼（「扫码支付 · 充值 100 墨点」）
    let title: String
    /// 服务端真实通道（`alipay` / `epay` / `wxpay`），只影响文案。
    let channel: String
    /// 下单时服务端给的实付金额（形如 "19.90"）；`/pay` 再回一次 amount，优先它。
    let amountYuan: String
    /// 兜底链接：下单返回的聚合短链（或收银台地址），出码失败时复制给用户。
    let fallbackLink: String
    /// 查单闭包：返回到账结果（paid == false 视为本轮未到账）
    let verify: () async throws -> APIClient.PayVerifyResult
    /// 到账回调：关弹窗 + 弹成功动效由调用方处理
    let onPaid: (APIClient.PayVerifyResult) -> Void

    @State private var qrImage: UIImage? = nil
    /// 真正编码进二维码的内容（服务端 `/pay` 的 `qrcode`，或兜底链接）。
    @State private var qrText = ""
    @State private var loading = true
    /// 提示 / 报错文案（服务端 msg 或本地兜底说明）。
    @State private var notice = ""
    /// `/pay` 返回的金额（服务端口径，优先于调用方传的 amountYuan）。
    @State private var serverAmount = ""
    @State private var confirming = false
    @State private var statusKind: StatusKind = .pending
    @State private var statusText = "等待付款…"

    private enum StatusKind { case pending, scanned, done, bad }

    /// 支付宝通道：文案换成支付宝（只有支付宝被唤起失败退回来时才走这里）。
    private var isAlipay: Bool {
        channel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "alipay"
    }

    /// 按钮 / 文案上的渠道名。
    private var brandName: String { isAlipay ? "支付宝" : "微信" }

    /// 面板上展示的金额：`/pay` 的 amount 优先，其次下单返回的 priceYuan。
    private var shownAmount: String {
        let s = serverAmount.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? amountYuan.trimmingCharacters(in: .whitespacesAndNewlines) : s
    }

    /// 订单号后 8 位（对账用，不暴露完整单号）。
    private var orderTail: String { String(orderID.suffix(8)) }

    /// 复制给用户的链接：优先下单返回的聚合短链，没有就用当前码内容。
    private var copyContent: String {
        let fb = fallbackLink.trimmingCharacters(in: .whitespacesAndNewlines)
        if fb.lowercased().hasPrefix("http") { return fb }
        return qrText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    init(
        orderID: String,
        payType: String,
        title: String,
        channel: String = "wxpay",
        amountYuan: String = "",
        fallbackLink: String = "",
        verify: @escaping () async throws -> APIClient.PayVerifyResult,
        onPaid: @escaping (APIClient.PayVerifyResult) -> Void
    ) {
        self.orderID = orderID
        self.payType = payType
        self.title = title
        self.channel = channel
        self.amountYuan = amountYuan
        self.fallbackLink = fallbackLink
        self.verify = verify
        self.onPaid = onPaid
    }

    /// 扫码引导：用户要的是「截图扫码」，这句话必须明写。
    private var scanHint: String {
        if isAlipay {
            return "用另一台手机扫码，或截图后在支付宝扫一扫里选相册识别"
        }
        return "点「复制链接并打开微信」，把链接粘贴给文件传输助手并点开即可付款；或截图后在微信扫一扫里选相册识别"
    }

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .bottom) {
            // 上半屏只压暗、不铺底：sheet 背景透明，背后页面透出来 → 半屏观感
            // 2026-11-25：**取消点击空白处关闭** —— 用户明确要求只有按钮出口。
            Color.black.opacity(0.10)
                .ignoresSafeArea()

            panel
        }
        .presentationDetents([.fraction(0.86)])   // iOS 16.0+ 可用
        // 禁止下滑关闭：付款过程中误滑关掉会丢掉订单上下文
        .interactiveDismissDisabled()
        .glassSheetBackground()                   // 16.4+ 走兼容包装，低版本退回系统默认底
        // 一出现：先拉服务端出码内容并画码，再进静默查单（每 4 秒一次、最多 5 分钟）
        .task {
            await loadQR()
            await autoWatch()
        }
        .onChange(of: scenePhase) { phase in
            guard phase == .active, statusKind != .done else { return }
            Task { _ = await quickCheck() }
        }
    }

    private var panel: some View {
        VStack(spacing: 12) {
            Text(title)
                .font(.ae(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(AE.accent)
                .multilineTextAlignment(.center)
                .lineLimit(2)

            // 金额 + 订单后 8 位（都是服务端值）
            HStack(spacing: 8) {
                if !shownAmount.isEmpty {
                    Text("¥\(shownAmount)")
                        .font(.ae(size: 20, weight: .heavy, design: .rounded))
                        .foregroundStyle(AE.textPrimary)
                }
                if !orderTail.isEmpty {
                    Text("订单尾号 \(orderTail)")
                        .font(.ae(size: 11.5, weight: .medium))
                        .foregroundStyle(AE.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .glassSurface(in: Capsule(), material: .thin,
                                      fillOpacity: 0.10, strokeOpacity: 0.18)
                }
            }

            // 二维码卡片（白底黑码，220pt；静区由渲染器画在图里）
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white)
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.black.opacity(0.06), lineWidth: 1)

                if let qrImage {
                    Image(uiImage: qrImage)
                        .interpolation(.none)          // 最近邻：模块边缘不糊
                        .resizable()
                        .scaledToFit()
                        .frame(width: 220, height: 220)
                } else if loading {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("正在获取付款码…")
                            .font(.ae(size: 12))
                            .foregroundStyle(Color.black.opacity(0.55))
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "qrcode")
                            .font(.ae(size: 34, weight: .light))
                            .foregroundStyle(Color.black.opacity(0.35))
                        Text(notice.isEmpty ? "暂时拿不到付款码" : notice)
                            .font(.ae(size: 12))
                            .foregroundStyle(Color.black.opacity(0.6))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 18)
                    }
                }
            }
            .frame(width: 244, height: 244)
            .shadow(color: Color.black.opacity(0.06), radius: 10, y: 4)

            Text(scanHint)
                .font(.ae(size: 12.5, weight: .medium))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Button { copyLink() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.doc")
                        .font(.ae(size: 13, weight: .semibold))
                    Text(isAlipay ? "复制支付链接" : "复制链接并打开微信")
                        .font(.ae(size: 14, weight: .medium))
                }
                .foregroundStyle(AE.accent)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .glassCard(cornerRadius: 21, material: .thin,
                           tintOpacity: 0.08, strokeOpacity: 0.18)
            }
            .buttonStyle(.plain)

            Text(statusText)
                .font(.ae(size: 12.5, weight: .medium))
                .foregroundStyle(statusColor)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            // 底部固定两个动作：取消 / 我已付好，查询（只有这两个出口，点空白不关）
            HStack(spacing: 10) {
                Button { dismiss() } label: {
                    Text("取消")
                        .font(.ae(size: 15, weight: .medium))
                        .foregroundStyle(AE.accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .glassCard(cornerRadius: 23, material: .thin,
                                   tintOpacity: 0.08, strokeOpacity: 0.18)
                }
                .buttonStyle(.plain)

                Button { Task { await confirmPayment() } } label: {
                    Text(confirming ? "正在检查…" : "我已付好，查询")
                        .font(.ae(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(confirming ? AE.accentDeep.opacity(0.45) : AE.accentDeep,
                                    in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(confirming)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        // 磨砂面板：Material 糊掉背后页面 + 半透明白提亮
        .glassCard(cornerRadius: AE.sheetRadius, material: .regular,
                   tintOpacity: 0.42, strokeOpacity: 0.28)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .animation(.easeInOut(duration: 0.18), value: confirming)
    }

    private var statusColor: Color {
        switch statusKind {
        case .done: return AE.accent
        case .bad: return Color.hex(0xE5484D)
        case .scanned: return AE.warm
        case .pending: return AE.textSecondary
        }
    }

    // MARK: - 出码（服务端 /pay → 本地画二维码）

    /// 拉服务端出码内容并画成二维码。降级顺序见文件头注释。
    @MainActor
    private func loadQR() async {
        loading = true
        notice = ""
        var code = ""
        var scheme = ""

        if !orderID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let r = try? await APIClient.paylinkPay(orderID: orderID, type: payType) {
                if r.ok {
                    code = r.qrcode.trimmingCharacters(in: .whitespacesAndNewlines)
                    scheme = r.scheme.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !r.amount.isEmpty { serverAmount = r.amount }
                } else if !r.msg.isEmpty {
                    notice = r.msg
                }
            }
        }

        // 服务端没给码：用下单时拿到的聚合短链 / 收银台地址兜底出码
        if code.isEmpty {
            let fb = fallbackLink.trimmingCharacters(in: .whitespacesAndNewlines)
            if fb.lowercased().hasPrefix("http") { code = fb }
        }

        // 没码可画、但通道给了 App scheme（少数通道回 weixin://…）：直接拉起它
        if code.isEmpty, !scheme.isEmpty {
            openScheme(scheme)
        }

        qrText = code
        guard !code.isEmpty else {
            loading = false
            if notice.isEmpty { notice = "服务端没有返回可用的付款码，请关闭后重新下单" }
            statusKind = .bad
            statusText = "暂时拿不到付款码，可点「\(isAlipay ? "复制支付链接" : "复制链接并打开微信")」完成付款"
            return
        }

        let img = PayQRCodeRenderer.make(code, side: 220)
        qrImage = img
        loading = false
        if img == nil {
            statusKind = .bad
            statusText = "付款码生成失败，可点「\(isAlipay ? "复制支付链接" : "复制链接并打开微信")」完成付款"
        }
    }

    /// 拉起通道给的 App scheme（只在没有 qrcode 时用；不会跳浏览器）。
    @MainActor
    private func openScheme(_ scheme: String) {
        guard let u = URL(string: scheme.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        UIApplication.shared.open(u, options: [:]) { ok in
            if !ok {
                Task { @MainActor in
                    statusKind = .bad
                    statusText = "没能打开\(brandName)，请用另一台手机扫码，或点「\(isAlipay ? "复制支付链接" : "复制链接并打开微信")」完成付款"
                }
            }
        }
    }

    /// 兜底：微信链接复制到剪贴板 + 拉起微信（ZPAY 链接只能在微信内打开，不跳浏览器）。
    private func copyLink() {
        let link = copyContent
        guard !link.isEmpty else {
            statusKind = .bad
            statusText = "暂时没有可复制的链接，请关闭后重新下单"
            return
        }
        UIPasteboard.general.string = link
        statusKind = .pending
        if isAlipay {
            statusText = "链接已复制，粘到支付宝里打开就能付款"
            return
        }
        statusText = "链接已复制并打开微信：粘贴给「文件传输助手」→ 点开链接付款；付完切回本页自动确认"
        // 2027-01-02：ZPAY 支付链接必须在微信内打开（微信里会 302 到 wxpay2 走 OAuth+JSAPI）。
        if let wx = URL(string: "weixin://"), UIApplication.shared.canOpenURL(wx) {
            UIApplication.shared.open(wx, options: [:], completionHandler: nil)
        }
    }

    // MARK: - 行为：自动查单（主）/ 手动检查（兜底）

    /// 静默自动查单：每 4 秒一次、最多 75 次（≈5 分钟）。
    /// 不打断用户 —— 期间只查单，不动状态文案；查到已付才翻成功。
    @MainActor
    private func autoWatch() async {
        for _ in 0..<75 {
            if Task.isCancelled || statusKind == .done { return }
            if await quickCheck() { return }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if Task.isCancelled { return }
        }
        guard statusKind != .done else { return }
        statusKind = .bad
        statusText = "还没查到这笔付款，确认已付就点一次「我已付好，查询」"
    }

    /// 查一次；已付就翻成功并回调。返回是否已到账。
    @discardableResult
    @MainActor
    private func quickCheck() async -> Bool {
        if Task.isCancelled || statusKind == .done { return false }
        do {
            let r = try await verify()
            guard r.paid else { return false }
            guard statusKind != .done else { return true }
            statusKind = .done
            statusText = "支付成功"
            onPaid(r)            // 调用方关闭弹窗并弹成功动效
            return true
        } catch {
            return false             // 网络抖动：本轮跳过，下一轮再试
        }
    }

    /// 点「我已付好，查询」后：置 confirming → 每 2 秒查单，最多 12 次（约 24 秒）。
    /// 到账 → onPaid；超时未到账 → 回面板 + 失败提示；网络抖动本轮跳过不中断。
    @MainActor
    private func confirmPayment() async {
        guard !confirming else { return }
        confirming = true
        statusKind = .scanned
        statusText = "正在确认支付…"

        var paidResult: APIClient.PayVerifyResult? = nil
        for _ in 0..<12 {
            if Task.isCancelled { return }
            do {
                let r = try await verify()
                if r.paid {
                    paidResult = r
                    break
                }
            } catch {
                // 查单网络错误：本轮跳过，下一轮重试
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }

        confirming = false
        if let paidResult {
            statusKind = .done
            statusText = "支付成功"
            onPaid(paidResult)   // 调用方关闭弹窗并弹成功动效
        } else {
            // 面板全过程可见，这里只改状态提示即可
            statusKind = .bad
            statusText = "还没查到这笔付款，确认已付就再点一次「我已付好，查询」"
        }
    }
}

// MARK: - 二维码渲染（CoreImage + UIGraphicsImageRenderer）

/// 本地画二维码（2026-12-14 19:51 用户：「微信的话呢，就是截图扫码啊」）。
///
/// 做法：`CIQRCodeGenerator`（纠错级 M）→ 取原始位图 → 用 `UIGraphicsImageRenderer`
/// 按**整数像素模块**最近邻重画，白底黑码，四周留 3 个模块的静区（≈12pt）。
/// 不用任何第三方库；也不靠 CIFilter 的输出尺寸硬撑（那样放大后会发糊）。
enum PayQRCodeRenderer {
    /// 静区宽度（单位：模块）。3 个模块 ≈ 12pt，扫码器认得出。
    private static let quietModules = 3

    /// 把文本画成二维码图（白底黑码 + 静区）。
    /// - Parameters:
    ///   - text: 要编码的内容（服务端 `qrcode` 字段原样，不做任何改写）。
    ///   - side: 交付的点尺寸（220pt 时每模块约 4pt）。
    /// - Returns: 生成失败（空串 / 过滤器不可用）返回 nil。
    static func make(_ text: String, side: CGFloat = 220) -> UIImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }

        // CIQRCodeGenerator 的输出是「1pt = 1 模块」（自带 1 模块细边，我们再加静区）
        let modules = Int(output.extent.width.rounded())
        guard modules > 0 else { return nil }

        // 先取 1:1 原始位图（先 createCGImage 再最近邻放大，避免 CI 采样插值糊边）
        guard let cg = CIContext(options: nil).createCGImage(output, from: output.extent) else { return nil }

        let total = modules + quietModules * 2
        let screenScale = max(1, UIScreen.main.scale)
        // 每个模块占整数个像素（向下取整 → 整张图是整数像素，最近邻绘制零模糊）
        let pxPerModule = max(1, Int((side * screenScale).rounded(.down)) / total)
        let pixelSide = pxPerModule * total

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1                 // 这里按像素算，交付时再套 screenScale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: pixelSide, height: pixelSide),
                                               format: format)
        let img = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: pixelSide, height: pixelSide))
            ctx.cgContext.interpolationQuality = .none
            let origin = quietModules * pxPerModule
            let codeSide = modules * pxPerModule
            ctx.cgContext.draw(cg, in: CGRect(x: origin, y: origin, width: codeSide, height: codeSide))
        }
        // 以点尺寸交付：SwiftUI 里 frame(220pt) 正好原样显示，不会二次缩放
        guard let cgImg = img.cgImage else { return nil }
        return UIImage(cgImage: cgImg, scale: screenScale, orientation: .up)
    }
}

// MARK: - 静默查单浮条（2026-12-14）

/// 下单后**不再弹半屏收银台面板**（用户原话：「那现在查单的话就不用弹那个弹窗了」），
/// 改成页面顶部一条轻量胶囊：小转圈 + 「正在确认到账…」+「看不到了？」兜底入口。
///
/// 为什么写在 `PayQRView.swift`：本文件是支付观感的唯一归属，商城 / 会员两页共用同一个
/// 组件才不会越改越不一样；同时**不新增文件**（pbxproj 在 Windows 上手改容易炸）。
///
/// - `note` 为空 → 等待态：转圈 + 提示 + 「看不到了？」（打开原面板）；
/// - `note` 非空 → 超时态：不转圈，只显示一句人话（调用方 3 秒后自己收起来）。
///
/// 它不是弹窗：由调用方当成页面顶部**一行**插在返回胶囊下面，不抢占 presenter、
/// 不挡操作、也不盖住返回键。
struct PayWatchPill: View {
    var note: String = ""
    var onOpenPanel: () -> Void = {}

    private var isWaiting: Bool {
        note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(spacing: 8) {
            if isWaiting {
                ProgressView()
                    .progressViewStyle(.circular)
                    .scaleEffect(0.62)
                    .frame(width: 14, height: 14)
            } else {
                Image(systemName: "clock")
                    .font(.ae(size: 11, weight: .semibold))
                    .foregroundStyle(AE.textSecondary)
            }

            Text(isWaiting ? "正在确认到账…" : note)
                .font(.ae(size: 12, weight: .medium))
                .foregroundStyle(AE.textPrimary)
                .lineLimit(1)

            if isWaiting {
                Button(action: onOpenPanel) {
                    Text("看不到了？")
                        .font(.ae(size: 11.5, weight: .semibold))
                        .foregroundStyle(AE.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .glassSurface(in: Capsule(), material: .thin, tint: AE.accent,
                      fillOpacity: 0.12, strokeOpacity: 0.22)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .accessibilityElement(children: .combine)
    }
}
