import SwiftUI
import UIKit

/// 支付收银台弹层（半屏 + 磨砂玻璃）—— **只负责"把用户送出去付款 + 回来了查单"**。
///
/// 2026-12-10 用户第三次收敛口径：**所有渠道都不在 App 内画二维码**。
/// 聚合码（paylink）后端照旧下发，只是客户端不再把它渲染成码 —— 一律交给系统浏览器 /
/// 支付宝 App 打开（`openapi.alipay.com` 的 H5 只有浏览器和支付宝能接管，
/// 用 `WKWebView` 会被支付宝拒绝渲染并提示「请在浏览器打开」）。
///
/// 现在的流程：
///   下单 → 本层立刻 `UIApplication.shared.open(链接)` → 用户付完切回 App
///   → 「未支付检查」（或自动）查单 → 到账 `onPaid(result)`。
///   跳不出去时，下面的「打开微信 / 打开支付宝」「复制链接」是兜底出口。
///
/// 查单逻辑没动：进来静默自动查（每 4 秒、最多 5 分钟），「未支付检查」按钮仍是兜底，
/// 回前台补一次。
struct PayQRView: View {
    @Environment(\.dismiss) private var dismiss
    /// 回前台要立刻补查一次：用户付完切回来，最多等一个轮询间隔太钝。
    @Environment(\.scenePhase) private var scenePhase

    /// 要打开的支付链接：优先聚合短链，回落收银台地址（由调用方 `directOpenURL` 决定）。
    let payURL: String
    /// 是否聚合短链：决定文案说「微信或支付宝」还是只说单一渠道。
    let aggregated: Bool
    /// 渠道（`"alipay"` / `"wxpay"` / `"epay"`），只影响文案与按钮名字。
    let channel: String
    /// 标题，由调用方拼（「扫码支付 · 会员 X · 30 天」）
    let title: String
    /// 查单闭包：返回到账结果（paid == false 视为本轮未到账）
    let verify: () async throws -> APIClient.PayVerifyResult
    /// 到账回调：关弹窗 + 弹成功动效由调用方处理
    let onPaid: (APIClient.PayVerifyResult) -> Void

    @State private var confirming = false
    @State private var statusKind: StatusKind = .pending
    @State private var statusText = "等待付款…"

    private enum StatusKind { case pending, scanned, done, bad }

    /// 支付宝通道：文案和品牌标识换成支付宝，并优先用网关地址直跳。
    private var isAlipay: Bool {
        channel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "alipay"
    }

    /// 按钮上的渠道名（打开微信 / 打开支付宝）。
    private var brandName: String { isAlipay ? "支付宝" : "微信" }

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

    /// 提示文案：不再提「扫一扫」，改说「在浏览器/微信里付款」。
    private var openHint: String {
        if aggregated {
            return "会在微信或浏览器里打开付款页，付完点下面的「未支付检查」"
        }
        return "会在\(brandName)或浏览器里打开付款页，付完点下面的「未支付检查」"
    }

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .bottom) {
            // 上半屏只压暗、不铺底：sheet 背景透明，背后商城透出来 → 半屏观感
            // 2026-11-25：**取消点击空白处关闭** —— 用户明确要求只有按钮出口。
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
        // 弹窗一出现就静默自动查单（每 4 秒一次、最多 5 分钟）。
        .task { await autoWatch() }
        .onChange(of: scenePhase) { phase in
            guard phase == .active, statusKind != .done else { return }
            Task { _ = await quickCheck() }
        }
    }

    private var panel: some View {
        VStack(spacing: 14) {
            Text(title)
                .font(.ae(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(AE.accent)
                .multilineTextAlignment(.center)

            HStack(spacing: 8) {
                if aggregated {
                    // 两个官方品牌标识并列，说明「浏览器里两边都能付」
                    PayBrandMark(brand: .wechat, size: 20)
                    PayBrandMark(brand: .alipay, size: 20)
                } else {
                    PayBrandMark(brand: isAlipay ? .alipay : .wechat, size: 20)
                }
            }

            Text(openHint)
                .font(.ae(size: 12))
                .foregroundStyle(AE.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            // 主出口：**打开浏览器/微信/支付宝去付款**（不看码、不画码）
            Button { openPayLink() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.ae(size: 15, weight: .semibold))
                    Text("打开\(brandName)付款")
                        .font(.ae(size: 15, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(AE.accentDeep, in: Capsule())
            }
            .buttonStyle(.plain)

            Button { copyLink() } label: {
                Text("复制支付链接")
                    .font(.ae(size: 14, weight: .medium))
                    .foregroundStyle(AE.accent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .glassCard(cornerRadius: 22, material: .thin,
                               tintOpacity: 0.08, strokeOpacity: 0.18)
            }
            .buttonStyle(.plain)

            Text(statusText)
                .font(.ae(size: 13, weight: .medium))
                .foregroundStyle(statusColor)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            // 底部固定两个动作：取消 / 未支付检查（只有这两个出口，点空白不关）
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
                    Text(confirming ? "正在检查…" : "未支付检查")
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

            // 「我去查一下」这层意思用小字说明，不占按钮位置
            Text("已付款但没到账？点「未支付检查」我去查一下")
                .font(.ae(size: 10.5))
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

    private var statusColor: Color {
        switch statusKind {
        case .done: return AE.accent
        case .bad: return Color.hex(0xE5484D)
        case .scanned: return AE.warm
        case .pending: return AE.textSecondary
        }
    }

    // MARK: - 打开 / 复制

    /// 进弹窗就替用户开一次：多数人点「立即支付」就是要跳出去付，不该先看一个面板。
    private func prepare() {
        guard !payURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            statusKind = .bad
            statusText = "支付链接为空，请关闭后重新下单"
            return
        }
        // 2026-12-10：支付宝直跳在调用方（ShopView/MemberView）已经做过一次；
        // 走到这里的都是兜底场景，进来再试一次无副作用（打不开就把链接复制给用户）。
        openPayLink()
    }

    /// 把链接交给系统（浏览器 / 微信 / 支付宝 App 自己接管）。
    private func openPayLink() {
        statusKind = .pending
        statusText = "正在打开\(brandName)付款页…"
        APIClient.openDirectPayLink(payURL,
                                    onOpened: {
            statusText = "已在\(brandName)里打开付款页，付完点「未支付检查」"
        },
                                    onFail: { msg in
            statusKind = .bad
            statusText = msg
        })
    }

    /// 兜底：链接复制到剪贴板，用户可以自己粘到浏览器里付。
    private func copyLink() {
        let link = payURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else {
            statusKind = .bad
            statusText = "支付链接为空，请关闭后重新下单"
            return
        }
        UIPasteboard.general.string = link
        statusKind = .pending
        statusText = "链接已复制，粘到浏览器里打开就能付款"
    }

    // MARK: - 行为：自动查单（主）/ 手动检查（兜底）

    /// 静默自动查单：每 4 秒一次、最多 75 次（≈5 分钟）。
    /// 不打断用户 —— 期间只查单，不动状态文案；查到已付才翻成功。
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
    /// 到账 → onPaid；超时未到账 → 回面板 + 失败提示；网络抖动本轮跳过不中断。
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
                // 面板全过程可见，这里只改状态提示即可
                statusKind = .bad
                statusText = "还没查到这笔付款，确认已付就再点一次「未支付检查」"
            }
        }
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
