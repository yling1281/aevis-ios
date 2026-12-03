import SwiftUI

/// 支付成功（2026-12-02 第 4 版）：和网页结果页**同一套版式**。
///
/// 旧的这一版是紫渐变勾 + 外圈脉冲 + `+N 墨点`，用户连着说「一股 AI 味」「跟网页不是一回事」。
/// 现在严格对齐 `aevis_shop._pay_result_page` 的视觉：
///   · 单一强调色（支付蓝 #1677FF），平涂，不做光晕、不做渐变、不做脉冲；
///   · 结构自上而下：状态行（● 已到账）→ 实心圆白勾 → 支付成功 → 订单号 → 金额 → 明细卡 → 完成；
///   · 动效只留两处克制动作：勾一笔画、卡片上浮。
///
/// 金额优先显示实付（`priceYuan`，如 "19.90"）；拿不到实付（老接口没回价格）时才退回
/// 「+N 单位」，绝不把到账数字冒充成金额。
struct PaySuccessView: View {
    @Environment(\.dismiss) private var dismiss

    /// 主标题（「支付成功」）
    var title: String = "支付成功"
    /// 到账数字（次数 / 墨点 / 天数 / 万 token）
    let amount: Int
    /// 单位（「次」/「墨点」/「天会员」/「万 token 额度」）
    let unit: String
    /// 明细卡里的第二行说明（留空则不显示）
    var subtitle: String = ""
    /// 订单号（有就显示在标题下面）
    var orderNo: String = ""
    /// 实付金额，形如 "19.90"；空串＝拿不到价格，退回展示到账数字
    var priceYuan: String = ""
    /// 完成回调：关闭 + 刷新由调用方处理
    var onDone: (() -> Void)? = nil

    @State private var appeared = false
    @State private var checkProgress: CGFloat = 0

    /// 到账行文案：`100 次` / `300 墨点` / `30 天会员`
    private var grantLine: String {
        "\(amount) \(unit)"
    }

    var body: some View {
        ZStack {
            GlassBackdrop()

            VStack(alignment: .leading, spacing: 0) {
                // 状态行
                HStack(spacing: 7) {
                    Circle()
                        .fill(AE.payAccent)
                        .frame(width: 6, height: 6)
                    Text("已到账")
                        .font(.system(size: 12.5))
                        .foregroundStyle(AE.payAccent)
                }

                // 实心圆 + 白勾（一笔画）
                ZStack {
                    Circle()
                        .fill(AE.payAccent)
                        .frame(width: 56, height: 56)
                    CheckmarkShape()
                        .trim(from: 0, to: checkProgress)
                        .stroke(
                            .white,
                            style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)
                        )
                        .frame(width: 26, height: 26)
                }
                .padding(.top, 18)

                Text(title)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(AE.textPrimary)
                    .padding(.top, 16)

                if !orderNo.isEmpty {
                    Text("订单 \(orderNo)")
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(AE.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.top, 6)
                }

                // 金额：有实付就显示 ¥，没有就显示到账数字
                Group {
                    if priceYuan.isEmpty {
                        (Text("+\(amount)")
                            .font(.system(size: 34, weight: .semibold))
                         + Text(" \(unit)")
                            .font(.system(size: 15, weight: .regular)))
                    } else {
                        Text("¥\(priceYuan)")
                            .font(.system(size: 36, weight: .semibold))
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(AE.textPrimary)
                .padding(.top, 18)

                // 明细卡
                VStack(spacing: 0) {
                    row("到账", grantLine)
                    if !subtitle.isEmpty {
                        Divider().overlay(AE.textSecondary.opacity(0.12))
                        row("说明", subtitle)
                    }
                }
                .padding(.horizontal, 16)
                .background(AE.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(AE.textSecondary.opacity(0.10), lineWidth: 1)
                )
                .padding(.top, 20)

                Button {
                    onDone?()
                    dismiss()
                } label: {
                    Text("完成")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(AE.payAccent,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.top, 22)
            }
            .padding(.horizontal, 22)
            .padding(.top, 28)
            .padding(.bottom, 26)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(appeared ? 1 : 0)
            // 2026-12-02 用户要的「弹跳动效」：0.82 → 1 的 spring 缩放。
            // 用 spring 而不是 easeOut 才有一点点过冲的"弹上来"手感；
            // damping 0.62 略欠阻尼，尾部只有一次很轻的回弹，不是那种弹三下的廉价感。
            // 刻意**不加**光晕 / 脉冲 / 渐变 —— 用户明确讨厌那套（见文件头注释）。
            .scaleEffect(appeared ? 1 : 0.82)
        }
        .onAppear { play() }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(spacing: 16) {
            Text(k)
                .font(.system(size: 13.5))
                .foregroundStyle(AE.textSecondary)
            Spacer(minLength: 8)
            Text(v)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(AE.textPrimary)
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: 44)
    }

    private func play() {
        // 弹跳进场（2026-12-02 用户要求）
        withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) { appeared = true }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 90_000_000)
            withAnimation(.easeOut(duration: 0.42)) { checkProgress = 1 }
        }
    }
}

/// 一笔画的对勾路径（左下 → 折点 → 右上）。normalize 到 0...1 坐标系便于缩放。
private struct CheckmarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let a = CGPoint(x: rect.minX + rect.width * 0.06, y: rect.minY + rect.height * 0.52)
        let b = CGPoint(x: rect.minX + rect.width * 0.38, y: rect.minY + rect.height * 0.84)
        let c = CGPoint(x: rect.minX + rect.width * 0.96, y: rect.minY + rect.height * 0.16)
        p.move(to: a)
        p.addLine(to: b)
        p.addLine(to: c)
        return p
    }
}

// MARK: - 回跳等待弹窗 / 成功卡适配（2026-12-03 第 2 版）

/// 「正在确认到账」弹窗。
///
/// 用户原话：「它不是这种弹窗，它是一个，就是跟我们那个强制更新的那个弹窗一样，
/// 还要留一个取消键」——所以这一版**不再用**原来那层全屏半透明遮罩，
/// 改成和 `Views/UpdateSheet.swift` 同一套视觉规格的半屏 sheet：
/// 磨砂背板 → 马灯 logo + 左对齐标题/副标题 → 一张磨砂说明卡 → 深藏青实心主按钮 → 低调取消。
///
/// **硬要求：任何时候都必须有「取消」**（转圈中、超时后、重新检测时都在）。
/// 取消 = 立刻关弹窗 + 停止轮询，但**不清**待对账订单 —— 下次真的离开 App 去付款回来还会再查。
struct PayConfirmSheet: View {
    @ObservedObject private var pay = PayReturnCenter.shared

    private var ink: Color { AE.accent }
    private var timedOut: Bool { pay.failed != nil }

    var body: some View {
        ZStack {
            GlassBackdrop()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    // 头部：与 UpdateSheet 同款「logo + 标题 + 副标题」左对齐版式
                    HStack(alignment: .center, spacing: 12) {
                        AevisMascot(size: 46)
                            .shadow(color: AE.shadowColor, radius: 6, y: 2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(timedOut ? "还没确认到账" : "正在确认到账")
                                .font(.system(size: 19, weight: .bold, design: .rounded))
                                .foregroundStyle(ink)
                            Text(timedOut ? "可以再检测一次，也可以先关掉"
                                          : "付款完成后会自动关闭")
                                .font(.system(size: 11.5))
                                .foregroundStyle(AE.textSecondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 2)

                    // 正文：一张磨砂说明卡，版式与 UpdateSheet 的【更新内容】卡一致
                    VStack(alignment: .leading, spacing: 10) {
                        Text(timedOut ? "【结果】" : "【确认中】")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ink)
                        HStack(alignment: .top, spacing: 10) {
                            if timedOut {
                                Image(systemName: "questionmark.circle")
                                    .font(.system(size: 16, weight: .light))
                                    .foregroundStyle(AE.textSecondary)
                                    .padding(.top, 1)
                            } else {
                                ProgressView()
                                    .controlSize(.small)
                                    .padding(.top, 2)
                            }
                            Text(pay.failed
                                 ?? "正在向服务器确认这笔订单，通常几秒内完成。关闭这个弹窗后仍会在下次回到 App 时继续对账。")
                                .font(.system(size: 14))
                                .lineSpacing(6)
                                .foregroundStyle(AE.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(cornerRadius: 18, material: .thin, tintOpacity: 0.20)

                    // 主按钮：深藏青实心大按钮（与 UpdateSheet 的「确定」同规格）
                    Button { pay.retryCheck() } label: {
                        Text(timedOut ? "重新检测" : "我已完成付款")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .background(AE.accentDeep,
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .shadow(color: AE.accentDeep.opacity(0.28), radius: 10, y: 4)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)

                    // 取消：硬要求，任何状态都在。点了立刻关、停止轮询，订单留着下次再查。
                    Button { pay.cancelWaiting() } label: {
                        Text("取消")
                            .font(.system(size: 13))
                            .foregroundStyle(AE.textSecondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 22)
                .padding(.top, 20)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// 把等待弹窗挂到某个页面上的宿主。
///
/// 为什么不直接在页面根上加 `.sheet`：商城 / 会员页根上已经挂了 4 个 `.sheet`
/// （渠道选择 / 二维码 / 成功卡 / …），同一个视图再叠一个，SwiftUI 在部分版本会让
/// 后一个顶掉前一个。挂到 `Color.clear` 子视图上，presentation 互不干扰。
///
/// 必须持有 `@ObservedObject`：Binding 的 get 要在 body 求值时读到最新状态，
/// 否则 `showWaiting` 变了这一层不重算，sheet 永远弹不出来。
struct PayWaitingSheetHost: View {
    let who: String
    @ObservedObject private var pay = PayReturnCenter.shared

    var body: some View {
        Color.clear
            .sheet(isPresented: pay.waitingBinding(for: who)) {
                PayConfirmSheet()
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.hidden)
                    .glassSheetBackground()
            }
    }
}

/// 回跳成功卡：把 `PayReturnInfo` 适配成 `PaySuccessView` 的入参。
/// 三个入口（根视图 / 商城 / 会员）共用同一套，避免各处拼参数拼出不一致的版式。
struct PayReturnSuccessSheet: View {
    let info: PayReturnInfo
    var onDone: () -> Void

    var body: some View {
        PaySuccessView(
            amount: info.amount,
            unit: info.unit,
            subtitle: info.subtitle,
            orderNo: info.orderID,
            priceYuan: info.state.amountYuan,
            onDone: onDone
        )
        .presentationDetents([.medium])
        .presentationDragIndicator(.hidden)
        .glassSheetBackground()
    }
}
