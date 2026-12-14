import SwiftUI

/// 语音气泡（2026-12-14）。
///
/// 形态照微信：左边播放/暂停三角，右边一排波形 + 时长；**宽度随时长变长**，
/// 播放时波形从左往右染色（进度就是 `VoicePlayer.progress`），不额外画进度条。
///
/// 数据来源只有 `Msg`：`audio`（相对路径）+ `duration` + `isVoice`。
/// 历史消息重进 App 照样能播 —— 文件在 `Documents/u-<账号>/voice/` 里，
/// 路径由 `VoiceStore.resolve` 按当前账号拼回（见该处注释：绝不能存绝对路径）。
struct VoiceBubble: View {
    let message: Msg
    let mine: Bool
    /// 跟随聊天字号设置，时长文字别比正文大。
    let fontSize: CGFloat
    /// 文件被清理/丢失时的提示入口（交给聊天页弹 toast，气泡自己不弹框）。
    var onMissing: (() -> Void)? = nil

    @ObservedObject private var player = VoicePlayer.shared

    private var duration: Double { max(0.1, message.duration) }
    private var seconds: Int { max(1, Int(duration.rounded())) }
    private var stamp: String { String(format: "%d:%02d", seconds / 60, seconds % 60) }
    private var playing: Bool { player.playingID == message.id }
    private var progress: Double { playing ? player.progress : 0 }

    /// 波形宽度：60pt 起步，最长 200pt（微信也是随时长变长，但不会撑满整行）。
    private var bubbleWidth: CGFloat {
        min(200, 78 + CGFloat(min(duration, 60)) * 2.1)
    }

    /// 波形柱高（0.25…1）。
    ///
    /// **不用随机数**：`body` 每次刷新都重算，随机会让波形原地抖动。
    /// 用「索引 + 时长」算一条固定的正弦形状，同一条语音永远是同一张波形。
    private var bars: [CGFloat] {
        let n = 22
        return (0..<n).map { i in
            let phase = Double(i) * 0.85 + duration * 1.7
            let v = 0.42 + 0.38 * abs(sin(phase)) + 0.14 * abs(cos(phase * 0.47))
            return CGFloat(min(1, max(0.22, v)))
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.ae(size: 12, weight: .semibold))
                .foregroundStyle(AE.accent)
                .frame(width: 16)

            HStack(alignment: .center, spacing: 2.5) {
                ForEach(Array(bars.enumerated()), id: \.offset) { pair in
                    let played = Double(pair.offset) / Double(max(1, bars.count - 1)) <= progress
                    Capsule(style: .continuous)
                        .fill(played && playing ? AE.accent : AE.textSecondary.opacity(0.45))
                        .frame(width: 2.2, height: 4 + pair.element * 16)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(stamp)
                .font(.ae(size: max(10.5, fontSize - 3)))
                .foregroundStyle(AE.textSecondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(width: bubbleWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AEGlass.bubbleRadius, style: .continuous)
            .fill(fill))
        .clipShape(RoundedRectangle(cornerRadius: AEGlass.bubbleRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: AEGlass.bubbleRadius, style: .continuous))
        .onTapGesture { tap() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("语音消息 \(stamp)\(playing ? "，正在播放" : "")")
        .accessibilityValue(message.content)
        .accessibilityHint("点一下\(playing ? "暂停" : "播放")")
        .accessibilityAddTraits(.isButton)
    }

    /// 气泡底色：和 `ChatView.bubbleFill` 同一套数值（那边是 private，这里只复制常量用法，
    /// 不复制魔法数 —— 颜色全部来自 `AEGlass`）。
    private var fill: Color {
        if mine {
            return Color.adaptive(
                dark: Color.hex(0x2E3A57).opacity(0.68),
                light: Color.white.opacity(AEGlass.bubbleFillOpacity))
        }
        return Color.adaptive(
            dark: Color.hex(0x232630).opacity(AEGlass.bubbleDarkFillOpacity),
            light: Color.white.opacity(AEGlass.bubbleFillOpacity))
    }

    private func tap() {
        guard let url = VoiceStore.resolve(message.audio) else {
            onMissing?()
            return
        }
        player.toggle(id: message.id, url: url)
    }
}

/// 「这段语音没转出文字」确认页里的**试听条**（2026-12-14）。
///
/// 单独做一个 View 只为一件事：`@ObservedObject` 挂上播放器，播放/暂停图标才会跟着状态翻。
/// 塞在 `ChatView` 的方法里是拿不到这个刷新的（那边的 `body` 不观察 `VoicePlayer`）。
struct VoicePreviewRow: View {
    let id: UUID
    let url: URL?
    let duration: Double

    @ObservedObject private var player = VoicePlayer.shared

    private var playing: Bool { player.playingID == id }
    private var stamp: String {
        let secs = max(1, Int(duration.rounded()))
        return String(format: "%d:%02d", secs / 60, secs % 60)
    }

    var body: some View {
        Button {
            guard let url else { return }
            player.toggle(id: id, url: url)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                    .font(.ae(size: 20))
                    .foregroundStyle(AE.accent)
                Text(playing ? "正在试听 \(stamp)" : "试听 \(stamp)")
                    .font(.ae(size: 13))
                    .foregroundStyle(AE.textPrimary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(url == nil)
        .opacity(url == nil ? 0.5 : 1)
    }
}
