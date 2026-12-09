import SwiftUI
import UIKit
import CoreImage

/// 聚合扫码支付弹窗：半屏 + 磨砂玻璃。
///
/// 2.8：下单响应里的 `pay_link` 是按扫码 App UA 自动跳微信/支付宝的短链，
/// 本地只生成**一个二维码**，微信和支付宝扫的是同一张图。老服务端没给 `pay_link` 时
/// 回落 `pay_url`，文案按 channel 区分，流程不变。
///
/// 流程：下单 → 本地用 `CIQRCodeGenerator` 生成二维码 → 用微信或支付宝扫码付款
/// → 点「未支付检查」→ 每 2 秒查单、最多 12 次（约 24 秒）：
///   · 到账 → `onPaid(result)`（调用方关闭弹窗并弹成功动效）；
///   · 未到账 → 二维码一直留在屏幕上，只把提示改成「支付失败，请重试」，不打断。
///
/// 版式（2026-11-22 改）：半屏磨砂卡片 —— `.presentationDetents([.fraction(0.78)])` 限高，
/// `glassSheetBackground()` 让 sheet 本身透明，内容用 `glassCard(material: .regular)` 做磨砂面板，
/// 上方留一层轻微压暗（不铺底色），背后的商城透出来，看起来就是半屏。
///
/// 二维码为什么之前是白框：`CIQRCodeGenerator` 产出的是 CIImage，
/// 旧实现直接 `UIImage(ciImage:)` 交给 `Image(uiImage:)` —— 这种 UIImage 没有 `cgImage`，
/// SwiftUI 渲染成一片空白。现在统一经 `CIContext.createCGImage` 转成 CGImage 再包 UIImage。
/// 也绝不走 `AsyncImage(url:)`：它只能加载远程/文件 URL，读不到内存里的图。
struct PayQRView: View {
    @Environment(\.dismiss) private var dismiss
    /// 回前台要立刻补查一次：用户去微信付完款切回来，最多等一个轮询间隔太钝。
    @Environment(\.scenePhase) private var scenePhase

    /// 二维码实际编码的内容：优先聚合短链，回落收银台地址。
    let payURL: String
    /// 是否聚合短链：决定文案说「微信或支付宝」还是只说单一渠道。
    let aggregated: Bool
    /// 用户下单时选的渠道（`"wxpay"` / `"alipay"`），仅用于回落文案，不参与二维码内容。
    let channel: String
    /// 标题，由调用方拼（「扫码支付 · 会员 X · 30 天」）
    let title: String
    /// 查单闭包：返回到账结果（paid == false 视为本轮未到账）
    let verify: () async throws -> APIClient.PayVerifyResult
    /// 到账回调：关弹窗 + 弹成功动效由调用方处理
    let onPaid: (APIClient.PayVerifyResult) -> Void

    @State private var qrImage: UIImage? = nil
    @State private var confirming = false
    @State private var statusKind: StatusKind = .pending
    @State private var statusText = "等待扫码付款…"

    private enum StatusKind { case pending, scanned, done, bad }

    /// 2026-12-10：支付宝通道**不出二维码**（支付宝 H5 只能在浏览器/支付宝 App 里打开）。
    /// 这个弹窗对支付宝只当兜底：进来就尝试跳系统，失败了留一个「点这里再试」的方块。
    private var isAlipay: Bool {
        channel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "alipay"
    }

    init(
        payment payURL: String,
        title: String,
        channel: String = "wxpay",
        aggregated: Bool = false,
        verify: @escaping () async throws -> APIClient.PayVerifyResult,
        onPaid: @escaping (APIClient.PayVerifyResult) -> Void
    ) {
        self.payURL = payURL
        self.title = title
        self.channel = channel
        self.aggregated = aggregated
        self.verify = verify
        self.onPaid = onPaid
    }

    /// 扫码提示：有聚合短链时明确告诉用户两个 App 都能扫；
    /// 回落旧收银台时按用户刚才选的渠道说，避免让用户拿支付宝去扫只能微信开的链接。
    private var scanHint: String {
        if isAlipay {
            return "已帮你在支付宝里打开付款页；没反应就点下面的方块再试一次"
        }
        if aggregated {
            return "请用微信或支付宝扫一扫付款，付完点下面的「未支付检查」"
        }
        return channel == "alipay"
            ? "请用支付宝扫一扫付款，付完点下面的「未支付检查」"
            : "请用微信扫一扫付款，付完点下面的「未支付检查」"
    }

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .bottom) {
            // 上半屏只压暗、不铺底：sheet 背景透明，背后商城透出来 → 半屏观感
            // 2026-11-25：**取消点击空白处关闭** —— 用户明确要求只有「取消」和
            // 「未支付检查」两个出口（点到旁边就关掉，会让人以为支付被取消了）。
            Color.black.opacity(0.10)
                .ignoresSafeArea()

            panel
        }
        .presentationDetents([.fraction(0.78)])   // iOS 16.0+ 可用
        // 禁止下滑关闭：付款过程中误滑关掉会丢掉订单上下文
        .interactiveDismissDisabled()
        .glassSheetBackground()                   // 16.4+ 走兼容包装，低版本退回系统默认底
        .onAppear(perform: prepare)
        // 2026-12-02 用户要求：「不要我们自己去点那个检查」。
        // 弹窗一出现就静默自动查单（每 4 秒一次、最多 5 分钟），
        // 微信里付完 →「回到商家」→ 回 App，本页还在就能自己翻成成功。
        // 「未支付检查」按钮保留，只作兜底。
        .task { await autoWatch() }
        .onChange(of: scenePhase) { phase in
            guard phase == .active, statusKind != .done else { return }
            Task { _ = await quickCheck() }
        }
    }

    private var panel: some View {
        VStack(spacing: 14) {
            Text(title)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(AE.accent)
                .multilineTextAlignment(.center)

            HStack(spacing: 8) {
                if aggregated {
                    // 两个官方品牌标识并列，直观说明「一个码两边都能扫」
                    PayBrandMark(brand: .wechat, size: 20)
                    PayBrandMark(brand: .alipay, size: 20)
                } else {
                    PayBrandMark(brand: channel == "alipay" ? .alipay : .wechat, size: 20)
                }
            }

            Text(scanHint)
                .font(.system(size: 12))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)

            if isAlipay {
                alipayBox
            } else {
                qrBox
            }

            Text(statusText)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(statusColor)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            // 底部固定两个动作（用户要求）：取消 / 未支付检查。
            // 没有第三个出口 —— 下滑关闭已禁用、点空白也不关。
            HStack(spacing: 10) {
                Button { dismiss() } label: {
                    Text("取消")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(AE.accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .glassCard(cornerRadius: 23, material: .thin,
                                   tintOpacity: 0.08, strokeOpacity: 0.18)
                }
                .buttonStyle(.plain)

                Button { Task { await confirmPayment() } } label: {
                    Text(confirming ? "正在检查…" : "未支付检查")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(
                            (confirming || (qrImage == nil && !isAlipay))
                                ? AE.accentDeep.opacity(0.45) : AE.accentDeep,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(confirming || (qrImage == nil && !isAlipay))
            }
            .padding(.top, 2)

            // 「我去查一下」这层意思用小字说明，不占按钮位置
            Text("已付款但没到账？点「未支付检查」我去查一下")
                .font(.system(size: 10.5))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 22)
        .padding(.top, 22)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
        // 磨砂面板：Material 糊掉背后商城 + 半透明白提亮，就是想要的那种磨砂质地
        .glassCard(cornerRadius: AE.sheetRadius, material: .regular,
                   tintOpacity: 0.42, strokeOpacity: 0.28)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .animation(.easeInOut(duration: 0.18), value: confirming)
    }

    /// 二维码白底方框：白底是给扫码识别的，不随磨砂改色。
    private var qrBox: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white)
                .frame(width: 220, height: 220)

            if let qrImage {
                Image(uiImage: qrImage)
                    .resizable()
                    .interpolation(.none)     // 二维码放大不做插值，否则边缘发虚扫不出来
                    .scaledToFit()
                    .frame(width: 200, height: 200)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.hex(0xE5484D))
                    Text("二维码生成失败\n请关闭后重新下单")
                        .font(.system(size: 12))
                        .foregroundStyle(AE.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(width: 200, height: 200)
            }

            if confirming {
                ZStack {
                    Color.white.opacity(0.86)
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("正在确认支付…")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(AE.accent)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .transition(.opacity)
            }
        }
        .frame(width: 220, height: 220)
        .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.6)
    }

    /// 支付宝通道：**没有二维码**，只有一个可点的方块 —— 点它就是「再用支付宝打开一次」。
    /// 支付宝的 H5 收银台不接受扫码，也拒绝在 App 内 WebView 里渲染（会提示「请在浏览器打开」），
    /// 所以这里唯一正确的动作是把链接交给系统。
    private var alipayBox: some View {
        Button {
            openAlipay()
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 220, height: 220)
                VStack(spacing: 10) {
                    PayBrandMark(brand: .alipay, size: 46)
                    Text("点这里用支付宝付款")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AE.accent)
                    Text("会在支付宝里打开付款页")
                        .font(.system(size: 11))
                        .foregroundStyle(AE.textSecondary)
                }
                .frame(width: 200, height: 200)

                if confirming {
                    ZStack {
                        Color.white.opacity(0.86)
                        VStack(spacing: 8) {
                            ProgressView()
                            Text("正在确认支付…")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(AE.accent)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .transition(.opacity)
                }
            }
            .frame(width: 220, height: 220)
            .glassCard(cornerRadius: 18, material: .regular, tintOpacity: 0.6)
        }
        .buttonStyle(.plain)
        .disabled(confirming)
    }

    /// 把支付宝链接再交给系统一次（成功后不再更新文案，查单靠自动轮询）。
    private func openAlipay() {
        APIClient.openDirectPayLink(payURL,
                                    onOpened: { statusText = "已在支付宝里打开付款页…" },
                                    onFail: { msg in
            statusKind = .bad
            statusText = msg
        })
    }

    private var statusColor: Color {
        switch statusKind {
        case .done: return AE.accent
        case .bad: return Color.hex(0xE5484D)
        case .scanned: return AE.warm
        case .pending: return AE.textSecondary
        }
    }

    // MARK: - 二维码生成

    private func prepare() {
        // 支付宝通道没有二维码可生成：进来先替用户开一次支付宝，之后靠下面的「点这里」重试。
        if isAlipay {
            qrImage = nil
            if payURL.isEmpty {
                statusKind = .bad
                statusText = "支付链接为空，请关闭后重试"
                return
            }
            statusKind = .pending
            statusText = "正在打开支付宝…"
            openAlipay()
            return
        }
        qrImage = Self.makeQRImage(payURL)
        if payURL.isEmpty {
            statusKind = .bad
            statusText = "支付链接为空，请关闭后重试"
        } else if qrImage == nil {
            statusKind = .bad
            statusText = "二维码生成失败，请关闭后重新下单"
        } else {
            statusKind = .pending
            statusText = "等待扫码付款…"
        }
    }

    /// pay_url → 二维码。放大 12 倍再用 CIContext 转 CGImage，
    /// `UIImage(cgImage:)` 才有位图数据，`Image(uiImage:)` 才画得出来。
    private static func makeQRImage(_ text: String) -> UIImage? {
        guard !text.isEmpty,
              let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")   // M 级纠错：容错与密度平衡
        guard let output = filter.outputImage else { return nil }

        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let context = CIContext(options: nil)
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    // MARK: - 行为：自动查单（主）/ 手动检查（兜底）

    /// 静默自动查单：每 4 秒一次、最多 75 次（≈5 分钟）。
    /// 不打断用户看二维码 —— 期间只查单，不动状态文案；查到已付才翻成功。
    private func autoWatch() async {
        for _ in 0..<75 {
            if Task.isCancelled || statusKind == .done { return }
            if await quickCheck() { return }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if Task.isCancelled { return }
        }
        await MainActor.run {
            guard statusKind != .done else { return }
            statusKind = .bad
            statusText = "还没查到这笔付款，确认已付就点一次「未支付检查」"
        }
    }

    /// 查一次；已付就翻成功并回调。返回是否已到账。
    @discardableResult
    private func quickCheck() async -> Bool {
        if Task.isCancelled || statusKind == .done { return false }
        do {
            let r = try await verify()
            guard r.paid else { return false }
            await MainActor.run {
                guard statusKind != .done else { return }
                statusKind = .done
                statusText = "支付成功"
                onPaid(r)            // 调用方关闭弹窗并弹成功动效
            }
            return true
        } catch {
            return false             // 网络抖动：本轮跳过，下一轮再试
        }
    }

    /// 点「未支付检查」后：置 confirming → 每 2 秒查单，最多 12 次（约 24 秒）。
    /// 到账 → onPaid；超时未到账 → 回二维码 + 失败提示；网络抖动本轮跳过不中断。
    private func confirmPayment() async {
        guard !confirming else { return }
        await MainActor.run {
            confirming = true
            statusKind = .scanned
            statusText = "正在确认支付…"
        }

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

        await MainActor.run {
            confirming = false
            if let paidResult {
                statusKind = .done
                statusText = "支付成功"
                onPaid(paidResult)   // 调用方关闭弹窗并弹成功动效
            } else {
                // 二维码全程可见（没被替换），这里只改状态提示即可「回到二维码」
                statusKind = .bad
                statusText = "还没查到这笔付款，确认已付就再点一次「未支付检查」"
            }
        }
    }
}
