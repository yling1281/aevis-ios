import SwiftUI

/// 门禁占位页（2026-12-01「空壳 App + 服务器最大权限」）。
///
/// 这是 App 的**唯一入口**：`/v1/app/gate` 没回 `allow == true` 时，除了这一页什么都渲染不出来。
/// 设计上要满足两个互相矛盾的要求：
/// 1. **不能有"绕过"的暗示** —— 没有"跳过"、没有"稍后再说"、没有隐藏的返回手势；
/// 2. **不能像崩了** —— 用户必须一眼看出"是网络/服务器的事，不是 App 坏了"，
///    并且有明确的下一步（重试）。
///
/// 三种状态对应三套文案：
/// - `checking`：转圈 + 「正在连接服务器」；
/// - `blocked`：wifi 图标 + 服务端给的 reason/detail（可能是维护公告）；
/// - 离线（`online == false`）：额外补一句"当前无网络"。
struct GateBlockerView: View {
    @ObservedObject private var gate = AppGate.shared
    /// 维护页「我知道了」的点击计数：只用来换一句提示，不改变任何状态。
    @State private var ackTick = 0

    var body: some View {
        ZStack {
            GlassBackdrop()

            VStack(spacing: 18) {
                Spacer(minLength: 0)

                icon

                VStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(AE.textPrimary)
                        .multilineTextAlignment(.center)

                    Text(detail)
                        .font(.system(size: 13.5))
                        .foregroundStyle(AE.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 34)

                if case .checking = gate.phase {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(AE.accent)
                        .padding(.top, 4)
                } else {
                    VStack(spacing: 10) {
                        retryButton
                        if gate.maintenance {
                            // 用户明确要求：点「我知道了」也不许进 App，只给一句提示留在本页。
                            Button {
                                ackTick += 1
                            } label: {
                                Text(ackTick % 2 == 0 ? "我知道了" : "还在维修中，请稍后重试")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(AE.textSecondary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 8)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !gate.online {
                    Label("设备当前没有网络连接", systemImage: "wifi.slash")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AE.textSecondary)
                        .padding(.top, 2)
                }

                Spacer(minLength: 0)

                Text("版本 \(AppGate.appVersion) · \(AppGate.appBuild)")
                    .font(.system(size: 11))
                    .foregroundStyle(AE.textSecondary.opacity(0.7))
                    .padding(.bottom, 22)
            }
            .padding(.top, 40)
        }
        // 门禁页是叶子视图：把它自己的返回/下拉全部关掉，避免任何"退回去看看"的可能
        .interactiveDismissDisabled(true)
    }

    // MARK: - 组件

    @ViewBuilder
    private var icon: some View {
        ZStack {
            Circle()
                .fill(AE.accent.opacity(0.10))
                .frame(width: 96, height: 96)
            // 未放行 ≠ 崩溃：用 wifi / 沙漏，而不是 warning 三角
            Image(systemName: isNetworkReason ? "wifi.exclamationmark" : "hourglass")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(AE.accent)
        }
    }

    private var retryButton: some View {
        Button {
            Task { await gate.retry() }
        } label: {
            Text("重试")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 40)
                .padding(.vertical, 12)
                .background(AE.accentDeep, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
    }

    // MARK: - 文案

    /// 是不是「网络类」拦截（决定图标用 wifi 还是时钟）。
    private var isNetworkReason: Bool {
        if case let .blocked(reason, _) = gate.phase { return reason.contains("联网") }
        return true
    }

    private var title: String {
        switch gate.phase {
        case .checking: return "正在连接服务器"
        case let .blocked(reason, _): return reason
        case .ready: return "已连接"
        }
    }

    private var detail: String {
        switch gate.phase {
        case .checking:
            return "Aevis 需要先向服务器确认你的使用权限，请稍候。"
        case let .blocked(_, detail):
            // 服务端下发的维护公告优先原样展示（它可能带具体恢复时间）
            if !detail.isEmpty { return detail }
            return "请检查网络后重试。"
        case .ready:
            return ""
        }
    }
}
