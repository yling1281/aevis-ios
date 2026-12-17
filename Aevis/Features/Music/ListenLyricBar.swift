import SwiftUI

/// 聊天页底部那条**歌词浮条** —— 「你们还在一起听，ta 也知道你在听」。
///
/// ## 用户 2026-12 要的
/// 「一起听退出后仍保留歌词条：从一起听页返回聊天页时，聊天里要保留一条歌词浮条
/// （当前正在播的那句，随进度滚动），让用户知道『还在一起听、AI 也知道你在听』。」
///
/// ## 为什么放在输入框上方、而不是消息流里
/// 它是一条**状态**，不是一个事件：
/// · 放进消息流 → 每次换一句就多一条消息，聊天记录会被歌词灌满；
/// · 做成浮条 → 永远只有一条，就在你打字的地方，抬眼就看见。
///
/// 它读的是 `MusicPlayer.currentLyricLine`（跟播放器里那屏歌词**同一个来源**），
/// 所以两边永远对得上；而 AI 侧读的是 `ListenTogetherService.liveStateLine`，
/// 那一行也带着同一句歌词（见 `ChatView.send` 把它塞进背景资料）。
struct ListenLyricBar: View {

    @ObservedObject private var player = MusicPlayer.shared
    @ObservedObject private var together = ListenTogetherService.shared
    @ObservedObject private var personaStore = PersonaStore.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var router = AppRouter.shared

    private var persona: Persona { personaStore.persona }
    private var name: String { persona.name.isEmpty ? "ta" : persona.name }

    /// 现在该显示哪一句。没歌词时退回「前奏…」—— 但**不消失**，
    /// 不然用户会以为一起听断了。
    private var line: String {
        if let current = player.currentLyricLine, !current.isEmpty { return current }
        if player.current == nil { return "" }
        return player.lyric.isEmpty ? "这首歌没有歌词" : "前奏…"
    }

    var body: some View {
        if together.active, player.current != nil {
            Button {
                BlackBox.tap("聊天页 · 点歌词浮条回一起听")
                router.showPlayer = true
            } label: {
                content
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.top, 6)
        }
    }

    private var content: some View {
        HStack(spacing: 9) {
            // 小音符 + 一点呼吸，说明"还在放"
            Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(settings.accentColor)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                // 歌词这一行**换句时上下滑动** —— 就是"随进度滚动"的那个观感。
                // ⚠️ 用 `.id(line)` 强制换视图，`transition` 才会真的跑；
                //    不加 id 的话 SwiftUI 会把它当成同一个 Text 改字，只有淡入淡出。
                ZStack(alignment: .leading) {
                    Text(line)
                        .font(.aevis(12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .id(line)
                        .transition(
                            .asymmetric(
                                insertion: .move(edge: .bottom).combined(with: .opacity),
                                removal: .move(edge: .top).combined(with: .opacity)
                            )
                        )
                }
                .frame(height: 17, alignment: .leading)
                .clipped()
                .animation(.easeOut(duration: 0.24), value: line)

                Text("和 \(name) 一起听 · \(player.current?.title ?? "")")
                    .font(.aevis(10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Image(systemName: "chevron.right")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .aevisGlass(cornerRadius: 13)
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("还在一起听：\(line)")
    }
}
