import SwiftUI

/// ta **主动邀请你一起听**时，从顶上滑进来的那张卡。
///
/// ## 用户 2026-12 要的
/// 「AI 能主动发起「一起听」：复用现有的分享卡片组件，但卡片文案/按钮改成
///  『TA 想和你一起听』，接受后进入一起听房间。」
///
/// ## 为什么单独做一张，不复用 `CompanionRequestBar` 那条小条
/// 那条小条是"顺手提一下"（看屏幕、打电话前的辅助说明），又窄又淡。
/// 而「一起听」是要**真的换一个界面**的：接受之后整屏播放器会盖上来。
/// 抖音式的轻提示撑不起这个动作，用户点完会一脸茫然"刚才那个去哪了"。
///
/// 所以照 `IncomingCallCard` 的做法：一张完整的卡，有头像、有歌、有两个按钮。
/// 里层的歌卡**复用** `SongCardBubble` 那套排版（封面 + 歌名 + 专辑/时长），
/// 保证"分享出去的卡"和"邀请你的卡"看起来是同一个东西。
struct ListenInviteCard: View {

    /// ta 邀请时说的那句话。
    let reason: String
    let persona: Persona
    /// 此刻正在放的那首（没在放歌就是 nil）。
    let song: SongShare?
    let onAccept: () -> Void
    let onDecline: () -> Void

    @ObservedObject private var settings = AppSettings.shared

    /// 头像外圈那圈呼吸的光 —— 跟来电卡同一套"活的"观感。
    @State private var breathing = false

    private var name: String { persona.name.isEmpty ? "ta" : persona.name }

    var body: some View {
        VStack(spacing: 13) {
            header
            if let song {
                songRow(song)
            }
            if !reason.isEmpty {
                Text("「\(reason)」")
                    .font(.aevis(12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }
            buttons
        }
        .padding(.top, 17)
        .padding(.horizontal, 16)
        .padding(.bottom, 15)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: Color.black.opacity(0.20), radius: 22, y: 8)
        )
        .padding(.horizontal, 14)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                breathing = true
            }
        }
    }

    // MARK: - 上半：头像 + 文案

    private var header: some View {
        HStack(spacing: 12) {
            AevisAvatar(source: .ai, size: 46, seed: persona.avatarSeed)
                .overlay(
                    Circle()
                        .strokeBorder(settings.accentColor.opacity(breathing ? 0.9 : 0.25),
                                      lineWidth: 2.2)
                        .scaleEffect(breathing ? 1.07 : 1.0)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("\(name) 想和你一起听")
                    .font(.aevis(16.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(song == nil ? "挑一首，一起听" : "就这首，一起听")
                        .font(.aevis(11.5))
                }
                .foregroundStyle(settings.accentColor)
            }

            Spacer(minLength: 4)
        }
    }

    // MARK: - 中间：那首歌

    /// 歌卡 —— **复用** `SongCardFace`（跟聊天里那张 `SongCardBubble` 同一套排版），
    /// 只是不能点、也不显示"分享"那行小字。
    private func songRow(_ share: SongShare) -> some View {
        SongCardFace(share: share, coverSide: 44, titleSize: 13.5)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
    }

    // MARK: - 下半：一起听 / 先不了

    private var buttons: some View {
        HStack(spacing: 10) {
            Button(action: onDecline) {
                Text("先不了")
                    .font(.aevis(14, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
            }
            .buttonStyle(.plain)

            Button(action: onAccept) {
                HStack(spacing: 5) {
                    Image(systemName: "headphones")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("一起听")
                        .font(.aevis(14, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(settings.accentColor)
                )
            }
            .buttonStyle(.plain)
        }
    }
}
