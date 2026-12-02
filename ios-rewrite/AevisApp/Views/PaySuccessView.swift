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
            .offset(y: appeared ? 0 : 8)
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
        withAnimation(.easeOut(duration: 0.32)) { appeared = true }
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
