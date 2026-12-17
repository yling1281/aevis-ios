import SwiftUI

/// 「聊天配置」——聊天页里能调的东西集中在这一页（2026-12）。
///
/// 用户要的三项（都在这里，**改完立刻生效**，不用退出去重进聊天）：
///  1. **气泡颜色**（我 / 对方各一组，实时预览）；
///  2. **气泡字号 / 大小**；
///  3. **要不要显示对方的头像**。
///
/// 全部落到 `AppSettings`（UserDefaults）—— 跟其它外观设置一个路子，
/// 不另开一套存储，备份/搬家天然覆盖得到。
///
/// ⚠️ 这里**不做**「气泡透明度」这一项：2026-12 已经把气泡统一成实底
///    （见 `AevisBubble` 的 `.glass` 那档），再给一个滑杆只会让人调回"透透的"。
struct ChatConfigView: View {
    @ObservedObject private var settings = AppSettings.shared
    /// 「聊天记录自动同步」的状态在 `ChatSyncService` 里（不是 AppSettings）。
    @ObservedObject private var sync = ChatSyncService.shared

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            AevisTopBar(backTitle: "聊天配置", onBack: { dismiss() })

            ScrollView {
                VStack(spacing: 14) {
                    colorCard.aevisStagger(0)
                    sizeCard.aevisStagger(1)
                    avatarCard.aevisStagger(2)
                    previewCard.aevisStagger(3)
                    syncCard.aevisStagger(4)
                }
                .padding(.horizontal, V2.gutter)
                .padding(.top, 4)
                .padding(.bottom, 34)
            }
        }
        .v2Page()
        .toolbar(.hidden, for: .navigationBar)
    }

    // MARK: - 颜色

    private var colorCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            sideColors("我发的", look: $settings.myBubble)
            AevisRule(leading: 16)
            sideColors("对方发的", look: $settings.aiBubble)
        }
        .background(cardBackground)
    }

    private func sideColors(_ title: String, look: Binding<BubbleLook>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.aevis(15, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(settings.bubbleColorName(look.wrappedValue))
                    .font(.aevis(11.5))
                    .foregroundStyle(V2.dim(0.42))
            }

            HStack(spacing: 9) {
                // ①「跟卡片同色」：唯一能保证"气泡和列表卡片是同一套材料"的那档
                swatch(fill: AnyShapeStyle(settings.bubbleColor(BubbleLook(style: .solid, colorIndex: -2))),
                       selected: look.wrappedValue.colorIndex == -2,
                       label: "跟卡片同色") {
                    look.wrappedValue.colorIndex = -2
                }

                // ②「跟随主题色」：用一个色环表示
                Button {
                    look.wrappedValue.colorIndex = -1
                } label: {
                    Circle()
                        .fill(AngularGradient(colors: AppSettings.accentPalette, center: .center))
                        .frame(width: 26, height: 26)
                        .overlay(
                            Circle().strokeBorder(
                                look.wrappedValue.colorIndex < 0 && look.wrappedValue.colorIndex != -2
                                    ? Color.primary.opacity(0.85)
                                    : Color.primary.opacity(0.14),
                                lineWidth: 2
                            )
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("跟随主题色")

                ForEach(Array(AppSettings.bubblePalette.enumerated()), id: \.offset) { index, color in
                    swatch(fill: AnyShapeStyle(color),
                           selected: look.wrappedValue.colorIndex == index,
                           label: AppSettings.bubbleColorNames[index]) {
                        look.wrappedValue.colorIndex = index
                    }
                }

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private func swatch(fill: AnyShapeStyle,
                        selected: Bool,
                        label: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(fill)
                .frame(width: 26, height: 26)
                .overlay(Circle().strokeBorder(V2.stroke, lineWidth: 0.5))
                .overlay(
                    Circle().strokeBorder(
                        selected ? Color.primary.opacity(0.85) : Color.clear,
                        lineWidth: 2
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - 字号

    private var sizeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("气泡字号")
                    .font(.aevis(15, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(String(format: "%.0f pt", settings.bubbleFontSize))
                    .font(.aevis(12.5))
                    .monospacedDigit()
                    .foregroundStyle(V2.dim(0.42))
            }

            Slider(value: $settings.bubbleFontSize, in: 13...19, step: 0.5)
                .tint(V2.accent)

            HStack {
                Text("小").font(.aevis(11)).foregroundStyle(V2.dim(0.32))
                Spacer(minLength: 0)
                Text("大").font(.aevis(11)).foregroundStyle(V2.dim(0.32))
            }

            Text("简易模式有自己的一套更大的字，这里只影响普通模式。")
                .font(.aevis(11))
                .foregroundStyle(V2.dim(0.32))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(cardBackground)
    }

    // MARK: - 头像

    private var avatarCard: some View {
        VStack(spacing: 0) {
            AevisSwitchRow(title: "显示对方的头像",
                           subtitle: "关掉之后 ta 的话只剩气泡，群里仍然显示发言人名字",
                           isOn: $settings.showAiAvatar)
            AevisRule(leading: 16)
            AevisSwitchRow(title: "显示我的头像",
                           subtitle: "关掉之后我发的那一侧更干净",
                           isOn: $settings.showMyAvatar)
        }
        .background(cardBackground)
    }

    // MARK: - 预览

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("预览")
                .font(.aevis(12))
                .foregroundStyle(V2.dim(0.4))

            HStack(spacing: 10) {
                if settings.showAiAvatar {
                    AevisAvatar(source: .ai, size: 30)
                }
                AevisBubble(
                    text: "刚到家，有点累",
                    look: settings.aiBubble,
                    color: settings.bubbleColor(settings.aiBubble),
                    corner: previewCorner(settings.aiBubble),
                    fontSize: CGFloat(settings.bubbleFontSize),
                    horizontalPadding: 14,
                    verticalPadding: 10,
                    plainTextColor: settings.fontColor
                )
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                Spacer(minLength: 0)
                AevisBubble(
                    text: "我煮了面，你吃不吃",
                    look: settings.myBubble,
                    color: settings.bubbleColor(settings.myBubble),
                    corner: previewCorner(settings.myBubble),
                    fontSize: CGFloat(settings.bubbleFontSize),
                    horizontalPadding: 14,
                    verticalPadding: 10,
                    plainTextColor: settings.fontColor
                )
                if settings.showMyAvatar {
                    AevisAvatar(source: .me, size: 30)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private func previewCorner(_ look: BubbleLook) -> CGFloat {
        max(6, AevisRadius.bubble * CGFloat(settings.cornerScale * look.cornerScale))
    }

    // MARK: - 同步

    /// 同步这一组里，「群消息多端同步」是**服务端说了算**的 ——
    /// 参考截图那种「适时不回 / 服务器常开」的形态：置灰、点不动、写清原因。
    private var syncCard: some View {
        VStack(spacing: 0) {
            AevisSwitchRow(title: "聊天记录自动同步",
                           subtitle: "登录账号后，新消息自动推一份到云端（多端可见）",
                           isOn: $sync.autoSyncEnabled)
            AevisRule(leading: 16)
            AevisSwitchRow(title: "群消息多端同步",
                           subtitle: nil,
                           isOn: .constant(true),
                           forcedByServer: true)
        }
        .background(cardBackground)
    }

    // MARK: - 零件

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: AevisRadius.card, style: .continuous)
            .fill(V2.card)
            .overlay(
                RoundedRectangle(cornerRadius: AevisRadius.card, style: .continuous)
                    .strokeBorder(V2.stroke, lineWidth: 0.5)
            )
            // ⚠️ 整层背景关掉命中测试 —— 见 `GlassSurface.swift` 里 0.0.110 那次
            //    「所有按钮点不动」的事故：填充形状会把里面开关的点击吃掉。
            .allowsHitTesting(false)
    }
}
