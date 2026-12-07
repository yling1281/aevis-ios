import SwiftUI

/// 后台视觉：深色工作台，跟你在电脑上用的那套一致（暗底 + 卡片 + 强调色）。
enum AC {
    static let accent     = Color(red: 0.36, green: 0.62, blue: 1.00)
    static let accentDeep = Color(red: 0.20, green: 0.42, blue: 0.92)
    static let ok         = Color(red: 0.24, green: 0.78, blue: 0.52)
    static let warn       = Color(red: 0.98, green: 0.70, blue: 0.24)
    static let bad        = Color(red: 0.96, green: 0.36, blue: 0.36)

    static let bg        = Color(red: 0.075, green: 0.082, blue: 0.096)
    static let card      = Color(red: 0.125, green: 0.135, blue: 0.155)
    static let cardAlt   = Color(red: 0.16, green: 0.172, blue: 0.196)
    static let hairline  = Color.white.opacity(0.08)
    static let textPri   = Color(red: 0.94, green: 0.95, blue: 0.97)
    static let textSec   = Color(red: 0.60, green: 0.63, blue: 0.68)
}

/// 卡片容器
///
/// ⚠️ 2026-12-07：`@ViewBuilder` 存储属性**不会**自动带到 memberwise init 的参数上，
/// 所以 `ACCard { ... }` 尾随闭包会编译失败（"does not accept a closure"）。
/// 必须手写 init 并把 `@ViewBuilder` 标在参数上。这是 15 分钟那次失败的第二个原因。
struct ACCard<Content: View>: View {
    var title: String?
    var icon: String?
    let content: Content

    init(title: String? = nil, icon: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(spacing: 7) {
                    if let icon {
                        Image(systemName: icon)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AC.accent)
                    }
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AC.textPri)
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AC.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(AC.hairline, lineWidth: 1)
        )
    }
}

/// 小指标块
struct ACStat: View {
    let label: String
    let value: String
    var tint: Color = AC.textPri

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(AC.textSec)
            Text(value)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 进度条（CPU/内存/磁盘）
struct ACBar: View {
    let label: String
    let detail: String
    let ratio: Double        // 0...1

    private var tint: Color {
        if ratio >= 0.9 { return AC.bad }
        if ratio >= 0.75 { return AC.warn }
        return AC.ok
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.system(size: 11.5)).foregroundStyle(AC.textSec)
                Spacer(minLength: 6)
                Text(detail).font(.system(size: 11.5, weight: .medium)).foregroundStyle(AC.textPri)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.07))
                    Capsule()
                        .fill(tint)
                        .frame(width: max(2, geo.size.width * min(max(ratio, 0), 1)))
                }
            }
            .frame(height: 5)
        }
    }
}

/// 小标签
struct ACTag: View {
    let text: String
    var tint: Color = AC.accent

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

extension View {
    /// 统一页面背景
    func adminPageBackground() -> some View {
        self.background(AC.bg.ignoresSafeArea())
    }
}

/// 数字格式化：12345 → 1.2万
func acNum(_ v: Int) -> String {
    if v >= 100_000_000 { return String(format: "%.1f亿", Double(v) / 100_000_000) }
    if v >= 10_000 { return String(format: "%.1f万", Double(v) / 10_000) }
    return "\(v)"
}

func acGB(_ bytes: Double) -> String {
    String(format: "%.1f", bytes / 1_073_741_824)
}

func acUptime(_ sec: Double) -> String {
    let d = Int(sec / 86400)
    let h = Int(sec.truncatingRemainder(dividingBy: 86400) / 3600)
    if d > 0 { return "\(d)天\(h)时" }
    let m = Int(sec.truncatingRemainder(dividingBy: 3600) / 60)
    return h > 0 ? "\(h)时\(m)分" : "\(m)分"
}
